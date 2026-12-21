import SwiftUI

/// Auftrag für eine manuelle Suche: welcher Dienst, welcher Titel, welche Staffeln.
struct ArrManualSearch: Identifiable {
    let id = UUID()
    let client: ArrClient
    let title: String
    let targets: [Target]

    struct Target: Hashable, Identifiable {
        let label: String
        let target: ArrSearchTarget
        var id: ArrSearchTarget { target }
    }

    static func movie(_ client: ArrClient, title: String, movieId: Int) -> ArrManualSearch {
        ArrManualSearch(client: client, title: title,
                        targets: [Target(label: title, target: .movie(id: movieId))])
    }

    static func seasons(_ client: ArrClient, title: String, seriesId: Int, seasons: [Int]) -> ArrManualSearch {
        ArrManualSearch(client: client, title: title, targets: seasons.sorted().map {
            Target(label: $0 == 0 ? "Specials" : "Staffel \($0)", target: .season(seriesId: seriesId, season: $0))
        })
    }

    static func episode(_ client: ArrClient, title: String, seriesId: Int, episode: ArrEpisode) -> ArrManualSearch {
        ArrManualSearch(client: client, title: "\(title) \(episode.fullCode)", targets: [
            Target(label: episode.fullCode,
                   target: .episode(seriesId: seriesId, episodeId: episode.id, season: episode.seasonNumber))
        ])
    }
}

/// In-App-Fenster mit den Treffern der manuellen Suche. Ein Tipp auf einen Treffer
/// lädt genau diesen und ersetzt laufende Downloads des Titels.
struct ArrReleaseSheet: View {
    let search: ArrManualSearch
    var onGrabbed: (ArrRelease) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var selected: ArrSearchTarget?
    @State private var releases: [ArrRelease] = []
    @State private var isLoading = false
    @State private var error: String?
    @State private var sort: Sort = .recommended
    @State private var showRejected = false
    @State private var confirm: ArrRelease?
    @State private var grabbing: String?
    @State private var grabbed: ArrRelease?

    init(search: ArrManualSearch, onGrabbed: @escaping (ArrRelease) -> Void = { _ in }) {
        self.search = search
        self.onGrabbed = onGrabbed
        _selected = State(initialValue: search.targets.first?.target)
    }

