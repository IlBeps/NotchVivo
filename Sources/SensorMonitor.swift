import AppKit
import CoreAudio
import CoreMediaIO

struct SensorState: Equatable {
    var camera = false
    /// Nome dell'app che usa il microfono, se c'è.
    var micApp: String?

    var mic: Bool { micApp != nil }
    var active: Bool { camera || mic }
}

/// Controlla se webcam o microfono sono accesi, senza usarli.
final class SensorMonitor {
    var onChange: (@MainActor (SensorState) -> Void)?

    private let queue = DispatchQueue(label: "notchvivo.sensors", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var last = SensorState()

    func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1.2, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in self?.check() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        queue.async { [weak self] in self?.last = SensorState() }
    }

    private func check() {
        let now = SensorState(camera: Self.cameraRunning(), micApp: Self.appUsingMic())
        guard now != last else { return }
        last = now
        let report = onChange
        onMain { report?(now) }
    }

    // MARK: Microfono

    private static func appUsingMic() -> String? {
        for id in SpotifyAudioTap.allProcesses() {
            guard number(id, kAudioProcessPropertyIsRunningInput) == 1 else { continue }
            let pid = pid_t(bitPattern: number(id, kAudioProcessPropertyPID) ?? 0)
            // Noi ascoltiamo l'uscita di Spotify, non il microfono.
            guard pid != ProcessInfo.processInfo.processIdentifier,
                  let bundle = SpotifyAudioTap.string(id, kAudioProcessPropertyBundleID), !bundle.isEmpty,
                  // L'ascolto di "Ehi Siri" è sempre acceso: non conta.
                  !bundle.lowercased().hasPrefix("com.apple.corespeech") else { continue }
            return name(bundle: bundle, pid: pid)
        }
        return nil
    }

    private static func name(bundle: String, pid: pid_t) -> String {
        if bundle.hasPrefix("com.apple.WebKit") { return "Safari" }
        // I browser usano un processo di servizio: si risale all'app vera.
        var main = bundle
        if let r = bundle.range(of: ".helper", options: .caseInsensitive) { main = String(bundle[..<r.lowerBound]) }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: main).first,
           let name = app.localizedName { return name }
        return NSRunningApplication(processIdentifier: pid)?.localizedName ?? bundle
    }

    private static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var addr = SpotifyAudioTap.address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    // MARK: Webcam

    private static func cameraAddress(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private static func cameraRunning() -> Bool {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var addr = cameraAddress(Int(kCMIOHardwarePropertyDevices))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &addr, 0, nil, size, &used, &ids) == noErr else { return false }
        for id in ids where id != 0 {
            var running = cameraAddress(Int(kCMIODevicePropertyDeviceIsRunningSomewhere))
            var value: UInt32 = 0
            var got: UInt32 = 0
            let length = UInt32(MemoryLayout<UInt32>.size)
            if CMIOObjectGetPropertyData(id, &running, 0, nil, length, &got, &value) == noErr, value != 0 {
                return true
            }
        }
        return false
    }
}
