import SwiftUI

/// Liste der letzten Anfragen mit Status. Mit dem API-Key (Admin) sind das alle
/// Anfragen auf dem Server, nicht nur die eigenen.
struct SeerrRequestsView: View {
    @Environment(ServerStore.self) private var serverStore
    @State private var rows: [Row] = []
    @State private var error: String?
    @State private var isLoading = false

    struct Row: Identifiable {
        let request: SeerrRequest
        let title: String
        let posterURL: URL?
        var id: Int { request.id }
    }

    var body: some View {
        List {
            Group {
                if let error {
                    Text(error).foregroundStyle(.red)
                }
                ForEach(rows) { row in
                    HStack(spacing: 12) {
                        SeerrPoster(url: row.posterURL)
                            .frame(width: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.title).font(.headline).lineLimit(2)
                            Text(subtitle(row.request))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        SeerrStatusBadge(status: row.request.media.status ?? .unknown, compact: true)
                    }
                }
            }
            .glassRows()
        }
        .overlay {
            if isLoading && rows.isEmpty { ProgressView() }
            else if !isLoading && rows.isEmpty && error == nil {
                ContentUnavailableView("Keine Anfragen", systemImage: "tray")
            }
        }
        .appBackground()
        .navigationTitle("Anfragen")
        .refreshable { await load() }
        .task { if rows.isEmpty { await load() } }
    }

    private func subtitle(_ request: SeerrRequest) -> String {
        var parts = [request.status.label]
        if let seasons = request.seasons, !seasons.isEmpty {
            parts.append("Staffel " + seasons.map { String($0.seasonNumber) }.joined(separator: ", "))
        }
        if let name = request.requestedBy?.displayName { parts.append(name) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        guard let endpoint = serverStore.endpoint(named: "Seerr") else {
            error = "Das Dashboard meldet keinen Seerr-Dienst."
            return
        }
        let client = SeerrClient(endpoint: endpoint)
        isLoading = true
        defer { isLoading = false }
        do {
            let list = try await client.requests(take: 30)
            // Die Anfrage-Liste enthält nur TMDB-IDs; Titel und Poster holen wir parallel nach.
            rows = await withTaskGroup(of: (Int, Row).self) { group in
                for (index, request) in list.results.enumerated() {
                    group.addTask {
                        (index, await Self.row(for: request, client: client))
                    }
                }
                var result: [(Int, Row)] = []
                for await entry in group { result.append(entry) }
                return result.sorted { $0.0 < $1.0 }.map(\.1)
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private static func row(for request: SeerrRequest, client: SeerrClient) async -> Row {
        let tmdbId = request.media.tmdbId ?? 0
        let isTv = (request.type ?? request.media.mediaType) == .tv
        if isTv, let tv = try? await client.tv(id: tmdbId) {
            return Row(request: request, title: tv.name, posterURL: SeerrImage.url(tv.posterPath, size: "w185"))
        }
        if !isTv, let movie = try? await client.movie(id: tmdbId) {
            return Row(request: request, title: movie.title, posterURL: SeerrImage.url(movie.posterPath, size: "w185"))
        }
        return Row(request: request, title: "TMDB \(tmdbId)", posterURL: nil)
    }
}
