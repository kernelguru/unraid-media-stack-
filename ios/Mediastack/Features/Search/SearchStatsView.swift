import SwiftUI
import UIKit

// Statistik: Prowlarr-Indexer (Aufrufe, Grabs; über den Agent, ohne Login) und der
// Such-Wrapper (Stufen, deutsche Titel, Whisparr; /api/stats des Wrappers, Login wie Apps).

struct SearchWrapperStats: Decodable, Sendable {
    var tiers_on: Bool?
    var stats: [String: LossyNumber]?
    var tiers: [Tier]
    var apps: [AppRow]
    var kinds: [Kind]?
    var misses: [Miss]?
    var recent: [String]?

    struct Tier: Decodable, Sendable, Identifiable {
        var id: Int
        var name: String
        var tier: Int
        var asked: Int
        var found: Int
        var suppressed: Int
        var rss_skipped: Int
    }
    struct AppRow: Decodable, Sendable, Identifiable {
        var app: String
        var searches: Int
        var renamed: Int
        var umlaut_rescued: Int
        var researched: Int
        var id: String { app }
    }
    struct Kind: Decodable, Sendable, Identifiable {
        var group: String
        var kind: String
        var label: String
        var tried: Int
        var won: Int
        var id: String { group + kind }
    }
    struct Miss: Decodable, Sendable, Identifiable {
        var title: String
        var year: LossyString?
        var q: String?
        var t: Double
        var id: String { "\(title)-\(t)" }
    }

    func stat(_ key: String) -> Int { Int(stats?[key]?.value ?? 0) }
}

enum SearchWrapperError: LocalizedError {
    case noLogin, rejected, tooOld, http(Int)

    var errorDescription: String? {
        switch self {
        case .noLogin: return "Für die Such-Wrapper-Statistik im Tab Server mit dem Admin-Login anmelden."
        case .rejected: return "Der Such-Wrapper lehnt den Admin-Login ab."
        case .tooOld: return "Der Such-Wrapper ist zu alt für die App-Statistik. Bitte auf dem Server ein Update laufen lassen."
        case .http(let c): return "Such-Wrapper antwortet mit HTTP \(c)."
        }
    }
}

struct SearchWrapperClient {
    let baseURL: URL

    func stats() async throws -> SearchWrapperStats {
        guard let user = KeychainStore.get(AgentClient.userAccount),
              let pass = KeychainStore.get(AgentClient.passAccount) else { throw SearchWrapperError.noLogin }
        var req = URLRequest(url: baseURL.appending(path: "api/stats"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Basic " + Data("\(user):\(pass)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        let (data, response) = try await AppNetwork.shared.data(for: req)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return try JSONDecoder().decode(SearchWrapperStats.self, from: data)
        case 401: throw SearchWrapperError.rejected
        case 404: throw SearchWrapperError.tooOld
        case let c: throw SearchWrapperError.http(c)
        }
    }
}

// MARK: - Farben (feste Reihenfolge nach Indexer-ID, wie im Web-Dashboard)

enum IndexerPalette {
    private static let light = [0x257de0, 0xf47230, 0x00b894, 0xf2a600, 0xee7fac, 0x008a17, 0x6a4ce2, 0xec4647]
    private static let dark = [0x338ced, 0xe76624, 0x00a888, 0xd28e05, 0xe24d8b, 0x0aac23, 0x9887ef, 0xeb6263]
    static let other = Color(.systemGray3)

    static func color(slot: Int) -> Color {
        guard slot >= 0 && slot < light.count else { return other }
        let l = light[slot], d = dark[slot]
        return Color(UIColor { trait in
            let v = trait.userInterfaceStyle == .dark ? d : l
            return UIColor(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                           blue: CGFloat(v & 0xff) / 255, alpha: 1)
        })
    }

    /// Indexer-ID -> Farbplatz; Farbe hängt am Indexer, nicht am Rang.
    static func slots(_ ids: [Int]) -> [Int: Int] {
        Dictionary(uniqueKeysWithValues: Array(Set(ids)).sorted().enumerated().map { ($1, $0) })
    }
}

/// Waagerechter Balken aus Anteilen mit 2 pt Abstand zwischen den Stücken.
struct SegmentBar: View {
    struct Part: Identifiable { var id: String; var value: Double; var color: Color }
    var parts: [Part]

