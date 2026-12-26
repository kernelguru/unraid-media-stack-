import Foundation

// Typed read-only views over the infinidysk 2.x API responses (see its OpenAPI schema).
// All timestamps are Unix milliseconds.

struct InfiniSnapshot {
    let date: Date
    let latency: TimeInterval
    let status: InfiniStatus
    let live: InfiniLive?
    let providerStates: [InfiniProviderState]
    let usage: InfiniUsage
    let queue: [InfiniQueueJob]
    let health: [InfiniHealthCount]

    func state(forProvider key: String) -> InfiniProviderState? {
        providerStates.first { $0.id == key }
    }

    var healthFiles: Int { health.reduce(0) { $0 + $1.files } }

    var problemFiles: Int {
        health.filter { $0.state.isProblem }.reduce(0) { $0 + $1.files }
    }
}

struct InfiniStatus {
    let raw: JSONValue
    var version: String { raw["version"].text ?? "–" }
    var commit: String? { raw["commit"].text }
    var startedAt: Date? { Fmt.date(ms: raw["started_ms"].double) }
    var uptime: TimeInterval? { startedAt.map { Date().timeIntervalSince($0) } }
    var backupWarning: String? { raw["backup_warning"].text }
    var updateVersion: String? { raw["update"]["version"].text }
    var updateURL: URL? { raw["update"]["url"].text.flatMap(URL.init(string:)) }
    var mount: InfiniMount { InfiniMount(raw: raw["mount"] ?? .null) }
    var diskCache: InfiniDiskCache? {
        guard let c = raw["disk_cache"], !c.isNull else { return nil }
        return InfiniDiskCache(raw: c)
    }
}

struct InfiniMount {
    let raw: JSONValue
    var dir: String { raw["dir"].text ?? "–" }
    var enabled: Bool { raw["enabled"].bool ?? false }
    var mounted: Bool { raw["mounted"].bool ?? false }
    var reason: String? { raw["reason"].text }
}

struct InfiniDiskCache {
    let raw: JSONValue
    var dir: String { raw["dir"].text ?? "–" }
    var used: Double { raw["used_bytes"].double ?? 0 }
    var limit: Double { raw["limit_bytes"].double ?? 0 }
    var capacity: Double { raw["capacity_bytes"].double ?? 0 }
    var free: Double? { raw["free_bytes"].double }
    var hits: Double { raw["hits"].double ?? 0 }
    var segments: Double { raw["segments"].double ?? 0 }
    var written: Double { raw["written_bytes"].double ?? 0 }
    var evicted: Double { raw["evicted_bytes"].double ?? 0 }
    var failedWrites: Double { raw["failed_writes"].double ?? 0 }
    var indexing: Bool { raw["indexing"].bool ?? false }
    var maxAgeHours: Double { raw["max_age_hours"].double ?? 0 }
    var reason: String? { raw["reason"].text }
    var fill: Double { limit > 0 ? (used / limit).clamped01 : 0 }
}

struct InfiniLive {
    let raw: JSONValue
    var readBps: Double { raw["read_bps"].double ?? 0 }
    var fetchBps: Double { raw["fetch_bps"].double ?? 0 }
    var requestsMinute: Double { raw["requests_minute"].double ?? 0 }
    var failuresMinute: Double { raw["failures_minute"].double ?? 0 }
    var readMinute: Double { raw["read_minute"].double ?? 0 }
    var articleBytes: Double { raw["article_bytes"].double ?? 0 }
    var articleCap: Double { raw["article_cap"].double ?? 0 }
    var budgetWaiters: Int { raw["budget_waiters"].int ?? 0 }
    var permitsFree: Int? { raw["permits_free"].int }
    var writerError: String? { raw["writer_error"].text }
    var reads: [InfiniLiveRead] { raw["reads"].list.map { InfiniLiveRead(raw: $0) } }
    var imports: [InfiniLiveImport] { raw["imports"].list.map { InfiniLiveImport(raw: $0) } }
    var providers: [InfiniLiveProvider] {
        raw["providers"].list.map { InfiniLiveProvider(raw: $0) }.sorted { ($0.priority, $0.name) < ($1.priority, $1.name) }
    }
    var maintenance: InfiniMaintenance? {
        guard let m = raw["maintenance"], !m.isNull else { return nil }
        return InfiniMaintenance(raw: m)
    }
    var resources: InfiniResources? {
        guard let r = raw["resources"], !r.isNull else { return nil }
        return InfiniResources(raw: r)
    }
    var resourcesUnavailable: String? { raw["resources_unavailable"].text }
    var activeConnections: Int { providers.reduce(0) { $0 + $1.workingConnections } }
    var maxConnections: Int { providers.reduce(0) { $0 + $1.maxConnections } }
}

