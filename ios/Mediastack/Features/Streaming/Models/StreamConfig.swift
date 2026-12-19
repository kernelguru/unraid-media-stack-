import Foundation

enum InfiniAuth: String, Codable, CaseIterable, Identifiable {
    case apiKey
    case login
    case none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .apiKey: return "API-Key"
        case .login: return "Benutzer & Passwort"
        case .none: return "Keine (lokales Netz)"
        }
    }
}

enum InfiniVersion: String, Codable, CaseIterable, Identifiable {
    case auto
    case v1
    case v2

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Automatisch"
        case .v1: return "1.x"
        case .v2: return "2.x"
        }
    }
}

/// Verbindung zu infinidysk und rclone (aus InfiniStream übernommen).
/// Mit `autoConfigure` kommen Adressen und Schlüssel aus apps.json des Dashboards,
/// sonst gelten die eigenen Angaben. Geheimnisse liegen in der Keychain.
struct StreamConfig: Codable, Equatable {
    var autoConfigure = true
    var serverName = "Medienserver"
    var refreshInterval: Double = 5
    var allowInsecureTLS = false

    var infiniEnabled = true
    var infiniURL = "http://192.168.1.10:3000"
    var infiniVersion: InfiniVersion = .auto
    var infiniAuth: InfiniAuth = .apiKey
    var infiniUser = ""

    var rcloneEnabled = false
    var rcloneURL = "http://192.168.1.10:5572"
    var rcloneUser = ""

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StreamConfig()
        autoConfigure = try c.decodeIfPresent(Bool.self, forKey: .autoConfigure) ?? d.autoConfigure
        serverName = try c.decodeIfPresent(String.self, forKey: .serverName) ?? d.serverName
        refreshInterval = try c.decodeIfPresent(Double.self, forKey: .refreshInterval) ?? d.refreshInterval
        allowInsecureTLS = try c.decodeIfPresent(Bool.self, forKey: .allowInsecureTLS) ?? d.allowInsecureTLS
        infiniEnabled = try c.decodeIfPresent(Bool.self, forKey: .infiniEnabled) ?? d.infiniEnabled
        infiniURL = try c.decodeIfPresent(String.self, forKey: .infiniURL) ?? d.infiniURL
        infiniVersion = (try? c.decodeIfPresent(InfiniVersion.self, forKey: .infiniVersion)) ?? d.infiniVersion
        infiniAuth = (try? c.decodeIfPresent(InfiniAuth.self, forKey: .infiniAuth)) ?? d.infiniAuth
        infiniUser = try c.decodeIfPresent(String.self, forKey: .infiniUser) ?? d.infiniUser
        rcloneEnabled = try c.decodeIfPresent(Bool.self, forKey: .rcloneEnabled) ?? d.rcloneEnabled
        rcloneURL = try c.decodeIfPresent(String.self, forKey: .rcloneURL) ?? d.rcloneURL
        rcloneUser = try c.decodeIfPresent(String.self, forKey: .rcloneUser) ?? d.rcloneUser
    }

    private static let defaultsKey = "stream.config.v1"

    static func load() -> StreamConfig {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let config = try? JSONDecoder().decode(StreamConfig.self, from: data)
        else { return StreamConfig() }
        return config
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    static var isFirstLaunch: Bool {
        UserDefaults.standard.data(forKey: defaultsKey) == nil
    }
}

/// The secrets that belong to a `StreamConfig`.
struct StreamSecrets: Equatable {
    var infiniAPIKey = ""
    var infiniPassword = ""
    var rclonePassword = ""

    static func load() -> StreamSecrets {
        StreamSecrets(
            infiniAPIKey: StreamKeychain.get("stream.infinidysk.apiKey"),
            infiniPassword: StreamKeychain.get("stream.infinidysk.password"),
            rclonePassword: StreamKeychain.get("stream.rclone.password")
        )
    }

    func save() {
        StreamKeychain.set(infiniAPIKey, for: "stream.infinidysk.apiKey")
        StreamKeychain.set(infiniPassword, for: "stream.infinidysk.password")
        StreamKeychain.set(rclonePassword, for: "stream.rclone.password")
    }
}

// MARK: - Automatisch aus mediastack (apps.json)

/// Was apps.json des Dashboards über infinidysk und rclone weiß.
struct StreamServerApps: Equatable {
    struct Infini: Equatable {
        var url: String
        /// 2 bei InfiniDysk 2.x (nd_ver), sonst 1.x
        var major: Int?
        /// SABnzbd-API-Key (1.x)
        var sabKey: String
        /// Admin-API-Key (2.x, ab mediastack 4.10.0)
        var adminKey: String
    }

    struct Rclone: Equatable {
        var url: String
        var user: String
        var password: String
    }

    var serverName: String
    var infini: Infini?
    var rclone: Rclone?
}

extension StreamConfig {
    /// Die tatsächlich benutzten Einstellungen: bei `autoConfigure` Adressen und Schlüssel
    /// aus apps.json, Aktualisierung, TLS und die 1.x-Anmeldung aus den eigenen Angaben.
    static func effective(_ settings: StreamConfig, _ secrets: StreamSecrets,
                          server: StreamServerApps?) -> (StreamConfig, StreamSecrets) {
        guard settings.autoConfigure else { return (settings, secrets) }
        var c = settings
        var s = secrets
        guard let server else {
            c.infiniEnabled = false
            c.rcloneEnabled = false
            return (c, s)
        }
        c.serverName = server.serverName
        if let i = server.infini {
            c.infiniEnabled = true
            c.infiniURL = i.url
            if i.major == 2 {
                c.infiniVersion = .v2
                c.infiniAuth = i.adminKey.isEmpty ? .none : .apiKey
                s.infiniAPIKey = i.adminKey
            } else {
                c.infiniVersion = .v1
                c.infiniAuth = .apiKey
                s.infiniAPIKey = i.sabKey
            }
        } else {
            c.infiniEnabled = false
        }
        if let r = server.rclone {
            c.rcloneEnabled = true
            c.rcloneURL = r.url
            c.rcloneUser = r.user
            s.rclonePassword = r.password
        } else {
            c.rcloneEnabled = false
        }
        return (c, s)
    }
}