    var body: some View {
        let total = parts.reduce(0) { $0 + $1.value }
        GeometryReader { geo in
            let visible = parts.filter { $0.value > 0 }
            let gaps = CGFloat(max(visible.count - 1, 0)) * 2
            HStack(spacing: 2) {
                ForEach(visible) { p in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(p.color)
                        .frame(width: max((geo.size.width - gaps) * p.value / max(total, 1), 2))
                }
            }
        }
        .frame(height: 14)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .accessibilityHidden(true)   // die Tabelle darunter trägt dieselben Zahlen
    }
}

// MARK: - Ansicht

struct SearchStatsView: View {
    @Environment(ServerStore.self) private var serverStore
    @State private var days = 7
    @State private var prowlarr: IndexerStats?
    @State private var prowlarrError: String?
    @State private var wrapper: SearchWrapperStats?
    @State private var wrapperError: String?
    @State private var loaded = false

    private var hasWrapper: Bool { serverStore.app(named: "Such-Wrapper") != nil }

    var body: some View {
        List {
            Group {
                Section {
                    Picker("Zeitraum", selection: $days) {
                        Text("24 h").tag(1)
                        Text("7 Tage").tag(7)
                        Text("30 Tage").tag(30)
                    }
                    .pickerStyle(.segmented)
                    if let prowlarrError { ErrorBanner(message: prowlarrError) }
                    if let prowlarr { prowlarrContent(prowlarr) }
                } header: {
                    Text("Prowlarr-Indexer")
                } footer: {
                    Text("Aufrufe = Suchen + RSS-Abrufe. Grabs je 100 zeigt, wie oft ein Aufruf zu einem Download führt.")
                }
                if hasWrapper {
                    if let wrapperError {
                        Section("Such-Wrapper") { ErrorBanner(message: wrapperError) }
                    }
                    if let wrapper { wrapperSections(wrapper) }
                }
            }
            .glassRows()
        }
        .overlay { if !loaded { ProgressView() } }
        .appBackground()
        .navigationTitle(hasWrapper ? "Such-Statistik" : "Indexer-Statistik")
        .refreshable { await reload() }
        .task(id: days) { await reload() }
    }

    // MARK: Prowlarr

