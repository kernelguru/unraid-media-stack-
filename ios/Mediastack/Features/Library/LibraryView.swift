import SwiftUI

/// Tab "Bibliothek": Filme aus Radarr und Serien aus Sonarr ansehen und bearbeiten,
/// dazu der Bibliotheks-Scan des Mediaservers (Emby/Jellyfin).
struct LibraryView: View {
    @Environment(ServerStore.self) private var serverStore
    @State private var kind: ArrKind = .radarr
    @State private var movies: [ArrMovie] = []
    @State private var series: [ArrSeries] = []
    @State private var loaded: Set<ArrKind> = []
    @State private var query = ""
    @State private var filter: LibraryFilter = .all
    @State private var isLoading = false
    @State private var error: String?
    @State private var scanTarget: ScanTarget?

    enum ScanTarget: Hashable, Identifiable { case main, plex; var id: Self { self } }

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    ErrorBanner(message: error)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                if kind == .radarr {
                    ForEach(filteredMovies) { movie in
                        NavigationLink(value: movie) { LibraryMovieRow(movie: movie) }
                    }
                    .glassRows()
                } else {
                    ForEach(filteredSeries) { show in
                        NavigationLink(value: show) { LibrarySeriesRow(series: show) }
                    }
                    .glassRows()
                }
            }
            .overlay { overlay }
            .safeAreaInset(edge: .top, spacing: 0) {
                Picker("Bereich", selection: $kind) {
                    Text("Filme").tag(ArrKind.radarr)
                    Text("Serien").tag(ArrKind.sonarr)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            .appBackground()
            .navigationTitle("Bibliothek")
            .searchable(text: $query, prompt: kind == .radarr ? "Filme filtern" : "Serien filtern")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Anzeigen", selection: $filter) {
                            ForEach(LibraryFilter.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
                        }
                    } label: {
                        Label("Filter", systemImage: filter == .all
                              ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                }
                let server = serverStore.mediaServer
                let plex = serverStore.app(named: "Plex") != nil && PlexAccount.isLoggedIn
                if server != nil || plex {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            if let server {
                                Button("\(server.name)-Scan", systemImage: "arrow.triangle.2.circlepath") { scanTarget = .main }
                            }
                            if plex {
                                Button("Plex-Scan", systemImage: "arrow.triangle.2.circlepath") { scanTarget = .plex }
                            }
                        } label: {
                            Label("Scan", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                }
            }
            .navigationDestination(item: $scanTarget) { target in
                switch target {
                case .main:
                    if let server = serverStore.mediaServer { LibraryScanView(app: server) }
                case .plex:
                    PlexScanView()
                }
            }
            .navigationDestination(for: ArrMovie.self) { movie in
                LibraryMovieDetailView(movie: movie) { updated in
                    replace(movieId: movie.id, with: updated)
                }
            }
            .navigationDestination(for: ArrSeries.self) { show in
                LibrarySeriesDetailView(series: show) { updated in
                    replace(seriesId: show.id, with: updated)
                }
            }
            .refreshable { await load(kind) }
            .task(id: kind) {
                if !loaded.contains(kind) { await load(kind) }
            }
        }
    }

    @ViewBuilder
    private var overlay: some View {
        let empty = kind == .radarr ? filteredMovies.isEmpty : filteredSeries.isEmpty
        if isLoading && empty {
            ProgressView()
        } else if empty && error == nil && loaded.contains(kind) {
            if !query.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ContentUnavailableView(kind == .radarr ? "Keine Filme" : "Keine Serien",
                                       systemImage: kind == .radarr ? "film" : "tv",
                                       description: Text(filter == .all ? "" : "Mit diesem Filter gibt es keine Einträge."))
            }
        }
    }

    private var filteredMovies: [ArrMovie] {
        movies.filter { movie in
            guard matches(movie.title) else { return false }
            switch filter {
            case .all: return true
            case .missing: return movie.monitored && !movie.isAvailable
            case .available: return movie.isAvailable
            case .unmonitored: return !movie.monitored
            }
        }
    }

    private var filteredSeries: [ArrSeries] {
        series.filter { show in
            guard matches(show.title) else { return false }
            switch filter {
            case .all: return true
            case .missing: return show.monitored && !show.isComplete
            case .available: return (show.statistics?.episodeFileCount ?? 0) > 0
            case .unmonitored: return !show.monitored
            }
        }
    }

    private func matches(_ title: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || title.localizedCaseInsensitiveContains(text)
    }

    private func load(_ kind: ArrKind) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let client = try ArrClient(store: serverStore, kind: kind)
            switch kind {
            case .radarr:
                movies = try await client.movies().sorted { Self.sortKey($0.title) < Self.sortKey($1.title) }
            case .sonarr:
                series = try await client.seriesList().sorted { Self.sortKey($0.title) < Self.sortKey($1.title) }
            }
            loaded.insert(kind)
            error = nil
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Alphabetisch ohne führende Artikel, wie in Radarr/Sonarr.
    private static func sortKey(_ title: String) -> String {
        var t = title.lowercased()
        for prefix in ["the ", "der ", "die ", "das ", "a "] where t.hasPrefix(prefix) {
            t.removeFirst(prefix.count)
            break
        }
        return t
    }

    private func replace(movieId: Int, with updated: ArrMovie?) {
        guard let index = movies.firstIndex(where: { $0.id == movieId }) else { return }
        if let updated { movies[index] = updated } else { movies.remove(at: index) }
    }

    private func replace(seriesId: Int, with updated: ArrSeries?) {
        guard let index = series.firstIndex(where: { $0.id == seriesId }) else { return }
        if let updated { series[index] = updated } else { series.remove(at: index) }
    }
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all, missing, available, unmonitored
    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "Alle"
        case .missing: return "Fehlend"
        case .available: return "Vorhanden"
        case .unmonitored: return "Nicht überwacht"
        }
    }

    var symbol: String {
        switch self {
        case .all: return "square.stack"
        case .missing: return "clock"
        case .available: return "checkmark.circle"
        case .unmonitored: return "bookmark.slash"
        }
    }
}

