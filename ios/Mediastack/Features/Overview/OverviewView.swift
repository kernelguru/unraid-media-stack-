import SwiftUI

/// Übersicht mit Kacheln: Dienste, laufende Streams, InfiniDysk, letzte Log-Zeilen.
/// Live: alle 2 s InfiniDysk-Live-Werte, alle 4 s die Streams, alle 16 s alles
/// (Dienststatus, Log, Warteschlange). Läuft nur, solange die Übersicht sichtbar
/// und die App im Vordergrund ist. Pull-to-Refresh lädt zusätzlich apps.json neu.
struct OverviewView: View {
    @Environment(ServerStore.self) private var store
    @Environment(MonitorStore.self) private var monitor
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = OverviewModel()

    static let tick: Duration = .seconds(2)
    static let streamsEvery = 2      // Ticks
    static let fullEvery = 8         // Ticks

    // Ohne eigenen NavigationStack: RootView legt jeden Tab in einen.
    var body: some View {
        OverviewContent(
            server: model.server,
            streams: model.streams,
            streamNotes: model.streamNotes,
            infiniDysk: model.infiniDysk,
            log: model.log,
            logNeedsLogin: model.logNeedsLogin,
            lastRefresh: model.lastRefresh,
            serverError: store.lastError,
            infiniDyskLive: model.infiniDyskLive,
            liveUpdated: model.lastLiveRefresh,
            streamingStates: [monitor.infiniState, monitor.rcloneState],
            streamingIssues: monitor.infiniIssues + monitor.rcloneIssues,
            liveSparkline: monitor.points(\.infiniReadBps),
            showInfiniV1Card: model.infiniDyskLive == nil && monitor.config.infiniEnabled && monitor.isInfiniV1,
            showRcloneCard: monitor.config.rcloneEnabled)
        .navigationTitle("Übersicht")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if store.isRefreshing {
                    ProgressView()
                } else {
                    Button {
                        Task { await reload(includeCatalog: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Aktualisieren")
                }
            }
        }
        .refreshable { await reload(includeCatalog: true) }
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            var tick = 0
            var first = true
            while !Task.isCancelled {
                if tick % Self.fullEvery == 0 {
                    // Beim ersten Mal auch apps.json, damit neue Schlüssel (z. B. InfiniDysk-Admin-Key) ankommen
                    await reload(includeCatalog: first)
                    first = false
                } else {
                    await model.refreshFast(includeStreams: tick % Self.streamsEvery == 0)
                }
                tick += 1
                try? await Task.sleep(for: Self.tick)
            }
        }
    }

    private func reload(includeCatalog: Bool = false) async {
        await store.refresh(includeCatalog: includeCatalog)
        await model.refresh(server: OverviewServerSnapshot(store: store), logSource: store.overviewLogSource)
    }
}

/// Reine Darstellung, unabhängig von ServerStore (auch für die Vorschau).
struct OverviewContent: View {
    var server: OverviewServerSnapshot
    var streams: OverviewLoad<[MediaSession]>
    var streamNotes: [String] = []
    var infiniDysk: OverviewLoad<InfiniDyskStatus>
    var log: OverviewLoad<OverviewLogSnapshot>
    var logNeedsLogin: Bool
    var lastRefresh: Date?
    var serverError: String? = nil
    var infiniDyskLive: OverviewLoad<InfiniDyskLive>? = nil
    var liveUpdated: Date? = nil
    /// Zustand von InfiniDysk/rclone aus der Überwachung (für den Kopf)
    var streamingStates: [ServiceState] = []
    /// Gründe dazu, falls einer davon warnt
    var streamingIssues: [ServiceIssue] = []
    var liveSparkline: [MetricPoint] = []
    /// Karten, die MonitorStore aus der Umgebung brauchen
    var showInfiniV1Card = false
    var showRcloneCard = false

    private let columns = [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                OverviewHeaderCard(server: server, lastRefresh: lastRefresh,
                                   streamingStates: streamingStates, streamingIssues: streamingIssues)
                if let serverError {
                    ErrorBanner(message: serverError, systemImage: "wifi.exclamationmark")
                }
            }
            .padding([.horizontal, .top])
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                ServicesTile(server: server)
                StreamsTile(load: streams, notes: streamNotes,
                            serverName: [server.mediaServer?.name, server.plex?.name].compactMap { $0 }.joined(separator: " + "))
                if let infiniDyskLive {
                    InfiniDyskLiveTile(load: infiniDyskLive, updated: liveUpdated, sparkline: liveSparkline)
                } else if showInfiniV1Card {
                    OverviewInfiniV1Card()
                }
                InfiniDyskTile(load: infiniDysk, online: server.isUp("InfiniDysk"),
                               mountOK: server.mountOK, mountDetail: server.mountDetail)
                if showRcloneCard {
                    OverviewRcloneCard()
                }
                LogTile(load: log, needsLogin: logNeedsLogin)
            }
            .padding()

            VStack(spacing: 2) {
                if let lastRefresh {
                    Text("Aktualisiert \(lastRefresh, format: .dateTime.hour().minute().second())")
                }
                Text(AppInfo.versionText)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.bottom)
        }
        .scrollContentBackground(.hidden)
        .background { AppBackground() }
    }
}