struct InfiniLiveRead: Identifiable {
    let raw: JSONValue
    var id: Int { raw["id"].int ?? 0 }
    var path: String { raw["path"].text ?? "" }
    var client: String { raw["client"].text ?? "–" }
    var delivery: String { raw["delivery"].text ?? "" }
    var bps: Double { raw["bps"].double ?? 0 }
    var position: Double { raw["position"].double ?? 0 }
    var size: Double { raw["size"].double ?? 0 }
    var served: Double { raw["served"].double ?? 0 }
    var stalls: Int { raw["stalls"].int ?? 0 }
    var stallMs: Double { raw["stall_ms"].double ?? 0 }
    var seeks: Int { raw["seeks"].int ?? 0 }
    var firstByteMs: Double? { raw["first_byte_ms"].double }
    var waitingMs: Double? { raw["waiting_ms"].double }
    var openedAt: Date? { Fmt.date(ms: raw["opened_at"].double) }
    var progress: Double { size > 0 ? (position / size).clamped01 : 0 }
}

struct InfiniLiveImport: Identifiable {
    let raw: JSONValue
    var id: String { raw["id"].text ?? UUID().uuidString }
    var percent: Double { raw["percent"].double ?? 0 }
    var step: String { raw["step"].text ?? "" }
    var etaMs: Double? { raw["eta_ms"].double }
}

struct InfiniLiveProvider: Identifiable {
    let raw: JSONValue
    var id: String { key }
    var key: String { raw["key"].text ?? name }
    var name: String { raw["name"].text ?? "Provider" }
    var bps: Double { raw["bps"].double ?? 0 }
    /// `active` from the server: connections whose request counter was non-zero at the
    /// sampling instant. Fast replies often finish between samples, so on its own it
    /// can read 0 while the provider is downloading.
    var active: Int { raw["active"].int ?? 0 }
    var busy: Int { raw["busy"].int ?? 0 }
    /// Connections the server lists with work on them (phase reply/transfer/…).
    var listedConnections: Int { raw["connections"].list.count }
    /// Best estimate of connections in use: the largest of the server's counters,
    /// requests in flight (at most one per open connection) only as a last resort.
    var workingConnections: Int {
        let direct = max(active, listedConnections)
        return direct > 0 ? direct : min(busy, live)
    }
    /// Data or requests arrived from this provider since the previous sample.
    var isFetching: Bool { bps > 0 || requests > 0 }
    var live: Int { raw["live"].int ?? 0 }
    var connecting: Int { raw["connecting"].int ?? 0 }
    var maxConnections: Int { raw["max_connections"].int ?? 0 }
    var failures: Int { raw["failures"].int ?? 0 }
    var requests: Int { raw["requests"].int ?? 0 }
    var priority: Int { raw["priority"].int ?? 0 }
    var openForMs: Double? { raw["open_for_ms"].double }
}

struct InfiniMaintenance {
    let raw: JSONValue
    var job: String { raw["job"].text ?? "Wartung" }
    var step: String { raw["step"].text ?? "" }
    var done: Double { raw["done"].double ?? 0 }
    var total: Double? { raw["total"].double }
    var dryRun: Bool { raw["dry_run"].bool ?? false }
    var progress: Double? { total.map { $0 > 0 ? (done / $0).clamped01 : 0 } }
}

