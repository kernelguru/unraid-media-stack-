import SwiftUI

/// Tab "Anfragen": Trending, Filme/Serien nach Genre, Suche und Anfrage-Knopf über Seerr.
struct SeerrView: View {
    @Environment(ServerStore.self) private var serverStore
    @State private var model = SeerrDiscoverModel()
    @State private var query = ""

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 12)]

    var body: some View {
        NavigationStack {
            Group {
                if let endpoint = serverStore.endpoint(named: "Seerr") {
                    content(client: SeerrClient(endpoint: endpoint))
                } else {
                    ContentUnavailableView("Seerr nicht gefunden",
                                           systemImage: "film.stack",
                                           description: Text("Das Dashboard meldet keinen Seerr-Dienst."))
                }
            }
            .appBackground()
            .navigationTitle(title)
            .toolbar {
                if serverStore.app(named: "Plex") != nil && PlexAccount.isLoggedIn {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink {
                            PlexWatchlistView()
                        } label: {
                            Label("Plex-Watchlist", systemImage: "bookmark")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SeerrRequestsView()
                    } label: {
                        Label("Meine Anfragen", systemImage: "tray.full")
                    }
                }
            }
        }
    }

    private var title: String {
        switch model.mode {
        case .search: return "Suche"
        case .trending: return "Im Trend"
        case .discover(let filter):
            return filter.genre?.name ?? (filter.type == .tv ? "Serien" : "Filme")
        }
    }

    private var isSearching: Bool {
        if case .search = model.mode { return true }
        return false
    }

    @ViewBuilder
    private func content(client: SeerrClient) -> some View {
        ScrollView {
            if !isSearching {
                SeerrFilterBar(model: model)
                    .padding(.bottom, 4)
            }
            if let error = model.error, model.items.isEmpty {
                ContentUnavailableView {
                    Label("Seerr nicht erreichbar", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Erneut versuchen") { Task { await model.reload() } }
                }
                .padding(.top, 40)
            } else if model.items.isEmpty && !model.isLoading, case .search(let text) = model.mode {
                ContentUnavailableView.search(text: text)
                    .padding(.top, 40)
            } else {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(model.items, id: \.listID) { item in
                        NavigationLink(value: item) {
                            SeerrPosterCell(item: item)
                        }
                        .buttonStyle(.plain)
                        .task { await model.loadMoreIfNeeded(current: item) }
                    }
                }
                .padding(.horizontal)
                if model.isLoading {
                    ProgressView().padding()
                }
            }
        }
        .searchable(text: $query, prompt: "Filme und Serien suchen")
        .onChange(of: query) { _, text in model.queryChanged(text) }
        .refreshable { await model.reload() }
        .navigationDestination(for: SeerrResult.self) { item in
            SeerrDetailView(item: item, client: client) { model.markRequested(item) }
        }
        .task {
            model.configure(client)
            if model.items.isEmpty { await model.reload() }
        }
    }
}

/// Auswahl Trend / Filme / Serien, darunter Sortierung und Genres als Glas-Chips.
private struct SeerrFilterBar: View {
    let model: SeerrDiscoverModel

    private enum Kind: Hashable { case trending, movie, tv }

    private var filter: SeerrDiscoverFilter? {
        if case .discover(let filter) = model.browse { return filter }
        return nil
    }

    private var kind: Binding<Kind> {
        Binding {
            switch filter?.type {
            case .movie?: return .movie
            case .tv?: return .tv
            default: return .trending
            }
        } set: { newKind in
            switch newKind {
            case .trending: model.setBrowse(.trending)
            case .movie: model.setBrowse(.discover(SeerrDiscoverFilter(type: .movie, sort: filter?.sort ?? .popular)))
            case .tv: model.setBrowse(.discover(SeerrDiscoverFilter(type: .tv, sort: filter?.sort ?? .popular)))
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Auswahl", selection: kind) {
                Text("Im Trend").tag(Kind.trending)
                Text("Filme").tag(Kind.movie)
                Text("Serien").tag(Kind.tv)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            if let filter {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Menu {
                            Picker("Sortierung", selection: Binding(
                                get: { filter.sort },
                                set: { sort in
                                    var next = filter
                                    next.sort = sort
                                    model.setBrowse(.discover(next))
                                })) {
                                ForEach(SeerrDiscoverSort.allCases) { sort in
                                    Label(sort.label, systemImage: sort.systemImage).tag(sort)
                                }
                            }
                        } label: {
                            Label(filter.sort.label, systemImage: "arrow.up.arrow.down")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .glassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)

                        GlassChip(title: "Alle Genres", selected: filter.genre == nil) {
                            select(nil, in: filter)
                        }
                        ForEach(model.genres[filter.type] ?? []) { genre in
                            GlassChip(title: genre.name, selected: filter.genre?.id == genre.id) {
                                select(genre, in: filter)
                            }
                        }
                        if model.genres[filter.type] == nil {
                            ProgressView().padding(.horizontal, 8)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 2)
                }
                .task(id: filter.type) { await model.loadGenres(for: filter.type) }
            }
        }
    }

    private func select(_ genre: SeerrGenre?, in filter: SeerrDiscoverFilter) {
        var next = filter
        next.genre = genre
        model.setBrowse(.discover(next))
    }
}

struct SeerrPosterCell: View {
    let item: SeerrResult

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SeerrPoster(url: item.posterURL)
                .overlay(alignment: .topTrailing) {
                    SeerrStatusBadge(status: item.status, compact: true)
                        .padding(6)
                }
            Text(item.displayTitle)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
            Text([item.mediaType == .tv ? "Serie" : "Film", item.year].compactMap { $0 }.joined(separator: " · "))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct SeerrPoster: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                    .overlay { Image(systemName: "film").foregroundStyle(.secondary) }
            }
        }
        .aspectRatio(2 / 3, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct SeerrStatusBadge: View {
    let status: SeerrMediaStatus
    var compact = false

    var body: some View {
        if status != .unknown && status != .deleted {
            Group {
                if compact {
                    Image(systemName: symbol)
                        .font(.caption.weight(.bold))
                        .padding(5)
                } else {
                    Label(status.label, systemImage: symbol)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
            }
            .foregroundStyle(color)
            .glassCapsule()
            .accessibilityLabel(status.label)
        }
    }

    private var symbol: String {
        switch status {
        case .available: return "checkmark"
        case .partiallyAvailable: return "circle.lefthalf.filled"
        case .processing: return "arrow.down"
        default: return "clock"
        }
    }

    private var color: Color {
        switch status {
        case .available: return .green
        case .partiallyAvailable: return .teal
        case .processing: return .indigo
        default: return .orange
        }
    }
}
