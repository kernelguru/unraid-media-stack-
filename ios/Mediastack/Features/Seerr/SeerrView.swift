import SwiftUI

/// Tab "Anfragen": Trending, Suche und Anfrage-Knopf über Seerr.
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
        if case .search = model.mode { return "Suche" }
        return "Im Trend"
    }

    @ViewBuilder
    private func content(client: SeerrClient) -> some View {
        ScrollView {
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
            .foregroundStyle(.white)
            .background(color, in: Capsule())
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
