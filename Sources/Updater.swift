import AppKit
import CryptoKit
import SwiftUI

/// Una versione pubblicata nelle Releases di GitHub.
struct Release: Equatable {
    var version: String
    var page: URL
    var dmg: URL
    var size: Int
    var sha256: String
}

/// Cerca una versione nuova su GitHub e la installa quando clicchi l'avviso.
@MainActor
final class Updater {
    enum Problem: LocalizedError {
        case server, release, location, download, content, tool(String)

        var errorDescription: String? {
            switch self {
            case .server: return "GitHub non risponde, riprova più tardi"
            case .release: return "La versione pubblicata non è completa"
            case .location: return "Sposta NotchVivo in Applicazioni"
            case .download: return "Il file scaricato non è integro"
            case .content: return "Il contenuto del DMG non è quello atteso"
            case .tool(let name): return "Operazione non riuscita (\(name))"
            }
        }
    }

    var onNotice: (Notice) -> Void = { _ in }
    /// Versione pronta da installare, per la voce del menu ✨.
    var onAvailable: (String) -> Void = { _ in }
    /// Se l'installazione fallisce, resta la strada a mano.
    var onFallback: (URL) -> Void = { NSWorkspace.shared.open($0) }

    private(set) var available: Release?
    private let feed: URL
    private let trusted: (URL) -> Bool
    private var timer: Timer?
    private var lastCheck = Date.distantPast
    private var checking = false
    private var installing = false

    static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    init(feed: URL = URL(string: "https://api.github.com/repos/IlBeps/NotchVivo/releases/latest")!,
         trusted: @escaping (URL) -> Bool = {
             $0.scheme == "https" && $0.host == "github.com" && $0.path.hasPrefix("/IlBeps/NotchVivo/")
         }) {
        self.feed = feed
        self.trusted = trusted
    }

    // MARK: Controllo

