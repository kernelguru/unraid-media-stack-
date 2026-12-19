import Foundation

/// Client for infinidysk 1.x (C#).
///
/// Two ways in through the web UI port (3000):
/// - the SABnzbd API key (Settings → SABnzbd → API Key) as `x-api-key`, enough for `/api/*`;
/// - a web UI session (`POST /login` with username/password). The frontend then adds the API key
///   itself, and the session also opens `/metrics`, which carries the live connection pool counts.
struct InfiniV1Client {
    let config: StreamConfig
    let secrets: StreamSecrets
    let http: HTTPClient

    var hasLogin: Bool { !config.infiniUser.trimmed.isEmpty && !secrets.infiniPassword.isEmpty }

    func get(_ path: String, query: [URLQueryItem] = []) async throws -> JSONValue {
        do {
            return try await request(path, query: query)
        } catch MonitorError.unauthorized(let message) where hasLogin {
            try await login()
            do {
                return try await request(path, query: query)
            } catch MonitorError.unauthorized {
                throw MonitorError.unauthorized(message)
            }
        }
    }

    /// Signs in to the web UI. The session cookie stays in the URLSession's cookie storage.
    func login() async throws {
        if let failed = http.lastLoginFailure, Date().timeIntervalSince(failed) < 60 {
            throw MonitorError.unauthorized("Anmeldung an der InfiniDysk-Weboberfläche fehlgeschlagen – Benutzer oder Passwort falsch.")
        }
        let url = try HTTPClient.url(base: config.infiniURL, path: "/login")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("text/html", forHTTPHeaderField: "Accept")
        if let scheme = url.scheme, let host = url.host() {
            let port = url.port.map { ":\($0)" } ?? ""
            req.setValue("\(scheme)://\(host)\(port)", forHTTPHeaderField: "Origin")
        }
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "username", value: config.infiniUser.trimmed),
            URLQueryItem(name: "password", value: secrets.infiniPassword),
        ]
        let body = (form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        req.httpBody = Data(body.utf8)
        _ = try await http.send(req)
        guard hasSession(for: url) else {
            http.lastLoginFailure = Date()
            throw MonitorError.unauthorized("Anmeldung an der InfiniDysk-Weboberfläche fehlgeschlagen – Benutzer oder Passwort falsch.")
        }
    }

    private func optionalMetrics() async -> String? {
        guard hasLogin else { return nil }
        return try? await metrics()
    }

    private func hasSession(for url: URL) -> Bool {
        let cookies = http.session.configuration.httpCookieStorage?.cookies(for: url) ?? []
        return cookies.contains { $0.name == "__session" && !$0.value.isEmpty }
    }

    /// Prometheus text from `/metrics`. Needs a web UI session unless frontend auth is disabled.
    func metrics() async throws -> String {
        let url = try HTTPClient.url(base: config.infiniURL, path: "/metrics")
        if hasLogin && !hasSession(for: url) { try await login() }
        var req = URLRequest(url: url)
        req.setValue("text/plain", forHTTPHeaderField: "Accept")
        if !secrets.infiniAPIKey.isEmpty { req.setValue(secrets.infiniAPIKey, forHTTPHeaderField: "x-api-key") }
        var (data, resp) = try await http.send(req)
        if resp.statusCode == 401 && hasLogin {
            try await login()
            (data, resp) = try await http.send(req)
        }
        guard resp.statusCode == 200 else { throw MonitorError.http(resp.statusCode, nil) }
        return String(decoding: data, as: UTF8.self)
    }

    private func request(_ path: String, query: [URLQueryItem]) async throws -> JSONValue {
        var url = try HTTPClient.url(base: config.infiniURL, path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if !secrets.infiniAPIKey.isEmpty {
            req.setValue(secrets.infiniAPIKey, forHTTPHeaderField: "x-api-key")
        }
        let (data, resp) = try await http.send(req)
        let value = JSONValue.decode(data)
        switch resp.statusCode {
        case 200..<300:
            guard let value else {
                throw MonitorError.server("InfiniDysk lieferte kein JSON. Stimmt die URL (Port 3000)?")
            }
            if value["status"].bool == false, let error = value["error"].text {
                throw MonitorError.server(error)
            }
            return value
        case 401, 403:
            let message = value["error"].text ?? "Zugriff verweigert"
            let hint = secrets.infiniAPIKey.isEmpty && !hasLogin
                ? "Für InfiniDysk 1.x API-Key (Einstellungen → SABnzbd → API Key) oder Benutzer & Passwort eintragen."
                : "Zugriff abgelehnt – prüfe den API-Key aus InfiniDysk → Einstellungen → SABnzbd bzw. Benutzer & Passwort."
            throw MonitorError.unauthorized("\(hint) (\(message), HTTP \(resp.statusCode))")
        default:
            throw MonitorError.http(resp.statusCode, value["error"].text)
        }
    }

    private func optional(_ path: String, query: [URLQueryItem] = []) async -> JSONValue? {
        try? await get(path, query: query)
    }

    private func sab(_ mode: String, _ extra: [URLQueryItem] = []) -> [URLQueryItem] {
        [URLQueryItem(name: "mode", value: mode), URLQueryItem(name: "output", value: "json")] + extra
    }

    func snapshot() async throws -> InfiniV1Snapshot {
        let start = Date()
        let overview = try await get("/api/get-overview-stats", query: [
            URLQueryItem(name: "window", value: "1h"),
            URLQueryItem(name: "sections", value: "window"),
        ])
        let latency = Date().timeIntervalSince(start)

        async let version = optional("/api", query: sab("version"))
        async let usage = optional("/api/get-provider-usage")
        async let queue = optional("/api", query: sab("queue", [
            URLQueryItem(name: "start", value: "0"),
            URLQueryItem(name: "limit", value: "50"),
        ]))
        async let healthQueue = optional("/api/get-health-check-queue", query: [URLQueryItem(name: "pageSize", value: "20")])
        async let healthHistory = optional("/api/get-health-check-history", query: [URLQueryItem(name: "pageSize", value: "1")])
        async let memory = optional("/api/memory-components")
        async let metricsText = optionalMetrics()

        return InfiniV1Snapshot(
            date: Date(),
            latency: latency,
            version: (await version)["version"].text,
            overview: InfiniV1Overview(raw: overview),
            usage: (await usage)["providers"].list.map { InfiniV1ProviderUsage(raw: $0) },
            queue: InfiniV1Queue(raw: await queue),
            healthQueue: (await healthQueue).map { InfiniV1HealthQueue(raw: $0) },
            healthStats: (await healthHistory)["stats"].list.map { InfiniV1HealthStat(raw: $0) },
            workingSetBytes: (await memory)["backendWorkingSetBytes"].double,
            pools: (await metricsText).map(InfiniV1Pool.parse) ?? [:]
        )
    }

    func overview(window: InfiniWindow) async throws -> InfiniV1Overview {
        InfiniV1Overview(raw: try await get("/api/get-overview-stats", query: [URLQueryItem(name: "window", value: window.rawValue)]))
    }

    func history(limit: Int = 100, failedOnly: Bool = false) async throws -> (slots: [InfiniV1HistorySlot], total: Int) {
        var extra = [URLQueryItem(name: "start", value: "0"), URLQueryItem(name: "pageSize", value: String(limit))]
        if failedOnly { extra.append(URLQueryItem(name: "failed_only", value: "1")) }
        let value = try await get("/api", query: sab("history", extra))
        let slots = value["history"]["slots"].list.map { InfiniV1HistorySlot(raw: $0) }
        return (slots, value["history"]["noofslots"].int ?? slots.count)
    }

    func arrHealth() async throws -> InfiniV1Arr {
        InfiniV1Arr(raw: try await get("/api/get-arr-health"))
    }
}
