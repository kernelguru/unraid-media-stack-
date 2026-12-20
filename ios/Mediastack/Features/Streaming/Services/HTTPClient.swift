import Foundation

enum MonitorError: LocalizedError {
    case invalidURL(String)
    case invalidResponse
    case http(Int, String?)
    case unauthorized(String)
    case server(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return "Ungültige URL: \(url.isEmpty ? "(leer)" : url)"
        case .invalidResponse:
            return "Ungültige Antwort vom Server"
        case .http(let code, let message):
            let text = message ?? HTTPURLResponse.localizedString(forStatusCode: code).capitalized
            return "HTTP \(code): \(text)"
        case .unauthorized(let message):
            return message
        case .server(let message):
            return message
        }
    }
}

/// One URLSession per server configuration. Optionally accepts self-signed certificates.
final class HTTPClient: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let allowInsecure: Bool
    private let timeout: TimeInterval
    private let lock = NSLock()
    private var _session: URLSession!
    /// NetBird-Proxy-Port, mit dem die Session gebaut wurde (siehe AppNetwork).
    private var builtForProxy = 0
    /// Last failed web UI login; avoids hammering the server's login rate limit.
    var lastLoginFailure: Date?

    /// Wird neu gebaut, wenn NetBird ein- oder ausgeschaltet wurde; Cookies bleiben erhalten.
    var session: URLSession {
        lock.lock(); defer { lock.unlock() }
        if _session == nil || builtForProxy != AppNetwork.proxyPort {
            makeSession(cookies: _session?.configuration.httpCookieStorage)
        }
        return _session
    }

    init(allowInsecure: Bool, timeout: TimeInterval = 10) {
        self.allowInsecure = allowInsecure
        self.timeout = timeout
        super.init()
        makeSession(cookies: nil)
    }

    private func makeSession(cookies: HTTPCookieStorage?) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout * 3
        cfg.waitsForConnectivity = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpShouldSetCookies = true
        cfg.httpCookieAcceptPolicy = .always
        if let cookies { cfg.httpCookieStorage = cookies }
        builtForProxy = AppNetwork.proxyPort
        AppNetwork.configure(cfg)
        _session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        _session?.invalidateAndCancel()
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw MonitorError.invalidResponse }
        return (data, http)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if allowInsecure,
           challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    static func url(base: String, path: String) throws -> URL {
        var root = base.trimmed
        if !root.lowercased().hasPrefix("http://") && !root.lowercased().hasPrefix("https://") {
            root = "http://" + root
        }
        while root.hasSuffix("/") { root.removeLast() }
        let tail = path.hasPrefix("/") ? path : "/" + path
        guard let url = URL(string: root + tail), url.host() != nil else {
            throw MonitorError.invalidURL(base)
        }
        return url
    }

    static func basicAuth(user: String, password: String) -> String {
        "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
    }
}
