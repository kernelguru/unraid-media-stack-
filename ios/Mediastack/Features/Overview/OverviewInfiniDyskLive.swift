import Foundation

// Live-Werte von InfiniDysk 2.x über die Admin-API (Port 3000, Header X-Api-Key).
// GET /api/v1/live liefert alle 2 s eine neue Stichprobe: Durchsatz, Provider mit
// Verbindungen, laufende Lesevorgänge. GET /api/v1/providers/status ergänzt den
// Verbindungszustand je Provider (verbunden, pausiert, Login abgelehnt …).
// InfiniDysk 1.x hat diese API nicht (404).

// MARK: - Modelle

struct InfiniDyskLive: Sendable, Equatable {
    var at: Date
    /// Bytes/s an Leser (Jellyfin/Emby, rclone, WebDAV)
    var readBps: UInt64
    /// Bytes/s von den Providern (alle Aufgaben, auch Import/Reparatur)
    var fetchBps: UInt64
    /// Letzte Minute: Abrufe, fehlgeschlagene Abrufe, gelesene Bytes
    var requestsMinute: UInt64
    var failuresMinute: UInt64
    var readMinute: UInt64
    /// Lesevorgänge, die auf Puffer warten
    var budgetWaiters: Int
    var providers: [InfiniDyskLiveProvider]
    var reads: [InfiniDyskLiveRead]
    var imports: Int

    var activeConnections: Int { providers.reduce(0) { $0 + $1.active } }
    var maxConnections: Int { providers.reduce(0) { $0 + $1.maxConnections } }
}

struct InfiniDyskLiveProvider: Sendable, Equatable, Identifiable {
    enum State: String, Sendable {
        case connected, waiting, paused, failing, loginRejected = "login_rejected"
    }

    var id: String               // Provider-Key
    var name: String
    var priority: Int
    var bps: UInt64
    /// Verbindungen mit Arbeit / offen / höchstens
    var active: Int
    var open: Int
    var maxConnections: Int
    var connecting: Int
    /// Seit der vorigen Stichprobe (2 s)
    var requests: UInt64
    var failures: UInt64
    /// Von der App über die letzte Minute aufsummiert
    var requestsMinute: UInt64 = 0
    var failuresMinute: UInt64 = 0
    /// Circuit Breaker offen (Provider pausiert) – Restzeit
    var pausedFor: TimeInterval?
    var state: State?
    var stateError: String?
}

struct InfiniDyskLiveRead: Sendable, Equatable, Identifiable {
    var id: UInt64
    var name: String             // Dateiname (letzter Pfadteil)
    var client: String
    var delivery: String         // fuse | webdav
    var bps: UInt64
    var progress: Double?        // Position in der Datei 0...1
    var stalls: UInt64
    var waiting: TimeInterval?   // wartet gerade auf Daten
    var sources: [String]        // Provider, die geliefert haben
}

enum InfiniDyskLiveError: LocalizedError {
    /// 404: InfiniDysk 1.x oder zu alte 2.x
    case unsupported
    /// 401/403: kein oder falscher Admin-API-Key
    case unauthorized(hasKey: Bool)

    var errorDescription: String? {
        switch self {
        case .unsupported: return "Live-Werte gibt es erst ab InfiniDysk 2.x"
        case .unauthorized(true): return "Admin-API-Key von InfiniDysk passt nicht"
        case .unauthorized(false): return "Für Live-Werte mediastack auf 4.10.0 aktualisieren (Admin-API-Key)"
        }
    }
}

// MARK: - Client

private var liveSession: URLSession {
    AppNetwork.session(named: "liveSession") {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 5
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return c
    }
}

struct InfiniDyskLiveClient: Sendable {
    var endpoint: OverviewEndpoint

    func live() async throws -> InfiniDyskLive {
        async let liveData = get("api/v1/live")
        async let statusData = optionalGet("api/v1/providers/status")
        let data = try await liveData
        guard let raw = try? JSONDecoder().decode(RawLive.self, from: data) else {
            throw OverviewServiceError.unreadable
        }
        var states: [String: RawProviderStatus] = [:]
        if let sd = await statusData, let list = try? JSONDecoder().decode([RawProviderStatus].self, from: sd) {
            for s in list { states[s.id] = s }
        }
        return InfiniDyskLive(
            at: Date(timeIntervalSince1970: Double(raw.at ?? 0) / 1000),
            readBps: raw.read_bps ?? 0,
            fetchBps: raw.fetch_bps ?? 0,
            requestsMinute: raw.requests_minute ?? 0,
            failuresMinute: raw.failures_minute ?? 0,
            readMinute: raw.read_minute ?? 0,
            budgetWaiters: raw.budget_waiters ?? 0,
            providers: (raw.providers ?? [])
                .sorted { ($0.priority ?? 0, $0.name ?? "") < ($1.priority ?? 0, $1.name ?? "") }
                .map { p in
                    let st = states[p.key]
                    return InfiniDyskLiveProvider(
                        id: p.key, name: p.name ?? p.key, priority: p.priority ?? 0,
                        bps: p.bps ?? 0,
                        active: p.workingConnections, open: p.live ?? 0,
                        maxConnections: p.max_connections ?? 0, connecting: p.connecting ?? 0,
                        requests: p.requests ?? 0, failures: p.failures ?? 0,
                        pausedFor: p.open_for_ms.map { Double($0) / 1000 },
                        state: st.flatMap { InfiniDyskLiveProvider.State(rawValue: $0.state ?? "") },
                        stateError: st?.error)
                },
            reads: (raw.reads ?? []).map { r in
                let size = r.size ?? 0
                return InfiniDyskLiveRead(
                    id: r.id,
                    name: (r.path ?? "").split(separator: "/").last.map(String.init) ?? "Datei",
                    client: r.client ?? "",
                    delivery: r.delivery ?? "",
                    bps: r.bps ?? 0,
                    progress: size > 0 ? min(Double(r.position ?? 0) / Double(size), 1) : nil,
                    stalls: r.stalls ?? 0,
                    waiting: r.waiting_ms.map { Double($0) / 1000 },
                    sources: (r.sources ?? []).compactMap(\.name))
            },
            imports: raw.imports?.count ?? 0)
    }

