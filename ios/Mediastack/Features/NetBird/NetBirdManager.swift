import Foundation
import NBKit
import Network
import Observation
import UIKit

/// NetBird in der App (aus Shellwave übernommen): eingebetteter NetBird-Client ohne
/// VPN-Profil. Ein lokaler Proxy (siehe AppNetwork) leitet Anfragen an Adressen im
/// Heimnetz über das Overlay; NetBird-Subnetz-Routen machen die gewohnten LAN-IPs
/// von unterwegs erreichbar.
@MainActor
@Observable
final class NetBirdManager {
    static let shared = NetBirdManager()

    enum Mode: String, CaseIterable, Identifiable {
        case off, auto, always
        var id: String { rawValue }
        var title: String {
            switch self {
            case .off: "Aus"
            case .auto: "Automatisch"
            case .always: "Immer"
            }
        }
    }

    enum State: Equatable {
        case idle, starting, running
        case failed(String)
    }

    struct Peer: Identifiable, Hashable, Decodable {
        var id: String { ip }
        let fqdn: String
        let ip: String
        let status: String
        let routes: [String]?
        var isConnected: Bool { status.lowercased() == "connected" }
    }

    struct LoginPrompt: Identifiable, Equatable {
        var id: URL { url }
        let url: URL
        let userCode: String
    }

    // MARK: Einstellungen

