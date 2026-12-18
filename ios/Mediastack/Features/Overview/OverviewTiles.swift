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
            HStack(alignment: .firstTextBaseline) {
                Label(title, systemImage: systemImage)
                    .font(.headline)
                    .foregroundStyle(tint)
                Spacer(minLength: 8)
                accessory
            }
            content
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

private struct StatusDot: View {
    var up: Bool?
    var body: some View {
        Circle()
            .fill(up == nil ? Color.gray : (up! ? Color.green : Color.red))
            .frame(width: 8, height: 8)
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
                TilePlaceholder(text: "\(serverName): \(msg)")
            case .loaded(let sessions) where sessions.isEmpty:
                TilePlaceholder(text: "Gerade wird nichts geschaut", systemImage: "moon.zzz")
            case .loaded(let sessions):
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(sessions) { StreamRow(session: $0) }
                }
            }
        }
    }
}

private struct StreamRow: View {
    var session: MediaSession

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: session.imageURL) { image in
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
                    Text(session.isTranscoding ? "Transcode" : "Direct Play")
                        .foregroundStyle(session.isTranscoding ? Color.orange : Color.green)
                    if let r = session.remaining, r > 0 {
                        Text("· noch \(Duration.seconds(r).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var who: String {
        [session.user, session.device ?? session.client].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - InfiniDysk

struct InfiniDyskTile: View {
    var load: OverviewLoad<InfiniDyskStatus>
    var online: Bool?
    var mountOK: Bool?
    var mountDetail: String?

    var body: some View {
        OverviewTile(title: "InfiniDysk", systemImage: "arrow.down.circle", tint: .blue) {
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
            if let job = load.value?.job { JobBadge(job: job) }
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
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }
}

private struct JobBadge: View {
    var job: OverviewJobState

    var body: some View {
        if job.running {
            CountBadge(text: "läuft: \(job.action ?? "Job")", tint: .blue)
        } else if let rc = job.rc {
            CountBadge(text: "\(job.action ?? "Job"): \(rc == 0 ? "ok" : "Fehler \(rc)")", tint: rc == 0 ? Color.green : Color.red)
        }
    }
}
