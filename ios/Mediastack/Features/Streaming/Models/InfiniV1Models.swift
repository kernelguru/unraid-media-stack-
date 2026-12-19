import Foundation

// Typed read-only views over the infinidysk 1.x (C#) API: the admin controllers under
// `/api/<name>` (camelCase JSON) and the SABnzbd-compatible `/api?mode=…` dispatcher.

struct InfiniV1Snapshot {
    let date: Date
    let latency: TimeInterval
    let version: String?
    let overview: InfiniV1Overview
    let usage: [InfiniV1ProviderUsage]
    let queue: InfiniV1Queue
    let healthQueue: InfiniV1HealthQueue?
    let healthStats: [InfiniV1HealthStat]
    let workingSetBytes: Double?
    /// Connection pool state per provider metrics key, from `/metrics` (needs a web UI login).
    let pools: [String: InfiniV1Pool]

    func usage(for provider: InfiniV1ProviderRow) -> InfiniV1ProviderUsage? {
        usage.first { u in
            (u.providerId != nil && u.providerId == provider.provider)
                || u.host == provider.provider
                || (u.nickname != nil && u.nickname == provider.nickname)
        }
    }

    var openCircuits: Int { overview.providers.filter { $0.circuit == .error }.count }

    var healthFiles: Int { healthStats.reduce(0) { $0 + $1.count } }

    var problemFiles: Int {
        healthStats.filter { $0.result != 0 && !$0.repaired }.reduce(0) { $0 + $1.count }
    }

    var hasPoolData: Bool { !pools.isEmpty }
    /// Connections busy with a request (pool "active").
    var activeConnections: Int { pools.values.reduce(0) { $0 + $1.active } }
    /// Open connections (pool "live"), what the web UI shows as connections.
    var liveConnections: Int { pools.values.reduce(0) { $0 + $1.live } }
    var maxConnections: Int {
        hasPoolData ? pools.values.reduce(0) { $0 + $1.max } : usage.compactMap(\.maxConnections).reduce(0, +)
    }

    func pool(for provider: InfiniV1ProviderRow) -> InfiniV1Pool? { pools[provider.provider] }
}

struct InfiniV1Overview {
    let raw: JSONValue

    // Live tiles (last minute)
    var activeReads: Int { raw["tiles"]["activeReads"].int ?? 0 }
    var articlesPerMinute: Double { raw["tiles"]["articlesPerMinute"].double ?? 0 }
    var errorsPerMinute: Double { raw["tiles"]["errorsPerMinute"].double ?? 0 }
    var bytesServedPerMinute: Double { raw["tiles"]["bytesServedPerMinute"].double ?? 0 }
    var inFlightBytes: Double { raw["tiles"]["inFlightArticleBytes"].double ?? 0 }
    var inFlightBudget: Double { raw["tiles"]["inFlightArticleBudgetBytes"].double ?? 0 }
    var throttleEvents: Double { raw["tiles"]["inFlightArticleThrottleEvents"].double ?? 0 }
    var readBps: Double { bytesServedPerMinute / 60 }

    // Window
    var bucketMs: Double { raw["throughputBucketSizeMs"].double ?? 60_000 }
    var throughput: [InfiniV1ThroughputPoint] {
        raw["throughput"].list.map { InfiniV1ThroughputPoint(raw: $0) }.sorted { $0.date < $1.date }
    }
    var peakFetchBps: Double { raw["peakFetchBytesPerSec"].double ?? 0 }
    var totalArticles: Double { raw["totalArticles"].double ?? 0 }
    var totalClientArticles: Double { raw["totalClientArticles"].double ?? 0 }
    var totalQueueArticles: Double { raw["totalQueueArticles"].double ?? 0 }
    var totalMisses: Double { raw["totalMisses"].double ?? 0 }
    var totalErrors: Double { raw["totalErrors"].double ?? 0 }
    var totalBytesFetched: Double { raw["totalBytesFetched"].double ?? 0 }
    var providers: [InfiniV1ProviderRow] {
        raw["providers"].list.map { InfiniV1ProviderRow(raw: $0) }.sorted { $0.bytesFetched > $1.bytesFetched }
    }

