import Foundation

/// Adresse des Servers. Enthält keine Geheimnisse und liegt daher in den
/// UserDefaults; API-Keys liegen ausschließlich in der Keychain.
struct ServerConfig: Codable, Equatable {
    /// Basis-URL des Dashboards, z. B. http://192.168.1.10:8090/
    var dashboardURL: URL

    static let defaultDashboardPort = 8090

    var host: String { dashboardURL.host() ?? "" }
    var dashboardPort: Int { dashboardURL.port ?? Self.defaultDashboardPort }

    var appsURL: URL { dashboardURL.appending(path: "apps.json") }
    var statusURL: URL { dashboardURL.appending(path: "status.json") }
    /// Agent-API (Login, Aktionen) hinter /api/ des Dashboards.
    var agentURL: URL { dashboardURL.appending(path: "api") }

    /// Akzeptiert "192.168.1.10", "192.168.1.10:8090", "tower.local"
    /// oder eine vollständige URL wie "https://dash.example.lan/".
    init?(userInput: String) {
        var text = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        guard var comps = URLComponents(string: text),
              let host = comps.host, !host.isEmpty,
              comps.scheme == "http" || comps.scheme == "https" else { return nil }
        // Ohne Port und bei http: Standard-Port des Dashboards
        if comps.port == nil, comps.scheme == "http" { comps.port = Self.defaultDashboardPort }
        if comps.path.isEmpty || !comps.path.hasSuffix("/") { comps.path += "/" }
        comps.query = nil
        comps.fragment = nil
        guard let url = comps.url else { return nil }
        self.dashboardURL = url
    }

    // MARK: Speicherung

    private static let defaultsKey = "server.config"

    static func load() -> ServerConfig? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(ServerConfig.self, from: data)
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}
