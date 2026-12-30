import Foundation

// Plex: Anmeldung per Code (plex.tv/link), API des eigenen Servers (Port 32400) und
// die Watchlist des Kontos (discover.provider.plex.tv). Das Konto-Token liegt nur in der
// Keychain dieses Geräts, nie in apps.json.

enum PlexError: LocalizedError {
    case notLoggedIn
    case noServer
    case http(Int, String)
    case expired
    case unreadable

    var errorDescription: String? {
        switch self {
        case .notLoggedIn: return "Bitte bei Plex anmelden."
        case .noServer: return "Plex ist auf dem Server nicht aktiviert (fehlt in apps.json)."
        case .http(401, _): return "Plex lehnt das Token ab. Bitte neu anmelden."
        case let .http(code, what): return "\(what) antwortet mit HTTP \(code)."
        case .expired: return "Der Code ist abgelaufen. Bitte einen neuen anfordern."
        case .unreadable: return "Antwort von Plex nicht lesbar."
        }
    }
}

/// Konto-Anmeldung: Token und Name in der Keychain, Geräte-ID in den UserDefaults.
enum PlexAccount {
    static let tokenAccount = "plex.token"
    static let userAccount = "plex.user"
    private static let clientKey = "plex.clientID"

    static var token: String? { KeychainStore.get(tokenAccount) }
    static var userName: String? { KeychainStore.get(userAccount) }
    static var isLoggedIn: Bool { !(token ?? "").isEmpty }

    /// Feste Kennung dieser App-Installation (Plex zeigt sie unter „Autorisierte Geräte“).
    static var clientID: String {
        if let id = UserDefaults.standard.string(forKey: clientKey) { return id }
        let id = "mediastack-ios-" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: clientKey)
        return id
    }

    static func store(token: String, user: String?) {
        KeychainStore.set(token, for: tokenAccount)
        KeychainStore.set(user, for: userAccount)
    }

    static func logout() {
        KeychainStore.delete(tokenAccount)
        KeychainStore.delete(userAccount)
    }

    static func headers(token: String? = PlexAccount.token) -> [String: String] {
        var h = ["Accept": "application/json",
                 "X-Plex-Product": "Mediastack",
                 "X-Plex-Version": AppInfo.version,
                 "X-Plex-Client-Identifier": clientID,
                 "X-Plex-Platform": "iOS",
                 "X-Plex-Device-Name": "Mediastack-App"]
        if let token, !token.isEmpty { h["X-Plex-Token"] = token }
        return h
    }
}

private var plexSession: URLSession {
    AppNetwork.session(named: "plex") {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return c
    }
}

private func plexSend(_ method: String, _ url: URL, what: String, token: String? = PlexAccount.token) async throws -> Data {
    var req = URLRequest(url: url)
    req.httpMethod = method
    for (k, v) in PlexAccount.headers(token: token) { req.setValue(v, forHTTPHeaderField: k) }
    let (data, response) = try await plexSession.data(for: req)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(code) else { throw PlexError.http(code, what) }
    return data
}

private func plexDecode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
    do { return try JSONDecoder().decode(type, from: data) } catch { throw PlexError.unreadable }
}

// MARK: - Anmeldung per Code

struct PlexPin: Decodable, Sendable {
    var id: Int
    var code: String
    var authToken: String?
    var expiresIn: Int?
}

enum PlexAuth {
    static let linkURL = URL(string: "https://plex.tv/link")!
    private static let api = URL(string: "https://plex.tv/api/v2")!

    /// Neuer vierstelliger Code für plex.tv/link.
    static func requestPin() async throws -> PlexPin {
        var url = api.appending(path: "pins")
        url.append(queryItems: [URLQueryItem(name: "strong", value: "false")])
        return try plexDecode(PlexPin.self, try await plexSend("POST", url, what: "plex.tv", token: nil))
    }

