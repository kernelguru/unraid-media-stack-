import SwiftUI

@main
struct MediastackApp: App {
    @State private var serverStore = ServerStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(serverStore)
        }
    }
}
