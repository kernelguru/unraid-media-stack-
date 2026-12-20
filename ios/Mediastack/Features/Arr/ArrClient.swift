import Foundation

/// Radarr oder Sonarr. Beide sprechen dieselbe /api/v3 mit X-Api-Key.
enum ArrKind: String, Hashable {
    case radarr, sonarr

    var displayName: String { self == .radarr ? "Radarr" : "Sonarr" }
}

enum ArrError: LocalizedError {
    case notConfigured(String)
    case missingAPIKey(String)
    case http(service: String, status: Int, message: String?)
    case invalidResponse(String)
    case notFound(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured(let name):
            return "Das Dashboard meldet keinen \(name)-Dienst."
        case .missingAPIKey(let name):
            return "Für \(name) ist kein API-Key gespeichert. Bitte die Server-Einrichtung erneut laden."
        case .http(let name, 401, _), .http(let name, 403, _):
            return "\(name) hat den API-Key abgelehnt."
        case .http(let name, let status, let message):
            return message.map { "\(name): \($0) (\(status))" } ?? "\(name) antwortet mit Fehler \(status)."
        case .invalidResponse(let name):
            return "\(name) hat eine unerwartete Antwort geschickt."
        case .notFound(let text):
            return text
        }
    }
}

/// Spricht Radarr bzw. Sonarr (/api/v3) mit dem API-Key aus der Keychain an.
///
/// Zum Ändern eines Films oder einer Serie wird das komplette Objekt als JSON
/// geladen, angepasst und zurückgeschickt (PUT erwartet alle Felder).
struct ArrClient {
    let endpoint: ServiceEndpoint
    let kind: ArrKind
    var session: URLSession = AppNetwork.shared

    var name: String { kind.displayName }

    init(endpoint: ServiceEndpoint, kind: ArrKind) {
        self.endpoint = endpoint
        self.kind = kind
    }

    @MainActor
    init(store: ServerStore, kind: ArrKind) throws {
        guard let endpoint = store.endpoint(named: kind.displayName) else {
            throw ArrError.notConfigured(kind.displayName)
        }
        self.init(endpoint: endpoint, kind: kind)
    }

    // MARK: Gemeinsam

    func qualityProfiles() async throws -> [ArrQualityProfile] {
        try await get("qualityprofile")
    }

    func rootFolders() async throws -> [ArrRootFolder] {
        try await get("rootfolder")
    }

    /// Ergebnisse einer manuellen (interaktiven) Suche. Kann je nach Indexern lange dauern.
    func releases(for target: ArrSearchTarget) async throws -> [ArrRelease] {
        switch target {
        case .movie(let id):
            return try await get("release", query: ["movieId": String(id)], timeout: 180)
        case .season(let seriesId, let season):
            return try await get("release", query: ["seriesId": String(seriesId), "seasonNumber": String(season)],
                                 timeout: 180)
        case .episode(_, let episodeId, _):
            return try await get("release", query: ["episodeId": String(episodeId)], timeout: 180)
        }
    }

    /// Lädt genau dieses Release. Vorher werden laufende Downloads desselben Titels
    /// (bzw. derselben Staffel) aus der Warteschlange entfernt, damit die manuelle
    /// Wahl die automatische ersetzt.
    func grab(_ release: ArrRelease, replacingQueueOf target: ArrSearchTarget) async throws {
        for item in try await queue(for: target) {
            _ = try await send("DELETE", "queue/\(item.id)",
                               query: ["removeFromClient": "true", "blocklist": "false"])
        }
        _ = try await send("POST", "release", body: ["guid": release.guid, "indexerId": release.indexerId])
    }

    func queue(for target: ArrSearchTarget) async throws -> [ArrQueueItem] {
        switch target {
        case .movie(let id):
            let items: [ArrQueueItem] = try await get("queue/details", query: ["movieId": String(id)])
            return items.filter { $0.movieId == nil || $0.movieId == id }
        case .season(let seriesId, let season):
            let items: [ArrQueueItem] = try await get("queue/details",
                                                      query: ["seriesId": String(seriesId), "includeEpisode": "true"])
            return items.filter {
                ($0.seriesId == nil || $0.seriesId == seriesId) && $0.season == season
            }
        case .episode(let seriesId, let episodeId, _):
            let items: [ArrQueueItem] = try await get("queue/details",
                                                      query: ["seriesId": String(seriesId), "includeEpisode": "true"])
            return items.filter {
                ($0.seriesId == nil || $0.seriesId == seriesId) && $0.episodeID == episodeId
            }
        }
    }