    /// Download rate of the last complete throughput bucket.
    var fetchBps: Double {
        let points = throughput
        guard bucketMs > 0, let last = points.dropLast().last ?? points.last else { return 0 }
        return last.bytesFetched / (bucketMs / 1000)
    }

    // Sessions
    var sessionCount: Double { raw["sessions"]["count"].double ?? 0 }
    var sessionBytes: Double { raw["sessions"]["totalBytesServed"].double ?? 0 }
    var sessionAvgMs: Double { raw["sessions"]["avgDurationMs"].double ?? 0 }
    var sessionLongestMs: Double { raw["sessions"]["longestDurationMs"].double ?? 0 }
    var sessionBiggest: Double { raw["sessions"]["biggestReadBytes"].double ?? 0 }

    // Detail
    var p50Ms: Double? { latencyValue("p50Ms") }
    var p95Ms: Double? { latencyValue("p95Ms") }
    var p99Ms: Double? { latencyValue("p99Ms") }
    var latencySamples: Double { raw["latency"]["samples"].double ?? 0 }
    var errorSlices: [(status: String, count: Double)] {
        raw["errors"].list.compactMap { e -> (status: String, count: Double)? in
            guard let s = e["status"].text else { return nil }
            return (s, e["count"].double ?? 0)
        }.sorted { $0.count > $1.count }
    }
    var articlesRecovered: Double { raw["failover"]["articlesRecovered"].double ?? 0 }

    // Static
    var catalogueFiles: Double { raw["catalogue"]["fileCount"].double ?? 0 }
    var catalogueBytes: Double { raw["catalogue"]["totalBytes"].double ?? 0 }
    var catalogueLargest: Double { raw["catalogue"]["largestFileBytes"].double ?? 0 }
    var catalogueAdded7d: Double { raw["catalogue"]["addedLast7Days"].double ?? 0 }
    var lifetimeFetched: Double { raw["lifetime"]["bytesFetched"].double ?? 0 }
    var lifetimeRead: Double { raw["lifetime"]["bytesRead"].double ?? 0 }
    var lifetimeSessions: Double { raw["lifetime"]["readSessions"].double ?? 0 }
    var lifetimeReadSeconds: Double { raw["lifetime"]["readSeconds"].double ?? 0 }
    var lifetimeSince: Date? { Fmt.date(ms: raw["lifetime"]["firstSeenAt"].double) }
    var bestDay: (date: Date, bytes: Double)? {
        guard let d = Fmt.date(ms: raw["records"]["bestDayAt"].double) else { return nil }
        return (d, raw["records"]["bestDayBytes"].double ?? 0)
    }
    var bestHour: (date: Date, bytes: Double)? {
        guard let d = Fmt.date(ms: raw["records"]["bestHourAt"].double) else { return nil }
        return (d, raw["records"]["bestHourBytes"].double ?? 0)
    }
    var indexers: [InfiniV1Indexer] { raw["indexers"].list.map { InfiniV1Indexer(raw: $0) } }
    var metricsError: String? { raw["metricsHealth"]["lastFlushError"].text }

    var missRate: Double? { totalArticles > 0 ? totalMisses / totalArticles : nil }

    private func latencyValue(_ key: String) -> Double? {
        guard (raw["latency"]["samples"].double ?? 0) > 0 else { return nil }
        return raw["latency"][key].double
    }
}

struct InfiniV1ThroughputPoint: Identifiable {
    let raw: JSONValue
    var id: Double { raw["bucket"].double ?? 0 }
    var date: Date { Fmt.date(ms: raw["bucket"].double) ?? .distantPast }
    var articles: Double { raw["articles"].double ?? 0 }
    var clientArticles: Double { raw["clientArticles"].double ?? 0 }
    var queueArticles: Double { raw["queueArticles"].double ?? 0 }
    var misses: Double { raw["misses"].double ?? 0 }
    var errors: Double { raw["errors"].double ?? 0 }
    var bytesServed: Double { raw["bytesServed"].double ?? 0 }
    var bytesFetched: Double { raw["bytesFetched"].double ?? 0 }
}

