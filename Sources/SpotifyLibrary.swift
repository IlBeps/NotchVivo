import AppKit
import CryptoKit
import Network

/// Il cuore: salva il brano tra i "Mi piace" con l'API ufficiale di Spotify.
/// Serve un account Premium e un proprio "Client ID" gratuito da developer.spotify.com.
@MainActor
final class SpotifyLibrary {
    private struct Session: Codable {
        var clientID: String
        var refreshToken: String
    }

    private struct Failure: Error { var status: Int }

    static let redirect = "http://127.0.0.1:8934/callback"
    private static let port: UInt16 = 8934

    var onMessage: (Notice) -> Void = { _ in }

    private let model: NotchModel
    private var session: Session?
    private var accessToken: String?
    private var accessExpiry = Date.distantPast
    private var refreshing: Task<String, Error>?
    private var listener: LoopbackListener?
    private var dialogOpen = false

    init(model: NotchModel) {
        self.model = model
        if let data = try? Data(contentsOf: Self.file) {
            session = try? JSONDecoder().decode(Session.self, from: data)
        }
    }

    // MARK: Cuore

    /// A ogni brano nuovo controlla se è già tra i preferiti.
    func trackChanged() {
        guard session != nil, let id = trackURI else { return }
        Task { [weak self] in
            guard let self, let data = try? await self.call("GET", "/contains", uri: id),
                  let answer = try? JSONDecoder().decode([Bool].self, from: data),
                  self.trackURI == id else { return }
            self.model.liked = answer.first ?? false
        }
    }