struct InfiniResources {
    let raw: JSONValue
    var processBytes: Double { raw["memory_process_bytes"].double ?? 0 }
    var memoryLimit: Double { raw["memory_limit_bytes"].double ?? 0 }
    var memoryLimited: Bool { raw["memory_limited"].bool ?? false }
    var kernelCache: Double { raw["memory_kernel_cache_bytes"].double ?? 0 }
    var segmentCache: Double { raw["memory_segment_cache_bytes"].double ?? 0 }
    var segmentCacheLimit: Double { raw["memory_segment_cache_limit_bytes"].double ?? 0 }
    var cpuCores: Double? { raw["cpu_cores"].double }
    var cpuLimit: Double { raw["cpu_limit_cores"].double ?? 0 }
    var rss: Double? { raw["process_memory"]["rss_bytes"].double }
    var rssPeak: Double? { raw["process_memory"]["rss_peak_bytes"].double }
    var threads: Int? { raw["process_memory"]["threads"].int }
    var uptimeMs: Double? { raw["process_memory"]["uptime_ms"].double }
}

struct InfiniProviderState {
    let raw: JSONValue
    var id: String { raw["id"].text ?? "" }
    /// connected | waiting | paused | failing | login_rejected
    /// waiting: seit dem Start hat noch nichts eine Verbindung gebraucht (kein Problem)
    var state: String { raw["state"].text ?? "unknown" }
    var error: String? { raw["error"].text }

    var label: String {
        switch state {
        case "connected": return "Verbunden"
        case "waiting": return "Bereit"
        case "paused": return "Pausiert"
        case "failing": return "Fehler"
        case "login_rejected": return "Login abgelehnt"
        default: return state
        }
    }

    var serviceState: ServiceState {
        switch state {
        case "connected", "waiting": return .ok
        case "paused": return .warning
        case "failing", "login_rejected": return .error
        default: return .unknown
        }
    }
}

struct InfiniUsage {
    let raw: JSONValue?
    func usage(for key: String) -> InfiniProviderUsage? {
        guard let v = raw["providers"][key], !v.isNull else { return nil }
        return InfiniProviderUsage(raw: v)
    }
}

struct InfiniProviderUsage {
    let raw: JSONValue
    var used: Double { raw["used"].double ?? 0 }
    var cap: Double? { raw["cap"].double }
    var exhausted: Bool { raw["exhausted"].bool ?? false }
    var resetsAt: Date? { Fmt.date(ms: raw["resets_at"].double) }
    var since: Date? { Fmt.date(ms: raw["since"].double) }
    var fill: Double? { cap.map { $0 > 0 ? (used / $0).clamped01 : 0 } }
}

struct InfiniQueueJob: Identifiable {
    let raw: JSONValue
    var id: String { raw["id"].text ?? UUID().uuidString }
    var name: String { raw["name"].text ?? raw["file_name"].text ?? "–" }
    var category: String { raw["category"].text ?? "" }
    var status: String { raw["status"].text ?? "" }
    var totalBytes: Double { raw["total_bytes"].double ?? 0 }
    var attempts: Int { raw["attempts"].int ?? 0 }
    var lastError: String? { raw["last_error"].text }
    var createdAt: Date? { Fmt.date(ms: raw["created_at"].double) }

    var statusLabel: String {
        switch status {
        case "importing": return "Importiert"
        case "queued": return "Wartet"
        case "paused": return "Pausiert"
        case "waiting": return "Wartet auf Retry"
        default: return status
        }
    }
}

struct InfiniHistoryJob: Identifiable {
    let raw: JSONValue
    var id: String { raw["id"].text ?? UUID().uuidString }
    var name: String { raw["name"].text ?? raw["file_name"].text ?? "–" }
    var category: String { raw["category"].text ?? "" }
    var status: String { raw["status"].text ?? "" }
    var failed: Bool { status == "failed" }
    var totalBytes: Double { raw["total_bytes"].double ?? 0 }
    var seconds: Double { raw["download_seconds"].double ?? 0 }
    var failMessage: String? { raw["fail_message"].text }
    var createdAt: Date? { Fmt.date(ms: raw["created_at"].double) }
}