struct InfiniV1ProviderRow: Identifiable {
    let raw: JSONValue
    var id: String { provider }
    var provider: String { raw["provider"].text ?? "Provider" }
    var nickname: String? { raw["nickname"].text }
    var name: String { nickname ?? provider }
    var articles: Double { raw["articles"].double ?? 0 }
    var bytesFetched: Double { raw["bytesFetched"].double ?? 0 }
    var errors: Double { raw["errors"].double ?? 0 }
    var retries: Double { raw["retries"].double ?? 0 }
    var errorRate: Double { raw["errorRate"].double ?? 0 }
    var avgDurationMs: Double { raw["avgDurationMs"].double ?? 0 }
    /// MB/s (decimal) as reported by infinidysk; converted to bytes/s.
    var speedBps: Double? { raw["speedMbPerSec"].double.map { $0 * 1_000_000 } }
    var peakBps: Double? { raw["peakMbPerSec"].double.map { $0 * 1_000_000 } }
    var activeAverageBps: Double? { raw["activeAverageMbPerSec"].double.map { $0 * 1_000_000 } }
    var circuitState: String { raw["circuitState"].text ?? "closed" }
    var cooldownSeconds: Int? { raw["cooldownRemainingSeconds"].int }
    var lastFailure: String? { raw["lastFailureReason"].text }
    var trips: Double { raw["tripCount"].double ?? 0 }
    var misses: Double { raw["articleMissCount"].double ?? 0 }
    var providerType: String? { raw["providerType"].text }

    var circuit: ServiceState {
        switch circuitState.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "") {
        case "closed": return .ok
        case "open": return .error
        case "halfopen": return .warning
        default: return .unknown
        }
    }

    var circuitLabel: String {
        switch circuit {
        case .ok: return "Verbunden"
        case .error: return "Gesperrt (Circuit offen)"
        case .warning: return "Probeweise"
        default: return circuitState
        }
    }
}

struct InfiniV1ProviderUsage: Identifiable {
    let raw: JSONValue
    var id: String { providerId ?? host }
    var host: String { raw["host"].text ?? "" }
    var nickname: String? { raw["nickname"].text }
    var providerId: String? { raw["providerId"].text }
    var bytesUsed: Double { raw["bytesUsed"].double ?? 0 }
    var byteLimit: Double? { raw["byteLimit"].double }
    var overLimit: Bool { raw["overLimit"].bool ?? false }
    var bytesPerDay: Double { raw["bytesPerDay"].double ?? 0 }
    var daysRemaining: Double? { raw["daysRemaining"].double }
    var maxConnections: Int? { raw["effectiveMaxConnections"].int ?? raw["configuredMaxConnections"].int }
    var activeTransfers: Int? { raw["connectionBudget"]["activeTransferOperations"].int }
    var waitingTransfers: Int? { raw["connectionBudget"]["waitingTransferOperations"].int }
    var fill: Double? {
        guard let byteLimit, byteLimit > 0 else { return nil }
        return (bytesUsed / byteLimit).clamped01
    }
}

struct InfiniV1Queue {
    let raw: JSONValue?
    var slots: [InfiniV1QueueSlot] { raw["queue"]["slots"].list.map { InfiniV1QueueSlot(raw: $0) } }
    var count: Int { raw["queue"]["noofslots"].int ?? slots.count }
    var paused: Bool { raw["queue"]["paused"].bool ?? false }
}

struct InfiniV1QueueSlot: Identifiable {
    let raw: JSONValue
    var id: String { raw["nzo_id"].text ?? name }
    var name: String { raw["filename"].text ?? "–" }
    var category: String { raw["cat"].text ?? "" }
    var status: String { raw["status"].text ?? "" }
    var percent: Double { raw["true_percentage"].double ?? raw["percentage"].double ?? 0 }
    var sizeBytes: Double { (raw["mb"].double ?? 0) * 1_000_000 }
    var leftBytes: Double { (raw["mbleft"].double ?? 0) * 1_000_000 }
}

