import Foundation

// Einzige Stelle, die die Typen des Grundgerüsts (ServerStore, AppCatalog,
// ServiceStatus) kennt. Die übrigen Dateien der Übersicht arbeiten nur mit
// den Overview-Typen.

extension OverviewServerSnapshot {
    @MainActor
    init(store: ServerStore) {
        let apps = store.catalog?.apps ?? []
        self.init()

        if let status = store.status {
            // Reihenfolge wie im Dashboard (apps.json), Unbekanntes hinten alphabetisch
            let order = apps.map(\.name)
            services = status.apps
                .map { OverviewServiceState(name: $0.key, up: $0.value) }
                .sorted { a, b in
                    let ia = order.firstIndex(of: a.name) ?? Int.max
                    let ib = order.firstIndex(of: b.name) ?? Int.max
                    return ia == ib ? a.name < b.name : ia < ib
                }
            checked = status.checked
            isStale = status.isStale()
            mountOK = status.mountOK
            mountDetail = (status.detail?.isEmpty ?? true) ? nil : status.detail
            mountPath = status.path
        }

        if let app = store.mediaServer {
            let ep = store.endpoint(for: app)
            mediaServer = OverviewEndpoint(kind: app.ct == "emby" ? .emby : .jellyfin,
                                           name: app.name, baseURL: ep.baseURL, apiKey: ep.apiKey)
        }
        if let app = store.app(named: "InfiniDysk") {
            let ep = store.endpoint(for: app)
            infiniDysk = OverviewEndpoint(kind: .infinidysk, name: app.name, baseURL: ep.baseURL, apiKey: ep.apiKey)
        }
    }
}

extension ServerStore {
    /// Log-Quelle für die Log-Kachel. Kommt vom gemeinsamen AgentClient des
    /// Admin-Bereichs; bis der im Projekt ist, zeigt die Kachel den Login-Hinweis.
    /// Danach: `extension AgentClient: OverviewLogSource` mit tailLog(maxLines:)
    /// und hier `agent` zurückgeben.
    var overviewLogSource: (any OverviewLogSource)? { nil }
}