struct InfiniHealthCount: Identifiable {
    let raw: JSONValue
    var id: String { state.rawValue }
    var files: Int { raw["files"].int ?? 0 }
    var state: ItemHealth { ItemHealth(rawValue: raw["state"].text ?? "") ?? .unchecked }
}

enum ItemHealth: String, CaseIterable {
    case healthy, unchecked, degraded, suspect, repairing, hidden, action_needed, ignored

    var label: String {
        switch self {
        case .healthy: return "Gesund"
        case .unchecked: return "Ungeprüft"
        case .degraded: return "Beschädigt"
        case .suspect: return "Verdächtig"
        case .repairing: return "In Reparatur"
        case .hidden: return "Ausgeblendet"
        case .action_needed: return "Aktion nötig"
        case .ignored: return "Ignoriert"
        }
    }

    var isProblem: Bool {
        [.degraded, .suspect, .action_needed].contains(self)
    }
}

struct InfiniArrInstance: Identifiable {
    let raw: JSONValue
    var id: String { raw["id"].text ?? name }
    var name: String { raw["name"].text ?? "Arr" }
    var version: String? { raw["version"].text }
    var error: String? { raw["error"].text }
    var deliveryError: String? { raw["delivery_error"].text }
    var webhookError: String? { raw["webhook_error"].text }
    var warnings: [String] { raw["warnings"].list.compactMap(\.text) }
    var queueIssues: Int { raw["queue_issues"].list.count }
    var checkedAt: Date? { Fmt.date(ms: raw["checked_at_ms"].double) }
    var problems: [String] { [error, deliveryError, webhookError].compactMap { $0 } + warnings }
}

enum InfiniWindow: String, CaseIterable, Identifiable {
    case h1 = "1h", h24 = "24h", d7 = "7d", d30 = "30d", all

    var id: String { rawValue }

    var label: String {
        switch self {
        case .h1: return "1 Std"
        case .h24: return "24 Std"
        case .d7: return "7 Tage"
        case .d30: return "30 Tage"
        case .all: return "Gesamt"
        }
    }
}

struct InfiniOverview {
    let raw: JSONValue
    var at: Date? { Fmt.date(ms: raw["at"].double) }
    var bucketMs: Double { raw["bucket_ms"].double ?? 3_600_000 }
    var totals: InfiniTotals { InfiniTotals(raw: raw["totals"] ?? .null) }
    var lifetime: InfiniTotals { InfiniTotals(raw: raw["lifetime"] ?? .null) }
    var points: [InfiniPoint] { raw["points"].list.map { InfiniPoint(raw: $0) } }
    var providers: [InfiniProviderScore] {
        raw["providers"].list.map { InfiniProviderScore(raw: $0) }.sorted { $0.bytes > $1.bytes }
    }
    var apps: [InfiniAppUsage] { raw["apps"].list.map { InfiniAppUsage(raw: $0) }.sorted { $0.served > $1.served } }
    var topReads: [InfiniTopRead] { raw["top_reads"].list.map { InfiniTopRead(raw: $0) } }
    var catalogueFiles: Double { raw["catalogue"]["files"].double ?? 0 }
    var catalogueBytes: Double { raw["catalogue"]["bytes"].double ?? 0 }
    var catalogueAdded7d: Double { raw["catalogue"]["added_7d"].double ?? 0 }
    var catalogueLargest: Double { raw["catalogue"]["largest"].double ?? 0 }
    var busiestDay: (date: Date, bytes: Double)? { mark("busiest_day") }
    var busiestHour: (date: Date, bytes: Double)? { mark("busiest_hour") }
    var recordsSince: Date? { Fmt.date(ms: raw["records"]["since"].double) }

