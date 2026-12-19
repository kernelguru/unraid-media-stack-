import SwiftUI

/// Tab „Streaming“: InfiniDysk, rclone und Statistik aus InfiniStream.
/// rclone erscheint nur, wenn es eingerichtet ist (rclone RC in apps.json oder manuell).
struct StreamingView: View {
    @Environment(MonitorStore.self) private var store
    @State private var section: Section = .infini
    @State private var showSettings = false

    enum Section: String, CaseIterable, Identifiable {
        case infini, rclone, stats
        var id: String { rawValue }
        var title: String {
            switch self {
            case .infini: return "InfiniDysk"
            case .rclone: return "rclone"
            case .stats: return "Statistik"
            }
        }
    }

    private var sections: [Section] {
        store.config.rcloneEnabled ? Section.allCases : [.infini, .stats]
    }

    var body: some View {
        NavigationStack {
            Group {
                switch section {
                case .infini: InfiniView()
                case .rclone: RcloneView()
                case .stats: StatsView()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Bereich", selection: $section) {
                        ForEach(sections) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Streaming-Einstellungen")
                }
            }
        }
        .onChange(of: store.config.rcloneEnabled) { _, enabled in
            if !enabled && section == .rclone { section = .infini }
        }
        .sheet(isPresented: $showSettings) {
            StreamSettingsView()
        }
    }
}
