import Foundation
import Observation

/// Basis-URL und API-Key eines Dienstes, für Feature-Clients (Seerr, Jellyfin, ...).
protocol ServiceEndpoint {
    var name: String { get }
    var baseURL: URL { get }
    var apiKey: String? { get }
}

struct AppEndpoint: ServiceEndpoint {
    var app: DashboardApp
    var name: String { app.name }
    var baseURL: URL { app.baseURL }
    /// Liest bei jedem Zugriff aus der Keychain.
    var apiKey: String? { KeychainStore.get(KeychainStore.apiKeyAccount(for: app.id)) }
}

/// Zentraler Zustand: Server-Adresse, App-Liste und Status.
@MainActor
@Observable
final class ServerStore {
    private(set) var config: ServerConfig?
    private(set) var catalog: AppCatalog?
    private(set) var status: ServiceStatus?
    private(set) var lastError: String?
    private(set) var isRefreshing = false

    private static let catalogCacheKey = "server.catalog"

    init() {
        config = ServerConfig.load()
        if let data = UserDefaults.standard.data(forKey: Self.catalogCacheKey) {
            catalog = try? JSONDecoder().decode(AppCatalog.self, from: data)
        }
    }

    // MARK: Einrichtung

    /// Ergebnis einer Verbindungsprüfung, bevor gespeichert wird.
    struct Probe {
        var config: ServerConfig
        var catalog: AppCatalog
        var status: ServiceStatus?
        var statusError: String?
        fileprivate var keys: [String: String]
        var keyCount: Int { keys.count }
    }

    /// Lädt apps.json (Pflicht) und status.json (optional) ohne etwas zu speichern.
    nonisolated func probe(_ config: ServerConfig) async throws -> Probe {
        let client = DashboardClient(config: config)
        let result = try await client.fetchCatalog()
        var status: ServiceStatus?
        var statusError: String?
        do { status = try await client.fetchStatus() } catch { statusError = error.localizedDescription }
        return Probe(config: config, catalog: result.catalog, status: status,
                     statusError: statusError, keys: result.keys)
    }

    /// Übernimmt eine geprüfte Verbindung: Adresse in UserDefaults, Keys in die Keychain.
    func connect(_ probe: Probe) {
        storeKeys(probe.keys, apps: probe.catalog.apps)
        probe.config.save()
        config = probe.config
        apply(catalog: probe.catalog)
        status = probe.status
        lastError = nil
    }

    /// Server vergessen und alle gespeicherten Schlüssel löschen.
    func disconnect() {
        KeychainStore.deleteAll()
        ServerConfig.clear()
        UserDefaults.standard.removeObject(forKey: Self.catalogCacheKey)
        config = nil
        catalog = nil
        status = nil
        lastError = nil
    }

    // MARK: Aktualisieren

    /// Lädt status.json neu; mit `includeCatalog` auch apps.json (inkl. neuer Keys).
    func refresh(includeCatalog: Bool = false) async {
        guard let config, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let client = DashboardClient(config: config)
        do {
            if includeCatalog || catalog == nil {
                let result = try await client.fetchCatalog()
                storeKeys(result.keys, apps: result.catalog.apps)
                apply(catalog: result.catalog)
            }
            status = try await client.fetchStatus()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: Zugriff für Features

    func app(named name: String) -> DashboardApp? {
        catalog?.apps.first { $0.name == name || $0.ct == name.lowercased() }
    }

    var mediaServer: DashboardApp? { catalog?.apps.first(where: \.isMediaServer) }

    func endpoint(for app: DashboardApp) -> ServiceEndpoint { AppEndpoint(app: app) }

    func endpoint(named name: String) -> ServiceEndpoint? { app(named: name).map(endpoint(for:)) }

    func apiKey(for app: DashboardApp) -> String? {
        KeychainStore.get(KeychainStore.apiKeyAccount(for: app.id))
    }

    /// Zweiter Schlüssel aus apps.json ("admin_key"), z. B. Admin-API von InfiniDysk 2.x.
    func adminKey(for app: DashboardApp) -> String? {
        KeychainStore.get(KeychainStore.apiKeyAccount(for: KeychainStore.adminKeyID(for: app.id)))
    }

    // MARK: intern

    private func apply(catalog: AppCatalog) {
        self.catalog = catalog
        // Cache ohne Schlüssel (AppCatalog enthält keine), damit die Liste sofort da ist
        if let data = try? JSONEncoder().encode(catalog) {
            UserDefaults.standard.set(data, forKey: Self.catalogCacheKey)
        }
    }

    private func storeKeys(_ keys: [String: String], apps: [DashboardApp]) {
        for app in apps {
            KeychainStore.set(keys[app.id], for: KeychainStore.apiKeyAccount(for: app.id))
            let admin = KeychainStore.adminKeyID(for: app.id)
            KeychainStore.set(keys[admin], for: KeychainStore.apiKeyAccount(for: admin))
        }
    }
}
