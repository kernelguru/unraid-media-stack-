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
        // rclone nur, wenn der Server es auch prüft: status.json führt „rclone RC“ nur,
        // wenn rclone mit Remote Control läuft (nicht beim eingebauten Mount von
        // InfiniDysk 2.x). Ältere Scripts tragen es in apps.json trotzdem ein.
        if let app = catalog.apps.first(where: { $0.name == "rclone RC" }),
           store.status?.apps[app.name] != nil {
            let user = app.user ?? ""
            rclone = Rclone(url: app.baseURL.absoluteString,
                            user: user.isEmpty ? "rclone" : user,
                            password: store.apiKey(for: app) ?? "")
        }
    }
}
