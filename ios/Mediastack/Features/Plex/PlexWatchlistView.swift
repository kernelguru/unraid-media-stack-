import SwiftUI

/// Plex-Watchlist des Kontos: ansehen, entfernen (Wischen), hinzufügen (Suche im Plex-Katalog).
/// Ist der Abgleich mit Seerr im Script an, stößt jede Änderung ihn sofort an.
struct PlexWatchlistView: View {
    @Environment(ServerStore.self) private var serverStore
    @State private var items: [PlexItem] = []
    @State private var bridge: WatchlistBridge?
    @State private var bridgeChecked = false
    @State private var error: String?
    @State private var notice: String?
    @State private var loaded = false
    @State private var showAdd = false
    @State private var syncing = false

    var body: some View {
        List {
            Group {
                if let error { Section { ErrorBanner(message: error) } }
                if let notice { Section { Label(notice, systemImage: "checkmark.circle").foregroundStyle(.green) } }
                bridgeSection
                Section(items.isEmpty ? "" : "\(items.count) Titel") {
                    ForEach(items) { item in
                        PlexItemRow(item: item, imageURL: PlexDiscover.imageURL(item.thumb),
                                    lines: [item.type == "show" ? "Serie" : "Film"])
                            .swipeActions {
                                Button("Entfernen", systemImage: "trash", role: .destructive) {
                                    Task { await remove(item) }
                                }
                            }
                    }
                }
            }
            .glassRows()
        }
        .overlay {
            if !loaded { ProgressView() }
            else if items.isEmpty && error == nil {
                ContentUnavailableView("Watchlist ist leer", systemImage: "bookmark",
                                       description: Text("Mit + Filme und Serien hinzufügen."))
            }
        }
        .appBackground()
        .navigationTitle("Watchlist")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showAdd = true } label: { Label("Hinzufügen", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $showAdd) {
            NavigationStack {
                PlexWatchlistAddView(onList: Set(items.compactMap(\.ratingKey))) { added in
                    items.insert(added, at: 0)
                    notice = "„\(added.mainTitle)“ hinzugefügt"
                    Task { await kickSync() }
                }
            }
        }
        .refreshable { await reload() }
        .task { await reload() }
    }

    @ViewBuilder private var bridgeSection: some View {
        if let bridge {
            Section {
                if let t = bridge.lastSync {
                    LabeledContent("Zuletzt abgeglichen", value: t.formatted(.relative(presentation: .named)))
                }
                if let n = bridge.summary?.requested {
                    LabeledContent("In Seerr angefragt", value: "\(n)")
                }
                if let err = bridge.summary?.error, !err.isEmpty {
                    Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.footnote)
                }
                ForEach((bridge.summary?.recent ?? []).prefix(5), id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    Task { await syncNow() }
                } label: {
                    HStack {
                        Label("Jetzt abgleichen", systemImage: "arrow.triangle.2.circlepath")
                        if syncing { Spacer(); ProgressView() }
                    }
                }
                .disabled(syncing)
            } header: {
                Text("Abgleich mit Seerr")
            } footer: {
                Text("Neue Titel werden alle \((bridge.summary?.interval ?? 120) / 60) Minuten in Seerr angefragt und automatisch freigegeben.")
            }
        } else if bridgeChecked {
            Section {
            } footer: {
                Text("Der Abgleich mit Seerr ist aus. Einschalten im Dashboard unter Einstellungen → Mediaserver → Plex-Watchlist.")
            }
        }
    }

    private func reload() async {
        let agent = serverStore.agent
        async let list = PlexDiscover.watchlist()
        async let br = agent?.watchlistBridge()
        do {
            items = try await list
            error = nil
        } catch {
            self.error = plexMessage(error)
        }
        bridge = (try? await br) ?? nil
        bridgeChecked = true
        loaded = true
    }

    private func remove(_ item: PlexItem) async {
        do {
            try await PlexDiscover.remove(item)
            items.removeAll { $0.ratingKey == item.ratingKey }
            notice = "„\(item.mainTitle)“ entfernt"
            error = nil
        } catch {
            self.error = plexMessage(error)
        }
    }

    /// Nach einer Änderung leise anstoßen (klappt nur mit Admin-Login).
    private func kickSync() async {
        guard bridge != nil else { return }
        try? await serverStore.agent?.syncWatchlist()
    }

    private func syncNow() async {
        syncing = true
        defer { syncing = false }
        do {
            try await serverStore.agent?.syncWatchlist()
            notice = "Abgleich gestartet"
            error = nil
            try? await Task.sleep(for: .seconds(4))
            bridge = (try? await serverStore.agent?.watchlistBridge()) ?? bridge
        } catch AgentError.notLoggedIn {
            error = "Für „Jetzt abgleichen“ im Tab Server als Admin anmelden."
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Suche im Plex-Katalog, Treffer auf die Watchlist setzen.
struct PlexWatchlistAddView: View {
    var onList: Set<String>
    var onAdd: (PlexItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [PlexItem] = []
    @State private var added: Set<String> = []
    @State private var error: String?
    @State private var searching = false

    var body: some View {
        List {
            if let error {
                ErrorBanner(message: error).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            ForEach(results) { item in
                let key = item.ratingKey ?? ""
                let has = onList.contains(key) || added.contains(key)
                HStack {
                    PlexItemRow(item: item, imageURL: PlexDiscover.imageURL(item.thumb),
                                lines: [item.type == "show" ? "Serie" : "Film"])
                    if has {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            .accessibilityLabel("Auf der Watchlist")
                    } else {
                        Button {
                            Task { await add(item) }
                        } label: {
                            Image(systemName: "plus.circle.fill").font(.title2)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Zur Watchlist hinzufügen")
                    }
                }
            }
            .glassRows()
        }
        .overlay {
            if searching { ProgressView() }
            else if results.isEmpty && !query.isEmpty && error == nil { ContentUnavailableView.search(text: query) }
        }
        .appBackground()
        .navigationTitle("Zur Watchlist")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Film oder Serie")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
        }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { results = []; return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            searching = true
            defer { searching = false }
            do {
                results = try await PlexDiscover.search(q)
                error = nil
            } catch is CancellationError {
            } catch {
                self.error = plexMessage(error)
            }
        }
    }

    private func add(_ item: PlexItem) async {
        do {
            try await PlexDiscover.add(item)
            if let k = item.ratingKey { added.insert(k) }
            onAdd(item)
            error = nil
        } catch {
            self.error = plexMessage(error)
        }
    }
}
