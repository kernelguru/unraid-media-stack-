import Foundation

/// apps.json des Dashboards. Bewusst ohne `key`: Schlüssel landen nur in der Keychain,
/// das Modell darf daher gefahrlos gecacht werden.
struct AppCatalog: Codable, Equatable {
    var generated: String?
    var version: String?
    var platform: String?
    var apps: [DashboardApp]
    var proxy: Proxy?

    struct Proxy: Codable, Equatable {
        var domain: String?
    }
}

struct DashboardApp: Codable, Equatable, Identifiable {
    var name: String
    var desc: String?
    var url: URL
    var ping: URL?
    var icon: URL?
    /// Container-Name (seerr, jellyfin/emby, radarr, ...), fehlt z. B. bei "rclone RC".
    var ct: String?
    /// Benutzername (nur rclone RC)
    var user: String?
    /// Bezeichnung des Schlüssels, wenn es kein API-Key ist ("Passwort", "Install-Link")
    var keyLabel: String?
    /// Nur InfiniDysk: 2 bei InfiniDysk 2.x (ab mediastack 4.10.0 in apps.json)
    var ndVer: Int?

    enum CodingKeys: String, CodingKey {
        case name, desc, url, ping, icon, ct, user, keyLabel
        case ndVer = "nd_ver"
    }

    /// Stabile ID, auch Name des Keychain-Eintrags.
    var id: String { ct ?? name.lowercased().replacingOccurrences(of: " ", with: "-") }

    /// Schema, Host und Port der App-URL, ohne Pfad (für API-Aufrufe).
    var baseURL: URL {
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) ?? URLComponents()
        comps.path = ""
        comps.query = nil
        comps.fragment = nil
        return comps.url ?? url
    }

    var isMediaServer: Bool { ct == "jellyfin" || ct == "emby" }
}

/// status.json des Dashboards, wird auf dem Server minütlich geschrieben.
struct ServiceStatus: Decodable, Equatable {
    var checked: Date
    /// App-Name (wie in apps.json) -> erreichbar
    var apps: [String: Bool]
    var mountOK: Bool
    var detail: String?
    var path: String?
    var watchdogChecked: Date?

    enum CodingKeys: String, CodingKey {
        case checked, apps, detail, path
        case mountOK = "mount_ok"
        case watchdogChecked = "watchdog_checked"
    }

    /// Wie im Web-Dashboard: älter als 5 Minuten gilt als veraltet.
    static let staleAfter: TimeInterval = 300

    func isStale(now: Date = .now) -> Bool {
        now.timeIntervalSince(checked) > Self.staleAfter
    }

    /// nil = unbekannt (veraltet oder nicht geprüft)
    func isUp(_ app: DashboardApp, now: Date = .now) -> Bool? {
        isStale(now: now) ? nil : apps[app.name]
    }
}

/// Rohform eines apps.json-Eintrags inkl. Schlüssel, nur zum Übernehmen in die Keychain.
struct DashboardAppSecret: Decodable {
    var name: String
    var ct: String?
    var key: String?
    /// Zweiter Schlüssel, z. B. der Admin-API-Key von InfiniDysk 2.x
    var adminKey: String?

    enum CodingKeys: String, CodingKey {
        case name, ct, key
        case adminKey = "admin_key"
    }

    var id: String { ct ?? name.lowercased().replacingOccurrences(of: " ", with: "-") }
}

struct AppCatalogSecrets: Decodable {
    var apps: [DashboardAppSecret]
}
