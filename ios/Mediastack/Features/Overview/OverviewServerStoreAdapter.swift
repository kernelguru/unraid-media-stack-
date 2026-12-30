import Foundation

// Einzige Stelle, die die Typen des Grundgerüsts (ServerStore, AppCatalog,
// ServiceStatus) kennt. Die übrigen Dateien der Übersicht arbeiten nur mit
// den Overview-Typen.

extension OverviewServerSnapshot {
    @MainActor
    init(store: ServerStore) {
        let apps = store.catalog?.apps ?? []
        self.init()
        serverName = store.config?.host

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
        if let app = store.app(named: "Plex"), let token = PlexAccount.token, !token.isEmpty {
            plex = OverviewEndpoint(kind: .plex, name: app.name, baseURL: app.baseURL, apiKey: token)
        }
        if let app = store.app(named: "InfiniDysk") {
            let ep = store.endpoint(for: app)
            infiniDysk = OverviewEndpoint(kind: .infinidysk, name: app.name, baseURL: ep.baseURL, apiKey: ep.apiKey,
                                          adminKey: store.adminKey(for: app), ndVersion: app.ndVer)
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
            let job = tail.job
            return OverviewLogSnapshot(
                lines: tail.lines,
                job: OverviewJobState(running: job.running, action: job.action == "update-ct" ? job.title : job.action, started: job.started, rc: job.rc))
        } catch AgentError.notLoggedIn {
            throw OverviewLogError.notLoggedIn
        }
    }
}
