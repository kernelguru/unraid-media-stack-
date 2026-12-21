import SwiftUI

/// Film aus Radarr bearbeiten: überwachen, Qualitätsprofil, Suche, Löschen.
struct LibraryMovieDetailView: View {
    @State var movie: ArrMovie
    /// Geänderter Film, oder nil nach dem Löschen.
    var onUpdate: (ArrMovie?) -> Void = { _ in }

    @Environment(ServerStore.self) private var serverStore
    @Environment(\.dismiss) private var dismiss
    @State private var profiles: [ArrQualityProfile] = []
    @State private var busy: String?
    @State private var notice: LibraryNotice?
    @State private var manualSearch: ArrManualSearch?
    @State private var confirmDelete = false

    var body: some View {
        Form {
            Group {
                Section {
                    LibraryHeader(posterURL: movie.posterURL, title: movie.title, lines: headerLines,
                                  monitored: movie.monitored, complete: movie.isAvailable)
                    if let overview = movie.overview, !overview.isEmpty {
                        Text(overview).font(.subheadline).foregroundStyle(.secondary).lineLimit(6)
                    }
                }

                if let notice {
                    Section { notice.view }
                }

                Section("Datei") {
                    if let file = movie.movieFile {
                        LabeledContent("Qualität", value: file.quality?.name ?? "–")
                        LabeledContent("Größe", value: Fmt.bytes((file.size ?? movie.sizeOnDisk).map { Double($0) }))
                        if let path = file.relativePath {
                            Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    } else {
                        Label("Noch keine Datei vorhanden", systemImage: "clock")
                            .foregroundStyle(.orange)
                    }
                }

                Section("Einstellungen") {
                    Toggle("Überwacht", isOn: Binding(get: { movie.monitored }, set: { value in
                        run("Speichern") { client in
                            movie = try await client.updateMovie(id: movie.id) { $0["monitored"] = value }
                            await reload()
                        }
                    }))
                    Picker("Qualitätsprofil", selection: Binding(get: { movie.qualityProfileId }, set: { value in
                        guard let value else { return }
                        run("Speichern") { client in
                            movie = try await client.updateMovie(id: movie.id) { $0["qualityProfileId"] = value }
                            await reload()
                        }
                    })) {
                        if profiles.isEmpty, let id = movie.qualityProfileId {
                            Text("Profil \(id)").tag(Optional(id))
                        }
                        ForEach(profiles) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                .disabled(busy != nil)

                Section("Suchen") {
                    actionButton("Automatisch suchen", systemImage: "magnifyingglass") { client in
                        try await client.command("MoviesSearch", ["movieIds": [movie.id]])
                        notice = .success("Radarr sucht jetzt automatisch nach „\(movie.title)“.")
                    }
                    Button {
                        if let client = try? ArrClient(store: serverStore, kind: .radarr) {
                            manualSearch = .movie(client, title: movie.title, movieId: movie.id)
                        }
                    } label: {
                        Label("Manuell suchen und auswählen", systemImage: "list.bullet.rectangle")
                    }
                    actionButton("Aktualisieren und Ordner scannen", systemImage: "arrow.clockwise") { client in
                        try await client.command("RefreshMovie", ["movieIds": [movie.id]])
                        notice = .success("Radarr aktualisiert die Daten und scannt den Ordner.")
                    }
                }
                .disabled(busy != nil)

                Section {
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Aus Radarr entfernen …", systemImage: "trash")
                    }
                    .disabled(busy != nil)
                }
            }
            .glassRows()
        }
        .appBackground()
        .navigationTitle(movie.title)
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .top) { LibraryBusyBadge(text: busy) }
        .confirmationDialog("„\(movie.title)“ entfernen?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Nur aus Radarr entfernen") { delete(files: false) }
            Button("Mit Dateien löschen", role: .destructive) { delete(files: true) }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Mit Dateien wird auch der Film auf der Platte gelöscht. Das lässt sich nicht rückgängig machen.")
        }
        .sheet(item: $manualSearch) { search in
            ArrReleaseSheet(search: search) { release in
                notice = .success("Download gestartet: \(release.title)")
            }
        }
        .refreshable { await reload() }
        .task {
            await reload()
            if let client = try? ArrClient(store: serverStore, kind: .radarr) {
                profiles = (try? await client.qualityProfiles()) ?? []
            }
        }
    }

    private var headerLines: [String] {
        var lines: [String] = []
        var first: [String] = ["Film"]
        if let year = movie.year, year > 0 { first.append(String(year)) }
        if let runtime = movie.runtime, runtime > 0 { first.append("\(runtime) Min.") }
        lines.append(first.joined(separator: " · "))
        if let status = movie.status { lines.append(LibraryText.movieStatus(status)) }
        return lines
    }

    private func reload() async {
        guard let client = try? ArrClient(store: serverStore, kind: .radarr) else { return }
        if let fresh = try? await client.movie(id: movie.id) {
            movie = fresh
            onUpdate(fresh)
        }
    }

    private func actionButton(_ title: String, systemImage: String,
                              _ action: @escaping (ArrClient) async throws -> Void) -> some View {
        Button { run(title, action) } label: { Label(title, systemImage: systemImage) }
    }

    private func run(_ title: String, _ action: @escaping (ArrClient) async throws -> Void) {
        Task {
            busy = title
            defer { busy = nil }
            do {
                let client = try ArrClient(store: serverStore, kind: .radarr)
                try await action(client)
            } catch {
                notice = .failure(error.localizedDescription)
            }
        }
    }

    private func delete(files: Bool) {
        run("Löschen") { client in
            try await client.deleteMovie(id: movie.id, deleteFiles: files)
            onUpdate(nil)
            dismiss()
        }
    }
}

// MARK: - Gemeinsame Bausteine der Bibliothek

enum LibraryNotice: Equatable {
    case success(String)
    case failure(String)

    @ViewBuilder var view: some View {
        switch self {
        case .success(let text):
            Label(text, systemImage: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.green)
        case .failure(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(.red)
        }
    }
}

struct LibraryHeader: View {
    let posterURL: URL?
    let title: String
    let lines: [String]
    let monitored: Bool
    let complete: Bool
    var partial = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            SeerrPoster(url: posterURL)
                .frame(width: 96)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title3.weight(.bold))
                ForEach(lines, id: \.self) { line in
                    Text(line).font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    LibraryStateIcon(monitored: monitored, complete: complete, partial: partial)
                    Text(complete ? "Vorhanden" : (monitored ? (partial ? "Teilweise vorhanden" : "Fehlt") : "Nicht überwacht"))
                        .font(.caption.weight(.semibold))
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct LibraryBusyBadge: View {
    let text: String?

    var body: some View {
        if let text {
            HStack(spacing: 8) {
                ProgressView()
                Text("\(text) …").font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassCapsule()
            .padding(.top, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

enum LibraryText {
    static func movieStatus(_ status: String) -> String {
        switch status {
        case "tba": return "Noch nicht angekündigt"
        case "announced": return "Angekündigt"
        case "inCinemas": return "Im Kino"
        case "released": return "Erschienen"
        case "deleted": return "Bei TMDB gelöscht"
        default: return status
        }
    }

    static func seriesStatus(_ status: String) -> String {
        switch status {
        case "continuing": return "Laufend"
        case "ended": return "Beendet"
        case "upcoming": return "Demnächst"
        case "deleted": return "Bei TVDB gelöscht"
        default: return status
        }
    }
}
