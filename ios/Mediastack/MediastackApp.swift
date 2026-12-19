import SwiftUI

@main
struct MediastackApp: App {
    @State private var serverStore = ServerStore()
    /// infinidysk/rclone-Überwachung und Live-Verlauf (aus InfiniStream)
    @State private var monitor = MonitorStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(serverStore)
                .environment(monitor)
        }
    }
}
