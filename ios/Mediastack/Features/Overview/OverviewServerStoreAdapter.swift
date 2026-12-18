import Foundation

// Einzige Stelle, die die Typen des Grundgerüsts (ServerStore, AppCatalog,
// ServiceStatus) und des Admin-Bereichs (AgentClient) kennt. Die übrigen
// Dateien der Übersicht arbeiten nur mit den Overview-Typen.
//
// Stand: geschrieben nach den Absprachen mit den Threads "SwiftUI-App mit
// Server-Einrichtung" und "Admin-Aktionen", bevor deren Code gepusht war.
// Feldnamen bitte beim Zusammenführen gegen die echten Typen prüfen.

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
            isStale = status.isStale
            mountOK = status.mountOK
            mountDetail = (status.detail?.isEmpty ?? true) ? nil : status.detail
            mountPath = status.path
        }

        if let app = apps.first(where: { $0.ct == "jellyfin" || $0.ct == "emby" }),
           let ep = store.endpoint(for: app) {
            mediaServer = OverviewEndpoint(kind: app.ct == "emby" ? .emby : .jellyfin,
                                           name: app.name, baseURL: ep.baseURL, apiKey: ep.apiKey)
        }
        if let app = apps.first(where: { $0.ct == "infinidysk" || $0.name == "InfiniDysk" }),
           let ep = store.endpoint(for: app) {
            infiniDysk = OverviewEndpoint(kind: .infinidysk, name: app.name, baseURL: ep.baseURL, apiKey: ep.apiKey)
        }
    }
}

extension ServerStore {
    /// Log-Quelle für die Log-Kachel: der gemeinsame AgentClient des Admin-Bereichs.
    var overviewLogSource: (any OverviewLogSource)? { agent }
}

extension AgentClient: OverviewLogSource {
    func recentLog(maxLines: Int) async throws -> OverviewLogSnapshot {
        do {
            let tail = try await tailLog(maxLines: maxLines)
            return OverviewLogSnapshot(
                lines: tail.lines,
                job: tail.job.map { OverviewJobState(running: $0.running, action: $0.action, started: $0.started, rc: $0.rc) })
        } catch AgentError.notLoggedIn {
            throw OverviewLogError.notLoggedIn
        }
    }
}
