import Foundation

// Einzige Stelle, an der der Streaming-Teil ServerStore kennt.
extension StreamServerApps {
    @MainActor
    init?(store: ServerStore) {
        guard let catalog = store.catalog else { return nil }
        let host = store.config?.host ?? ""
        self.init(serverName: host.isEmpty ? "Medienserver" : host)
        if let app = store.app(named: "InfiniDysk") {
            infini = Infini(url: app.baseURL.absoluteString,
                            major: app.ndVer,
                            sabKey: store.apiKey(for: app) ?? "",
                            adminKey: store.adminKey(for: app) ?? "")
        }
        if let app = catalog.apps.first(where: { $0.name == "rclone RC" }) {
            let user = app.user ?? ""
            rclone = Rclone(url: app.baseURL.absoluteString,
                            user: user.isEmpty ? "rclone" : user,
                            password: store.apiKey(for: app) ?? "")
        }
    }
}
