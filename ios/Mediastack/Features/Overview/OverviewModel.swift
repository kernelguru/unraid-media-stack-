import Foundation
import Observation

/// Lädt die Daten aller Kacheln parallel. Jede Kachel hat ihren eigenen
/// Zustand, damit ein ausgefallener Dienst nicht die ganze Übersicht leert.
@Observable
@MainActor
final class OverviewModel {
    private(set) var server = OverviewServerSnapshot()
    private(set) var streams: OverviewLoad<[MediaSession]> = .idle
    private(set) var infiniDysk: OverviewLoad<InfiniDyskStatus> = .idle
    private(set) var log: OverviewLoad<OverviewLogSnapshot> = .idle
    private(set) var logNeedsLogin = false
    private(set) var lastRefresh: Date?

    static let logLines = 8

    func refresh(server snapshot: OverviewServerSnapshot, logSource: (any OverviewLogSource)?) async {
        server = snapshot

        // Beim Nachladen den alten Inhalt stehen lassen, nur beim ersten Mal "lädt" zeigen.
        if streams.value == nil { streams = .loading }
        if infiniDysk.value == nil { infiniDysk = .loading }
        if log.value == nil { log = .loading }

        async let s = Self.loadStreams(snapshot.mediaServer)
        async let i = Self.loadInfiniDysk(snapshot.infiniDysk)
        async let l = Self.loadLog(logSource)
        let (streamsResult, infiniResult, logResult) = await (s, i, l)

        streams = streamsResult
        infiniDysk = infiniResult
        log = logResult.load
        logNeedsLogin = logResult.needsLogin
        lastRefresh = .now
    }

    // MARK: - Einzelne Quellen

    nonisolated private static func loadStreams(_ endpoint: OverviewEndpoint?) async -> OverviewLoad<[MediaSession]> {
        guard let endpoint else { return .failed("Mediaserver nicht in apps.json gefunden") }
        do { return .loaded(try await MediaServerClient(endpoint: endpoint).activeSessions()) }
        catch { return .failed(message(for: error)) }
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
