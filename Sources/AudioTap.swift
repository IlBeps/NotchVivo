import AudioToolbox
import CoreAudio
import Foundation

/// I 5 livelli correnti, condivisi tra audio e grafica.
final class LevelStore {
    private let lock = NSLock()
    private var values = [Float](repeating: 0, count: 5)
    private var heard = false
    private var lastSignal = Date()

    /// nil finché non è arrivato suono vero.
    func current() -> [Float]? {
        lock.lock(); defer { lock.unlock() }
        return heard ? values : nil
    }

    /// Secondi trascorsi senza sentire nulla.
    var silence: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(lastSignal)
    }

    func update(_ new: [Float], hasSignal: Bool) {
        lock.lock(); defer { lock.unlock() }
        if hasSignal {
            heard = true
            lastSignal = Date()
        }
        values = new
    }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        values = [Float](repeating: 0, count: 5)
        heard = false
        lastSignal = Date()
    }
}

/// Divide il suono in 5 bande (dai bassi agli alti) e ne segue i colpi.
final class BandAnalyzer {
    private struct Band {
        var b0: Float = 0, a1: Float = 0, a2: Float = 0
        var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
        var peak: Float = 0.001, floor: Float = 0
    }

    private var bands: [Band] = []

    init(sampleRate: Double) {
        for center in [70.0, 220.0, 700.0, 2200.0, 6500.0] {
            let w = 2 * Double.pi * center / sampleRate
            let alpha = sin(w) / (2 * 0.9)
            var band = Band()
            band.b0 = Float(alpha / (1 + alpha))
            band.a1 = Float(-2 * cos(w) / (1 + alpha))
            band.a2 = Float((1 - alpha) / (1 + alpha))
            bands.append(band)
        }
    }

    func process(_ samples: [Float], seconds: Float) -> [Float] {
        var out = [Float](repeating: 0, count: 5)
        guard !samples.isEmpty else { return out }
        for i in 0..<5 {
            var b = bands[i]
            var sum: Float = 0
            for x in samples {
                let y = b.b0 * (x - b.x2) - b.a1 * b.y1 - b.a2 * b.y2
                b.x2 = b.x1; b.x1 = x
                b.y2 = b.y1; b.y1 = y
                sum += y * y
            }
            let rms = (sum / Float(samples.count)).squareRoot()
            // Il massimo e il minimo recenti si adattano al volume del brano.
            b.peak = max(rms, b.peak * exp(-seconds / 4), 0.0005)
            b.floor = min(rms, b.floor + (rms - b.floor) * (1 - exp(-seconds / 2)))
            let low = b.floor * 0.8
            let v = (rms - low) / max(b.peak - low, 0.0001)
            out[i] = min(max(v, 0), 1)
            bands[i] = b
        }
        return out
    }
}

/// Ascolta solo l'audio di Spotify (macOS 14.2+). Niente viene registrato o salvato.
final class SpotifyAudioTap {
    private let store: LevelStore
    private let queue = DispatchQueue(label: "notchvivo.tap")
    private let ioQueue = DispatchQueue(label: "notchvivo.tap.io", qos: .userInteractive)

    private var timer: DispatchSourceTimer?
    private var processes: [AudioObjectID] = []
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var retryAfter = Date.distantPast
    private var useOutputClock = false
    private var triedOutputClock = false

    init(store: LevelStore) { self.store = store }

    func setActive(_ active: Bool) {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            guard active else { teardown(); return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 1.0)
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }
    }

    func shutdown() {
        queue.sync {
            timer?.cancel()
            timer = nil
            teardown()
        }
    }

    private func tick() {
        let found = Self.spotifyProcesses()
        guard !found.isEmpty else { teardown(); return }
        let running = deviceID != AudioObjectID(kAudioObjectUnknown)
        if running && found == processes {
            // Solo silenzio mentre Spotify suona: capita se il permesso è appena stato dato
            // o se macOS smette di consegnare l'audio. Si ricrea tutto, provando anche
            // ad agganciarsi all'uscita audio.
            if store.silence > (triedOutputClock ? 10 : 3) {
                useOutputClock.toggle()
                triedOutputClock = true
                teardown()
                build(found)
            }
            return
        }
        guard Date() >= retryAfter else { return }
        teardown()
        build(found)
    }

    private func build(_ targets: [AudioObjectID]) {
        let description = CATapDescription(stereoMixdownOfProcesses: targets)
        description.uuid = UUID()
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return failed() }
        tapID = tap

        var config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "NotchVivo",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true
            ] as [String: Any]]
        ]
        if useOutputClock, let uid = Self.defaultOutputUID() {
            config[kAudioAggregateDeviceMainSubDeviceKey] = uid
            config[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: uid]]
        }
        var device = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(config as CFDictionary, &device) == noErr else { return failed() }
        deviceID = device

        let rate = Self.sampleRate(ofTap: tap)
        let analyzer = BandAnalyzer(sampleRate: rate)
        let store = self.store
        var proc: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, ioQueue) { _, input, _, _, _ in
            let samples = Self.mono(input)
            guard !samples.isEmpty else { return }
            let hasSignal = samples.contains { abs($0) > 0.0002 }
            let levels = analyzer.process(samples, seconds: Float(Double(samples.count) / rate))
            store.update(levels, hasSignal: hasSignal)
        }
        guard status == noErr, let proc else { return failed() }
        procID = proc
        guard AudioDeviceStart(device, proc) == noErr else { return failed() }
        processes = targets
    }

    private func failed() {
        teardown()
        retryAfter = Date().addingTimeInterval(10)
    }

    private func teardown() {
        let unknown = AudioObjectID(kAudioObjectUnknown)
        if deviceID != unknown {
            if let procID {
                AudioDeviceStop(deviceID, procID)
                AudioDeviceDestroyIOProcID(deviceID, procID)
            }
            AudioHardwareDestroyAggregateDevice(deviceID)
        }
        if tapID != unknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        deviceID = unknown
        tapID = unknown
        processes = []
        store.reset()
    }

    // MARK: Core Audio

    /// Ultimo buffer (quello del tap) ridotto a un canale solo.
    private static func mono(_ input: UnsafePointer<AudioBufferList>) -> [Float] {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let buffer = list.last, let data = buffer.mData else { return [] }
        let channels = max(Int(buffer.mNumberChannels), 1)
        let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
        let frames = count / channels
        guard frames > 0 else { return [] }
        let source = data.assumingMemoryBound(to: Float.self)
        var out = [Float](repeating: 0, count: frames)
        for f in 0..<frames {
            var sum: Float = 0
            for c in 0..<channels { sum += source[f * channels + c] }
            out[f] = sum / Float(channels)
        }
        return out
    }

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    /// Tutti i processi che stanno usando l'audio.
    static func allProcesses() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { $0 != 0 }
    }

    /// Spotify può suonare dal processo principale o da un suo "helper".
    private static func spotifyProcesses() -> [AudioObjectID] {
        allProcesses().filter { id in
            (string(id, kAudioProcessPropertyBundleID) ?? "").hasPrefix("com.spotify.client")
        }.sorted()
    }

    private static func sampleRate(ofTap tap: AudioObjectID) -> Double {
        var addr = address(kAudioTapPropertyFormat)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tap, &addr, 0, nil, &size, &format) == noErr,
              format.mSampleRate > 0 else { return 48000 }
        return format.mSampleRate
    }

    private static func defaultOutputUID() -> String? {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr
        else { return nil }
        return string(device, kAudioDevicePropertyDeviceUID)
    }
}
