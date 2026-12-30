import SwiftUI

// MARK: - Gemeinsamer Kachel-Rahmen

struct OverviewTile<Accessory: View, Content: View>: View {
    var title: String
    var systemImage: String
    var tint: Color = .accentColor
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Kopf wie in InfiniStream: Symbol in getöntem Quadrat, Titel, rechts Zusatz
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 8)
                accessory
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .card(tint: tint)
        .accessibilityElement(children: .contain)
    }
}

private struct TilePlaceholder: View {
    var text: String
    var systemImage: String = "exclamationmark.triangle"
    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TileLoading: View {
    var body: some View {
        ProgressView().frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CountBadge: View {
    var text: String
    var tint: Color
    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(tint.opacity(0.15), in: Capsule())
            .foregroundStyle(tint)
    }
}

// MARK: - Dienste (status.json)

struct ServicesTile: View {
    var server: OverviewServerSnapshot

    private var allUp: Bool { !server.services.isEmpty && server.onlineCount == server.services.count }
    private let columns = [GridItem(.adaptive(minimum: 120), spacing: 8, alignment: .leading)]

    var body: some View {
        OverviewTile(title: "Dienste", systemImage: "server.rack", tint: allUp ? .green : .orange) {
            if !server.services.isEmpty {
                CountBadge(text: "\(server.onlineCount)/\(server.services.count) online", tint: allUp ? .green : .orange)
            }
        } content: {
            if server.services.isEmpty {
                TilePlaceholder(text: "Noch kein Status geladen", systemImage: "hourglass")
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach(server.services) { s in
                        HStack(spacing: 6) {
                            StatusDot(up: s.up)
                            Text(s.name).font(.subheadline).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(s.name) \(s.up ? "online" : "offline")")
                    }
                }
            }

            if let ok = server.mountOK {
                Divider()
                HStack(spacing: 6) {
                    Image(systemName: ok ? "externaldrive.fill.badge.checkmark" : "externaldrive.fill.badge.xmark")
                        .foregroundStyle(ok ? Color.green : Color.red)
                    Text(ok ? "rclone-Mount in Ordnung" : (server.mountDetail ?? "Mount gestört"))
                        .font(.subheadline)
                        .lineLimit(2)
                }
            }

            if let checked = server.checked {
                Text(server.isStale ? "Status veraltet, zuletzt geprüft \(checked, style: .relative)"
                                    : "Geprüft vor \(checked, style: .relative)")
                    .font(.caption)
                    .foregroundStyle(server.isStale ? Color.orange : Color.secondary)
            }
        }
    }
}

// MARK: - Streams (Jellyfin/Emby)

struct StreamsTile: View {
    var load: OverviewLoad<[MediaSession]>
    var notes: [String] = []
    var serverName: String

    var body: some View {
        OverviewTile(title: "Läuft gerade", systemImage: "play.tv", tint: .purple) {
            if let sessions = load.value {
                CountBadge(text: sessions.isEmpty ? "nichts" : "\(sessions.count)", tint: .purple)
            }
        } content: {
            switch load {
            case .idle, .loading:
                TileLoading()
            case .failed(let msg):
                TilePlaceholder(text: msg.contains(":") ? msg : "\(serverName.isEmpty ? "Mediaserver" : serverName): \(msg)")
            case .loaded(let sessions) where sessions.isEmpty:
                TilePlaceholder(text: "Gerade wird nichts geschaut", systemImage: "moon.zzz")
                notesView
            case .loaded(let sessions):
                let several = Set(sessions.compactMap(\.server)).count > 1 || serverName.contains("+")
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(sessions) { StreamRow(session: $0, showServer: several) }
                }
                notesView
            }
        }
    }
}

extension StreamsTile {
    @ViewBuilder fileprivate var notesView: some View {
        ForEach(notes, id: \.self) { note in
            Label(note, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}

private struct StreamRow: View {
    var session: MediaSession
    var showServer = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            NetImage(url: session.imageURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: session.itemType == "Episode" ? "tv" : "film")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.tertiarySystemFill))
            }
            .frame(width: 40, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(session.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if session.isPaused {
                        Image(systemName: "pause.fill").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let sub = session.subtitle {
                    Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(who).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let p = session.progress {
                    ProgressView(value: p).tint(session.isPaused ? Color.gray : Color.purple)
                }
                HStack(spacing: 6) {
                    if showServer, let server = session.server {
                        Text(server)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                    }
                    Text(session.method.label)
                        .foregroundStyle(session.method.tint)
                    if let r = session.remaining, r > 0 {
                        Text("· noch \(Duration.seconds(r).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption2)
                if let detail = session.detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var who: String {
        [session.user, session.device ?? session.client].compactMap { $0 }.joined(separator: " · ")
    }
}

extension PlaybackMethod {
    var tint: Color {
        switch self {
        case .directPlay: return .green
        case .directStream: return .teal
        case .transcode: return .orange
        }
    }
}

// MARK: - InfiniDysk

struct InfiniDyskTile: View {
    var load: OverviewLoad<InfiniDyskStatus>
    var online: Bool?
    var mountOK: Bool?
    var mountDetail: String?

    var body: some View {
        OverviewTile(title: "InfiniDysk", systemImage: "tray.full.fill", tint: .indigo) {
            HStack(spacing: 6) {
                StatusDot(up: online)
                Text(online == true ? "online" : (online == false ? "offline" : "unbekannt"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        } content: {
            switch load {
            case .idle, .loading:
                TileLoading()
            case .failed(let msg):
                TilePlaceholder(text: msg)
            case .loaded(let st):
                content(st)
            }
        }
    }

    @ViewBuilder
    private func content(_ st: InfiniDyskStatus) -> some View {
        if st.paused {
            Label("Warteschlange pausiert", systemImage: "pause.circle").font(.subheadline).foregroundStyle(.orange)
        }
        if st.queue.isEmpty {
            TilePlaceholder(text: "Warteschlange leer", systemImage: "checkmark.circle")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(st.queue.prefix(3)) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).font(.subheadline).lineLimit(1).truncationMode(.middle)
                        if let p = item.progress { ProgressView(value: p) }
                        Text([item.status, item.category, item.timeLeft].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if st.queue.count > 3 {
                    Text("+ \(st.queue.count - 3) weitere").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        if !st.history.isEmpty {
            Divider()
            Text("Zuletzt").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(st.history.prefix(3)) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: item.failed ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(item.failed ? Color.red : Color.green)
                            .font(.caption)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name).font(.caption).lineLimit(1).truncationMode(.middle)
                            if let msg = item.failMessage, item.failed {
                                Text(msg).font(.caption2).foregroundStyle(.red).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        if let d = item.completed {
                            Text(d, style: .relative).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Log (mediastack-agent)

struct LogTile: View {
    var load: OverviewLoad<OverviewLogSnapshot>
    var needsLogin: Bool

    var body: some View {
        OverviewTile(title: "Letzte Log-Einträge", systemImage: "text.alignleft", tint: .teal) {
            if let job = load.value?.job { OverviewJobBadge(job: job) }
        } content: {
            switch load {
            case .idle, .loading:
                TileLoading()
            case .failed(let msg):
                TilePlaceholder(text: msg, systemImage: needsLogin ? "lock" : "exclamationmark.triangle")
            case .loaded(let snap) where snap.lines.isEmpty:
                TilePlaceholder(text: "Noch kein Log vorhanden", systemImage: "doc")
            case .loaded(let snap):
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(snap.lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.caption2, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }
}

private struct OverviewJobBadge: View {
    var job: OverviewJobState

    var body: some View {
        if job.running {
            CountBadge(text: "läuft: \(job.action ?? "Job")", tint: .blue)
        } else if let rc = job.rc {
            CountBadge(text: "\(job.action ?? "Job"): \(rc == 0 ? "ok" : "Fehler \(rc)")", tint: rc == 0 ? Color.green : Color.red)
        }
    }
}

// MARK: - InfiniDysk 2.x live (Durchsatz, Provider, Lesevorgänge)

struct InfiniDyskLiveTile: View {
    var load: OverviewLoad<InfiniDyskLive>
    var updated: Date?
    /// Lesedurchsatz der letzten Minuten aus dem Live-Verlauf
    var sparkline: [MetricPoint] = []

    var body: some View {
        OverviewTile(title: "InfiniDysk live", systemImage: "gauge.with.dots.needle.67percent", tint: Theme.infini) {
            if let updated {
                HStack(spacing: 4) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(updated, format: .dateTime.hour().minute().second())
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        } content: {
            switch load {
            case .idle, .loading:
                TileLoading()
            case .failed(let msg):
                TilePlaceholder(text: msg)
            case .loaded(let live):
                content(live)
            }
        }
    }

    @ViewBuilder
    private func content(_ live: InfiniDyskLive) -> some View {
        TileGrid {
            StatTile(title: "Wiedergabe", value: OverviewFormat.rate(live.readBps),
                     subtitle: "\(live.reads.count) Lesevorgänge", systemImage: "play.circle.fill", tint: Theme.read)
            StatTile(title: "Von Providern", value: OverviewFormat.rate(live.fetchBps),
                     subtitle: "\(live.activeConnections)/\(live.maxConnections) Verbindungen",
                     systemImage: "antenna.radiowaves.left.and.right", tint: Theme.fetch)
        }
        if sparkline.count >= 2 {
            Sparkline(points: sparkline, tint: Theme.read)
        }
        HStack(alignment: .top, spacing: 12) {
            LiveFigure(title: "Abrufe/min", value: "\(live.requestsMinute)", systemImage: "arrow.down.doc", small: true)
            LiveFigure(title: "Verbindungen", value: "\(live.activeConnections)/\(live.maxConnections)",
                       systemImage: "point.3.connected.trianglepath.dotted", small: true)
            LiveFigure(title: "Fehler/min", value: "\(live.failuresMinute)", systemImage: "exclamationmark.triangle",
                       small: true, tint: live.failuresMinute > 0 ? .red : nil)
        }
        Text("\(live.requestsMinute) Abrufe und \(OverviewFormat.bytes(live.readMinute)) gelesen in der letzten Minute"
             + (live.budgetWaiters > 0 ? " · \(live.budgetWaiters) warten auf Puffer" : "")
             + (live.imports > 0 ? " · \(live.imports) Import(e)" : ""))
            .font(.caption2).foregroundStyle(.secondary)

        if !live.providers.isEmpty {
            Divider()
            Text("Provider").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(live.providers) { LiveProviderRow(provider: $0) }
            }
        }

        Divider()
        Text("Aktive Lesevorgänge").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        if live.reads.isEmpty {
            TilePlaceholder(text: "Gerade liest niemand", systemImage: "moon.zzz")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(live.reads.sorted { $0.bps > $1.bps }.prefix(5)) { LiveReadRow(read: $0) }
                if live.reads.count > 5 {
                    Text("+ \(live.reads.count - 5) weitere").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct LiveFigure: View {
    var title: String
    var value: String
    var systemImage: String
    var small = false
    var tint: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: systemImage)
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            Text(value)
                .font((small ? Font.body : Font.title3).weight(.semibold).monospacedDigit())
                .foregroundStyle(tint ?? .primary)
                .contentTransition(.numericText())
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct LiveProviderRow: View {
    var provider: InfiniDyskLiveProvider

    private var stateText: (String, Color)? {
        if provider.pausedFor != nil { return ("pausiert", .orange) }
        switch provider.state {
        case .connected?: return ("verbunden", .green)
        case .waiting?: return ("bereit", .secondary)
        case .paused?: return ("pausiert", .orange)
        case .failing?: return ("Fehler", .red)
        case .loginRejected?: return ("Login abgelehnt", .red)
        case nil: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(provider.name).font(.subheadline.weight(.medium)).lineLimit(1)
                if let s = stateText { CountBadge(text: s.0, tint: s.1) }
                Spacer(minLength: 4)
                Text(OverviewFormat.rate(provider.bps))
                    .font(.subheadline.monospacedDigit())
                    .contentTransition(.numericText())
            }
            if provider.maxConnections > 0 {
                ProgressView(value: Double(min(provider.active, provider.maxConnections)),
                             total: Double(provider.maxConnections))
                    .tint(provider.active >= provider.maxConnections ? .orange : .teal)
            }
            HStack(spacing: 10) {
                Text("Verbindungen \(provider.active)/\(provider.maxConnections)"
                     + (provider.open > provider.active ? " · \(provider.open) offen" : "")
                     + (provider.connecting > 0 ? " · \(provider.connecting) bauen auf" : "")
                     + (provider.active == 0 && provider.bps > 0 ? " · lädt" : ""))
                Spacer(minLength: 4)
                Text("Fehler/min \(provider.failuresMinute)")
                    .foregroundStyle(provider.failuresMinute > 0 ? Color.red : Color.secondary)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            if let err = provider.stateError {
                Text(err).font(.caption2).foregroundStyle(.red).lineLimit(2)
            } else if let paused = provider.pausedFor {
                Text("Pause noch \(Int(paused.rounded())) s nach zu vielen Fehlern")
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct LiveReadRow: View {
    var read: InfiniDyskLiveRead

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(read.name).font(.subheadline).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(OverviewFormat.rate(read.bps))
                    .font(.caption.monospacedDigit())
                    .contentTransition(.numericText())
            }
            if let p = read.progress { ProgressView(value: p) }
            HStack(spacing: 6) {
                Text([read.client.isEmpty ? nil : read.client,
                      read.delivery.isEmpty ? nil : read.delivery.uppercased(),
                      read.sources.isEmpty ? nil : read.sources.joined(separator: ", ")]
                        .compactMap { $0 }.joined(separator: " · "))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let w = read.waiting, w >= 1 {
                    Label("wartet \(Int(w)) s", systemImage: "hourglass").foregroundStyle(.orange)
                } else if read.stalls > 0 {
                    Text("\(read.stalls)× gestockt")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
