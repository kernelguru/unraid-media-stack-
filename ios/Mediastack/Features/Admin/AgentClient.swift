import Foundation

enum AgentError: LocalizedError {
    /// Kein Login gespeichert oder der gespeicherte Login gilt nicht mehr.
    case notLoggedIn
    case badCredentials(String)
    /// Es läuft bereits ein Script-Lauf (HTTP 409).
    case busy(String)
    /// nginx lehnt die Anfrage ab, meist weil die Adresse nicht im LAN liegt (HTTP 403).
    case forbidden
    case server(Int, String?)
    case network(Error)
    case decoding(Error)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn:
            return "Bitte mit dem Admin-Login anmelden."
        case let .badCredentials(message):
            return message
        case let .busy(message):
            return message
        case .forbidden:
            return "Der Server lehnt Admin-Aktionen von dieser Adresse ab. Sie gehen nur im Heimnetz oder per VPN (bei Tailscale DASHBOARD_ALLOW_NETS setzen)."
        case let .server(code, message):
            return message ?? "Der Agent antwortet mit HTTP \(code)."
        case let .network(error):
            return DashboardError.network(error).errorDescription
        case let .decoding(error):
            return "Unerwartete Antwort vom Agent (\(error.localizedDescription))."
        }
    }
}

/// Client für den mediastack-agent hinter /api/ des Dashboards.
///
/// Login-Daten liegen in der Keychain (`agent.user`, `agent.pass`, `agent.token`).
/// Läuft eine Sitzung ab (z. B. nach einem Neustart eines älteren Agents), meldet
/// sich der Client einmal neu an und wiederholt die Anfrage.
actor AgentClient {
    static let userAccount = "agent.user"
    static let passAccount = "agent.pass"
    static let tokenAccount = "agent.token"

    let baseURL: URL
    /// nil = AppNetwork.shared (folgt dem NetBird-Proxy, auch wenn er später eingeschaltet wird)
    private let customSession: URLSession?
    private var session: URLSession { customSession ?? AppNetwork.shared }
    private var token: String?
    /// Merkt sich das Ende des Protokolls für tailLog, damit nicht jedes Mal alles geladen wird.
    private var tailCache: (offset: Int, lines: [String], started: String?)?

    init(baseURL: URL, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.customSession = session
        self.token = KeychainStore.get(Self.tokenAccount)
    }

    // MARK: Login

    static var savedUser: String? { KeychainStore.get(userAccount) }
    static var hasCredentials: Bool { KeychainStore.get(passAccount) != nil }

    /// Meldet an und speichert Benutzer und Passwort für den automatischen Re-Login.
    func login(user: String, password: String) async throws {
        try await authenticate(user: user, password: password)
        KeychainStore.set(user, for: Self.userAccount)
        KeychainStore.set(password, for: Self.passAccount)
    }

    /// Meldet beim Agent ab und löscht Token und Passwort (der Benutzername bleibt).
    func logout() async {
        if token != nil {
            _ = try? await raw("POST", "logout", body: [:], token: token)
        }
        setToken(nil)
        KeychainStore.delete(Self.passAccount)
    }

    // MARK: Endpunkte

    /// Version, laufender Job, Container und Image-Updates. Geht auch ohne Login;
    /// mit gespeichertem Login wird eine abgelaufene Sitzung dabei erneuert (`authed`).
    func info() async throws -> AgentInfo {
        let (data, code) = try await raw("GET", "info", token: token)
        try check(data, code)
        let info = try decode(AgentInfo.self, data)
        guard !info.authed, Self.hasCredentials else { return info }
        try await relogin()
        let (fresh, freshCode) = try await raw("GET", "info", token: token)
        try check(fresh, freshCode)
        return try decode(AgentInfo.self, fresh)
    }

    /// Protokoll ab Byte-Offset (max. 256 KB pro Abruf). `offset` der Antwort ist der nächste Startpunkt.
    func log(offset: Int = 0) async throws -> AgentLogChunk {
        let data = try await authed("GET", "log", query: [URLQueryItem(name: "offset", value: String(offset))])
        var chunk = try decode(AgentLogChunk.self, data)
        chunk.data = AgentText.clean(chunk.data)
        return chunk
    }

    /// Die letzten `maxLines` Zeilen des Protokolls und der Job-Zustand.
    /// Lädt nur, was seit dem letzten Aufruf dazugekommen ist.
    func tailLog(maxLines: Int) async throws -> AgentLogTail {
        var offset = tailCache?.offset ?? 0
        // Letztes Element = noch offene Zeile (leer, wenn das Log mit \n endet)
        var lines = tailCache?.lines ?? [""]
        var job = AgentJob(running: false, action: nil, started: nil, rc: nil)
        while true {
            let chunk = try await log(offset: offset)
            job = chunk.job
            if offset > 0, let cached = tailCache, cached.started != chunk.job.started {
                lines = [""]; offset = 0; tailCache = nil         // neuer Lauf: von vorn lesen
                continue
            }
            if chunk.offset < offset { lines = [""] }      // Log neu begonnen
            let read = chunk.offset - (chunk.offset < offset ? 0 : offset)
            offset = chunk.offset
            if !chunk.data.isEmpty {
                let parts = chunk.data.components(separatedBy: "\n")
                lines[lines.count - 1] += parts[0]
                lines.append(contentsOf: parts.dropFirst())
                if lines.count > maxLines * 4 { lines = Array(lines.suffix(maxLines * 2)) }
            }
            if read < 256 * 1024 { break }                   // Ende erreicht
        }
        tailCache = (offset, lines, job.started)
        var visible = lines
        while visible.last?.isEmpty == true { visible.removeLast() }
        return AgentLogTail(lines: Array(visible.suffix(maxLines)), job: job)
    }

    /// Startet einen Script-Lauf. Wirft `.busy`, wenn schon einer läuft.
    func run(_ action: AgentAction) async throws {
        _ = try await authed("POST", "run", body: ["action": action.rawValue])
        tailCache = nil
    }

    /// Lädt das Image eines Containers neu und legt ihn bei einem neuen Image neu an
    /// (Script-Lauf "update-ct", ab API 3). Wirft `.busy`, wenn schon ein Lauf läuft.
    func updateContainer(_ name: String) async throws {
        _ = try await authed("POST", "run", body: ["action": "update-ct", "container": name])
        tailCache = nil
    }

    /// InfiniDysk-2.x-Versionen (ghcr.io) mit Verlauf stabil/defekt (ab API 4).
    func infinidyskVersions(refresh: Bool = false) async throws -> NDVersions {
        let query = refresh ? [URLQueryItem(name: "refresh", value: "1")] : []
        return try decode(NDVersions.self, try await authed("GET", "infinidysk", query: query))
    }

    /// Installiert eine InfiniDysk-Version (latest, nightly, vX.Y.Z), testet sie und rollt bei Fehler zurück.
    func installInfinidysk(version: String) async throws {
        _ = try await authed("POST", "run", body: ["action": "infinidysk-version", "version": version])
        tailCache = nil
    }

    /// Startet einen Container neu. Gibt true zurück, wenn sich der Agent selbst neu startet.
    @discardableResult
    func restart(container: String) async throws -> Bool {
        let data = try await authed("POST", "restart", body: ["container": container])
        struct Reply: Decodable {
            var isSelf: Bool?
            enum CodingKeys: String, CodingKey { case isSelf = "self" }
        }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.isSelf ?? false
    }

    /// Abgleich Plex-Watchlist → Seerr (nil, wenn er im Script aus ist). Geht ohne Login.
    func watchlistBridge() async throws -> WatchlistBridge? {
        let (data, code) = try await raw("GET", "info", token: token)
        try check(data, code)
        struct Reply: Decodable {
            var system: Systems?
            struct Systems: Decodable {
                var watchlist: WatchlistBridge?
                enum CodingKeys: String, CodingKey { case watchlist = "plex-watchlist" }
            }
        }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.system?.watchlist
    }

    /// Watchlist sofort abgleichen statt erst beim nächsten 2-Minuten-Takt (Admin).
    func syncWatchlist() async throws {
        _ = try await authed("POST", "restart", body: ["container": "plex-watchlist"])
    }

    /// Prowlarr-Indexer-Statistik (Aufrufe, Grabs) der letzten 1, 7 oder 30 Tage. Geht ohne Login.
    func indexerStats(days: Int) async throws -> IndexerStats {
        let (data, code) = try await raw("GET", "indexerstats", query: [URLQueryItem(name: "days", value: String(days))], token: token)
        try check(data, code)
        return try decode(IndexerStats.self, data)
    }

    // MARK: intern

    private func setToken(_ value: String?) {
        token = value
        KeychainStore.set(value, for: Self.tokenAccount)
    }

    private func authenticate(user: String, password: String) async throws {
        let (data, code) = try await raw("POST", "login", body: ["user": user, "pass": password], token: nil)
        if code == 401 {
            throw AgentError.badCredentials(Self.message(data) ?? "Benutzer oder Passwort falsch.")
        }
        try check(data, code)
        struct Reply: Decodable { var token: String }
        setToken(try decode(Reply.self, data).token)
    }

    /// Neu anmelden mit den gespeicherten Zugangsdaten.
    private func relogin() async throws {
        guard let user = KeychainStore.get(Self.userAccount),
              let pass = KeychainStore.get(Self.passAccount) else { throw AgentError.notLoggedIn }
        do {
            try await authenticate(user: user, password: pass)
        } catch AgentError.badCredentials {
            KeychainStore.delete(Self.passAccount)   // Passwort geändert -> neu eingeben
            throw AgentError.notLoggedIn
        }
    }

    /// Anfrage mit Login; bei 401 einmal neu anmelden und wiederholen.
    private func authed(_ method: String, _ path: String, query: [URLQueryItem] = [],
                        body: [String: String]? = nil) async throws -> Data {
        if token == nil { try await relogin() }
        var (data, code) = try await raw(method, path, query: query, body: body, token: token)
        if code == 401 {
            setToken(nil)
            try await relogin()
            (data, code) = try await raw(method, path, query: query, body: body, token: token)
            if code == 401 { setToken(nil); throw AgentError.notLoggedIn }
        }
        try check(data, code)
        return data
    }

    private func raw(_ method: String, _ path: String, query: [URLQueryItem] = [],
                     body: [String: String]? = nil, token: String?) async throws -> (Data, Int) {
        var url = baseURL.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("1", forHTTPHeaderField: "X-Mediastack")      // Pflicht für POST (CSRF-Schutz)
        if let token { request.setValue(token, forHTTPHeaderField: "X-Auth-Token") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            throw AgentError.network(error)
        }
    }

    private func check(_ data: Data, _ code: Int) throws {
        switch code {
        case 200..<300: return
        case 401: throw AgentError.notLoggedIn
        case 403: throw AgentError.forbidden
        case 409: throw AgentError.busy(Self.message(data) ?? "Es läuft bereits eine Aktion.")
        default: throw AgentError.server(code, Self.message(data))
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw AgentError.decoding(error) }
    }

    private static func message(_ data: Data) -> String? {
        struct Reply: Decodable { var error: String? }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.error
    }
}

/// Ein Client pro Server-Adresse, damit Token und Log-Cache geteilt werden.
@MainActor
enum AgentClients {
    private static var clients: [URL: AgentClient] = [:]

    static func client(for url: URL) -> AgentClient {
        if let client = clients[url] { return client }
        let client = AgentClient(baseURL: url)
        clients = [url: client]                    // nur der aktuelle Server
        return client
    }
}

extension ServerStore {
    /// Agent-Client für den eingerichteten Server (nil ohne Server).
    var agent: AgentClient? {
        config.map { AgentClients.client(for: $0.agentURL) }
    }
}