    @ViewBuilder private func prowlarrContent(_ s: IndexerStats) -> some View {
        let list = s.indexers.sorted { $0.calls > $1.calls }
        let slots = IndexerPalette.slots(s.indexers.map(\.stableID))
        if list.isEmpty {
            Text("Keine Aufrufe in diesem Zeitraum").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                barBlock("Aufrufe", total: list.reduce(0) { $0 + $1.calls }, parts: list.map {
                    .init(id: "c\($0.stableID)", value: Double($0.calls), color: IndexerPalette.color(slot: slots[$0.stableID] ?? 99))
                })
                barBlock("Grabs", total: list.reduce(0) { $0 + $1.grabs }, parts: list.map {
                    .init(id: "g\($0.stableID)", value: Double($0.grabs), color: IndexerPalette.color(slot: slots[$0.stableID] ?? 99))
                })
            }
            .padding(.vertical, 4)
            ForEach(list, id: \.stableID) { ix in
                HStack(alignment: .top, spacing: 10) {
                    Circle().fill(IndexerPalette.color(slot: slots[ix.stableID] ?? 99)).frame(width: 10, height: 10).padding(.top, 5)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(ix.name).font(.subheadline.weight(.semibold))
                            if s.tiers_on == true, let t = ix.tier { TierBadge(tier: t) }
                        }
                        Text("\(Fmt.number(ix.calls)) Aufrufe (\(Fmt.number(ix.queries)) Suchen, \(Fmt.number(ix.rss)) RSS)")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(["\(Fmt.number(ix.grabs)) Grabs", perHundred(ix), ix.failed > 0 ? "\(Fmt.number(ix.failed)) Fehler" : nil,
                              ix.avg_ms > 0 ? "Ø \(Int(ix.avg_ms)) ms" : nil].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(ix.failed > 0 ? Color.orange : Color.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func perHundred(_ ix: IndexerStats.Indexer) -> String? {
        guard ix.calls > 0 else { return nil }
        return String(format: "%.1f je 100", Double(ix.grabs) * 100 / Double(ix.calls)).replacingOccurrences(of: ".", with: ",")
    }

    private func barBlock(_ title: String, total: Int, parts: [SegmentBar.Part]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption.weight(.semibold))
                Spacer()
                Text(Fmt.number(total)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            SegmentBar(parts: parts)
        }
    }

    // MARK: Such-Wrapper

    @ViewBuilder private func wrapperSections(_ w: SearchWrapperStats) -> some View {
        Section("Such-Wrapper") {
            TileGrid(minimum: 130) {
                StatTile(title: "Suchen", value: Fmt.number(w.apps.reduce(0) { $0 + $1.searches }), systemImage: "magnifyingglass", tint: .blue)
                StatTile(title: "Deutsch umbenannt", value: Fmt.number(w.apps.reduce(0) { $0 + $1.renamed }), systemImage: "character.book.closed", tint: .teal)
                StatTile(title: "Per Umlaut gerettet", value: Fmt.number(w.apps.reduce(0) { $0 + $1.umlaut_rescued }), systemImage: "textformat.abc", tint: .green)
                StatTile(title: "Erneut gesucht", value: Fmt.number(w.apps.reduce(0) { $0 + $1.researched }), systemImage: "arrow.clockwise", tint: .orange)
                StatTile(title: "Eskaliert", value: Fmt.number(w.stat("escalated")), subtitle: "an Stufe 2/3", systemImage: "arrow.up.right", tint: .pink)
            }
            .padding(.vertical, 4)
        }
        Section {
            ForEach(w.tiers) { t in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(t.name).font(.subheadline.weight(.semibold))
                        if w.tiers_on == true { TierBadge(tier: t.tier) }
                    }
                    Text("gefragt \(Fmt.number(t.asked)) · mit Treffern \(Fmt.number(t.found)) · übersprungen \(Fmt.number(t.suppressed)) · RSS aus Speicher \(Fmt.number(t.rss_skipped))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Indexer-Stufen")
        } footer: {
            Text(w.tiers_on == true
                 ? "Stufe 1 wird immer gefragt, Stufe 2 nur ohne Treffer bei Stufe 1, Stufe 3 zuletzt. Stufen stellst du im Dashboard unter Einstellungen → Such-Wrapper ein."
                 : "Stufen sind aus: kein Indexer steht auf Stufe 1. Einstellen im Dashboard unter Einstellungen → Such-Wrapper.")
        }
        if !w.apps.isEmpty {
            Section("Je App") {
                ForEach(w.apps) { a in
                    LabeledContent(a.app.capitalized) {
                        Text("\(Fmt.number(a.searches)) Suchen · \(Fmt.number(a.renamed)) umbenannt · \(Fmt.number(a.umlaut_rescued)) Umlaut · \(Fmt.number(a.researched)) erneut")
                            .font(.caption).multilineTextAlignment(.trailing)
                    }
                }
            }
        }
        if w.stat("searches") > 0 || !(w.kinds ?? []).isEmpty {
            Section("Whisparr") {
                LabeledContent("Suchen", value: Fmt.number(w.stat("searches")))
                LabeledContent("Gerettet", value: Fmt.number(w.stat("rescued")))
                LabeledContent("Zusatzsuchen", value: Fmt.number(w.stat("extra")))
                if let kinds = w.kinds, !kinds.isEmpty {
                    DisclosureGroup("Was wirkt") {
                        ForEach(kinds) { k in
                            LabeledContent("\(k.group == "scene" ? "Szene" : "Film"): \(k.label)", value: "\(k.won) von \(k.tried)")
                                .font(.caption)
                        }
                    }
                }
                if let misses = w.misses, !misses.isEmpty {
                    DisclosureGroup("Ohne Treffer (\(misses.count))") {
                        ForEach(misses.prefix(40)) { m in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.title + (m.year?.value.map { " (\($0))" } ?? "")).font(.caption)
                                Text([m.q, Date(timeIntervalSince1970: m.t).formatted(date: .abbreviated, time: .shortened)]
                                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        if let recent = w.recent, !recent.isEmpty {
            Section("Zuletzt") {
                ForEach(Array(recent.suffix(25).reversed().enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(3)
                }
            }
        }
    }

    private func reload() async {
        let agent = serverStore.agent
        let wrapperURL = serverStore.app(named: "Such-Wrapper")?.baseURL
        async let p = agent?.indexerStats(days: days)
        async let w = wrapperURL.map { SearchWrapperClient(baseURL: $0) }?.stats()
        do {
            prowlarr = try await p
            prowlarrError = nil
        } catch {
            prowlarrError = error.localizedDescription
        }
        if wrapperURL != nil {
            do {
                wrapper = try await w
                wrapperError = nil
            } catch {
                wrapperError = AppNetwork.proxyErrorText(error) ?? error.localizedDescription
            }
        }
        loaded = true
    }
}

struct TierBadge: View {
    var tier: Int

    var body: some View {
        Text("Stufe \(tier)")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(tier == 1 ? Color.green : (tier == 3 ? Color.secondary : Color.blue))
            .background((tier == 1 ? Color.green : (tier == 3 ? Color.gray : Color.blue)).opacity(0.15), in: Capsule())
    }
}
