import Foundation

enum SeerrError: LocalizedError {
    case missingAPIKey
    case http(status: Int, message: String?)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Für Seerr ist kein API-Key gespeichert. Bitte die Server-Einrichtung erneut laden."
        case .http(401, _), .http(403, _):
            return "Seerr hat den API-Key abgelehnt."
        case .http(let status, let message):
            return message.map { "Seerr: \($0) (\(status))" } ?? "Seerr antwortet mit Fehler \(status)."
        case .invalidResponse:
            return "Seerr hat eine unerwartete Antwort geschickt."
        }
    }
}

/// Spricht die Seerr-REST-API (/api/v1) mit dem API-Key aus der Keychain an.
/// Anfragen laufen damit im Namen des Seerr-Admins (automatisch freigegeben).
struct SeerrClient {
    let endpoint: ServiceEndpoint
    var language = "de"
    var session: URLSession = AppNetwork.shared

    // MARK: Entdecken

    func trending(page: Int = 1) async throws -> SeerrPage<SeerrResult> {
        try await get("discover/trending", query: ["page": String(page), "language": language])
    }

    func search(_ text: String, page: Int = 1) async throws -> SeerrPage<SeerrResult> {
        try await get("search", query: ["query": text, "page": String(page), "language": language])
    }

    /// Genres für Filme bzw. Serien (TMDB, Namen in der Seerr-Sprache).
    func genres(for type: SeerrMediaType) async throws -> [SeerrGenre] {
        try await get("genres/\(type == .tv ? "tv" : "movie")", query: ["language": language])
    }

    /// Filme oder Serien entdecken, optional nach Genre gefiltert und sortiert.
    /// Kein `language`-Parameter: Seerr würde damit auf die Originalsprache filtern.
    func discover(_ filter: SeerrDiscoverFilter, page: Int = 1) async throws -> SeerrPage<SeerrResult> {
        var query = ["page": String(page), "sortBy": filter.sort.value(for: filter.type)]
        if let genre = filter.genre { query["genre"] = String(genre.id) }
        if filter.sort == .rating { query["voteCountGte"] = "300" }
        if filter.sort == .newest {
            // Sonst stehen angekündigte Titel ohne Datum ganz oben
            let today = Date.now.formatted(.iso8601.year().month().day())
            query[filter.type == .tv ? "firstAirDateLte" : "primaryReleaseDateLte"] = today
        }
        return try await get(filter.type == .tv ? "discover/tv" : "discover/movies", query: query)
    }

    func movie(id: Int) async throws -> SeerrMovieDetails {
        try await get("movie/\(id)", query: ["language": language])
    }

    func tv(id: Int) async throws -> SeerrTvDetails {
        try await get("tv/\(id)", query: ["language": language])
    }

    // MARK: Anfragen

    @discardableResult
    func requestMovie(tmdbId: Int, options: SeerrRequestOptions? = nil) async throws -> SeerrRequest {
        var body = SeerrNewRequest(mediaType: .movie, mediaId: tmdbId)
        body.apply(options)
        return try await post("request", body: body)
    }

    @discardableResult
    func requestTv(tmdbId: Int, tvdbId: Int?, seasons: SeerrNewRequest.Seasons,
                   options: SeerrRequestOptions? = nil) async throws -> SeerrRequest {
        var body = SeerrNewRequest(mediaType: .tv, mediaId: tmdbId, tvdbId: tvdbId, seasons: seasons)
        body.apply(options)
        return try await post("request", body: body)
    }

    // MARK: Radarr/Sonarr-Einstellungen aus Seerr

    /// Qualitätsprofile des Standard-Servers (ohne 4K) für Filme bzw. Serien.
    /// nil, wenn in Seerr kein passender Server eingetragen ist.
    func requestOptions(for type: SeerrMediaType) async throws -> SeerrRequestOptions? {
        let service = type == .tv ? "sonarr" : "radarr"
        let servers: [SeerrArrServer] = try await get("service/\(service)", query: [:])
        let normal = servers.filter { $0.is4k != true }
        guard let server = normal.first(where: { $0.isDefault == true }) ?? normal.first ?? servers.first else {
            return nil
        }
        let details: SeerrArrServerDetails = try await get("service/\(service)/\(server.id)", query: [:])
        let profileId = server.activeProfileId ?? details.server.activeProfileId ?? details.profiles.first?.id
        return SeerrRequestOptions(serverId: server.id, profiles: details.profiles, profileId: profileId,
                                   rootFolder: server.activeDirectory ?? details.rootFolders?.first?.path)
    }

    func requests(take: Int = 20, skip: Int = 0) async throws -> SeerrRequestList {
        try await get("request", query: ["take": String(take), "skip": String(skip), "filter": "all", "sort": "added"])
    }

    // MARK: HTTP

    private func get<T: Decodable>(_ path: String, query: [String: String]) async throws -> T {
        try await send(makeRequest(path, query: query, method: "GET"))
    }

    private func post<T: Decodable, B: Encodable>(_ path: String, body: B) async throws -> T {
        var request = try makeRequest(path, query: [:], method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try await send(request)
    }

    private func makeRequest(_ path: String, query: [String: String], method: String) throws -> URLRequest {
        guard let key = endpoint.apiKey, !key.isEmpty else { throw SeerrError.missingAPIKey }
        var url = endpoint.baseURL.appendingPathComponent("api/v1").appendingPathComponent(path)
        if !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            // Seerr verlangt streng kodierte Query-Werte (wie encodeURIComponent);
            // URLComponents lässt sonst z. B. "&", "+" oder ":" stehen.
            components.percentEncodedQuery = query
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\(Self.encode($0.value))" }
                .joined(separator: "&")
            url = components.url ?? url
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "X-Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SeerrError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.message
            throw SeerrError.http(status: http.statusCode, message: message)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw SeerrError.invalidResponse
        }
    }

    private struct ErrorBody: Decodable { let message: String? }


    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }
}