struct InfiniV1HistorySlot: Identifiable {
    let raw: JSONValue
    var id: String { raw["nzo_id"].text ?? name }
    var name: String { raw["name"].text ?? raw["nzb_name"].text ?? "–" }
    var category: String { raw["category"].text ?? "" }
    var status: String { raw["status"].text ?? "" }
    var failed: Bool { status.lowercased() == "failed" }
    var bytes: Double { raw["bytes"].double ?? 0 }
    var downloadSeconds: Double { raw["download_time"].double ?? 0 }
    var failMessage: String? { raw["fail_message"].text }
    var completedAt: Date? {
        guard let s = raw["completed"].double, s > 0 else { return nil }
        return Date(timeIntervalSince1970: s > 10_000_000_000 ? s / 1000 : s)
    }
}

struct InfiniV1HealthQueue {
    let raw: JSONValue
    var unchecked: Int { raw["uncheckedCount"].int ?? 0 }
    var items: [InfiniV1HealthItem] { raw["items"].list.map { InfiniV1HealthItem(raw: $0) } }
    var checksOpen: Bool? { raw["schedule"]["checksOpen"].bool }
    var repairsOpen: Bool? { raw["schedule"]["repairsOpen"].bool }
    var pendingRepairs: Int { raw["schedule"]["pendingRepairCount"].int ?? 0 }
    var nextChecksChange: Date? { Fmt.parseRFC3339(raw["schedule"]["nextChecksChange"].text) }
    var active: [InfiniV1HealthItem] { items.filter { $0.progress != nil || $0.phase != nil } }
}

struct InfiniV1HealthItem: Identifiable {
    let raw: JSONValue
    var id: String { raw["id"].text ?? name }
    var name: String { raw["name"].text ?? Fmt.fileName(raw["path"].text) }
    var progress: Double? { raw["progress"].double }
    var phase: String? { raw["phase"].text }
    var nextCheck: Date? { Fmt.parseRFC3339(raw["nextHealthCheck"].text) }
}

/// One row of the health-check history statistics.
struct InfiniV1HealthStat: Identifiable {
    let raw: JSONValue
    var id: String { "\(result)-\(repairStatus)" }
    /// 0 healthy, 1 unhealthy, 2 degraded
    var result: Int { raw["result"].int ?? Self.code(raw["result"].text, ["healthy", "unhealthy", "degraded"]) }
    /// 0 none, 1 repaired, 2 deleted, 3 action needed, 4 repaired via PAR2
    var repairStatus: Int {
        raw["repairStatus"].int ?? Self.code(raw["repairStatus"].text, ["none", "repaired", "deleted", "actionneeded", "repairedviapar2"])
    }
    var count: Int { raw["count"].int ?? 0 }
    var repaired: Bool { [1, 2, 4].contains(repairStatus) }

    var label: String {
        switch (result, repairStatus) {
        case (_, 1), (_, 4): return "Repariert"
        case (_, 2): return "Gelöscht"
        case (_, 3): return "Aktion nötig"
        case (0, _): return "Gesund"
        case (2, _): return "Beschädigt"
        default: return "Defekt"
        }
    }

    private static func code(_ text: String?, _ names: [String]) -> Int {
        guard let t = text?.lowercased().replacingOccurrences(of: "_", with: "") else { return 0 }
        return names.firstIndex(of: t) ?? 0
    }
}

struct InfiniV1Indexer: Identifiable {
    let raw: JSONValue
    var id: String { name }
    var name: String { raw["name"].text ?? "Indexer" }
    var completed: Double { raw["completed"].double ?? 0 }
    var failed: Double { raw["failed"].double ?? 0 }
    var bytes: Double { raw["bytesCompleted"].double ?? 0 }
    var successRate: Double { raw["successRate"].double ?? 0 }
}

