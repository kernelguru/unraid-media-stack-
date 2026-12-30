import Foundation
import Observation

/// Lädt die Daten aller Kacheln parallel. Jede Kachel hat ihren eigenen
/// Zustand, damit ein ausgefallener Dienst nicht die ganze Übersicht leert.
@Observable
@MainActor
final class OverviewModel {
    private(set) var server = OverviewServerSnapshot()
    private(set) var streams: OverviewLoad<[MediaSession]> = .idle
    /// Ausfall eines von mehreren Mediaservern (die anderen Streams stehen trotzdem da)
    private(set) var streamNotes: [String] = []
    private(set) var infiniDysk: OverviewLoad<InfiniDyskStatus> = .idle
    private(set) var log: OverviewLoad<OverviewLogSnapshot> = .idle
    private(set) var logNeedsLogin = false
    private(set) var lastRefresh: Date?
    /// Live-Werte von InfiniDysk 2.x; nil = Kachel ausblenden (1.x)
    private(set) var infiniDyskLive: OverviewLoad<InfiniDyskLive>? = nil
    private(set) var lastLiveRefresh: Date?
    private var providerWindow = InfiniDyskProviderWindow()
    /// InfiniDysk ohne Live-API (404): nicht alle 2 s erneut fragen
    private var liveUnsupportedAt: URL?

    static let logLines = 8

    func refresh(server snapshot: OverviewServerSnapshot, logSource: (any OverviewLogSource)?) async {
        server = snapshot

        // Beim Nachladen den alten Inhalt stehen lassen, nur beim ersten Mal "lädt" zeigen.
        if streams.value == nil { streams = .loading }
        if infiniDysk.value == nil { infiniDysk = .loading }
        if log.value == nil { log = .loading }

        async let s = Self.loadStreams(snapshot)
        async let i = Self.loadInfiniDysk(snapshot.infiniDysk)
        async let l = Self.loadLog(logSource)
        async let v: Void = refreshLive()
        let (streamsResult, infiniResult, logResult, _) = await (s, i, l, v)

        streams = streamsResult.load
        streamNotes = streamsResult.notes
        infiniDysk = infiniResult
        log = logResult.load
        logNeedsLogin = logResult.needsLogin
        lastRefresh = .now
    }

    /// Schnelle Runde zwischen den vollen Aktualisierungen: laufende Streams und
    /// InfiniDysk-Live-Werte (Server misst alle 2 s).
    func refreshFast(includeStreams: Bool) async {
        async let v: Void = refreshLive()
        if includeStreams {
            let result = await Self.loadStreams(server)
            // Bei einem kurzen Aussetzer die letzte Liste stehen lassen
            if result.load.value != nil || streams.value == nil {
                streams = result.load
                streamNotes = result.notes
            }
        }
        await v
    }

    private func refreshLive() async {
        guard let ep = server.infiniDysk else { infiniDyskLive = nil; return }
        let hasKey = !(ep.adminKey ?? "").isEmpty
        guard hasKey || ep.ndVersion == 2 else {
            // Altes Script (ohne nd_ver/admin_key) oder InfiniDysk 1.x: nicht abfragen
            infiniDyskLive = nil
            return
        }
        if liveUnsupportedAt == ep.baseURL { infiniDyskLive = nil; return }
        var isFailed = false
        if case .failed? = infiniDyskLive { isFailed = true }
        if isFailed && !hasKey { return }   // Hinweis steht schon, ohne Key nicht weiter fragen
        if infiniDyskLive?.value == nil && !isFailed { infiniDyskLive = .loading }
        do {
            let live = try await InfiniDyskLiveClient(endpoint: ep).live()
            infiniDyskLive = .loaded(providerWindow.add(live))
            lastLiveRefresh = .now
        } catch InfiniDyskLiveError.unsupported {
            liveUnsupportedAt = ep.baseURL
            infiniDyskLive = nil
        } catch {
            // Bei Aussetzern die letzten Werte zeigen, bis es wieder klappt
            if infiniDyskLive?.value == nil || error is InfiniDyskLiveError {
                providerWindow.reset()
                infiniDyskLive = .failed(Self.message(for: error))
            }
        }
    }

    // MARK: - Einzelne Quellen

    /// Emby/Jellyfin und (falls angemeldet) Plex zusammen. Fällt einer aus, stehen die
    /// Streams des anderen da und der Fehler als Hinweis darunter.
    nonisolated private static func loadStreams(_ server: OverviewServerSnapshot) async -> (load: OverviewLoad<[MediaSession]>, notes: [String]) {
        async let main = loadMain(server.mediaServer)
        async let plex = loadPlex(server.plex)
        let (a, b) = await (main, plex)
        let parts = [a, b].compactMap { $0 }
        if parts.isEmpty { return (.failed("Mediaserver nicht in apps.json gefunden"), []) }
        let ok = parts.compactMap { try? $0.get() }
        let errors = parts.compactMap { r -> String? in if case .failure(let e) = r { return e.text } else { return nil } }
        if ok.isEmpty { return (.failed(errors.joined(separator: "\n")), []) }
        return (.loaded(ok.flatMap { $0 }), errors)
    }

    private struct StreamError: Error { var text: String }

    nonisolated private static func loadMain(_ endpoint: OverviewEndpoint?) async -> Result<[MediaSession], StreamError>? {
        guard let endpoint else { return nil }
        do { return .success(try await MediaServerClient(endpoint: endpoint).activeSessions()) }
        catch { return .failure(StreamError(text: "\(endpoint.name): \(message(for: error))")) }
    }

    nonisolated private static func loadPlex(_ endpoint: OverviewEndpoint?) async -> Result<[MediaSession], StreamError>? {
        guard let endpoint else { return nil }
        do { return .success(try await PlexSessionsClient(endpoint: endpoint).activeSessions()) }
        catch { return .failure(StreamError(text: "\(endpoint.name): \(message(for: error))")) }
    }

    nonisolated private static func loadInfiniDysk(_ endpoint: OverviewEndpoint?) async -> OverviewLoad<InfiniDyskStatus> {
        guard let endpoint else { return .failed("InfiniDysk nicht in apps.json gefunden") }
        do { return .loaded(try await InfiniDyskClient(endpoint: endpoint).status()) }
        catch { return .failed(message(for: error)) }
    }

    nonisolated private static func loadLog(_ source: (any OverviewLogSource)?) async
        -> (load: OverviewLoad<OverviewLogSnapshot>, needsLogin: Bool) {
        guard let source else { return (.failed("Log ist nach dem Admin-Login verfügbar"), true) }
        do {
            var snap = try await source.recentLog(maxLines: logLines)
            snap.lines = snap.lines.map(OverviewText.stripANSI).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            snap.lines = Array(snap.lines.suffix(logLines))
            return (.loaded(snap), false)
        } catch OverviewLogError.notLoggedIn {
            return (.failed("Für das Log bitte als Admin anmelden"), true)
        } catch {
            return (.failed(message(for: error)), false)
        }
    }

    nonisolated private static func message(for error: Error) -> String {
        if let text = AppNetwork.proxyErrorText(error) { return text }
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .timedOut, .networkConnectionLost:
                return "Nicht erreichbar (im LAN oder VPN?)"
            default: break
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
