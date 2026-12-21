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
    /// Aufgeklappte Staffeln.
    @State private var expanded: Set<Int> = []
    /// Folgen je Staffel, erst geladen, wenn eine Staffel aufgeklappt wird.
    @State private var episodes: [Int: [ArrEpisode]]?
    @State private var loadingEpisodes = false
    @State private var episodeError: String?

    var body: some View {
        Form {
            Group {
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
                        if expanded.contains(season.seasonNumber) {
                            episodeRows(season)
                        }
                    }
                } header: {
                    Text("Staffeln")
                } footer: {
                    Text("Tippe auf eine Staffel, um ihre Folgen zu sehen. Der Schalter legt fest, ob Sonarr neue und fehlende Folgen automatisch lädt, für die ganze Staffel oder je Folge. Über die Lupe lässt sich jede Staffel und jede Folge automatisch oder manuell suchen.")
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
            .glassRows()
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
        let isOpen = expanded.contains(season.seasonNumber)
        return HStack(spacing: 12) {
            Button {
                toggleExpanded(season.seasonNumber)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(season.title)
                            .foregroundStyle(.primary)
                        Text(seasonDetail(season))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(season.title)
            .accessibilityHint(isOpen ? "Folgen zuklappen" : "Folgen aufklappen")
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
                if let ids = missingEpisodeIDs(season), !ids.isEmpty {
                    Button {
                        run("Suche") { client in
                            try await client.command("EpisodeSearch", ["episodeIds": ids])
                            notice = .success("Sonarr sucht jetzt \(ids.count) fehlende Folgen aus \(season.title).")
                        }
                    } label: {
                        Label("Nur fehlende Folgen suchen", systemImage: "questionmark.circle")
                    }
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

    // MARK: Folgen

    @ViewBuilder
    private func episodeRows(_ season: ArrSeason) -> some View {
        if let list = episodes?[season.seasonNumber] {
            if list.isEmpty {
                Text("Sonarr kennt für diese Staffel noch keine Folgen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 24)
            } else {
                HStack(spacing: 16) {
                    Button("Alle an") { setMonitored(list, true) }
                        .disabled(list.allSatisfy(\.monitored))
                    Button("Alle aus") { setMonitored(list, false) }
                        .disabled(list.allSatisfy { !$0.monitored })
                    Spacer()
                    Text("\(list.filter(\.monitored).count) von \(list.count) überwacht")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
                .padding(.leading, 24)
                ForEach(list) { episode in
                    episodeRow(episode)
                }
            }
        } else if let episodeError {
            Label(episodeError, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(.leading, 24)
        } else {
            HStack(spacing: 10) {
                ProgressView()
                Text("Folgen werden geladen …")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 24)
        }
    }

    private func episodeRow(_ episode: ArrEpisode) -> some View {
        HStack(spacing: 12) {
            Image(systemName: episodeIcon(episode))
                .foregroundStyle(episodeTint(episode))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(episodeTitle(episode))
                    .font(.subheadline)
                    .lineLimit(2)
                Text(episodeDetail(episode))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Menu {
                Button {
                    run("Suche") { client in
                        try await client.command("EpisodeSearch", ["episodeIds": [episode.id]])
                        notice = .success("Sonarr sucht jetzt automatisch nach \(episode.fullCode).")
                    }
                } label: {
                    Label("Automatisch suchen", systemImage: "magnifyingglass")
                }
                Button {
                    if let client = try? ArrClient(store: serverStore, kind: .sonarr) {
                        manualSearch = .episode(client, title: series.title, seriesId: series.id, episode: episode)
                    }
                } label: {
                    Label("Manuell suchen und auswählen", systemImage: "list.bullet.rectangle")
                }
            } label: {
                Image(systemName: "magnifyingglass.circle")
                    .font(.body)
            }
            .accessibilityLabel("\(episode.fullCode) suchen")
            Toggle(episode.fullCode, isOn: Binding(get: { episode.monitored }, set: { value in
                setMonitored([episode], value)
            }))
            .labelsHidden()
        }
        .padding(.leading, 24)
    }

    /// Überwachte, schon ausgestrahlte Folgen ohne Datei (nur wenn die Folgen geladen sind).
    private func missingEpisodeIDs(_ season: ArrSeason) -> [Int]? {
        episodes?[season.seasonNumber]?.filter { $0.monitored && !$0.isAvailable && !$0.isUpcoming }.map(\.id)
    }

    private func episodeTitle(_ episode: ArrEpisode) -> String {
        guard let title = episode.title, !title.isEmpty, title != "TBA" else { return episode.code }
        return "\(episode.code) · \(title)"
    }

    private func episodeDetail(_ episode: ArrEpisode) -> String {
        var parts: [String] = []
        if episode.isAvailable {
            if let quality = episode.episodeFile?.quality?.name { parts.append(quality) }
            if let size = episode.episodeFile?.size, size > 0 { parts.append(Fmt.bytes(Double(size))) }
            if parts.isEmpty { parts.append("Vorhanden") }
        } else if let date = episode.airDate, date > Date() {
            parts.append("Erscheint \(date.formatted(date: .abbreviated, time: .omitted))")
        } else if episode.airDate == nil {
            parts.append("Noch kein Termin")
        } else {
            parts.append("Fehlt")
        }
        if let date = episode.airDate, date <= Date() {
            parts.append(date.formatted(date: .abbreviated, time: .omitted))
        }
        if !episode.monitored { parts.append("nicht überwacht") }
        return parts.joined(separator: " · ")
    }

    private func episodeIcon(_ episode: ArrEpisode) -> String {
        if episode.isAvailable { return "checkmark.circle.fill" }
        if episode.isUpcoming { return "clock" }
        return episode.monitored ? "arrow.down.circle" : "circle.dashed"
    }

    private func episodeTint(_ episode: ArrEpisode) -> Color {
        if episode.isAvailable { return .green }
        if episode.isUpcoming { return .secondary }
        return episode.monitored ? .orange : .secondary
    }

    private func toggleExpanded(_ number: Int) {
        withAnimation(.easeInOut(duration: 0.2)) {
            if expanded.contains(number) {
                expanded.remove(number)
            } else {
                expanded.insert(number)
            }
        }
        if episodes == nil && !loadingEpisodes {
            Task { await loadEpisodes() }
        }
    }

    private func loadEpisodes() async {
        guard let client = try? ArrClient(store: serverStore, kind: .sonarr) else { return }
        loadingEpisodes = true
        defer { loadingEpisodes = false }
        do {
            let list = try await client.episodes(seriesId: series.id)
            episodes = Dictionary(grouping: list, by: \.seasonNumber)
                .mapValues { $0.sorted { $0.episodeNumber < $1.episodeNumber } }
            episodeError = nil
        } catch {
            episodeError = error.localizedDescription
        }
    }

    /// Folgen an- oder abwählen. Lokal sofort umstellen, danach Statistik neu laden.
    private func setMonitored(_ list: [ArrEpisode], _ value: Bool) {
        let ids = list.filter { $0.monitored != value }.map(\.id)
        guard !ids.isEmpty else { return }
        run("Speichern") { client in
            try await client.setEpisodesMonitored(ids, monitored: value)
            if var all = episodes {
                let changed = Set(ids)
                for (season, items) in all {
                    all[season] = items.map { changed.contains($0.id) ? $0.with(monitored: value) : $0 }
                }
                episodes = all
            }
            await reload()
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
        // Sonarr stellt beim Umschalten einer Staffel auch deren Folgen um
        if episodes != nil || episodeError != nil { await loadEpisodes() }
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