    private func mark(_ key: String) -> (date: Date, bytes: Double)? {
        guard let m = raw["records"][key], let d = Fmt.date(ms: m["at"].double) else { return nil }
        return (d, m["bytes"].double ?? 0)
    }
}

struct InfiniTotals {
    let raw: JSONValue
    func n(_ key: String) -> Double { raw[key].double ?? 0 }
    var reads: Double { n("reads") }
    var served: Double { n("served") }
    var fetched: Double { n("fetched") }
    var retrieved: Double { n("retrieved") }
    var requests: Double { n("requests") }
    var failures: Double { n("failures") }
    var missing: Double { n("missing") }
    var stalls: Double { n("stalls") }
    var stallMs: Double { n("stall_ms") }
    var seeks: Double { n("seeks") }
    var imports: Double { n("imports") }
    var importFailures: Double { n("import_failures") }
    var importBytes: Double { n("import_bytes") }
    var cacheHits: Double { n("cache_hits") }
    var cacheMisses: Double { n("cache_misses") }
    var healthy: Double { n("healthy") }
    var unhealthy: Double { n("unhealthy") }
    var repaired: Double { n("repaired") }
    var rescues: Double { n("rescues") }
    var trips: Double { n("trips") }
    var peakFetchBps: Double { n("peak_fetch_bps") }
    var firstByteAvgMs: Double? { raw["first_byte_ms_avg"].double }
    var cacheHitRate: Double? {
        let all = cacheHits + cacheMisses
        return all > 0 ? cacheHits / all : nil
    }
}

struct InfiniPoint: Identifiable {
    let raw: JSONValue
    var id: Double { raw["ts"].double ?? 0 }
    var date: Date { Fmt.date(ms: raw["ts"].double) ?? .distantPast }
    var streamBytes: Double { raw["stream_bytes"].double ?? 0 }
    var queueBytes: Double { raw["queue_bytes"].double ?? 0 }
    var healthBytes: Double { raw["health_bytes"].double ?? 0 }
    var fetched: Double { raw["fetched"].double ?? 0 }
    var served: Double { raw["served"].double ?? 0 }
    var reads: Double { raw["reads"].double ?? 0 }
    var errors: Double { raw["errors"].double ?? 0 }
    var stalls: Double { raw["stalls"].double ?? 0 }
    var imports: Double { raw["imports"].double ?? 0 }
    var peakBps: Double { raw["peak_bps"].double ?? 0 }
    var peakFetchBps: Double { raw["peak_fetch_bps"].double ?? 0 }
}

struct InfiniProviderScore: Identifiable {
    let raw: JSONValue
    var id: String { raw["key"].text ?? name }
    var name: String { raw["name"].text ?? "Provider" }
    var bytes: Double { raw["bytes"].double ?? 0 }
    var attempts: Double { raw["attempts"].double ?? 0 }
    var failures: Double { raw["failures"].double ?? 0 }
    var missing: Double { raw["missing"].double ?? 0 }
    var peakBps: Double { raw["peak_bps"].double ?? 0 }
    var p50Ms: Double? { raw["p50_us"].double.map { $0 / 1000 } }
    var p95Ms: Double? { raw["p95_us"].double.map { $0 / 1000 } }
}

struct InfiniAppUsage: Identifiable {
    let raw: JSONValue
    var id: String { app + delivery }
    var app: String { raw["app"].text ?? "Unbekannt" }
    var delivery: String { raw["delivery"].text ?? "" }
    var reads: Double { raw["reads"].double ?? 0 }
    var served: Double { raw["served"].double ?? 0 }
}

struct InfiniTopRead: Identifiable {
    let raw: JSONValue
    var id: String { raw["item_id"].text ?? path }
    var path: String { raw["path"].text ?? "" }
    var reads: Double { raw["reads"].double ?? 0 }
    var served: Double { raw["served"].double ?? 0 }
    var lastReadAt: Date? { Fmt.date(ms: raw["last_read_at"].double) }
}
