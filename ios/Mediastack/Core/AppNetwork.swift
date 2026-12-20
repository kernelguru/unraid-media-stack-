import Foundation

/// URLSessions der App. Ist NetBird eingeschaltet, laufen alle Anfragen über den
/// lokalen Proxy des eingebetteten NetBird-Clients (127.0.0.1): Adressen im Heimnetz
/// gehen dann über das Overlay (Subnetz-Routen), alles andere direkt ins Internet.
/// Ohne NetBird ändert sich nichts.
///
/// Feature-Code nimmt `AppNetwork.shared` statt `URLSession.shared` und ruft für
/// eigene Konfigurationen `AppNetwork.configure(_:)` auf.
enum AppNetwork {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var port = 0
    nonisolated(unsafe) private static var cache: [String: URLSession] = [:]

    /// Port des lokalen NetBird-Proxys, 0 = keiner.
    static var proxyPort: Int {
        lock.lock(); defer { lock.unlock() }
        return port
    }

    /// Setzt den Proxy für alle neu erzeugten Sessions; zwischengespeicherte werden neu gebaut.
    static func setProxyPort(_ newValue: Int) {
        lock.lock()
        if port != newValue {
            port = newValue
            // Alte Sessions nicht invalidieren: Clients, die sie noch halten, würden sonst abstürzen.
            cache = [:]
        }
        lock.unlock()
    }

    /// Trägt den Proxy in eine Konfiguration ein (falls NetBird aktiv ist).
    static func configure(_ configuration: URLSessionConfiguration) {
        let p = proxyPort
        guard p > 0 else { return }
        configuration.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: true,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: p,
            "HTTPSEnable": true,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": p,
        ]
    }

    /// Ersatz für `URLSession.shared`.
    static var shared: URLSession {
        session(named: "shared") { .default }
    }

    /// Zwischengespeicherte Session je Name; wird neu gebaut, wenn sich der Proxy ändert.
    static func session(named name: String, _ make: () -> URLSessionConfiguration) -> URLSession {
        lock.lock()
        if let s = cache[name] { lock.unlock(); return s }
        lock.unlock()
        let cfg = make()
        configure(cfg)
        let s = URLSession(configuration: cfg)
        lock.lock(); defer { lock.unlock() }
        if let existing = cache[name] { return existing }
        cache[name] = s
        return s
    }
}