    /// All'avvio e poi una volta al giorno. Senza rete si riprova dopo un'ora.
    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            onMain { [weak self] in self?.checkIfDue() }
        }
        t.tolerance = 300
        RunLoop.main.add(t, forMode: .common)
        timer = t
        onMain(after: 15) { [weak self] in self?.checkIfDue() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func checkIfDue() {
        guard timer != nil, Date().timeIntervalSince(lastCheck) > 86400 else { return }
        check(byHand: false)
    }

    /// A mano risponde sempre; da solo parla solo se c'è una versione nuova, una volta per versione.
    func check(byHand: Bool) {
        guard !checking, !installing else { return }
        checking = true
        Task {
            defer { checking = false }
            do {
                let release = try await latest()
                lastCheck = Date()
                guard Self.isNewer(release.version, than: Self.current) else {
                    available = nil
                    if byHand { onNotice(Self.upToDate) }
                    return
                }
                available = release
                onAvailable(release.version)
                let defaults = UserDefaults.standard
                if byHand || defaults.string(forKey: "updateNotified") != release.version {
                    defaults.set(release.version, forKey: "updateNotified")
                    onNotice(Self.notice(version: release.version))
                }
            } catch {
                if byHand { onNotice(Self.failed("Controllo non riuscito", error)) }
            }
        }
    }

    private func latest() async throws -> Release {
        struct Reply: Decodable {
            struct Asset: Decodable {
                var name: String
                var size: Int
                var digest: String?
                var browser_download_url: URL
            }
            var tag_name: String
            var html_url: URL
            var assets: [Asset]
        }
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { throw Problem.server }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
              let asset = reply.assets.first(where: { $0.name.hasSuffix(".dmg") }),
              let digest = asset.digest, digest.hasPrefix("sha256:"),
              trusted(asset.browser_download_url), trusted(reply.html_url) else { throw Problem.release }
        let tag = reply.tag_name
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, page: reply.html_url,
                       dmg: asset.browser_download_url, size: asset.size,
                       sha256: String(digest.dropFirst("sha256:".count)))
    }

    /// Confronta i numeri uno a uno: 1.10 viene dopo 1.9.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    // MARK: Installazione

    /// Scarica, controlla, sostituisce l'app e la riapre. Se qualcosa non torna, l'app resta com'è.
    func install() {
        guard let release = available, !installing else { return }
        installing = true
        onNotice(Notice(symbol: "arrow.down.circle", title: "Scarico NotchVivo \(release.version)",
                        subtitle: "Si riaprirà da sola", detail: nil, color: .cyan))
        Task {
            do {
                try await replaceApp(with: release)
                UserDefaults.standard.set(release.version, forKey: "updateInstalled")
                try relaunch()
            } catch {
                installing = false
                onNotice(Self.failed("Aggiornamento non riuscito", error))
                onFallback(release.page)
            }
        }
    }

    private func replaceApp(with release: Release) async throws {
        let files = FileManager.default
        let app = Bundle.main.bundleURL
        // Aperta dal DMG o dai Download, macOS la esegue da una copia di sola lettura.
        guard app.pathExtension == "app", !app.path.contains("/AppTranslocation/"),
              files.isWritableFile(atPath: app.path),
              files.isWritableFile(atPath: app.deletingLastPathComponent().path) else { throw Problem.location }

        let work = files.temporaryDirectory.appendingPathComponent("NotchVivo-\(UUID().uuidString)")
        let disk = work.appendingPathComponent("disco")
        try files.createDirectory(at: disk, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }

        guard let (downloaded, response) = try? await URLSession.shared.download(from: release.dmg),
              (response as? HTTPURLResponse)?.statusCode == 200 else { throw Problem.server }
        let dmg = work.appendingPathComponent("NotchVivo.dmg")
        try files.moveItem(at: downloaded, to: dmg)
        let data = try Data(contentsOf: dmg)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == release.size, hash == release.sha256.lowercased() else { throw Problem.download }

        // Vicino all'app, così lo scambio finale è immediato.
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: app, create: true)
        defer { try? files.removeItem(at: staging) }
        let new = staging.appendingPathComponent("NotchVivo.app")

        try await Self.run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-quiet",
                                                "-mountpoint", disk.path, dmg.path])
        do {
            try await Self.run("/usr/bin/ditto", [disk.appendingPathComponent("NotchVivo.app").path, new.path])
        } catch {
            try? await Self.run("/usr/bin/hdiutil", ["detach", "-force", "-quiet", disk.path])
            throw error
        }
        try? await Self.run("/usr/bin/hdiutil", ["detach", "-force", "-quiet", disk.path])

        let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info?["CFBundleShortVersionString"] as? String == release.version else { throw Problem.content }
        try await Self.run("/usr/bin/codesign", ["--verify", "--strict", "--deep", new.path])

        _ = try files.replaceItemAt(app, withItemAt: new)
    }

    /// Aspetta che questa copia si chiuda, azzera i permessi legati alla vecchia build e apre la nuova.
    private func relaunch() throws {
        let script = """
        i=0; while kill -0 "$1" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.2; i=$((i+1)); done
        for s in AppleEvents AudioCapture Calendar SystemPolicyDownloadsFolder; do
            /usr/bin/tccutil reset "$s" "$2" >/dev/null 2>&1
        done
        /usr/bin/open "$3"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", "\(ProcessInfo.processInfo.processIdentifier)",
                             Bundle.main.bundleIdentifier ?? "", Bundle.main.bundlePath]
        try process.run()
        NSApplication.shared.terminate(nil)
    }

    private nonisolated static func run(_ tool: String, _ arguments: [String]) async throws {
        let name = URL(fileURLWithPath: tool).lastPathComponent
        let status: Int32 = try await withCheckedThrowingContinuation { done in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume(throwing: Problem.tool(name))
            }
        }
        guard status == 0 else { throw Problem.tool(name) }
    }

    // MARK: Avvisi

    /// Al primo avvio dopo un aggiornamento, spiega perché macOS richiede i permessi.
    func announceIfUpdated() {
        let defaults = UserDefaults.standard
        guard let version = defaults.string(forKey: "updateInstalled") else { return }
        defaults.removeObject(forKey: "updateInstalled")
        guard version == Self.current else { return }
        onNotice(Notice(symbol: "checkmark.circle.fill", title: "NotchVivo è aggiornata",
                        subtitle: "Ora hai la \(version)", detail: "macOS può chiedere di nuovo i permessi",
                        color: .green))
    }

    static func notice(version: String, action: Notice.Action = .update) -> Notice {
        Notice(symbol: "arrow.down.circle.fill", title: "Nuova versione: \(version)",
               subtitle: "Clicca per aggiornare", detail: nil, color: .cyan, action: action)
    }

    private static var upToDate: Notice {
        Notice(symbol: "checkmark.circle.fill", title: "NotchVivo è aggiornata",
               subtitle: "Hai già l'ultima, la \(current)", detail: nil, color: .green)
    }

    private static func failed(_ title: String, _ error: Error) -> Notice {
        Notice(symbol: "exclamationmark.triangle.fill", title: title,
               subtitle: (error as? Problem)?.errorDescription ?? "Riprova più tardi", detail: nil, color: .orange)
    }
}