    /// Startet einen Befehl, z. B. MoviesSearch oder RefreshSeries.
    func command(_ name: String, _ fields: [String: Any] = [:]) async throws {
        var body = fields
        body["name"] = name
        _ = try await send("POST", "command", body: body)
    }

    // MARK: Radarr

    func movies() async throws -> [ArrMovie] {
        try await get("movie", timeout: 60)
    }

    func movie(id: Int) async throws -> ArrMovie {
        try await get("movie/\(id)")
    }

    func movie(tmdbId: Int) async throws -> ArrMovie? {
        let list: [ArrMovie] = try await get("movie", query: ["tmdbId": String(tmdbId)])
        return list.first
    }

    /// Film in Radarr anlegen, ohne dass Radarr automatisch sucht.
    /// Ist er schon da, wird der vorhandene Eintrag zurückgegeben.
    func ensureMovie(tmdbId: Int, profileId: Int?, rootFolder: String?) async throws -> ArrMovie {
        if let existing = try await movie(tmdbId: tmdbId) { return existing }
        guard var movie = try await getJSON("movie/lookup/tmdb", query: ["tmdbId": String(tmdbId)]) as? [String: Any] else {
            throw ArrError.notFound("Radarr kennt diesen Film nicht (TMDB \(tmdbId)).")
        }
        movie["qualityProfileId"] = try await resolvedProfile(profileId)
        movie["rootFolderPath"] = try await resolvedRootFolder(rootFolder)
        movie["monitored"] = true
        movie["minimumAvailability"] = movie["minimumAvailability"] ?? "released"
        movie["addOptions"] = ["searchForMovie": false, "monitor": "movieOnly"]
        return try decode(try await send("POST", "movie", body: movie))
    }

    /// Film ändern: komplettes Objekt laden, anpassen, zurückschicken.
    func updateMovie(id: Int, _ change: (inout [String: Any]) -> Void) async throws -> ArrMovie {
        guard var raw = try await getJSON("movie/\(id)") as? [String: Any] else { throw ArrError.invalidResponse(name) }
        change(&raw)
        return try decode(try await send("PUT", "movie/\(id)", body: raw))
    }

    func deleteMovie(id: Int, deleteFiles: Bool) async throws {
        _ = try await send("DELETE", "movie/\(id)",
                           query: ["deleteFiles": String(deleteFiles), "addImportExclusion": "false"])
    }

    // MARK: Sonarr

    func seriesList() async throws -> [ArrSeries] {
        try await get("series", timeout: 60)
    }

    func series(id: Int) async throws -> ArrSeries {
        try await get("series/\(id)")
    }

    func series(tvdbId: Int) async throws -> ArrSeries? {
        let list: [ArrSeries] = try await get("series", query: ["tvdbId": String(tvdbId)])
        return list.first { $0.tvdbId == tvdbId } ?? list.first
    }

    /// Serie in Sonarr anlegen (nur die gewählten Staffeln überwacht), ohne automatische Suche.
    func ensureSeries(tvdbId: Int, profileId: Int?, rootFolder: String?, seasons: [Int]) async throws -> ArrSeries {
        if let existing = try await series(tvdbId: tvdbId) { return existing }
        let results = try await getJSON("series/lookup", query: ["term": "tvdb:\(tvdbId)"]) as? [[String: Any]]
        guard var series = results?.first else {
            throw ArrError.notFound("Sonarr kennt diese Serie nicht (TVDB \(tvdbId)).")
        }
        let wanted = Set(seasons)
        if let list = series["seasons"] as? [[String: Any]] {
            series["seasons"] = list.map { season -> [String: Any] in
                var season = season
                let number = season["seasonNumber"] as? Int ?? -1
                season["monitored"] = wanted.contains(number)
                return season
            }
        }
        series["qualityProfileId"] = try await resolvedProfile(profileId)
        series["rootFolderPath"] = try await resolvedRootFolder(rootFolder)
        series["languageProfileId"] = series["languageProfileId"] ?? 1   // nur Sonarr v3, v4 ignoriert es
        series["monitored"] = true
        series["seasonFolder"] = true
        series["addOptions"] = ["searchForMissingEpisodes": false, "searchForCutoffUnmetEpisodes": false]
        return try decode(try await send("POST", "series", body: series))
    }

