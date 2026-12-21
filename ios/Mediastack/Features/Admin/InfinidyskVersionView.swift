import SwiftUI

/// InfiniDysk 2.x: Version wählen (latest, nightly, Releases von ghcr.io).
/// Das Script lädt sie, startet sie und prüft den Start. Klappt er nicht, laufen wieder
/// die letzte stabile Version und die gesicherte Konfiguration. Der Verlauf zeigt, was stabil lief.
struct InfinidyskVersionView: View {
    @Environment(ServerStore.self) private var serverStore

    @State private var versions: NDVersions?
    @State private var error: String?
    @State private var loading = false
    @State private var working = false
    @State private var pending: NDVersionOption?
    @State private var showLog = false

    private var jobRunning: Bool { versions?.job?.running == true }
    private var locked: Bool { versions?.image_fixed == true }

    var body: some View {
        List {
            Group {
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                }
                if let versions {
                    currentSection(versions)
                    optionsSection(versions)
                    historySection(versions)
                } else if loading {
                    Section { HStack { ProgressView(); Text("Versionen werden geladen …").foregroundStyle(.secondary) } }
                }
            }
            .glassRows()
        }
        .appBackground()
        .navigationTitle("InfiniDysk-Version")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load(refresh: true) }
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: jobRunning ? .seconds(4) : .seconds(30))
            }
        }
        .confirmationDialog(pending.map { "InfiniDysk \($0.tag) installieren?" } ?? "",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible,
                            presenting: pending) { option in
            Button("Installieren und testen") { install(option) }
        } message: { option in
            Text(confirmText(option))
        }
        .sheet(isPresented: $showLog) {
            NavigationStack { AgentLogView() }
        }
    }

    // MARK: Abschnitte

    @ViewBuilder private func currentSection(_ v: NDVersions) -> some View {
        Section {
            LabeledContent("Gewählt", value: v.target ?? "–")
            LabeledContent("Läuft") {
                HStack(spacing: 6) {
                    Circle().fill(v.running?.running == true ? Color.green : Color.red).frame(width: 8, height: 8)
                    Text(v.running?.version ?? "–")
                }
            }
            LabeledContent("Stabil", value: v.stable?.version ?? "–")
            if let since = v.stable?.since, !since.isEmpty {
                LabeledContent("Stabil seit", value: since)
            }
            LabeledContent("Bei Full-Update", value: v.auto_update == false ? "nicht aktualisieren" : "mit aktualisieren")
            if jobRunning {
                Button { showLog = true } label: {
                    Label("Läuft gerade: \(v.job?.title ?? "Aktion") – Protokoll", systemImage: "text.alignleft")
                }
            }
        } header: {
            Text("Aktuell")
        } footer: {
            if locked {
                Text("IMG_INFINIDYSK2 ist in der mediastack.conf fest gesetzt, die Auswahl ist gesperrt.")
            } else {
                Text("„Bei Full-Update“ stellst du im Web-Dashboard unter Einstellungen → rclone & InfiniDysk um.")
            }
        }
    }

    @ViewBuilder private func optionsSection(_ v: NDVersions) -> some View {
        Section {
            ForEach(v.options) { option in
                Button { pending = option } label: {
                    HStack(spacing: 12) {
                        statusIcon(option)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.title).foregroundStyle(.primary)
                            Text(detail(option)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if option.tag == v.target {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .disabled(locked || jobRunning || working)
            }
            if v.options.isEmpty {
                Text("Keine Versionen gefunden.").foregroundStyle(.secondary)
            }
        } header: {
            Text("Verfügbar")
        } footer: {
            if let err = v.error {
                Text(err)
            } else if let checked = v.checked {
                Text("Von ghcr.io, \(Date(timeIntervalSince1970: checked).formatted(.relative(presentation: .named))). Ziehen zum Neuladen.")
            }
        }
    }

    @ViewBuilder private func historySection(_ v: NDVersions) -> some View {
        if !v.history.isEmpty {
            Section("Verlauf") {
                ForEach(v.history.prefix(10)) { entry in
                    HStack(spacing: 12) {
                        Image(systemName: entry.ok ? "checkmark.circle.fill" : "arrow.uturn.backward.circle.fill")
                            .foregroundStyle(entry.ok ? Color.green : Color.red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(entry.tag) · \(entry.version)")
                            Text(entry.ok ? "stabil · \(entry.at)" : "Rollback · \(entry.at)" + (entry.why.map { $0.isEmpty ? "" : " · \($0)" } ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func statusIcon(_ option: NDVersionOption) -> some View {
        switch option.status {
        case "ok": Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
        case "bad": Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        default: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        }
    }

    private func detail(_ option: NDVersionOption) -> String {
        var parts = [option.subtitle]
        if option.running { parts.append("läuft") }
        switch option.status {
        case "ok": parts.append("lief stabil")
        case "bad": parts.append("startete nicht" + (option.why.map { $0.isEmpty ? "" : " (\($0))" } ?? ""))
        default: break
        }
        return parts.joined(separator: " · ")
    }

    private func confirmText(_ option: NDVersionOption) -> String {
        var text = "Die Konfiguration wird gesichert, das Image geladen und gestartet. Startet es nicht sauber, kommen die letzte stabile Version und die gesicherte Konfiguration automatisch zurück. Streams sind kurz unterbrochen."
        if option.status == "bad" { text += "\n\nAchtung: Diese Version startete beim letzten Versuch nicht." }
        if option.risky { text += "\n\nVorab- und Nightly-Builds können die Datenbank umbauen. Zurück auf eine ältere Version klappt dann eventuell nicht." }
        return text
    }

    // MARK: Laden und Installieren

    private func load(refresh: Bool = false) async {
        guard let agent = serverStore.agent else { return }
        loading = true
        defer { loading = false }
        do {
            versions = try await agent.infinidyskVersions(refresh: refresh)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func install(_ option: NDVersionOption) {
        guard let agent = serverStore.agent else { return }
        working = true
        Task {
            defer { working = false }
            do {
                try await agent.installInfinidysk(version: option.tag)
                error = nil
                showLog = true
                await load()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
