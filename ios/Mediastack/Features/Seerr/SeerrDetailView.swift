import SwiftUI

/// Detailseite mit Anfrage-Knopf. Bei Serien lassen sich Staffeln auswählen.
struct SeerrDetailView: View {
    let item: SeerrResult
    let client: SeerrClient
    var onRequested: () -> Void = {}

    @State private var movie: SeerrMovieDetails?
    @State private var tv: SeerrTvDetails?
    @State private var selectedSeasons: Set<Int> = []
    @State private var isRequesting = false
    @State private var requested = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let overview = (movie?.overview ?? tv?.overview ?? item.overview), !overview.isEmpty {
                    Text(overview)
                        .font(.body)
                }
                if let tv, status.canRequest, !requested {
                    seasonPicker(tv)
                }
                requestButton
                if let error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            .padding()
        }
        .appBackground()
        .navigationTitle(item.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadDetails() }
    }

    private var status: SeerrMediaStatus {
        if requested { return .pending }
        return movie?.mediaInfo?.status ?? tv?.mediaInfo?.status ?? item.status
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            SeerrPoster(url: item.posterURL)
                .frame(width: 120)
            VStack(alignment: .leading, spacing: 8) {
                Text(item.displayTitle)
                    .font(.title2.weight(.bold))
                Text(metadata)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                SeerrStatusBadge(status: status)
            }
        }
    }

    private var metadata: String {
        var parts: [String] = [item.mediaType == .tv ? "Serie" : "Film"]
        if let year = item.year { parts.append(year) }
        if let runtime = movie?.runtime, runtime > 0 { parts.append("\(runtime) Min.") }
        if let count = tv?.requestableSeasons.count, count > 0 {
            parts.append(count == 1 ? "1 Staffel" : "\(count) Staffeln")
        }
        if let vote = item.voteAverage, vote > 0 { parts.append(String(format: "★ %.1f", vote)) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func seasonPicker(_ tv: SeerrTvDetails) -> some View {
        let open = tv.requestableSeasons.filter { tv.status(ofSeason: $0.seasonNumber).canRequest }
        if !open.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Staffeln").font(.headline)
                    Spacer()
                    Button(selectedSeasons.count == open.count ? "Keine" : "Alle") {
                        selectedSeasons = selectedSeasons.count == open.count
                            ? [] : Set(open.map(\.seasonNumber))
                    }
                    .font(.subheadline)
                }
                ForEach(tv.requestableSeasons) { season in
                    let seasonStatus = tv.status(ofSeason: season.seasonNumber)
                    Toggle(isOn: binding(for: season.seasonNumber)) {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(season.name ?? "Staffel \(season.seasonNumber)")
                                if let episodes = season.episodeCount {
                                    Text("\(episodes) Folgen").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if !seasonStatus.canRequest {
                                SeerrStatusBadge(status: seasonStatus, compact: true)
                            }
                        }
                    }
                    .disabled(!seasonStatus.canRequest)
                }
            }
        }
    }

    private func binding(for season: Int) -> Binding<Bool> {
        Binding(
            get: { selectedSeasons.contains(season) },
            set: { on in
                if on { selectedSeasons.insert(season) } else { selectedSeasons.remove(season) }
            }
        )
    }

    @ViewBuilder
    private var requestButton: some View {
        if status.canRequest {
            Button {
                Task { await sendRequest() }
            } label: {
                HStack {
                    if isRequesting { ProgressView().tint(.white) }
                    Text(buttonTitle)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isRequesting || (item.mediaType == .tv && (tv == nil || selectedSeasons.isEmpty)))
        } else if requested {
            Label("Angefragt", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(.green)
        }
    }

    private var buttonTitle: String {
        guard item.mediaType == .tv else { return "Film anfragen" }
        switch selectedSeasons.count {
        case 0: return "Staffeln auswählen"
        case 1: return "1 Staffel anfragen"
        default: return "\(selectedSeasons.count) Staffeln anfragen"
        }
    }

    private func loadDetails() async {
        do {
            switch item.mediaType {
            case .movie:
                movie = try await client.movie(id: item.id)
            case .tv:
                let details = try await client.tv(id: item.id)
                tv = details
                // Vorauswahl: alle Staffeln, die noch fehlen.
                selectedSeasons = Set(details.requestableSeasons
                    .filter { details.status(ofSeason: $0.seasonNumber).canRequest }
                    .map(\.seasonNumber))
            case .person:
                break
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func sendRequest() async {
        isRequesting = true
        defer { isRequesting = false }
        do {
            switch item.mediaType {
            case .movie:
                try await client.requestMovie(tmdbId: item.id)
            case .tv:
                try await client.requestTv(tmdbId: item.id,
                                           tvdbId: tv?.externalIds?.tvdbId,
                                           seasons: .list(selectedSeasons.sorted()))
            case .person:
                return
            }
            error = nil
            requested = true
            onRequested()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
