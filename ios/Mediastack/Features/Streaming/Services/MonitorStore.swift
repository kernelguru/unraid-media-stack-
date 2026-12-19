import Foundation
import Observation

struct MetricPoint: Identifiable, Codable, Hashable {
    var date: Date
    var value: Double
    var id: Date { date }
}

/// One local measurement, taken on every refresh. Feeds the history charts.
struct StreamSample: Codable, Identifiable, Hashable {
    var date: Date
    var id: Date { date }

    // infinidysk
    var infiniReadBps: Double?
    var infiniFetchBps: Double?
    var infiniReads: Int?
    var infiniConnections: Int?
    var infiniRequestsMinute: Double?
    var infiniFailuresMinute: Double?
    var infiniMemory: Double?
    var infiniSegmentCache: Double?
    var infiniLatency: Double?

    // rclone
    var rcloneSpeed: Double?
    var rcloneBytes: Double?
    var rcloneActive: Int?
    var rcloneErrors: Int?
    var rcloneHeap: Double?
    var rcloneSys: Double?
    var rcloneVfsCache: Double?
    var rcloneLatency: Double?
}

@MainActor
@Observable
final class MonitorStore {
    /// Benutzte Einstellungen (bei Automatik mit Werten aus apps.json)
    private(set) var config: StreamConfig
    private(set) var secrets: StreamSecrets
    /// Gespeicherte eigene Einstellungen
    private(set) var settings: StreamConfig
    private(set) var settingsSecrets: StreamSecrets
    /// infinidysk und rclone laut apps.json
    private(set) var serverApps: StreamServerApps?

    private(set) var infini: InfiniSnapshot?
    /// infinidysk 1.x data, when the server runs 1.x.
    private(set) var infiniV1: InfiniV1Snapshot?
    /// The infinidysk major version found on the server (for `.auto`).
    private(set) var detectedInfiniVersion: InfiniVersion?
    private(set) var infiniError: String?
    private(set) var rclone: RcloneSnapshot?
    private(set) var rcloneError: String?
    private(set) var lastUpdate: Date?
    private(set) var isRefreshing = false
    private(set) var samples: [StreamSample] = []

    /// ~24 h at the default 5 s interval while the app is open.
    static let maxSamples = 17_280

    @ObservationIgnored private var http: HTTPClient
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    init() {
        let settings = StreamConfig.load()
        let secrets = StreamSecrets.load()
        self.settings = settings
        self.settingsSecrets = secrets
        let (config, effectiveSecrets) = StreamConfig.effective(settings, secrets, server: nil)
        self.config = config
        self.secrets = effectiveSecrets
        self.http = HTTPClient(allowInsecure: config.allowInsecureTLS)
        self.samples = Self.loadSamples()
    }

    /// Ohne Automatik nie eingerichtet; mit Automatik ist nichts einzurichten.
    var needsSetup: Bool { !settings.autoConfigure && StreamConfig.isFirstLaunch }

    /// Ist überhaupt etwas zu überwachen?
    var hasAnything: Bool { config.infiniEnabled || config.rcloneEnabled }

    var infiniClient: InfiniClient { InfiniClient(config: config, secrets: secrets, http: http) }
    var infiniV1Client: InfiniV1Client { InfiniV1Client(config: config, secrets: secrets, http: http) }

    /// The version in use: chosen in settings, or detected.
    var infiniVersion: InfiniVersion? {
        config.infiniVersion == .auto ? detectedInfiniVersion : config.infiniVersion
    }

    var isInfiniV1: Bool { infiniVersion == .v1 }
    var rcloneClient: RcloneClient { RcloneClient(config: config, secrets: secrets, http: http) }

    var infiniState: ServiceState {
        guard config.infiniEnabled else { return .disabled }
        if infiniError != nil { return .error }
        if let v1 = infiniV1 {
            if v1.openCircuits > 0 || v1.overview.errorsPerMinute > 0 && v1.overview.articlesPerMinute == 0 { return .error }
            if v1.problemFiles > 0 || v1.usage.contains(where: \.overLimit) || v1.overview.providers.contains(where: { $0.circuit == .warning }) {
                return .warning
            }
            return .ok
        }
        guard let s = infini else { return .unknown }
        if s.failingProviders > 0 || (s.status.mount.enabled && !s.status.mount.mounted) || s.live?.writerError != nil {
            return .error
        }
        if s.problemFiles > 0 || s.status.backupWarning != nil || s.providerStates.contains(where: { $0.serviceState == .warning }) {
            return .warning
        }
        return .ok
    }

    var rcloneState: ServiceState {
        guard config.rcloneEnabled else { return .disabled }
        if rcloneError != nil { return .error }
        guard let s = rclone else { return .unknown }
        if s.stats.fatalError { return .error }
        if s.stats.errors > 0 || s.vfs.contains(where: { $0.outOfSpace || $0.cacheErrored > 0 }) { return .warning }
        return .ok
    }

    // MARK: Polling