    func updateSeries(id: Int, _ change: (inout [String: Any]) -> Void) async throws -> ArrSeries {
        guard var raw = try await getJSON("series/\(id)") as? [String: Any] else { throw ArrError.invalidResponse(name) }
        change(&raw)
        return try decode(try await send("PUT", "series/\(id)", body: raw))
    }

    /// Alle Folgen einer Serie, mit Datei-Infos (Qualität, Größe).
    func episodes(seriesId: Int) async throws -> [ArrEpisode] {
        try await get("episode", query: ["seriesId": String(seriesId), "includeEpisodeFile": "true"], timeout: 60)
    }

    /// Folgen gezielt überwachen oder nicht mehr überwachen.
    func setEpisodesMonitored(_ ids: [Int], monitored: Bool) async throws {
        guard !ids.isEmpty else { return }
        _ = try await send("PUT", "episode/monitor", body: ["episodeIds": ids, "monitored": monitored])
    }

    func deleteSeries(id: Int, deleteFiles: Bool) async throws {
        _ = try await send("DELETE", "series/\(id)",
                           query: ["deleteFiles": String(deleteFiles), "addImportListExclusion": "false"])
    }

    // MARK: Hilfen

    private func resolvedProfile(_ id: Int?) async throws -> Int {
        if let id { return id }
        guard let first = try await qualityProfiles().first else {
            throw ArrError.notFound("In \(name) ist kein Qualitätsprofil angelegt.")
        }
        return first.id
    }

    private func resolvedRootFolder(_ path: String?) async throws -> String {
        if let path, !path.isEmpty { return path }
        guard let first = try await rootFolders().first else {
            throw ArrError.notFound("In \(name) ist kein Stammordner angelegt.")
        }
        return first.path
    }

    // MARK: HTTP

    private func get<T: Decodable>(_ path: String, query: [String: String] = [:],
                                   timeout: TimeInterval = 20) async throws -> T {
        try decode(try await send("GET", path, query: query, timeout: timeout))
    }

    private func getJSON(_ path: String, query: [String: String] = [:]) async throws -> Any {
        let data = try await send("GET", path, query: query)
        guard let object = try? JSONSerialization.jsonObject(with: data) else { throw ArrError.invalidResponse(name) }
        return object
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ArrError.invalidResponse(name)
        }
    }

    @discardableResult
    private func send(_ method: String, _ path: String, query: [String: String] = [:], body: Any? = nil,
                      timeout: TimeInterval = 20) async throws -> Data {
        guard let key = endpoint.apiKey, !key.isEmpty else { throw ArrError.missingAPIKey(name) }
        var url = endpoint.baseURL.appending(path: "api/v3/\(path)")
        if !query.isEmpty {
            url.append(queryItems: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) })
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "X-Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ArrError.invalidResponse(name) }
        guard (200..<300).contains(http.statusCode) else {
            throw ArrError.http(service: name, status: http.statusCode, message: Self.message(from: data))
        }
        return data
    }

    /// Fehlertext aus {"message": ...} oder einer Liste von Validierungsfehlern.
    private static func message(from data: Data) -> String? {
        let object = try? JSONSerialization.jsonObject(with: data)
        if let dict = object as? [String: Any] {
            return dict["message"] as? String ?? dict["errorMessage"] as? String
        }
        if let list = object as? [[String: Any]] {
            let texts = list.compactMap { $0["errorMessage"] as? String }
            return texts.isEmpty ? nil : texts.joined(separator: " ")
        }
        return nil
    }
}

/// Wofür eine manuelle Suche läuft.
enum ArrSearchTarget: Hashable {
    case movie(id: Int)
    case season(seriesId: Int, season: Int)
    case episode(seriesId: Int, episodeId: Int, season: Int)
}