    /// nil, solange der Code noch nicht bestätigt wurde.
    static func checkPin(_ pin: PlexPin) async throws -> String? {
        do {
            let p = try plexDecode(PlexPin.self, try await plexSend("GET", api.appending(path: "pins/\(pin.id)"), what: "plex.tv", token: nil))
            return (p.authToken ?? "").isEmpty ? nil : p.authToken
        } catch PlexError.http(404, _) {
            throw PlexError.expired
        }
    }

    /// Anzeigename des Kontos.
    static func userName(token: String) async -> String? {
        struct User: Decodable { var username: String?; var title: String?; var friendlyName: String? }
        guard let data = try? await plexSend("GET", api.appending(path: "user"), what: "plex.tv", token: token),
              let u = try? JSONDecoder().decode(User.self, from: data) else { return nil }
        return [u.friendlyName, u.title, u.username].compactMap { $0 }.first { !$0.isEmpty }
    }
}

// MARK: - Modelle (Feldnamen wie in der Plex-API)

struct PlexContainer<T: Decodable>: Decodable {
    var MediaContainer: T
}

struct PlexMetadataList: Decodable {
    var size: Int?
    var totalSize: Int?
    var Metadata: [PlexItem]?
}

struct PlexItem: Decodable, Identifiable, Hashable, Sendable {
    var ratingKey: String?
    var key: String?
    var guid: String?
    var historyKey: String?
    var sessionKey: String?
    var type: String?
    var title: String?
    var grandparentTitle: String?
    var parentTitle: String?
    var parentIndex: Int?
    var index: Int?
    var year: Int?
    var thumb: String?
    var parentThumb: String?
    var grandparentThumb: String?
    var duration: Int?
    var viewOffset: Int?
    var addedAt: Int?
    var viewedAt: Int?
    var accountID: Int?
    var librarySectionTitle: String?
    var summary: String?
    var User: PlexUser?
    var Player: PlexPlayer?
    var Session: PlexSessionInfo?
    var TranscodeSession: PlexTranscode?
    var Media: [PlexMedia]?

    var id: String {
        historyKey ?? sessionKey.map { "s\($0)" } ?? ratingKey ?? guid ?? key ?? "\(title ?? "")-\(viewedAt ?? addedAt ?? 0)"
    }

    var isEpisode: Bool { type == "episode" }
    var isTrack: Bool { type == "track" }

    /// Hauptzeile: bei Folgen der Serienname, bei Musik der Interpret
    var mainTitle: String {
        if isEpisode || isTrack { return grandparentTitle ?? title ?? "?" }
        if type == "season" { return parentTitle ?? title ?? "?" }
        return title ?? "?"
    }

    var subtitle: String? {
        if isEpisode {
            let se = [parentIndex.map { String(format: "S%02d", $0) }, index.map { String(format: "E%02d", $0) }]
                .compactMap { $0 }.joined()
            return [se.isEmpty ? nil : se, title].compactMap { $0 }.joined(separator: " · ")
        }
        if isTrack { return [title, parentTitle].compactMap { $0 }.joined(separator: " · ") }
        if type == "season" { return title }
        return year.map(String.init)
    }

    /// Bild für Listen: Serienposter statt Episodenbild
    var posterPath: String? {
        if isEpisode { return grandparentThumb ?? parentThumb ?? thumb }
        if isTrack { return parentThumb ?? grandparentThumb ?? thumb }
        return thumb ?? parentThumb
    }

    var symbol: String {
        switch type {
        case "episode", "show", "season": return "tv"
        case "track", "album", "artist": return "music.note"
        default: return "film"
        }
    }

    var progress: Double? {
        guard let d = duration, d > 0 else { return nil }
        return min(max(Double(viewOffset ?? 0) / Double(d), 0), 1)
    }
}