// MARK: - Zeilen

private struct LibraryMovieRow: View {
    let movie: ArrMovie

    var body: some View {
        HStack(spacing: 12) {
            SeerrPoster(url: movie.posterURL)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(movie.title).font(.headline).lineLimit(2)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            LibraryStateIcon(monitored: movie.monitored, complete: movie.isAvailable,
                             partial: false)
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let year = movie.year, year > 0 { parts.append(String(year)) }
        if movie.isAvailable {
            if let quality = movie.movieFile?.quality?.name { parts.append(quality) }
            if let size = movie.sizeOnDisk, size > 0 { parts.append(Fmt.bytes(Double(size))) }
        } else {
            parts.append("Fehlt")
        }
        return parts.joined(separator: " · ")
    }
}

private struct LibrarySeriesRow: View {
    let series: ArrSeries

    var body: some View {
        HStack(spacing: 12) {
            SeerrPoster(url: series.posterURL)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(series.title).font(.headline).lineLimit(2)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            LibraryStateIcon(monitored: series.monitored, complete: series.isComplete,
                             partial: (series.statistics?.episodeFileCount ?? 0) > 0)
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let year = series.year, year > 0 { parts.append(String(year)) }
        if let episodes = series.episodeText { parts.append(episodes) }
        if let size = series.statistics?.sizeOnDisk, size > 0 { parts.append(Fmt.bytes(Double(size))) }
        return parts.joined(separator: " · ")
    }
}

struct LibraryStateIcon: View {
    let monitored: Bool
    let complete: Bool
    var partial = false

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .accessibilityLabel(label)
    }

    private var symbol: String {
        if complete { return "checkmark.circle.fill" }
        if !monitored { return "bookmark.slash" }
        return partial ? "circle.lefthalf.filled" : "clock"
    }

    private var color: Color {
        if complete { return .green }
        if !monitored { return .secondary }
        return partial ? .teal : .orange
    }

    private var label: String {
        if complete { return "Vorhanden" }
        if !monitored { return "Nicht überwacht" }
        return partial ? "Teilweise vorhanden" : "Fehlt"
    }
}
