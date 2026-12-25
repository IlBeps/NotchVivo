import AppKit
import SwiftUI

/// Legge da Spotify brano, stato e copertina, e gli manda i comandi.
@MainActor
final class SpotifyMonitor: NSObject {
    static let bundleID = "com.spotify.client"

    private let model: NotchModel
    private let scripts = DispatchQueue(label: "notchvivo.spotify", qos: .userInitiated)
    private var artworkTrack: String?

    init(model: NotchModel) {
        self.model = model
        super.init()
    }

    func start() {
        // Spotify annuncia da solo ogni play, pausa e cambio brano.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(playbackChanged(_:)),
            name: Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil,
            suspensionBehavior: .deliverImmediately)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(appLaunched(_:)),
                              name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(appQuit(_:)),
                              name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        refresh()
    }

    private var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    func send(_ command: SpotifyCommand) {
        guard isRunning else { return }
        let source = "tell application \"Spotify\" to \(command.rawValue)"
        scripts.async { _ = Self.run(source) }
    }

    func seek(to seconds: Double) {
        guard isRunning else { return }
        // Secondi interi: i decimali cambierebbero scrittura con la lingua del Mac.
        let source = "tell application \"Spotify\" to set player position to \(Int(seconds.rounded()))"
        scripts.async { _ = Self.run(source) }
    }

    // MARK: Notifiche

    @objc private func playbackChanged(_ note: Notification) {
        guard isOn(.spotify) else { return }
        let info = note.userInfo ?? [:]
        let state = info["Player State"] as? String ?? ""
        guard state != "Stopped" else { clear(); return }
        let id = info["Track ID"] as? String ?? ""
        let title = info["Name"] as? String ?? ""
        guard !id.isEmpty || !title.isEmpty else { refresh(); return }
        let ms = (info["Duration"] as? NSNumber)?.doubleValue ?? 0
        let position = (info["Playback Position"] as? NSNumber)?.doubleValue ?? 0
        apply(track: Track(id: id, title: title,
                           artist: info["Artist"] as? String ?? "", duration: ms / 1000),
              playing: state == "Playing", position: position, artworkURL: nil)
    }

    @objc private func appLaunched(_ note: Notification) {
        guard isSpotify(note) else { return }
        onMain(after: 3) { [weak self] in self?.refresh() }
    }

    @objc private func appQuit(_ note: Notification) {
        if isSpotify(note) { clear() }
    }

    private func isSpotify(_ note: Notification) -> Bool {
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        return app?.bundleIdentifier == Self.bundleID
    }

    func clear() {
        model.isPlaying = false
        model.track = nil
        model.artwork = nil
        model.accent = .white
        artworkTrack = nil
    }

    // MARK: Lettura diretta

    /// Chiede a Spotify lo stato attuale (all'avvio e quando apri il notch).
    func refresh() {
        guard isOn(.spotify), isRunning else { return }
        scripts.async { [weak self] in
            guard let out = Self.run(Self.stateScript) else { return }
            let parts = out.components(separatedBy: "\n")
            guard parts.count >= 7 else { return }
            onMain { [weak self] in
                guard let self, self.isRunning, isOn(.spotify) else { return }
                guard parts[0] == "playing" || parts[0] == "paused" else { return }
                // Con il Mac in italiano i decimali arrivano con la virgola.
                let position = Double(parts[1].replacingOccurrences(of: ",", with: ".")) ?? 0
                let ms = Double(parts[2].replacingOccurrences(of: ",", with: ".")) ?? 0
                self.apply(track: Track(id: parts[3], title: parts[4], artist: parts[5], duration: ms / 1000),
                           playing: parts[0] == "playing", position: position,
                           artworkURL: URL(string: parts[6]))
            }
        }
    }

    nonisolated private static let stateScript = """
    if application "Spotify" is running then
        tell application "Spotify"
            set t to current track
            set art to ""
            try
                set art to artwork url of t
            end try
            return (player state as text) & linefeed & (player position as text) & linefeed & (duration of t as text) & linefeed & (id of t) & linefeed & (name of t) & linefeed & (artist of t) & linefeed & art & linefeed & "."
        end tell
    end if
    """

    nonisolated private static func run(_ source: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .newlines)
    }

    // MARK: Aggiornamento

    private func apply(track: Track, playing: Bool, position: Double, artworkURL: URL?) {
        let newSong = model.track != nil && model.track?.id != track.id
        if model.track != track { model.track = track }
        if newSong {
            model.scrub = nil
            if playing { model.peek() }
        }
        model.position = position
        model.positionDate = Date()
        model.isPlaying = playing
        guard artworkTrack != track.id else { return }
        artworkTrack = track.id
        if let artworkURL, artworkURL.scheme != nil {
            loadArtwork(artworkURL, for: track.id)
        } else {
            findArtwork(for: track.id)
        }
    }

    /// Indirizzo della copertina dal servizio pubblico oEmbed di Spotify, senza login.
    private func findArtwork(for id: String) {
        guard id.hasPrefix("spotify:") else { model.artwork = nil; model.accent = .white; return }
        var parts = URLComponents(string: "https://open.spotify.com/oembed")
        parts?.queryItems = [URLQueryItem(name: "url", value: id)]
        guard let url = parts?.url else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let art = (json?["thumbnail_url"] as? String).flatMap { URL(string: $0) }
            onMain { [weak self] in
                guard let self, self.artworkTrack == id else { return }
                if let art {
                    self.loadArtwork(art, for: id)
                } else {
                    self.model.artwork = nil
                    self.model.accent = .white
                    self.artworkTrack = nil   // riprova alla prossima occasione
                }
            }
        }.resume()
    }

    private func loadArtwork(_ url: URL, for id: String) {
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            onMain { [weak self] in
                guard let self, self.artworkTrack == id else { return }
                guard let data, let image = NSImage(data: data) else {
                    self.model.artwork = nil
                    self.artworkTrack = nil
                    return
                }
                self.model.artwork = image
                self.model.accent = Self.accent(of: image)
            }
        }.resume()
    }

    /// Colore vivace preso dalla copertina, abbastanza chiaro da leggersi sul nero.
    private static func accent(of image: NSImage) -> Color {
        let n = 16
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return .white }
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: n, height: n,
                                      bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard drawn else { return .white }
        var r = 0.0, g = 0.0, b = 0.0, total = 0.0
        for i in 0..<(n * n) {
            let pr = Double(pixels[i * 4]) / 255
            let pg = Double(pixels[i * 4 + 1]) / 255
            let pb = Double(pixels[i * 4 + 2]) / 255
            let chroma = max(pr, pg, pb) - min(pr, pg, pb)
            let weight = chroma * chroma + 0.0005
            r += pr * weight; g += pg * weight; b += pb * weight; total += weight
        }
        let base = NSColor(srgbRed: CGFloat(r / total), green: CGFloat(g / total),
                           blue: CGFloat(b / total), alpha: 1)
        let saturation = base.saturationComponent
        if saturation < 0.12 { return .white }
        return Color(nsColor: NSColor(hue: base.hueComponent, saturation: min(saturation, 0.7),
                                      brightness: max(base.brightnessComponent, 0.9), alpha: 1))
    }
}
