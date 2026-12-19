import Foundation

/// Client for the infinidysk 2.x admin API (`/api/v1/...`).
///
/// Auth: the admin API key (Settings → Admin API) sent as `X-Api-Key`, or a
/// username/password login that sets the session cookie.
struct InfiniClient {
    let config: StreamConfig
    let secrets: StreamSecrets
    let http: HTTPClient

    func get(_ path: String, query: [URLQueryItem] = []) async throws -> JSONValue {
        do {
            return try await request(path, query: query)
        } catch MonitorError.unauthorized(let message) where config.infiniAuth == .login {
            // Session cookie missing or expired: sign in once and retry.
            try await login()
            do {
                return try await request(path, query: query)
            } catch MonitorError.unauthorized {
                throw MonitorError.unauthorized(message)
            }
        }
    }

    private func request(_ path: String, query: [URLQueryItem]) async throws -> JSONValue {
        var url = try HTTPClient.url(base: config.infiniURL, path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if config.infiniAuth == .apiKey, !secrets.infiniAPIKey.isEmpty {
            req.setValue(secrets.infiniAPIKey, forHTTPHeaderField: "X-Api-Key")
        }
        let (data, resp) = try await http.send(req)
        let value = JSONValue.decode(data)
        switch resp.statusCode {
        case 200..<300:
            guard let value else { throw MonitorError.server("InfiniDysk lieferte kein JSON. Stimmt die URL (Port 3000)?") }
            return value
        case 401, 403:
            let hint: String
            switch config.infiniAuth {
            case .apiKey: hint = secrets.infiniAPIKey.isEmpty ? "Kein API-Key hinterlegt." : "API-Key abgelehnt."
            case .login: hint = "Anmeldung abgelehnt."
            case .none: hint = "InfiniDysk verlangt eine Anmeldung. Hinterlege den API-Key."
            }
            throw MonitorError.unauthorized("\(hint) (HTTP \(resp.statusCode))")
        default:
            throw MonitorError.http(resp.statusCode, value["error"].text)
        }
    }

    func login() async throws {
        let url = try HTTPClient.url(base: config.infiniURL, path: "/api/v1/auth/login")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["username": config.infiniUser, "password": secrets.infiniPassword])
        let (data, resp) = try await http.send(req)
        guard (200..<300).contains(resp.statusCode) else {
            let message = JSONValue.decode(data)["error"].text ?? "Anmeldung fehlgeschlagen"
            throw MonitorError.unauthorized("\(message) (HTTP \(resp.statusCode))")
        }
    }

    private func optional(_ path: String, query: [URLQueryItem] = []) async -> JSONValue? {
        try? await get(path, query: query)
    }

    /// Everything the live screens need, fetched in parallel.
    func snapshot() async throws -> InfiniSnapshot {
        let start = Date()
        let status = try await get("/api/v1/status")
        let latency = Date().timeIntervalSince(start)

        async let live = optional("/api/v1/live")
        async let providers = optional("/api/v1/providers/status")
        async let usage = optional("/api/v1/provider-usage")
        async let queue = optional("/api/v1/queue")
        async let health = optional("/api/v1/health/summary")

        return InfiniSnapshot(
            date: Date(),
            latency: latency,
            status: InfiniStatus(raw: status),
            live: (await live).map { InfiniLive(raw: $0) },
            providerStates: (await providers).list.map { InfiniProviderState(raw: $0) },
            usage: InfiniUsage(raw: await usage),
            queue: (await queue).list.map { InfiniQueueJob(raw: $0) },
            health: (await health).list.map { InfiniHealthCount(raw: $0) }
        )
    }

    func overview(window: InfiniWindow) async throws -> InfiniOverview {
        InfiniOverview(raw: try await get("/api/v1/overview", query: [URLQueryItem(name: "window", value: window.rawValue)]))
    }

    func history(limit: Int = 100, status: String? = nil) async throws -> [InfiniHistoryJob] {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if let status { q.append(URLQueryItem(name: "status", value: status)) }
        return try await get("/api/v1/history", query: q).list.map { InfiniHistoryJob(raw: $0) }
    }

    func arrStatus() async throws -> [InfiniArrInstance] {
        try await get("/api/v1/arr/status")["instances"].list.map { InfiniArrInstance(raw: $0) }
    }
}