    /// Zusatzdaten: ein Fehler hier soll die Live-Werte nicht verhindern.
    private func optionalGet(_ path: String) async -> Data? {
        try? await get(path)
    }

    private func get(_ path: String) async throws -> Data {
        var req = URLRequest(url: endpoint.baseURL.appending(path: path))
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let key = endpoint.adminKey ?? ""
        if !key.isEmpty { req.setValue(key, forHTTPHeaderField: "X-Api-Key") }
        let (data, response) = try await liveSession.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200..<300: return data
        case 401, 403: throw InfiniDyskLiveError.unauthorized(hasKey: !key.isEmpty)
        case 404: throw InfiniDyskLiveError.unsupported
        default: throw OverviewServiceError.http(code)
        }
    }

    // Feldnamen wie in der InfiniDysk-API (snake_case), alles optional
    private struct RawLive: Decodable {
        var at: Int64?
        var read_bps: UInt64?
        var fetch_bps: UInt64?
        var requests_minute: UInt64?
        var failures_minute: UInt64?
        var read_minute: UInt64?
        var budget_waiters: Int?
        var providers: [RawProvider]?
        var reads: [RawRead]?
        var imports: [RawImport]?
    }
    private struct RawProvider: Decodable {
        var key: String
        var name: String?
        var priority: Int?
        var live: Int?
        var busy: Int?
        var active: Int?
        var max_connections: Int?
        var open_for_ms: UInt64?
        var bps: UInt64?
        var requests: UInt64?
        var failures: UInt64?
        var connecting: Int?
        /// Verbindungen mit Arbeit (Phase reply/transfer/…); nur die Anzahl zählt.
        var connections: [RawConnection]?

        /// `active` ist der Stand genau im Moment der Stichprobe. Schnelle Antworten
        /// sind dann oft schon fertig, und der Wert steht auf 0, obwohl geladen wird.
        /// Deshalb das Größte aus `active` und der Verbindungsliste, sonst die
        /// laufenden Anfragen (höchstens eine je offener Verbindung).
        var workingConnections: Int {
            let direct = max(active ?? 0, connections?.count ?? 0)
            return direct > 0 ? direct : min(busy ?? 0, live ?? 0)
        }
    }
    private struct RawConnection: Decodable {
        var id: UInt32?
    }
    private struct RawRead: Decodable {
        var id: UInt64
        var path: String?
        var delivery: String?
        var client: String?
        var size: UInt64?
        var position: UInt64?
        var bps: UInt64?
        var stalls: UInt64?
        var waiting_ms: UInt64?
        var sources: [RawSource]?
    }
    private struct RawSource: Decodable { var name: String? }
    private struct RawImport: Decodable { var percent: Int? }
    private struct RawProviderStatus: Decodable {
        var id: String
        var state: String?
        var error: String?
    }
}

// MARK: - Fehler und Abrufe je Provider über die letzte Minute

/// /api/v1/live meldet Abrufe und Fehler je Provider nur seit der vorigen Stichprobe.
/// Die App sammelt die Stichproben (nach Zeitstempel entdoppelt) und summiert 60 s auf.
struct InfiniDyskProviderWindow: Sendable {
    private struct Sample { var at: Date; var requests: UInt64; var failures: UInt64 }
    private var samples: [String: [Sample]] = [:]
    private var lastAt: Date?
    static let window: TimeInterval = 60

    mutating func add(_ live: InfiniDyskLive) -> InfiniDyskLive {
        if lastAt != live.at {
            lastAt = live.at
            for p in live.providers {
                samples[p.id, default: []].append(Sample(at: live.at, requests: p.requests, failures: p.failures))
            }
            let cutoff = live.at.addingTimeInterval(-Self.window)
            for key in samples.keys { samples[key]?.removeAll { $0.at <= cutoff } }
        }
        var out = live
        for i in out.providers.indices {
            let list = samples[out.providers[i].id] ?? []
            out.providers[i].requestsMinute = list.reduce(0) { $0 + $1.requests }
            out.providers[i].failuresMinute = list.reduce(0) { $0 + $1.failures }
        }
        return out
    }

    mutating func reset() { samples = [:]; lastAt = nil }
}

enum OverviewFormat {
    /// 12,3 MB/s – Dezimal-Bytes wie InfiniDysk selbst
    static func rate(_ bps: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bps), countStyle: .decimal) + "/s"
    }

    static func bytes(_ b: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: b), countStyle: .decimal)
    }
}