struct PlexUser: Decodable, Hashable, Sendable { var title: String? }
struct PlexPlayer: Decodable, Hashable, Sendable {
    var title: String?
    var product: String?
    var platform: String?
    var device: String?
    var state: String?
    var local: Bool?
}
struct PlexSessionInfo: Decodable, Hashable, Sendable {
    var bandwidth: Int?
    var location: String?
}
struct PlexTranscode: Decodable, Hashable, Sendable {
    var throttled: Bool?
    var progress: Double?
    var speed: Double?
    var videoDecision: String?
    var audioDecision: String?
    var subtitleDecision: String?
    var sourceVideoCodec: String?
    var videoCodec: String?
    var sourceAudioCodec: String?
    var audioCodec: String?
    var width: Int?
    var height: Int?
    var transcodeHwRequested: Bool?
    var transcodeHwEncoding: String?
    var transcodeHwDecoding: String?
    var transcodeHwFullPipeline: Bool?
}
struct PlexMedia: Decodable, Hashable, Sendable {
    var videoResolution: String?
    var videoCodec: String?
    var audioCodec: String?
    var bitrate: Int?
    var container: String?
    var Part: [PlexPart]?
}
struct PlexPart: Decodable, Hashable, Sendable { var decision: String? }

struct PlexSection: Decodable, Identifiable, Hashable, Sendable {
    var key: String
    var title: String
    var type: String?
    var refreshing: Bool?
    var scannedAt: Int?
    var Location: [Loc]?
    struct Loc: Decodable, Hashable, Sendable { var path: String? }

    var id: String { key }
    var symbol: String {
        switch type {
        case "movie": return "film"
        case "show": return "tv"
        case "artist": return "music.note"
        case "photo": return "photo"
        default: return "folder"
        }
    }
}

struct PlexActivity: Decodable, Identifiable, Hashable, Sendable {
    var uuid: String
    var type: String?
    var title: String?
    var subtitle: String?
    var progress: Int?
    var id: String { uuid }
}

struct PlexServerInfo: Decodable, Sendable {
    var friendlyName: String?
    var version: String?
    var platform: String?
    var platformVersion: String?
    var machineIdentifier: String?
    var myPlex: Bool?
    var myPlexUsername: String?
    var myPlexMappingState: String?
    var myPlexSigninState: String?
    var transcoderActiveVideoSessions: Int?
    var transcoderVideo: Bool?
    var allowMediaDeletion: Bool?
    var updatedAt: Int?
}

// MARK: - Server-API

struct PlexServerClient: Sendable {
    let baseURL: URL
    let token: String

    init(baseURL: URL, token: String) {
        self.baseURL = baseURL
        self.token = token
    }

    /// Aus apps.json: Eintrag "Plex", URL http://IP:32400/web.
    @MainActor
    init(store: ServerStore) throws {
        guard let app = store.app(named: "Plex") else { throw PlexError.noServer }
        guard let token = PlexAccount.token, !token.isEmpty else { throw PlexError.notLoggedIn }
        self.init(baseURL: app.baseURL, token: token)
    }

