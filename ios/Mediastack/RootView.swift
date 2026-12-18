import SwiftUI

/// Einstieg: ohne gespeicherten Server die Einrichtung, sonst die Tabs.
/// Weitere Features hängen hier ihren Tab an.
struct RootView: View {
    @Environment(ServerStore.self) private var serverStore

    var body: some View {
        if serverStore.config == nil {
            NavigationStack {
                SetupView()
            }
        } else {
            TabView {
                NavigationStack {
                    OverviewView()
                }
                .tabItem { Label("Übersicht", systemImage: "square.grid.2x2") }

                NavigationStack {
                    StatusView()
                }
                .tabItem { Label("Status", systemImage: "waveform.path.ecg") }

                SeerrView()   // bringt einen eigenen NavigationStack mit
                    .tabItem { Label("Anfragen", systemImage: "film.stack") }

                NavigationStack {
                    AdminView()
                }
                .tabItem { Label("Admin", systemImage: "wrench.and.screwdriver") }
            }
        }
    }
}
