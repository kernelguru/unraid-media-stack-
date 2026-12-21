import Foundation
import Observation

/// Zustand für Trending, Genres und Suche, mit Nachladen beim Scrollen.
@Observable @MainActor
final class SeerrDiscoverModel {
    private(set) var items: [SeerrResult] = []
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var mode: Mode = .trending

    enum Mode: Equatable {
        case trending
        case discover(SeerrDiscoverFilter)
        case search(String)
    }

    /// Was ohne Suchtext gezeigt wird: Trending oder Filme/Serien nach Genre.
    private(set) var browse: Mode = .trending
    /// Genres je Typ, beim ersten Bedarf geladen.
    private(set) var genres: [SeerrMediaType: [SeerrGenre]] = [:]

    private var client: SeerrClient?
    private var page = 0
    private var totalPages = 1
    private var searchTask: Task<Void, Never>?
    private var generation = 0

    func configure(_ client: SeerrClient) {
        self.client = client
    }

    var hasMore: Bool { page < totalPages }

    func reload() async {
        generation += 1      // laufende Ladevorgänge der alten Liste verwerfen
        isLoading = false
        page = 0
        totalPages = 1
        items = []
        await loadMore()
    }

    /// Wird von der Suchleiste bei jedem Tastendruck aufgerufen (entprellt).
    func queryChanged(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let newMode: Mode = trimmed.isEmpty ? browse : .search(trimmed)
        searchTask?.cancel()
        guard newMode != mode else { return }
        searchTask = Task {
            if case .search = newMode {
                try? await Task.sleep(for: .milliseconds(350))
            }
            guard !Task.isCancelled else { return }
            mode = newMode
            await reload()
        }
    }

    /// Wechsel zwischen Trend, Filmen und Serien bzw. Genre und Sortierung.
    func setBrowse(_ newBrowse: Mode) {
        guard newBrowse != browse else { return }
        browse = newBrowse
        if case .search = mode { return }   // greift, sobald die Suche leer ist
        searchTask?.cancel()
        mode = newBrowse
        Task { await reload() }
    }

    func loadGenres(for type: SeerrMediaType) async {
        guard genres[type] == nil, let client else { return }
        let list = (try? await client.genres(for: type)) ?? []
        genres[type] = list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func loadMoreIfNeeded(current item: SeerrResult) async {
        guard item.listID == items.last?.listID else { return }
        await loadMore()
    }

    private func loadMore() async {
        guard let client, !isLoading, hasMore else { return }
        let requestedGeneration = generation
        let requestedMode = mode
        isLoading = true
        defer { if requestedGeneration == generation { isLoading = false } }
        do {
            let next = page + 1
            let result: SeerrPage<SeerrResult>
            switch requestedMode {
            case .trending: result = try await client.trending(page: next)
            case .discover(let filter): result = try await client.discover(filter, page: next)
            case .search(let text): result = try await client.search(text, page: next)
            }
            guard requestedGeneration == generation else { return }  // Liste wurde inzwischen neu geladen
            page = result.page
            totalPages = result.totalPages
            let known = Set(items.map(\.listID))
            items += result.results.filter { $0.mediaType != .person && !known.contains($0.listID) }
            error = nil
        } catch is CancellationError {
        } catch {
            guard requestedGeneration == generation, (error as? URLError)?.code != .cancelled else { return }
            self.error = error.localizedDescription
        }
    }

    /// Nach einer Anfrage den Status in der Liste aktualisieren, ohne neu zu laden.
    func markRequested(_ item: SeerrResult) {
        guard let index = items.firstIndex(where: { $0.listID == item.listID }) else { return }
        let old = items[index]
        let info = SeerrMediaInfo(id: old.mediaInfo?.id, tmdbId: old.id, tvdbId: old.mediaInfo?.tvdbId,
                                  status: .pending, seasons: old.mediaInfo?.seasons)
        items[index] = SeerrResult(id: old.id, mediaType: old.mediaType, title: old.title, name: old.name,
                                   posterPath: old.posterPath, backdropPath: old.backdropPath,
                                   profilePath: old.profilePath, overview: old.overview,
                                   releaseDate: old.releaseDate, firstAirDate: old.firstAirDate,
                                   voteAverage: old.voteAverage, mediaInfo: info)
    }
}