    private func get(_ path: String, _ query: [String: String] = [:]) async throws -> Data {
        var url = baseURL.appending(path: path)
        if !query.isEmpty {
            url.append(queryItems: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) })
        }
        return try await plexSend("GET", url, what: "Plex", token: token)
    }

    func sessions() async throws -> [PlexItem] {
        try plexDecode(PlexContainer<PlexMetadataList>.self, try await get("status/sessions")).MediaContainer.Metadata ?? []
    }

    func recentlyAdded(limit: Int = 40) async throws -> [PlexItem] {
        try plexDecode(PlexContainer<PlexMetadataList>.self,
                       try await get("library/recentlyAdded", ["X-Plex-Container-Start": "0", "X-Plex-Container-Size": String(limit)]))
            .MediaContainer.Metadata ?? []
    }

    func history(limit: Int = 60) async throws -> [PlexItem] {
        try plexDecode(PlexContainer<PlexMetadataList>.self,
                       try await get("status/sessions/history/all", ["sort": "viewedAt:desc",
                                                                       "X-Plex-Container-Start": "0", "X-Plex-Container-Size": String(limit)]))
            .MediaContainer.Metadata ?? []
    }

    /// Konto-ID -> Name (für den Verlauf)
    func accounts() async throws -> [Int: String] {
        struct List: Decodable { var Account: [Acc]? }
        struct Acc: Decodable { var id: Int; var name: String? }
        let list = try plexDecode(PlexContainer<List>.self, try await get("accounts")).MediaContainer.Account ?? []
        return Dictionary(list.compactMap { a in a.name.map { (a.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    func sections() async throws -> [PlexSection] {
        struct List: Decodable { var Directory: [PlexSection]? }
        return try plexDecode(PlexContainer<List>.self, try await get("library/sections")).MediaContainer.Directory ?? []
    }

    /// Neue und geänderte Dateien einlesen (wie „Bibliothek scannen“ in Plex Web).
    func scan(_ section: PlexSection?) async throws {
        _ = try await get("library/sections/\(section?.key ?? "all")/refresh")
    }

    func activities() async throws -> [PlexActivity] {
        struct List: Decodable { var Activity: [PlexActivity]? }
        return try plexDecode(PlexContainer<List>.self, try await get("activities")).MediaContainer.Activity ?? []
    }

    func info() async throws -> PlexServerInfo {
        try plexDecode(PlexContainer<PlexServerInfo>.self, try await get("")).MediaContainer
    }

    /// Bild über den Transcoder des Servers verkleinert; das Token hängt an der URL,
    /// weil die Bildansicht keine Header setzt (bleibt im Heimnetz).
    func imageURL(_ path: String?, width: Int = 120, height: Int = 180) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        var u = baseURL.appending(path: "photo/:/transcode")
        u.append(queryItems: [URLQueryItem(name: "width", value: String(width)),
                              URLQueryItem(name: "height", value: String(height)),
                              URLQueryItem(name: "minSize", value: "1"),
                              URLQueryItem(name: "upscale", value: "1"),
                              URLQueryItem(name: "url", value: path),
                              URLQueryItem(name: "X-Plex-Token", value: token)])
        return u
    }
}

// MARK: - Watchlist (Plex-Konto)

enum PlexDiscover {
    private static let base = URL(string: "https://discover.provider.plex.tv")!

    static func watchlist() async throws -> [PlexItem] {
        guard PlexAccount.isLoggedIn else { throw PlexError.notLoggedIn }
        var all: [PlexItem] = []
        var start = 0
        let size = 100
        for _ in 0..<20 {
            var url = base.appending(path: "library/sections/watchlist/all")
            url.append(queryItems: [URLQueryItem(name: "includeGuids", value: "1"),
                                    URLQueryItem(name: "X-Plex-Container-Start", value: String(start)),
                                    URLQueryItem(name: "X-Plex-Container-Size", value: String(size))])
            let page = try plexDecode(PlexContainer<PlexMetadataList>.self,
                                      try await plexSend("GET", url, what: "Plex-Watchlist")).MediaContainer
            let items = page.Metadata ?? []
            all += items
            start += items.count
            if items.count < size || start >= (page.totalSize ?? 0) { break }
        }
        return all
    }

    /// Filme und Serien im Plex-Katalog suchen (zum Hinzufügen).
    static func search(_ query: String) async throws -> [PlexItem] {
        guard PlexAccount.isLoggedIn else { throw PlexError.notLoggedIn }
        struct List: Decodable { var SearchResults: [Group]? }
        struct Group: Decodable { var id: String?; var SearchResult: [Hit]? }
        struct Hit: Decodable { var Metadata: PlexItem? }
        var url = base.appending(path: "library/search")
        url.append(queryItems: [URLQueryItem(name: "query", value: query),
                                URLQueryItem(name: "limit", value: "25"),
                                URLQueryItem(name: "searchTypes", value: "movies,tv"),
                                URLQueryItem(name: "searchProviders", value: "discover"),
                                URLQueryItem(name: "includeMetadata", value: "1")])
        let groups = try plexDecode(PlexContainer<List>.self, try await plexSend("GET", url, what: "Plex-Suche")).MediaContainer.SearchResults ?? []
        let hits = (groups.first { $0.id == "external" } ?? groups.first)?.SearchResult ?? []
        return hits.compactMap(\.Metadata).filter { $0.type == "movie" || $0.type == "show" }
    }

    static func add(_ item: PlexItem) async throws { try await action("addToWatchlist", item) }
    static func remove(_ item: PlexItem) async throws { try await action("removeFromWatchlist", item) }

    private static func action(_ name: String, _ item: PlexItem) async throws {
        guard let key = item.ratingKey else { throw PlexError.unreadable }
        var url = base.appending(path: "actions/\(name)")
        url.append(queryItems: [URLQueryItem(name: "ratingKey", value: key)])
        _ = try await plexSend("PUT", url, what: "Plex-Watchlist")
    }

    /// Bilder des Katalogs sind meist volle URLs (metadata-static.plex.tv).
    static func imageURL(_ path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("http") { return URL(string: path) }
        return nil
    }
}

// MARK: - Wiedergabe-Art für „Läuft gerade“

extension PlexItem {
    /// Direct Play, Direct Stream oder Transcode, dazu eine kurze Beschreibung.
    var playback: (method: PlaybackMethod, detail: String?) {
        let media = Media?.first
        guard let ts = TranscodeSession else {
            let parts = [Fmt.resolution(media?.videoResolution), media?.videoCodec?.uppercased(),
                         media?.bitrate.map { Fmt.bitrate(kbps: $0) }].compactMap { $0 }
            return (.directPlay, parts.isEmpty ? nil : parts.joined(separator: " · "))
        }
        var notes: [String] = []
        let video = ts.videoDecision ?? (isTrack ? nil : "copy")
        let method: PlaybackMethod
        if video == "transcode" || (isTrack && ts.audioDecision == "transcode") {
            method = .transcode
            if isTrack {
                notes.append([ts.sourceAudioCodec?.uppercased(), ts.audioCodec?.uppercased()].compactMap { $0 }.joined(separator: " → "))
            } else {
                let codec = [ts.sourceVideoCodec?.uppercased(), ts.videoCodec?.uppercased()].compactMap { $0 }.joined(separator: " → ")
                if !codec.isEmpty { notes.append(codec) }
                if let h = ts.height { notes.append("\(h)p") }
                let hw = !(ts.transcodeHwEncoding ?? "").isEmpty || ts.transcodeHwFullPipeline == true
                notes.append(hw ? "Hardware" : "Software")
            }
        } else {
            method = .directStream
            notes.append(ts.audioDecision == "transcode"
                         ? "Audio " + [ts.sourceAudioCodec?.uppercased(), ts.audioCodec?.uppercased()].compactMap { $0 }.joined(separator: " → ")
                         : "Container wird umgepackt")
        }
        if ts.subtitleDecision == "burn" { notes.append("Untertitel eingebrannt") }
        if let speed = ts.speed, method == .transcode, ts.throttled != true, speed > 0 {
            notes.append(String(format: "%.1fx", speed))
        }
        if let bw = Session?.bandwidth, bw > 0 { notes.append(Fmt.bitrate(kbps: bw)) }
        return (method, notes.filter { !$0.isEmpty }.joined(separator: " · "))
    }
}

extension Fmt {
    /// "1080" -> "1080p", "4k" -> "4K"
    static func resolution(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.lowercased() == "4k" { return "4K" }
        if raw.lowercased() == "sd" { return "SD" }
        return Int(raw) != nil ? raw + "p" : raw
    }

    static func bitrate(kbps: Int) -> String {
        kbps >= 1000 ? String(format: "%.1f Mbit/s", Double(kbps) / 1000).replacingOccurrences(of: ".", with: ",")
                     : "\(kbps) kbit/s"
    }
}