    func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                let interval = max(1, self.config.refreshInterval)
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        saveSamples()
    }

    func restart() {
        stop()
        start()
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let cfg = config
        let infiniClient = self.infiniClient
        let infiniV1Client = self.infiniV1Client
        let rcloneClient = self.rcloneClient
        let version = cfg.infiniEnabled ? (infiniVersion ?? .auto) : nil

        async let infiniResult = Self.fetchInfini(infiniClient, infiniV1Client, version: version)
        async let rcloneResult = Self.fetchRclone(rcloneClient, enabled: cfg.rcloneEnabled)

        let (i, r) = await (infiniResult, rcloneResult)
        guard cfg == config else { return } // settings changed meanwhile

        var v2Snap: InfiniSnapshot?
        var v1Snap: InfiniV1Snapshot?
        switch i {
        case .success(.v2(let snap)):
            infini = snap; infiniV1 = nil; infiniError = nil; v2Snap = snap
            detectedInfiniVersion = .v2
        case .success(.v1(let snap)):
            infiniV1 = snap; infini = nil; infiniError = nil; v1Snap = snap
            detectedInfiniVersion = .v1
        case .failure(let error):
            infiniError = Self.describe(error)
        case nil:
            infini = nil; infiniV1 = nil; infiniError = nil
        }
        switch r {
        case .success(let snap): rclone = snap; rcloneError = nil
        case .failure(let error): rcloneError = Self.describe(error)
        case nil: rclone = nil; rcloneError = nil
        }
        lastUpdate = Date()
        record(infini: v2Snap, infiniV1: v1Snap, rclone: try? r?.get())
    }

    enum InfiniData {
        case v1(InfiniV1Snapshot)
        case v2(InfiniSnapshot)
    }

    /// Fetches infinidysk data. With `.auto`, a 404 on the 2.x API means the server runs 1.x.
    private nonisolated static func fetchInfini(_ v2: InfiniClient, _ v1: InfiniV1Client, version: InfiniVersion?) async -> Result<InfiniData, Error>? {
        guard let version else { return nil }
        do {
            switch version {
            case .v1:
                return .success(.v1(try await v1.snapshot()))
            case .v2:
                return .success(.v2(try await v2.snapshot()))
            case .auto:
                do {
                    return .success(.v2(try await v2.snapshot()))
                } catch MonitorError.http(404, _) {
                    return .success(.v1(try await v1.snapshot()))
                }
            }
        } catch {
            return .failure(error)
        }
    }

    private nonisolated static func fetchRclone(_ client: RcloneClient, enabled: Bool) async -> Result<RcloneSnapshot, Error>? {
        guard enabled else { return nil }
        do { return .success(try await client.snapshot()) } catch { return .failure(error) }
    }

    private static func describe(_ error: Error) -> String {
        if let e = error as? URLError {
            switch e.code {
            case .cannotConnectToHost, .cannotFindHost:
                return "Server nicht erreichbar. Prüfe Adresse und Port."
            case .timedOut:
                return "Zeitüberschreitung – der Server antwortet nicht."
            case .notConnectedToInternet:
                return "Keine Netzwerkverbindung."
            case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .secureConnectionFailed:
                return "TLS-Zertifikat nicht vertrauenswürdig. Ggf. „Selbstsignierte Zertifikate erlauben“ aktivieren."
            default:
                return e.localizedDescription
            }
        }
        return error.localizedDescription
    }

    private func record(infini: InfiniSnapshot?, infiniV1: InfiniV1Snapshot?, rclone: RcloneSnapshot?) {
        guard infini != nil || infiniV1 != nil || rclone != nil else { return }
        let live = infini?.live
        var vfsCache: Double?
        if let rclone {
            vfsCache = rclone.vfs.map(\.cacheBytes).reduce(0, +)
        }
        let sample = StreamSample(
            date: Date(),
            infiniReadBps: live?.readBps ?? infiniV1?.overview.readBps,
            infiniFetchBps: live?.fetchBps ?? infiniV1?.overview.fetchBps,
            infiniReads: live?.reads.count ?? infiniV1?.overview.activeReads,
            infiniConnections: live?.activeConnections ?? ((infiniV1?.hasPoolData ?? false) ? infiniV1?.liveConnections : nil),
            infiniRequestsMinute: live?.requestsMinute ?? infiniV1?.overview.articlesPerMinute,
            infiniFailuresMinute: live?.failuresMinute ?? infiniV1?.overview.errorsPerMinute,
            infiniMemory: live?.resources?.processBytes ?? infiniV1?.workingSetBytes,
            infiniSegmentCache: live?.resources?.segmentCache ?? infiniV1?.overview.inFlightBytes,
            infiniLatency: infini?.latency ?? infiniV1?.latency,
            rcloneSpeed: rclone?.stats.speed,
            rcloneBytes: rclone?.stats.bytes,
            rcloneActive: rclone?.stats.transferring.count,
            rcloneErrors: rclone?.stats.errors,
            rcloneHeap: rclone?.memory?.heapInuse,
            rcloneSys: rclone?.memory?.sys,
            rcloneVfsCache: vfsCache,
            rcloneLatency: rclone?.latency
        )
        samples.append(sample)
        if samples.count > Self.maxSamples {
            samples.removeFirst(samples.count - Self.maxSamples)
        }
        if samples.count % 60 == 0 { saveSamples() }
    }

    // MARK: Settings

    /// Eigene Einstellungen sichern (aus den Streaming-Einstellungen).
    func apply(config newSettings: StreamConfig, secrets newSecrets: StreamSecrets) {
        newSettings.save()
        newSecrets.save()
        settings = newSettings
        settingsSecrets = newSecrets
        reconfigure(force: true)
    }

    /// Neue apps.json-Daten vom ServerStore. Ändert sich nichts, läuft alles weiter.
    func updateServer(_ apps: StreamServerApps?) {
        guard apps != serverApps else { return }
        serverApps = apps
        reconfigure(force: false)
    }

    private func reconfigure(force: Bool) {
        let (newConfig, newSecrets) = StreamConfig.effective(settings, settingsSecrets, server: serverApps)
        guard force || newConfig != config || newSecrets != secrets else { return }
        let serverChanged = newConfig.infiniURL != config.infiniURL || newConfig.rcloneURL != config.rcloneURL
            || newConfig.infiniVersion != config.infiniVersion
        http.invalidate()
        http = HTTPClient(allowInsecure: newConfig.allowInsecureTLS)
        config = newConfig
        secrets = newSecrets
        infini = nil
        infiniV1 = nil
        detectedInfiniVersion = nil
        rclone = nil
        infiniError = nil
        rcloneError = nil
        if serverChanged && !samples.isEmpty && force { clearHistory() }
        if pollTask != nil { restart() }
    }

    /// Einstellungen so, wie sie mit diesen eigenen Angaben gelten würden (für den Verbindungstest).
    func effective(_ draft: StreamConfig, _ draftSecrets: StreamSecrets) -> (StreamConfig, StreamSecrets) {
        StreamConfig.effective(draft, draftSecrets, server: serverApps)
    }

    func clearHistory() {
        samples.removeAll()
        saveSamples()
    }

    /// Checks both services with the given (unsaved) settings.
    func test(config: StreamConfig, secrets: StreamSecrets) async -> [TestResult] {
        let http = HTTPClient(allowInsecure: config.allowInsecureTLS)
        defer { http.invalidate() }
        var results: [TestResult] = []
        if config.infiniEnabled {
            let client = InfiniClient(config: config, secrets: secrets, http: http)
            let v1 = InfiniV1Client(config: config, secrets: secrets, http: http)
            do {
                switch await Self.fetchInfini(client, v1, version: config.infiniVersion) {
                case .success(.v2(let snap)):
                    results.append(TestResult(service: "InfiniDysk 2.x", ok: true,
                                              message: "Version \(snap.status.version) · \(Fmt.latency(snap.latency))"))
                case .success(.v1(let snap)):
                    results.append(TestResult(service: "InfiniDysk 1.x", ok: true,
                                              message: "Version \(snap.version ?? "1.x") · \(Fmt.latency(snap.latency))"))
                    if v1.hasLogin {
                        do {
                            let pools = InfiniV1Pool.parse(try await v1.metrics())
                            let live = pools.values.reduce(0) { $0 + $1.live }
                            let max = pools.values.reduce(0) { $0 + $1.max }
                            results.append(TestResult(service: "InfiniDysk-Weboberfläche", ok: true,
                                                      message: "Anmeldung ok · \(live)/\(max) Verbindungen offen"))
                        } catch {
                            results.append(TestResult(service: "InfiniDysk-Weboberfläche", ok: false,
                                                      message: Self.describe(error)))
                        }
                    } else {
                        results.append(TestResult(service: "InfiniDysk-Weboberfläche", ok: false,
                                                  message: "Kein Benutzer/Passwort – Live-Verbindungen werden nicht angezeigt."))
                    }
                case .failure(let error):
                    throw error
                case nil:
                    break
                }
            } catch {
                results.append(TestResult(service: "InfiniDysk", ok: false, message: Self.describe(error)))
            }
        }
        if config.rcloneEnabled {
            let client = RcloneClient(config: config, secrets: secrets, http: http)
            do {
                let start = Date()
                let v = try await client.call("core/version")
                results.append(TestResult(service: "rclone", ok: true,
                                          message: "\(v["version"].text ?? "rclone") · \(Fmt.latency(Date().timeIntervalSince(start)))"))
            } catch {
                results.append(TestResult(service: "rclone", ok: false, message: Self.describe(error)))
            }
        }
        return results
    }

    // MARK: Persistence of the local history

    private static var samplesURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("samples.json")
    }

    private static func loadSamples() -> [StreamSample] {
        guard let data = try? Data(contentsOf: samplesURL),
              let list = try? JSONDecoder().decode([StreamSample].self, from: data)
        else { return [] }
        return Array(list.suffix(maxSamples))
    }

    func saveSamples() {
        let list = samples
        let url = Self.samplesURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(list) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}

struct TestResult: Identifiable {
    let id = UUID()
    let service: String
    let ok: Bool
    let message: String
}
