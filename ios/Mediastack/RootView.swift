import SwiftUI

/// Einstieg: ohne gespeicherten Server die Einrichtung, sonst die Tabs.
/// Weitere Features hängen hier ihren Tab an.
struct RootView: View {
    @Environment(ServerStore.self) private var serverStore
    @Environment(MonitorStore.self) private var monitor
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: AppTab = .overview

    enum AppTab: Hashable {
        case overview, status, requests, library, streaming, admin
    }

    var body: some View {
        Group {
            if serverStore.config == nil {
                NavigationStack {
                    SetupView()
                }
            } else {
                TabView(selection: $tab) {
                    Tab("Übersicht", systemImage: "gauge.with.dots.needle.67percent", value: AppTab.overview) {
                        NavigationStack {
                            OverviewView()
                        }
                    }
                    Tab("Anfragen", systemImage: "film.stack", value: AppTab.requests) {
                        SeerrView()   // bringt einen eigenen NavigationStack mit
                    }
                    Tab("Bibliothek", systemImage: "books.vertical", value: AppTab.library) {
                        LibraryView()   // Radarr/Sonarr + Mediaserver-Scan, eigener NavigationStack
                    }
                    Tab("Streaming", systemImage: "externaldrive.connected.to.line.below", value: AppTab.streaming) {
                        StreamingView()   // bringt einen eigenen NavigationStack mit
                    }
                    Tab("Status", systemImage: "waveform.path.ecg", value: AppTab.status) {
                        NavigationStack {
                            StatusView()
                        }
                    }
                    Tab("Admin", systemImage: "wrench.and.screwdriver", value: AppTab.admin) {
                        NavigationStack {
                            AdminView()
                        }
                    }
                }
                .tabViewStyle(.sidebarAdaptable)
            }
        }
        // InfiniDysk und rclone kommen automatisch aus apps.json
        .onChange(of: serverStore.catalog, initial: true) { _, _ in
            monitor.updateServer(StreamServerApps(store: serverStore))
        }
        .onChange(of: serverStore.status) { _, _ in
            monitor.updateServer(StreamServerApps(store: serverStore))
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active:
                NetBirdManager.shared.prepareForeground()
                Task { await NetBirdManager.shared.evaluate() }
                monitor.updateServer(StreamServerApps(store: serverStore))
                if serverStore.config != nil { monitor.start() }
            case .background:
                monitor.stop()
                Task { await NetBirdManager.shared.enterBackground() }
            default:
                break
            }
        }
        .onChange(of: serverStore.config == nil) { _, disconnected in
            if disconnected { monitor.stop() } else if scenePhase == .active { monitor.start() }
            if !disconnected { Task { await NetBirdManager.shared.evaluate() } }
        }
    }
}