    var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: "netbird.mode") ?? "") ?? .off {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: "netbird.mode")
            guard mode != oldValue else { return }
            note("Modus: \(mode.title)")
            if mode == .off {
                Task { await stopOverlay() }
            } else {
                startProxy()
                Task { await evaluate() }
            }
        }
    }

    var managementURL: String = UserDefaults.standard.string(forKey: "netbird.managementURL") ?? "https://api.netbird.io" {
        didSet { UserDefaults.standard.set(managementURL, forKey: "netbird.managementURL") }
    }

    /// DNS-Server im Heimnetz (z. B. die Fritzbox), für Namen wie Traefik-Subdomains,
    /// die nur zuhause auflösbar sind. Leer = aus den Routen raten.
    var homeDNS: String = UserDefaults.standard.string(forKey: "netbird.homeDNS") ?? "" {
        didSet {
            UserDefaults.standard.set(homeDNS, forKey: "netbird.homeDNS")
            NbkitSetHomeDNS(homeDNS)
        }
    }

    /// Namen, die die App zuhause gelernt hat ("name ip").
    private(set) var learnedHosts: [String] = []

    /// Setup-Key nur für die erste Anmeldung; liegt in der Keychain.
    var setupKey: String = KeychainStore.get(NetBirdManager.setupKeyAccount) ?? "" {
        didSet { KeychainStore.set(setupKey.trimmed, for: Self.setupKeyAccount) }
    }

    // MARK: Zustand

    private(set) var state: State = .idle
    private(set) var peers: [Peer] = []
    private(set) var ownIP = ""
    private(set) var managementConnected = false
    private(set) var log: [String] = []
    private(set) var startingSince: Date?
    private(set) var lastCrash = ""
    private(set) var goLog = ""
    /// Ergebnis der letzten Prüfung im Automatik-Modus: Server direkt erreichbar?
    private(set) var directReachable: Bool?
    private(set) var loginBusy = false
    var loginPrompt: LoginPrompt?

    private(set) var peerRegistered = UserDefaults.standard.bool(forKey: "netbird.registered") {
        didSet { UserDefaults.standard.set(peerRegistered, forKey: "netbird.registered") }
    }

    @ObservationIgnored private var node: NbkitNode?
    @ObservationIgnored private let pending = NetBirdPendingNode()
    @ObservationIgnored private var evaluating = false
    @ObservationIgnored private var routeTask: Task<Void, Never>?
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var pathSignature: String?
    @ObservationIgnored private var pathTask: Task<Void, Never>?
    @ObservationIgnored private var isForeground = false
    /// Port des eigenen Proxys (bleibt, auch wenn AppNetwork vorübergehend direkt verbindet).
    @ObservationIgnored private var ownProxyPort = 0
    /// Proxy-Zustand für die Anzeige.
    private(set) var proxyHealthy = true
    struct ProxyRoute: Identifiable, Hashable {
        var id: String { target }
        let target: String
        let info: String
    }
    private(set) var proxyRoutes: [ProxyRoute] = []

    static let setupKeyAccount = "netbird.setupkey"
    /// So lange warten Anfragen ins Heimnetz auf ein startendes Overlay.
    private static let startWaitSeconds = 60

    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("netbird", isDirectory: true)
    }

    private static var appLogURL: URL { directory.appendingPathComponent("app.log") }

    private init() {
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        if let text = try? String(contentsOf: Self.appLogURL, encoding: .utf8) {
            log = text.split(separator: "\n").suffix(150).map(String.init)
        }
        loadDiagnostics()
        AppNetwork.lastProxyError = {
            NbkitProxyHealthy() ? NbkitLastProxyError() : "der interne Proxy antwortet nicht"
        }
    }

    var isEnabled: Bool { mode != .off }
    var proxyPortText: String { ownProxyPort == 0 ? "aus" : "127.0.0.1:\(ownProxyPort)" }
    var proxyRestartCount: Int { ownProxyPort == 0 ? 0 : NbkitProxyRestarts() }
    var usingProxy: Bool { AppNetwork.proxyPort > 0 }
    var isRunning: Bool { node != nil }

    // MARK: Lebenszyklus

    /// Beim App-Start, bevor die erste URLSession gebaut wird.
    func bootstrap() {
        if isEnabled { startProxy() }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let signature = "\(path.status)|" + path.availableInterfaces.map { "\($0.type)" }.joined(separator: ",")
                + (path.usesInterfaceType(.wifi) ? "|wifi" : "") + (path.usesInterfaceType(.cellular) ? "|cell" : "")
            Task { @MainActor in self?.networkChanged(signature) }
        }
        pathMonitor.start(queue: .main)
    }

    /// WLAN <-> Mobilfunk: neu entscheiden, ob NetBird gebraucht wird. Ein laufendes
    /// Overlay wird neu verbunden (der eingebettete Client bemerkt den Wechsel nicht selbst).
    private func networkChanged(_ signature: String) {
        defer { pathSignature = signature }
        guard let old = pathSignature, old != signature else { return }
        guard isForeground, mode != .off else { return }
        ensureProxy()
        pathTask?.cancel()
        // Anfragen ins Heimnetz warten, bis entschieden ist
        NbkitSetStarting(6)
        pathTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, !Task.isCancelled else { return }
            self.note("Netzwechsel erkannt")
            if self.node != nil {
                if self.mode == .auto, let config = ServerConfig.load(), await Self.probeDirect(config) {
                    self.directReachable = true
                    self.note("Server direkt erreichbar, NetBird wird nicht gebraucht")
                    await self.stopOverlay()
                } else {
                    self.note("NetBird verbindet neu")
                    await self.stopOverlay()
                    await self.startOverlay()
                }
            } else {
                await self.evaluate()
            }
            NbkitSetStarting(0)
        }
    }

    /// Proxy einmal starten; danach bleibt er bis zum App-Ende (ohne Overlay leitet er direkt).
    private func startProxy() {
        guard ownProxyPort == 0 else { return }
        NbkitSetDataDir(Self.directory.path)
        NbkitSetHomeDNS(homeDNS)
        var port = 0
        var err: NSError?
        if NbkitStartProxy(&port, &err), port > 0 {
            ownProxyPort = port
            AppNetwork.setProxyPort(port)
            note("Proxy läuft auf 127.0.0.1:\(port)")
        } else {
            note("Proxy konnte nicht starten: \(err?.localizedDescription ?? "?")")
        }
    }

    /// Vor evaluate() aufrufen (synchron, z. B. beim Wechsel in den Vordergrund): Anfragen
    /// ins Heimnetz warten dann kurz, bis feststeht, ob NetBird gebraucht wird.
    func prepareForeground() {
        isForeground = true
        ensureProxy()
        guard mode != .off, node == nil, state != .starting else { return }
        if mode == .always || ServerConfig.load() != nil { NbkitSetStarting(4) }
    }

    /// Prüft den Proxy (iOS schließt seinen Socket gern, während die App pausiert) und
    /// öffnet ihn neu. Bleibt er tot, verbindet die App direkt, statt nur Fehler zu zeigen.
    func ensureProxy() {
        guard ownProxyPort > 0 else { return }
        let ok = NbkitEnsureProxy()
        proxyHealthy = ok
        if ok {
            if AppNetwork.proxyPort != ownProxyPort {
                AppNetwork.setProxyPort(ownProxyPort)
                note("Proxy antwortet wieder")
            }
        } else if AppNetwork.proxyPort != 0 {
            AppNetwork.setProxyPort(0)
            note("Proxy antwortet nicht, verbinde ohne NetBird direkt")
        }
    }

    /// App im Vordergrund oder Einstellung geändert: Overlay nach Modus starten oder stoppen.
    func evaluate() async {
        guard !evaluating else { return }
        evaluating = true
        defer { evaluating = false }
        switch mode {
        case .off:
            await stopOverlay()
        case .always:
            await startOverlay()
        case .auto:
            guard let config = ServerConfig.load() else {
                // Noch kein Server eingerichtet: Overlay nur von Hand (NetBird-Einstellungen).
                return
            }
            if node != nil {
                // Läuft schon: nur prüfen, ob wir wieder zuhause sind.
                if await Self.probeDirect(config) {
                    directReachable = true
                    note("Server direkt erreichbar, NetBird wird nicht gebraucht")
                    await stopOverlay()
                }
                return
            }
            // Anfragen ins Heimnetz kurz warten lassen, bis klar ist, welcher Weg gilt.
            NbkitSetStarting(4)
            let direct = await Self.probeDirect(config)
            directReachable = direct
            if direct {
                NbkitSetStarting(0)
            } else {
                note("Server \(config.host) nicht direkt erreichbar, starte NetBird")
                await startOverlay()
            }
        }
    }

    /// App geht in den Hintergrund: Overlay abbauen (iOS pausiert es ohnehin).
    func enterBackground() async {
        isForeground = false
        pathTask?.cancel()
        guard node != nil else { return }
        await stopOverlay()
    }

    private static func probeDirect(_ config: ServerConfig) async -> Bool {
        let address = "\(config.host):\(config.dashboardPort)"
        return await Task.detached { NbkitProbeDirect(address, 1500) }.value
    }

    // MARK: Overlay

    func startOverlay() async {
        guard node == nil else { refreshPeers(); return }
        guard state != .starting else { return }
        guard !managementURL.trimmed.isEmpty else {
            state = .failed(NetBirdError.badURL.localizedDescription)
            return
        }
        startProxy()
        state = .starting
        startingSince = .now
        NbkitSetStarting(Self.startWaitSeconds)
        defer { startingSince = nil }
        do {
            // Gespeicherter Peer-Schlüssel: anmelden ohne Setup-Key und ohne Browser
            if peerRegistered || NbkitHasStoredPeer(Self.directory.path) {
                do {
                    try await launch(setupKey: "", jwt: "")
                } catch let error where Self.needsLogin(error) {
                    note("NetBird lehnt den Peer ab (\(Self.describe(error))), melde neu an …")
                    try await register()
                }
            } else {
                try await register()
            }
            peerRegistered = true
            state = .running
            note("NetBird läuft")
            refreshPeers()
            watchRoutes()
        } catch is CancellationError {
            NbkitClearActive()
            state = .idle
            note("Start abgebrochen")
        } catch {
            NbkitClearActive()
            let text = Self.describe(error)
            state = text == "Abgebrochen" ? .idle : .failed(text)
            note("Fehler: \(text)")
            loadDiagnostics()
        }
    }

    /// Neue Anmeldung: mit Setup-Key, und wenn der ungültig oder verbraucht ist
    /// (Einmal-Key), mit dem NetBird-Login im Browser.
    private func register() async throws {
        let key = setupKey.trimmed
        if !key.isEmpty {
            do {
                try await launch(setupKey: key, jwt: "")
                return
            } catch let error where error.localizedDescription.lowercased().contains("setup key") {
                note("Setup-Key ungültig oder schon verbraucht, Login im Browser …")
                setupKey = ""
            }
        }
        let jwt = try await obtainToken()
        startingSince = .now
        try await launch(setupKey: "", jwt: jwt)
    }

    private func launch(setupKey: String, jwt: String) async throws {
        let dir = Self.directory
        let url = managementURL.trimmed
        let name = "mediastack-" + Self.deviceSlug
        note("Starte Peer \(name)\(jwt.isEmpty ? "" : " mit Login")\(setupKey.isEmpty ? "" : " mit Setup-Key") …")
        let pending = self.pending
        let node: NbkitNode = try await Task.detached {
            var err: NSError?
            guard let n = NbkitNewNode(url, setupKey, jwt, name, dir.path, &err) else {
                throw err ?? NetBirdError.message("Peer konnte nicht angelegt werden")
            }
            pending.set(n)
            defer { pending.set(nil) }
            do {
                try n.start(40)
            } catch {
                if pending.wasCancelled { throw CancellationError() }
                throw error
            }
            if pending.wasCancelled {
                try? n.stop()
                throw CancellationError()
            }
            return n
        }.value
        self.node = node
        NbkitSetActive(node)
    }

    private static func needsLogin(_ error: Error) -> Bool {
        let text = error.localizedDescription.lowercased()
        return ["permission", "login", "expired", "unauthenticated", "jwt", "sso"].contains { text.contains($0) }
    }

    func cancelOverlayStart() {
        guard state == .starting else { return }
        note("Breche Start ab …")
        if loginPrompt != nil { cancelLogin() }
        NbkitSetStarting(0)
        let pending = self.pending
        Task.detached { pending.cancel() }
    }

    func stopOverlay() async {
        routeTask?.cancel()
        routeTask = nil
        NbkitSetStarting(0)
        guard let node else {
            if case .failed = state {} else { state = .idle }
            return
        }
        self.node = nil
        peers = []
        ownIP = ""
        managementConnected = false
        NbkitClearActive()
        _ = await Task.detached { try? node.stop() }.value
        state = .idle
        note("NetBird gestoppt")
    }

    /// Löscht Peer-Schlüssel, Logs und Absturzmeldungen; danach meldet sich die App als neuer Peer an.
    func resetData() async {
        await stopOverlay()
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: Self.directory, includingPropertiesForKeys: nil) {
            for item in items { try? fm.removeItem(at: item) }
        }
        peerRegistered = false
        lastCrash = ""
        goLog = ""
        state = .idle
        log = []
        note("NetBird-Daten zurückgesetzt. Den alten Peer „mediastack-…“ bitte im NetBird-Dashboard löschen.")
    }

    func refreshPeers() {
        loadProxyErrors()
        guard let node else { return }
        node.refreshRoutes()
        let json = node.statusJSON(nil)
        struct Status: Decodable {
            let ip: String
            let management: Bool?
            let peers: [Peer]?
        }
        if let status = try? JSONDecoder().decode(Status.self, from: Data(json.utf8)) {
            ownIP = status.ip
            managementConnected = status.management ?? false
            peers = (status.peers ?? []).sorted { $0.fqdn < $1.fqdn }
        }
    }

    /// Routen und Peer-Status kommen erst nach und nach: die ersten Sekunden öfter nachlesen.
    private func watchRoutes() {
        routeTask?.cancel()
        routeTask = Task { [weak self] in
            for delay in [1, 2, 3, 5, 10, 20, 30] {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, self.node != nil else { return }
                self.refreshPeers()
            }
        }
    }

    // MARK: Routen

    /// Peer und Route, über die eine IPv4-Adresse erreichbar ist (für die Anzeige).
    func route(for host: String) -> (peer: Peer, route: String)? {
        guard let ip = IPv4(host) else { return nil }
        if let peer = peers.first(where: { $0.ip == host }) { return (peer, "Peer-IP") }
        var best: (Peer, String, Int)?
        for peer in peers {
            for route in peer.routes ?? [] {
                guard let (net, bits) = IPv4.cidr(route), net.contains(ip, bits: bits) else { continue }
                if best == nil || bits > best!.2 { best = (peer, route, bits) }
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    struct RouteEntry: Identifiable, Hashable {
        var id: String { route + "@" + peer.ip }
        let route: String
        let peer: Peer
    }

    var allRoutes: [RouteEntry] {
        peers.flatMap { peer in (peer.routes ?? []).map { RouteEntry(route: $0, peer: peer) } }
            .sorted { $0.route < $1.route }
    }

    // MARK: Login (originaler NetBird-Ablauf)

    func obtainToken() async throws -> String {
        let url = managementURL.trimmed
        guard URL(string: url) != nil, !url.isEmpty else { throw NetBirdError.badURL }
        loginBusy = true
        defer { loginBusy = false }
        note("Login über NetBird (\(url)) …")

        let opener = NetBirdLoginOpener { [weak self] link, code in
            Task { @MainActor in
                guard let self else { return }
                self.loginBusy = false
                if let target = URL(string: link) {
                    self.loginPrompt = LoginPrompt(url: target, userCode: code)
                    NetBirdLoginBrowser.shared.onUserDismiss = { [weak self] in self?.cancelLogin() }
                    NetBirdLoginBrowser.shared.show(target)
                    self.note(code.isEmpty ? "Browser-Login geöffnet" : "Browser-Login geöffnet, Code \(code)")
                } else {
                    self.note("Ungültiger Login-Link: \(link)")
                }
            }
        }
        defer {
            loginPrompt = nil
            NetBirdLoginBrowser.shared.dismiss()
        }
        let jwt: String = try await Task.detached {
            var err: NSError?
            let t = NbkitRequestJWT(url, opener, 300, &err)
            if let err { throw err }
            return t
        }.value
        guard jwt.split(separator: ".").count == 3 else { throw NetBirdError.message("Kein Login-Token erhalten") }
        note("Angemeldet")
        return jwt
    }

    func cancelLogin() {
        loginPrompt = nil
        NetBirdLoginBrowser.shared.dismiss()
        Task.detached { NbkitCancelJWTRequest() }
        note("Login abgebrochen")
    }

    // MARK: Diagnose und Protokoll

    func loadDiagnostics() {
        let crash = NbkitLastCrash(Self.directory.path)
        if !crash.isEmpty, crash != lastCrash {
            lastCrash = crash
            note("Go-Absturz im letzten Lauf gefunden")
        }
    }

    func clearCrash() {
        NbkitClearCrash(Self.directory.path)
        lastCrash = ""
    }

    /// Letzte fehlgeschlagene Verbindungen über den Proxy.
    private(set) var proxyErrors: [String] = []

    func loadProxyErrors() {
        proxyErrors = NbkitProxyErrors().split(separator: "\n").map(String.init).reversed()
        learnedHosts = NbkitLearnedHosts().split(separator: "\n").map(String.init).sorted()
        proxyHealthy = ownProxyPort == 0 || NbkitProxyHealthy()
        proxyRoutes = NbkitProxyRoutes().split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            return parts.count == 2 ? ProxyRoute(target: parts[0], info: parts[1]) : nil
        }
    }

    func forgetLearnedHosts() {
        NbkitForgetHosts()
        learnedHosts = []
    }

    func loadGoLog() {
        goLog = NbkitLogTail(Self.directory.path, 12_000)
        if goLog.isEmpty { goLog = "(leer – NetBird wurde noch nicht gestartet)" }
    }

    func note(_ text: String) {
        let stamp = Date.now.formatted(date: .omitted, time: .standard)
        let line = "\(stamp)  \(text)"
        log.append(line)
        if log.count > 200 { log.removeFirst(log.count - 200) }
        let data = Data((line.replacingOccurrences(of: "\n", with: " ") + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: Self.appLogURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: Self.appLogURL)
        }
    }

    func clearLog() {
        log = []
        try? FileManager.default.removeItem(at: Self.appLogURL)
    }

    static func describe(_ error: Error) -> String {
        if let url = error as? URLError {
            switch url.code {
            case .timedOut: return "Server antwortet nicht"
            case .cannotConnectToHost: return "Server nicht erreichbar"
            case .notConnectedToInternet: return "Keine Internetverbindung"
            case .cancelled: return "Abgebrochen"
            default: return "Netzwerkfehler \(url.code.rawValue)"
            }
        }
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if text.localizedCaseInsensitiveContains("context canceled") { return "Abgebrochen" }
        if text.localizedCaseInsensitiveContains("deadline exceeded") { return "Zeitlimit überschritten: \(text)" }
        return text
    }

    static var deviceSlug: String {
        let name = UIDevice.current.name.lowercased()
        let allowed = name.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let slug = String(allowed).split(separator: "-").joined(separator: "-")
        return slug.isEmpty ? "ios" : slug
    }
}

/// Brücke für den Go-Callback „Browser öffnen“.
final class NetBirdLoginOpener: NSObject, NbkitURLOpenerProtocol, @unchecked Sendable {
    private let handler: @Sendable (String, String) -> Void

    init(handler: @escaping @Sendable (String, String) -> Void) {
        self.handler = handler
    }

    func open(_ url: String?, userCode: String?) {
        handler(url ?? "", userCode ?? "")
    }
}

/// Hält den Peer, solange er startet, damit Abbrechen ihn stoppen kann.
final class NetBirdPendingNode: @unchecked Sendable {
    private let lock = NSLock()
    private var node: NbkitNode?
    private var cancelled = false

    func set(_ node: NbkitNode?) {
        lock.lock()
        self.node = node
        if node != nil { cancelled = false }
        lock.unlock()
    }

    var wasCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let node = self.node
        lock.unlock()
        try? node?.stop()
    }
}

enum NetBirdError: LocalizedError {
    case badURL
    case message(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "Keine gültige NetBird-Management-URL."
        case .message(let m): return m
        }
    }
}

/// Minimale IPv4-Hilfe für die Routen-Anzeige.
private struct IPv4 {
    let value: UInt32

    init?(_ text: String) {
        let parts = text.split(separator: ".")
        guard parts.count == 4 else { return nil }
        var v: UInt32 = 0
        for p in parts {
            guard let b = UInt8(p) else { return nil }
            v = v << 8 | UInt32(b)
        }
        value = v
    }

    static func cidr(_ text: String) -> (IPv4, Int)? {
        let parts = text.split(separator: "/")
        guard parts.count == 2, let ip = IPv4(String(parts[0])), let bits = Int(parts[1]), (0...32).contains(bits) else { return nil }
        return (ip, bits)
    }

    func contains(_ other: IPv4, bits: Int) -> Bool {
        let mask: UInt32 = bits == 0 ? 0 : ~UInt32(0) << (32 - bits)
        return value & mask == other.value & mask
    }
}