    func toggle() {
        guard session != nil else { openSetup(); return }
        guard let id = trackURI else { NSSound.beep(); return }
        let target = !model.liked
        model.liked = target
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.call(target ? "PUT" : "DELETE", "", uri: id)
            } catch {
                if self.trackURI == id { self.model.liked = !target }
                self.report((error as? Failure)?.status ?? 0)
            }
        }
    }

    private var trackURI: String? {
        guard let id = model.track?.id, id.hasPrefix("spotify:track:") else { return nil }
        return id
    }

    private func report(_ status: Int) {
        let text: String
        switch status {
        case 0: text = "Controlla la connessione e riprova"
        case 400, 401: text = "Collegamento scaduto: ricollega dal menu ✨"
        case 403: text = "Servono Premium e il tuo utente tra quelli dell'app"
        case 429: text = "Troppe richieste: riprova tra poco"
        default: text = "Spotify ha risposto con errore \(status)"
        }
        onMessage(Notice(symbol: "heart.slash", title: "Mi piace non salvato", subtitle: text,
                         detail: nil, color: .green))
    }

    // MARK: Richieste

    private func call(_ method: String, _ path: String, uri: String) async throws -> Data {
        let token = try await validToken()
        var parts = URLComponents(string: "https://api.spotify.com/v1/me/library" + path)
        parts?.queryItems = [URLQueryItem(name: "uris", value: uri)]
        guard let url = parts?.url else { throw Failure(status: 0) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if method == "PUT" { request.httpBody = Data() }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { accessToken = nil }
        guard (200..<300).contains(status) else { throw Failure(status: status) }
        return data
    }

    private func validToken() async throws -> String {
        if let accessToken, accessExpiry > Date() { return accessToken }
        if let refreshing { return try await refreshing.value }
        guard let session else { throw Failure(status: 401) }
        let task = Task { [weak self] () async throws -> String in
            guard let self else { throw Failure(status: 0) }
            return try await self.requestToken(clientID: session.clientID, [
                "grant_type": "refresh_token", "refresh_token": session.refreshToken,
                "client_id": session.clientID
            ])
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func requestToken(clientID: String, _ fields: [String: String]) async throws -> String {
        guard let url = URL(string: "https://accounts.spotify.com/api/token") else { throw Failure(status: 0) }
        var body = URLComponents()
        body.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        let encoded = (body.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(encoded.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure(status: status) }

        struct Answer: Decodable {
            var access_token: String
            var expires_in: Double
            var refresh_token: String?
        }
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        accessToken = answer.access_token
        accessExpiry = Date().addingTimeInterval(answer.expires_in - 60)
        if let refresh = answer.refresh_token {
            save(Session(clientID: clientID, refreshToken: refresh))
        }
        return answer.access_token
    }

    // MARK: Collegamento

    func openSetup() {
        guard !dialogOpen else { return }
        dialogOpen = true
        defer { dialogOpen = false }

        let alert = NSAlert()
        alert.messageText = session == nil ? "Collega Spotify per i Mi piace" : "Spotify è collegato"
        alert.informativeText = """
        Serve Spotify Premium. Si fa una volta sola:

        1. Premi "Apri il sito" e accedi con il tuo account Spotify.
        2. Crea un'app (Create app) con un nome a piacere.
        3. In "Redirect URI" incolla l'indirizzo qui sotto (te lo copio io) e premi Add:
        \(Self.redirect)
        4. Scegli "Web API", salva e copia il Client ID.
        5. Clicca di nuovo il cuore, incolla qui il Client ID e premi "Collega".
        """
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "Client ID (32 caratteri)"
        field.stringValue = session?.clientID ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Collega")
        alert.addButton(withTitle: "Apri il sito")
        alert.addButton(withTitle: "Annulla").keyEquivalent = "\u{1b}"
        if session != nil { alert.addButton(withTitle: "Scollega") }
        NSApplication.shared.activate(ignoringOtherApps: true)
        alert.window.level = .modalPanel
        alert.window.initialFirstResponder = field

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let id = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard id.count == 32, id.allSatisfy(\.isHexDigit) else {
                onMessage(Notice(symbol: "exclamationmark.circle", title: "Client ID non valido",
                                 subtitle: "Deve avere 32 lettere e numeri", detail: nil, color: .orange))
                return
            }
            login(clientID: id)
        case .alertSecondButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(Self.redirect, forType: .string)
            if let url = URL(string: "https://developer.spotify.com/dashboard") { NSWorkspace.shared.open(url) }
        case .alertThirdButtonReturn:
            break
        default:
            if session != nil { disconnect() }
        }
    }

    private func disconnect() {
        session = nil
        accessToken = nil
        model.liked = false
        try? FileManager.default.removeItem(at: Self.file)
    }

    /// Accesso nel browser: la password la vede solo Spotify, qui torna un codice monouso.
    private func login(clientID: String) {
        let verifier = Self.random(48)
        let state = Self.random(16)
        let challenge = Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))

        listener?.stop()
        let server = LoopbackListener()
        listener = server
        do {
            try server.start(port: Self.port) { [weak self] answer in
                guard let self, answer["state"] == state else { return }
                self.listener?.stop()
                self.listener = nil
                guard let code = answer["code"] else { self.report(401); return }
                self.finishLogin(clientID: clientID, code: code, verifier: verifier)
            }
        } catch {
            report(0)
            return
        }
        // Se non completi l'accesso, dopo 5 minuti si smette di aspettare.
        onMain(after: 300) { [weak self, weak server] in
            guard let self, let server, self.listener === server else { return }
            server.stop()
            self.listener = nil
        }

        var parts = URLComponents(string: "https://accounts.spotify.com/authorize")
        parts?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirect),
            URLQueryItem(name: "scope", value: "user-library-read user-library-modify"),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: state)
        ]
        if let url = parts?.url { NSWorkspace.shared.open(url) }
    }

    private func finishLogin(clientID: String, code: String, verifier: String) {
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.requestToken(clientID: clientID, [
                    "grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect,
                    "client_id": clientID, "code_verifier": verifier
                ])
                self.onMessage(Notice(symbol: "heart.fill", title: "Spotify collegato",
                                      subtitle: "Ora il cuore salva i brani", detail: nil, color: .green))
                self.trackChanged()
            } catch {
                self.report((error as? Failure)?.status ?? 0)
            }
        }
    }

    // MARK: Salvataggio

    /// Contiene solo il permesso di leggere e modificare i Mi piace, leggibile dal tuo utente.
    private static var file: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("NotchVivo", isDirectory: true).appendingPathComponent("spotify.json")
    }

    private func save(_ new: Session) {
        session = new
        guard let data = try? JSONEncoder().encode(new) else { return }
        let folder = Self.file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? data.write(to: Self.file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.file.path)
    }

    private static func random(_ count: Int) -> String {
        base64url(Data((0..<count).map { _ in UInt8.random(in: 0...255) }))
    }

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Riceve la risposta dell'accesso. Ascolta solo da questo Mac e solo durante il collegamento.
@MainActor
final class LoopbackListener {
    private var listener: NWListener?

    func start(port: UInt16, onAnswer: @escaping @MainActor ([String: String]) -> Void) throws {
        guard let number = NWEndpoint.Port(rawValue: port) else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: number)
        parameters.allowLocalEndpointReuse = true
        let l = try NWListener(using: parameters)
        l.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                let words = request.components(separatedBy: " ")
                let path = words.count > 1 ? words[1] : ""
                var answer: [String: String] = [:]
                if path.hasPrefix("/callback"), let parts = URLComponents(string: "http://127.0.0.1" + path) {
                    for item in parts.queryItems ?? [] { answer[item.name] = item.value }
                }
                let page = "<!doctype html><meta charset=utf-8><body style='font:18px -apple-system;text-align:center;padding-top:20vh'>Fatto, puoi chiudere questa pagina e tornare al notch."
                let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n" + page
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                let result = answer
                if !result.isEmpty { onMain { onAnswer(result) } }
            }
        }
        l.start(queue: .main)
        listener = l
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }
}
