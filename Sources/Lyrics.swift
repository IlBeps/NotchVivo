import Foundation

struct LyricLine: Equatable {
    var time: Double
    var text: String
}

/// Scarica il testo sincronizzato da LRCLIB (archivio libero, senza account).
/// Lavora solo se il tasto del testo è acceso: allora invia titolo e artista del brano.
@MainActor
final class LyricsController {
    private let model: NotchModel
    private let resync: @MainActor () -> Void
    private var loadedTrack: String?
    private var timer: Timer?
    private var ticks = 0

    init(model: NotchModel, resync: @escaping @MainActor () -> Void) {
        self.model = model
        self.resync = resync
    }

    func start() {
        model.onLyricsToggle = { [weak self] in self?.update() }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            onMain { [weak self] in self?.tick() }
        }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
        update()
    }

    private func tick() {
        guard model.lyricsOn else { return }
        update()
        ticks += 1
        // Ogni 5 secondi si riallinea, nel caso tu abbia spostato il brano da Spotify.
        if ticks % 5 == 0 && model.isPlaying && model.scrub == nil { resync() }
    }

    private func update() {
        guard model.lyricsOn, let track = model.track else {
            if loadedTrack != nil || !model.lyrics.isEmpty || model.lyricsState != .off {
                loadedTrack = nil
                model.lyrics = []
                model.lyricsState = .off
            }
            return
        }
        guard loadedTrack != track.id else { return }
        loadedTrack = track.id
        model.lyrics = []
        model.lyricsState = .loading
        fetch(track)
    }

    private func fetch(_ track: Track) {
        var parts = URLComponents(string: "https://lrclib.net/api/search")
        parts?.queryItems = [URLQueryItem(name: "track_name", value: Self.clean(track.title)),
                             URLQueryItem(name: "artist_name", value: track.artist)]
        // URLComponents lascia il "+" com'è, ma i server lo leggono come spazio.
        let query = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        parts?.percentEncodedQuery = query
        guard let url = parts?.url else { model.lyricsState = .missing; return }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("NotchVivo/1.1 (app personale per macOS)", forHTTPHeaderField: "User-Agent")
        let duration = track.duration
        let id = track.id
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            let lines = Self.best(in: data, duration: duration)
            onMain { [weak self] in
                guard let self, self.loadedTrack == id else { return }
                self.model.lyrics = lines
                self.model.lyricsState = lines.isEmpty ? .missing : .ready
            }
        }.resume()
    }

    /// Toglie le aggiunte che confondono la ricerca, come "- Remastered 2011" o "(feat. ...)".
    nonisolated static func clean(_ title: String) -> String {
        var t = title
        if let r = t.range(of: " - ") { t = String(t[..<r.lowerBound]) }
        for mark in ["(feat", "[feat", "(with ", "(ft"] {
            if let r = t.range(of: mark, options: .caseInsensitive) { t = String(t[..<r.lowerBound]) }
        }
        let trimmed = t.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? title : trimmed
    }

    /// Tra i risultati sceglie la versione con la durata più vicina al brano.
    nonisolated private static func best(in data: Data?, duration: Double) -> [LyricLine] {
        guard let data, let json = try? JSONSerialization.jsonObject(with: data),
              let results = json as? [[String: Any]] else { return [] }
        var chosen: String?
        var smallest = 4.0
        for r in results {
            guard let text = r["syncedLyrics"] as? String, !text.isEmpty,
                  let d = (r["duration"] as? NSNumber)?.doubleValue else { continue }
            let gap = abs(d - duration)
            if gap < smallest { smallest = gap; chosen = text }
        }
        return chosen.map(parse) ?? []
    }

    /// Formato LRC: "[01:23.45] riga", anche con più tempi sulla stessa riga.
    nonisolated static func parse(_ lrc: String) -> [LyricLine] {
        var out: [LyricLine] = []
        for raw in lrc.components(separatedBy: .newlines) {
            var rest = Substring(raw)
            var times: [Double] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let stamp = rest[rest.index(after: rest.startIndex)..<close].split(separator: ":")
                if stamp.count == 2, let m = Double(stamp[0]), let s = Double(stamp[1]) {
                    times.append(m * 60 + s)
                }
                rest = rest[rest.index(after: close)...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            for t in times { out.append(LyricLine(time: t, text: text)) }
        }
        return out.sorted { $0.time < $1.time }
    }
}
