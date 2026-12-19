import SwiftUI

/// Serie aus Sonarr bearbeiten: Staffeln überwachen, Qualitätsprofil, Suche je Staffel, Löschen.
struct LibrarySeriesDetailView: View {
    @State var series: ArrSeries
    /// Geänderte Serie, oder nil nach dem Löschen.
    var onUpdate: (ArrSeries?) -> Void = { _ in }

    @Environment(ServerStore.self) private var serverStore
    @Environment(\.dismiss) private var dismiss
    @State private var profiles: [ArrQualityProfile] = []
    @State private var busy: String?
    @State private var notice: LibraryNotice?
    @State private var manualSearch: ArrManualSearch?
    @State private var confirmDelete = false

    var body: some View {
        Form {
            Section {
                LibraryHeader(posterURL: series.posterURL, title: series.title, lines: headerLines,
                              monitored: series.monitored, complete: series.isComplete,
                              partial: (series.statistics?.episodeFileCount ?? 0) > 0)
                if let overview = series.overview, !overview.isEmpty {
                    Text(overview).font(.subheadline).foregroundStyle(.secondary).lineLimit(6)
                }
            }

            if let notice {
                Section { notice.view }
            }

            Section("Einstellungen") {
                Toggle("Serie überwacht", isOn: Binding(get: { series.monitored }, set: { value in
                    save { $0["monitored"] = value }
                }))
                Picker("Qualitätsprofil", selection: Binding(get: { series.qualityProfileId }, set: { value in
                    guard let value else { return }
                    save { $0["qualityProfileId"] = value }
                })) {
                    if profiles.isEmpty, let id = series.qualityProfileId {
                        Text("Profil \(id)").tag(Optional(id))
                    }
                    ForEach(profiles) { Text($0.name).tag(Optional($0.id)) }
                }
                if let size = series.statistics?.sizeOnDisk, size > 0 {
                    LabeledContent("Belegt", value: Fmt.bytes(Double(size)))
                }
            }
            .disabled(busy != nil)

            Section {
                ForEach(seasons) { season in
                    seasonRow(season)
                }
            } header: {
                Text("Staffeln")
            } footer: {
                Text("Der Schalter legt fest, ob Sonarr neue und fehlende Folgen der Staffel automatisch lädt. Über die Lupe lässt sich jede Staffel automatisch oder manuell suchen.")
            }
            .disabled(busy != nil)

            Section("Ganze Serie") {
                Button { run("Suche") { client in
                    try await client.command("SeriesSearch", ["seriesId": series.id])
                    notice = .success("Sonarr sucht jetzt alle fehlenden überwachten Folgen.")
                } } label: {
                    Label("Fehlende Folgen automatisch suchen", systemImage: "magnifyingglass")
                }
                Button { run("Aktualisieren") { client in
                    try await client.command("RefreshSeries", ["seriesId": series.id])
                    notice = .success("Sonarr aktualisiert die Daten und scannt den Ordner.")
                } } label: {
                    Label("Aktualisieren und Ordner scannen", systemImage: "arrow.clockwise")
                }
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Aus Sonarr entfernen …", systemImage: "trash")
                }
            }
            .disabled(busy != nil)
        }
        .appBackground()
        .navigationTitle(series.title)
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .top) { LibraryBusyBadge(text: busy) }
        .confirmationDialog("„\(series.title)“ entfernen?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Nur aus Sonarr entfernen") { delete(files: false) }
            Button("Mit Dateien löschen", role: .destructive) { delete(files: true) }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Mit Dateien werden auch alle Folgen auf der Platte gelöscht. Das lässt sich nicht rückgängig machen.")
        }
        .sheet(item: $manualSearch) { search in
            ArrReleaseSheet(search: search) { release in
                notice = .success("Download gestartet: \(release.title)")
            }
        }
        .refreshable { await reload() }
        .task {
            await reload()
            if let client = try? ArrClient(store: serverStore, kind: .sonarr) {
                profiles = (try? await client.qualityProfiles()) ?? []
            }
        }
    }

    /// Neueste Staffel oben, Specials ganz unten.
    private var seasons: [ArrSeason] {
        (series.seasons ?? []).sorted { a, b in
            if a.seasonNumber == 0 { return false }
            if b.seasonNumber == 0 { return true }
            return a.seasonNumber > b.seasonNumber
        }
    }

    private var headerLines: [String] {
        var first: [String] = ["Serie"]
        if let year = series.year, year > 0 { first.append(String(year)) }
        if let network = series.network, !network.isEmpty { first.append(network) }
        var lines = [first.joined(separator: " · ")]
        var second: [String] = []
        if let status = series.status { second.append(LibraryText.seriesStatus(status)) }
        if let episodes = series.episodeText { second.append(episodes) }
        if !second.isEmpty { lines.append(second.joined(separator: " · ")) }
        return lines
    }

    private func seasonRow(_ season: ArrSeason) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(season.title)
                Text(seasonDetail(season))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button {
                    run("Suche") { client in
                        try await client.command("SeasonSearch", ["seriesId": series.id,
                                                                  "seasonNumber": season.seasonNumber])
                        notice = .success("Sonarr sucht jetzt automatisch nach \(season.title).")
                    }
                } label: {
                    Label("Automatisch suchen", systemImage: "magnifyingglass")
                }
                Button {
                    if let client = try? ArrClient(store: serverStore, kind: .sonarr) {
                        manualSearch = .seasons(client, title: series.title, seriesId: series.id,
                                                seasons: [season.seasonNumber])
                    }
                } label: {
                    Label("Manuell suchen und auswählen", systemImage: "list.bullet.rectangle")
                }
            } label: {
                Image(systemName: "magnifyingglass.circle")
                    .font(.title3)
            }
            .accessibilityLabel("\(season.title) suchen")
            Toggle(season.title, isOn: Binding(get: { season.monitored }, set: { value in
                save { raw in
                    guard let list = raw["seasons"] as? [[String: Any]] else { return }
                    raw["seasons"] = list.map { entry -> [String: Any] in
                        var entry = entry
                        if entry["seasonNumber"] as? Int == season.seasonNumber { entry["monitored"] = value }
                        return entry
                    }
                }
            }))
            .labelsHidden()
        }
    }

    private func seasonDetail(_ season: ArrSeason) -> String {
        var parts: [String] = []
        if let have = season.statistics?.episodeFileCount, let total = season.statistics?.episodeCount {
            parts.append("\(have)/\(total) Folgen")
        }
        if let size = season.statistics?.sizeOnDisk, size > 0 { parts.append(Fmt.bytes(Double(size))) }
        if !season.monitored { parts.append("nicht überwacht") }
        return parts.isEmpty ? "–" : parts.joined(separator: " · ")
    }

    private func reload() async {
        guard let client = try? ArrClient(store: serverStore, kind: .sonarr) else { return }
        if let fresh = try? await client.series(id: series.id) {
            series = fresh
            onUpdate(fresh)
        }
    }

    private func save(_ change: @escaping (inout [String: Any]) -> Void) {
        run("Speichern") { client in
            series = try await client.updateSeries(id: series.id, change)
            await reload()   // PUT liefert keine vollständige Statistik
        }
    }

    private func run(_ title: String, _ action: @escaping (ArrClient) async throws -> Void) {
        Task {
            busy = title
            defer { busy = nil }
            do {
                let client = try ArrClient(store: serverStore, kind: .sonarr)
                try await action(client)
            } catch {
                notice = .failure(error.localizedDescription)
            }
        }
    }

    private func delete(files: Bool) {
        run("Löschen") { client in
            try await client.deleteSeries(id: series.id, deleteFiles: files)
            onUpdate(nil)
            dismiss()
        }
    }
}