struct InfiniV1Arr {
    let raw: JSONValue
    var configured: Bool { raw["configured"].bool ?? false }
    var online: Int { raw["summary"]["instancesOnline"].int ?? 0 }
    var total: Int { raw["summary"]["instancesTotal"].int ?? 0 }
    var imports: Int { raw["summary"]["importsCompleted"].int ?? 0 }
    var awaiting: Int { raw["summary"]["awaitingImport"].int ?? 0 }
    var medianHandoffMs: Double? { raw["summary"]["medianHandoffMs"].double }
    var instances: [InfiniV1ArrInstance] { raw["instances"].list.map { InfiniV1ArrInstance(raw: $0) } }
    var awaitingItems: [JSONValue] { raw["awaiting"].list }
}

struct InfiniV1ArrInstance: Identifiable {
    let raw: JSONValue
    var id: String { raw["key"].text ?? name }
    var name: String { raw["name"].text ?? "Arr" }
    var appType: String { raw["appType"].text ?? "" }
    var host: String { raw["host"].text ?? "" }
    var status: String { raw["status"].text ?? "pending" }
    var imports: Int { raw["imports"].int ?? 0 }
    var queueCount: Int { raw["queueCount"].int ?? 0 }
    var awaitingCount: Int { raw["awaitingCount"].int ?? 0 }
    var hasErrors: Bool { raw["hasErrors"].bool ?? false }
    var hasWarnings: Bool { raw["hasWarnings"].bool ?? false }
    var lastError: String? { raw["lastError"].text }
    var lastImport: Date? { Fmt.date(ms: raw["lastImportAtMs"].double) }
    var medianHandoffMs: Double? { raw["medianHandoffMs"].double }

    var state: ServiceState {
        if hasErrors || status.lowercased() == "offline" || status.lowercased() == "error" { return .error }
        if hasWarnings { return .warning }
        if status.lowercased() == "pending" { return .unknown }
        return .ok
    }
}

/// NNTP connection pool counts of one provider, parsed from the Prometheus gauges
/// `nzbdav_nntp_pool_connections{provider_key,state}` and `nzbdav_nntp_pool_max_connections{provider_key,limit}`.
struct InfiniV1Pool {
    var live = 0
    var idle = 0
    var active = 0
    var pending = 0
    var max = 0

    static func parse(_ text: String) -> [String: InfiniV1Pool] {
        var pools: [String: InfiniV1Pool] = [:]
        for line in text.split(separator: "\n") {
            guard line.hasPrefix("nzbdav_nntp_pool_"),
                  let open = line.firstIndex(of: "{"),
                  let close = line[open...].firstIndex(of: "}")
            else { continue }
            let name = line[..<open]
            let labels = labelMap(line[line.index(after: open)..<close])
            let rest = line[line.index(after: close)...].split(separator: " ")
            guard let key = labels["provider_key"], let first = rest.first, let value = Double(first), value.isFinite else { continue }
            let n = Int(value)
            var pool = pools[key] ?? InfiniV1Pool()
            if name == "nzbdav_nntp_pool_connections" {
                switch labels["state"] {
                case "live": pool.live = n
                case "idle": pool.idle = n
                case "active": pool.active = n
                case "pending": pool.pending = n
                default: break
                }
            } else if name == "nzbdav_nntp_pool_max_connections" {
                switch labels["limit"] {
                case "effective": pool.max = n
                case "configured": if pool.max == 0 { pool.max = n }
                default: break
                }
            } else {
                continue
            }
            pools[key] = pool
        }
        return pools
    }

    private static func labelMap(_ s: Substring) -> [String: String] {
        var result: [String: String] = [:]
        var rest = s[...]
        while let eq = rest.firstIndex(of: "=") {
            let key = rest[..<eq].trimmingCharacters(in: CharacterSet(charactersIn: ", "))
            var i = rest.index(after: eq)
            guard i < rest.endIndex, rest[i] == "\"" else { break }
            i = rest.index(after: i)
            var value = ""
            while i < rest.endIndex, rest[i] != "\"" {
                if rest[i] == "\\", rest.index(after: i) < rest.endIndex { i = rest.index(after: i) }
                value.append(rest[i])
                i = rest.index(after: i)
            }
            result[key] = value
            rest = i < rest.endIndex ? rest[rest.index(after: i)...] : ""
        }
        return result
    }
}