#Preview("Übersicht") {
    NavigationStack {
        OverviewContent(
            server: .preview,
            streams: .loaded(MediaSession.previews),
            infiniDysk: .loaded(.preview),
            log: .loaded(.preview),
            logNeedsLogin: false,
            lastRefresh: .now,
            infiniDyskLive: .loaded(.preview),
            liveUpdated: .now)
        .navigationTitle("Übersicht")
    }
}

#Preview("Fehlerfälle") {
    NavigationStack {
        OverviewContent(
            server: OverviewServerSnapshot(
                services: [.init(name: "Seerr", up: true), .init(name: "Jellyfin", up: false)],
                checked: .now.addingTimeInterval(-600), isStale: true,
                mountOK: false, mountDetail: "Mount leer oder nicht vorhanden"),
            streams: .failed("Nicht erreichbar (im LAN oder VPN?)"),
            infiniDysk: .failed("Kein API-Key für InfiniDysk hinterlegt"),
            log: .failed("Für das Log bitte als Admin anmelden"),
            logNeedsLogin: true,
            lastRefresh: nil)
        .navigationTitle("Übersicht")
    }
}

// MARK: - Vorschaudaten

extension OverviewServerSnapshot {
    static let preview = OverviewServerSnapshot(
        services: ["Seerr", "Jellyfin", "Radarr", "Sonarr", "Prowlarr", "InfiniDysk"].map { .init(name: $0, up: $0 != "Prowlarr") },
        checked: .now.addingTimeInterval(-40), isStale: false,
        mountOK: true, mountDetail: nil, mountPath: "/mnt/user/media/nzbdav")
}

extension MediaSession {
    static let previews: [MediaSession] = [
        MediaSession(id: "1", user: "marc", client: "Infuse", device: "Apple TV Wohnzimmer",
                     title: "Severance", subtitle: "S02E04 · Woe's Hollow", itemType: "Episode",
                     progress: 0.42, remaining: 1_860, isPaused: false, method: .directPlay, detail: "4K · HEVC · 38,0 Mbit/s", server: "Emby"),
        MediaSession(id: "2", user: "gast", client: "Jellyfin Web", device: "Firefox",
                     title: "Dune: Part Two", subtitle: "2024", itemType: "Movie",
                     progress: 0.81, remaining: 1_200, isPaused: true, method: .transcode, detail: "HEVC → H.264 · 1080p · Hardware · 8,0 Mbit/s", server: "Plex"),
    ]
}

extension InfiniDyskStatus {
    static let preview = InfiniDyskStatus(
        paused: false,
        queue: [InfiniDyskQueueItem(id: "a", name: "Andor.S02E01.2160p.WEB", category: "tv",
                                    status: "Downloading", progress: 0.6, timeLeft: "0:00:12")],
        history: [
            InfiniDyskHistoryItem(id: "b", name: "Dune.Part.Two.2024.2160p", category: "movies",
                                  failed: false, completed: .now.addingTimeInterval(-3600)),
            InfiniDyskHistoryItem(id: "c", name: "Some.Show.S01E02", category: "tv",
                                  failed: true, failMessage: "Artikel fehlen", completed: .now.addingTimeInterval(-7200)),
        ])
}

extension OverviewLogSnapshot {
    static let preview = OverviewLogSnapshot(
        lines: ["── rclone-Mount: Prüfung 1 ──", "✓ InfiniDysk erreichbar", "✓ WebDAV antwortet",
                "✓ Mount /mnt/user/media/nzbdav enthält Dateien", "rclone-Mount ist in Ordnung."],
        job: OverviewJobState(running: false, action: "doctor", started: "2026-12-18T21:20:00+01:00", rc: 0))
}

extension InfiniDyskLive {
    static let preview = InfiniDyskLive(
        at: .now, readBps: 38_400_000, fetchBps: 41_200_000,
        requestsMinute: 5_310, failuresMinute: 3, readMinute: 2_300_000_000, budgetWaiters: 0,
        providers: [
            InfiniDyskLiveProvider(id: "a", name: "Newshosting", priority: 0, bps: 36_900_000,
                                   active: 38, open: 50, maxConnections: 50, connecting: 0,
                                   requests: 170, failures: 0, requestsMinute: 4_900, failuresMinute: 0,
                                   state: .connected),
            InfiniDyskLiveProvider(id: "b", name: "Eweka (Backup)", priority: 1, bps: 4_300_000,
                                   active: 6, open: 6, maxConnections: 20, connecting: 2,
                                   requests: 14, failures: 1, requestsMinute: 410, failuresMinute: 3,
                                   state: .connected),
        ],
        reads: [
            InfiniDyskLiveRead(id: 1, name: "Severance.S02E04.2160p.WEB.mkv", client: "jellyfin", delivery: "fuse",
                               bps: 31_000_000, progress: 0.42, stalls: 0, waiting: nil, sources: ["Newshosting"]),
            InfiniDyskLiveRead(id: 2, name: "Dune.Part.Two.2024.2160p.mkv", client: "rclone", delivery: "webdav",
                               bps: 7_400_000, progress: 0.81, stalls: 2, waiting: nil, sources: ["Newshosting", "Eweka (Backup)"]),
        ],
        imports: 0)
}