    enum Sort: String, CaseIterable, Identifiable {
        case recommended = "Empfohlen"
        case size = "Größe"
        case age = "Alter"
        case seeders = "Seeder"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            List {
                if search.targets.count > 1 {
                    Picker("Staffel", selection: $selected) {
                        ForEach(search.targets) { Text($0.label).tag(Optional($0.target)) }
                    }
                    .glassRows()
                }
                if let grabbed {
                    Label("Download gestartet: \(grabbed.title)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.subheadline)
                        .glassRows()
                }
                if let error {
                    ErrorBanner(message: error)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                if isLoading {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("\(search.client.name) durchsucht die Indexer … das kann bis zu einer Minute dauern.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                    .glassRows()
                } else if visible.isEmpty && error == nil {
                    ContentUnavailableView("Keine Treffer", systemImage: "magnifyingglass",
                                           description: Text(hiddenCount > 0
                                               ? "\(hiddenCount) abgelehnte Treffer sind ausgeblendet."
                                               : "Die Indexer haben nichts gefunden."))
                }
                if !isLoading {
                    Section {
                        ForEach(visible) { release in
                            Button { confirm = release } label: {
                                ArrReleaseRow(release: release, isGrabbing: grabbing == release.id)
                            }
                            .buttonStyle(.plain)
                            .disabled(grabbing != nil)
                        }
                        .glassRows()
                    } header: {
                        if !visible.isEmpty {
                            Text(hiddenCount > 0 ? "\(visible.count) Treffer · \(hiddenCount) abgelehnt ausgeblendet"
                                                 : "\(visible.count) Treffer")
                        }
                    }
                }
            }
            .appBackground()
            .navigationTitle(search.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Schließen") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Sortierung", selection: $sort) {
                            ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Toggle("Abgelehnte zeigen", isOn: $showRejected)
                        Button {
                            Task { await load() }
                        } label: {
                            Label("Erneut suchen", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Label("Optionen", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
            }
            .confirmationDialog("Diesen Treffer laden?", isPresented: confirmBinding, titleVisibility: .visible,
                                presenting: confirm) { release in
                Button("Laden") { Task { await grab(release) } }
                Button("Abbrechen", role: .cancel) {}
            } message: { release in
                Text(confirmMessage(release))
            }
            .task(id: selected) { await load() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var confirmBinding: Binding<Bool> {
        Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })
    }

    private func confirmMessage(_ release: ArrRelease) -> String {
        var text = release.title
        if release.isRejected, let reasons = release.rejections?.map(\.text), !reasons.isEmpty {
            text += "\n\n\(search.client.name) würde ihn ablehnen: " + reasons.joined(separator: "; ")
        }
        text += "\n\nLaufende Downloads dieses Titels werden durch diesen ersetzt."
        return text
    }

    private var visible: [ArrRelease] {
        let list = showRejected ? releases : releases.filter { !$0.isRejected }
        switch sort {
        case .recommended: return list
        case .size: return list.sorted { ($0.size ?? 0) > ($1.size ?? 0) }
        case .age: return list.sorted { ($0.hoursOld ?? .infinity) < ($1.hoursOld ?? .infinity) }
        case .seeders: return list.sorted { ($0.seeders ?? -1) > ($1.seeders ?? -1) }
        }
    }

    private var hiddenCount: Int { showRejected ? 0 : releases.filter(\.isRejected).count }

    private func load() async {
        guard let target = selected ?? search.targets.first?.target else { return }
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let result = try await search.client.releases(for: target)
            guard !Task.isCancelled else { return }
            releases = result
            // Wenn nur abgelehnte Treffer kommen, diese gleich zeigen
            if !result.isEmpty && result.allSatisfy(\.isRejected) { showRejected = true }
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            releases = []
            self.error = error.localizedDescription
        }
    }

    private func grab(_ release: ArrRelease) async {
        guard let target = selected ?? search.targets.first?.target else { return }
        grabbing = release.id
        defer { grabbing = nil }
        do {
            try await search.client.grab(release, replacingQueueOf: target)
            error = nil
            grabbed = release
            onGrabbed(release)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ArrReleaseRow: View {
    let release: ArrRelease
    var isGrabbing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(release.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(3)
                    .foregroundStyle(release.isRejected ? .secondary : .primary)
                Spacer(minLength: 8)
                if isGrabbing {
                    ProgressView()
                } else {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(Color.accentColor)
                }
            }
            HStack(spacing: 6) {
                tag(release.quality?.name ?? "?", tint: .indigo)
                if let label = release.episodeLabel { tag(label, tint: .teal) }
                if let score = release.customFormatScore, score != 0 {
                    tag(score > 0 ? "+\(score)" : "\(score)", tint: score > 0 ? .green : .orange)
                }
                Spacer(minLength: 0)
                Text(Fmt.bytes(release.size.map { Double($0) }))
                    .font(.caption.monospacedDigit().weight(.semibold))
            }
            Text(details)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if release.isRejected, let reasons = release.rejections, !reasons.isEmpty {
                Text(reasons.map(\.text).joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var details: String {
        var parts: [String] = []
        if let indexer = release.indexer { parts.append(indexer) }
        if let age = release.ageText { parts.append(age) }
        if release.isTorrent {
            parts.append("\(release.seeders ?? 0)↑ \(release.leechers ?? 0)↓")
        } else if let proto = release.downloadProtocol, !proto.isEmpty {
            parts.append(proto.lowercased() == "usenet" ? "Usenet" : proto)
        }
        if let languages = release.languageText { parts.append(languages) }
        return parts.joined(separator: " · ")
    }

    private func tag(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: Capsule())
    }
}
