import Foundation

enum DashboardError: LocalizedError {
    case http(Int, URL)
    case decoding(String, Error)
    case network(Error)

    var errorDescription: String? {
        switch self {
        case let .http(code, url):
            return "Der Server antwortet mit HTTP \(code) für \(url.lastPathComponent)."
        case let .decoding(file, error):
            return "\(file) hat ein unerwartetes Format (\(error.localizedDescription))."
        case let .network(error) where AppNetwork.proxyErrorText(error) != nil:
            return AppNetwork.proxyErrorText(error)
        case let .network(error as URLError):
            switch error.code {
            case .cannotConnectToHost, .cannotFindHost, .timedOut:
                return "Server nicht erreichbar. Bist du im selben WLAN oder per VPN verbunden, und ist der Zugriff auf das lokale Netzwerk erlaubt (Einstellungen > Datenschutz > Lokales Netzwerk)?"
            case .notConnectedToInternet:
                return "Keine Netzwerkverbindung."
            case .appTransportSecurityRequiresSecureConnection:
                return "iOS blockiert unverschlüsseltes HTTP zu dieser Adresse. Nutze die IP-Adresse statt eines Hostnamens."
            default:
                return error.localizedDescription
            }
        case let .network(error):
            return error.localizedDescription
        }
    }
}

/// Lädt apps.json und status.json vom Dashboard (beides ohne Login).
struct DashboardClient {
    var config: ServerConfig
    var session: URLSession = AppNetwork.shared

    struct CatalogResult {
        var catalog: AppCatalog
        /// App-ID -> Schlüssel aus apps.json
        var keys: [String: String]
    }

    func fetchCatalog() async throws -> CatalogResult {
        let data = try await get(config.appsURL)
        do {
            let catalog = try JSONDecoder().decode(AppCatalog.self, from: data)
            let secrets = try JSONDecoder().decode(AppCatalogSecrets.self, from: data)
            var keys: [String: String] = [:]
            for app in secrets.apps {
                if let key = app.key, !key.isEmpty { keys[app.id] = key }
                if let key = app.adminKey, !key.isEmpty { keys[KeychainStore.adminKeyID(for: app.id)] = key }
            }
            return CatalogResult(catalog: catalog, keys: keys)
        } catch {
            throw DashboardError.decoding("apps.json", error)
        }
    }

    func fetchStatus() async throws -> ServiceStatus {
        let data = try await get(config.statusURL)
        do {
            return try Self.statusDecoder.decode(ServiceStatus.self, from: data)
        } catch {
            throw DashboardError.decoding("status.json", error)
        }
    }

    private func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw DashboardError.network(error)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DashboardError.http(http.statusCode, url)
        }
        return data
    }

    /// status.json nutzt `date -Iseconds`, also z. B. 2026-12-18T22:33:04+01:00.
    static let statusDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
