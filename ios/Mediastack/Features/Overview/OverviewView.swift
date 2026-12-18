import SwiftUI

/// Übersicht mit Kacheln: Dienste, laufende Streams, InfiniDysk, letzte Log-Zeilen.
/// Lädt beim Erscheinen, danach alle 30 s und per Pull-to-Refresh.
struct OverviewView: View {
    @Environment(ServerStore.self) private var store
    @State private var model = OverviewModel()

    static let refreshInterval: Duration = .seconds(30)

    // Ohne eigenen NavigationStack: RootView legt jeden Tab in einen.
    var body: some View {
        OverviewContent(
            server: model.server,
            streams: model.streams,
            infiniDysk: model.infiniDysk,
            log: model.log,
            logNeedsLogin: model.logNeedsLogin,
            lastRefresh: model.lastRefresh,
            serverError: store.lastError)
        .navigationTitle("Übersicht")
        .refreshable { await reload(includeCatalog: true) }
        .task {
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(for: Self.refreshInterval)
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
    var infiniDysk: OverviewLoad<InfiniDyskStatus>
    var log: OverviewLoad<OverviewLogSnapshot>
    var logNeedsLogin: Bool
    var lastRefresh: Date?
    var serverError: String? = nil

    private let columns = [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)]

    var body: some View {
        ScrollView {
            if let serverError {
                Label(serverError, systemImage: "wifi.exclamationmark")
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .top])
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                ServicesTile(server: server)
                StreamsTile(load: streams, serverName: server.mediaServer?.name ?? "Mediaserver")
                InfiniDyskTile(load: infiniDysk, online: server.isUp("InfiniDysk"),
                               mountOK: server.mountOK, mountDetail: server.mountDetail)
                LogTile(load: log, needsLogin: logNeedsLogin)
            }
            .padding()

            if let lastRefresh {
                Text("Aktualisiert \(lastRefresh, format: .dateTime.hour().minute().second())")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom)
            }
        }
        .background(Color(.systemGroupedBackground))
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
            lastRefresh: .now)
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
                     progress: 0.42, remaining: 1_860, isPaused: false, isTranscoding: false),
        MediaSession(id: "2", user: "gast", client: "Jellyfin Web", device: "Firefox",
                     title: "Dune: Part Two", subtitle: "2024", itemType: "Movie",
                     progress: 0.81, remaining: 1_200, isPaused: true, isTranscoding: true),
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
