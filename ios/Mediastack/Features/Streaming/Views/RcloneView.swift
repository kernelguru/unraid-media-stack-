import SwiftUI

struct RcloneView: View {
    @Environment(MonitorStore.self) private var store

    var body: some View {
        // Navigation kommt von StreamingView
        Group {
            ScrollView {
                VStack(spacing: 16) {
                    if !store.config.rcloneEnabled {
                        ContentUnavailableView("rclone ist deaktiviert", systemImage: "pause.circle",
                                               description: Text("Aktiviere die Überwachung in den Einstellungen."))
                    } else {
                        if let error = store.rcloneError {
                            ErrorBanner(message: error)
                        }
                        if let s = store.rclone {
                            content(s)
                        } else if store.rcloneError == nil {
                            ProgressView("Lade rclone…").padding(.top, 60)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .screen("rclone", store: store)
        }
    }

    @ViewBuilder
    private func content(_ s: RcloneSnapshot) -> some View {
        statsCard(s)
        transfersCard(s)
        if !s.mounts.isEmpty || !s.vfs.isEmpty {
            mountsCard(s)
        }
        if !s.remotes.isEmpty {
            remotesCard(s)
        }
        systemCard(s)
        GlassCard {
            NavigationLink {
                CompletedTransfersView(items: s.completed)
            } label: {
                HStack {
                    CardHeader(title: "Abgeschlossene Transfers", systemImage: "checkmark.circle.fill", tint: .green,
                               trailing: "\(s.completed.count)")
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
                .foregroundStyle(.primary)
            }
        }
    }

    private func statsCard(_ s: RcloneSnapshot) -> some View {
        let st = s.stats
        return GlassCard(tint: Theme.rclone) {
            HStack {
                CardHeader(title: "Transfer-Statistik", systemImage: "speedometer", tint: Theme.rclone)
                StatusPill(state: store.rcloneState)
            }
            TileGrid {
                StatTile(title: "Geschwindigkeit", value: Fmt.speed(st.speed), systemImage: "speedometer", tint: Theme.rclone)
                StatTile(title: "Übertragen", value: Fmt.bytes(st.bytes),
                         subtitle: st.totalBytes > 0 ? "von \(Fmt.bytes(st.totalBytes))" : nil, systemImage: "arrow.down.doc.fill", tint: .blue)
                StatTile(title: "Dateien", value: "\(Fmt.number(st.transfers)) / \(Fmt.number(st.totalTransfers))",
                         systemImage: "doc.on.doc.fill", tint: .teal)
                StatTile(title: "Checks", value: "\(Fmt.number(st.checks)) / \(Fmt.number(st.totalChecks))",
                         systemImage: "checklist", tint: .mint)
                StatTile(title: "Fehler", value: Fmt.number(st.errors), subtitle: st.fatalError ? "fatal" : nil,
                         systemImage: "exclamationmark.triangle.fill", tint: st.errors > 0 ? .orange : .green)
                StatTile(title: "ETA", value: Fmt.duration(st.eta), systemImage: "hourglass", tint: .indigo)
            }
            if let p = st.progress, st.totalBytes > 0 {
                LabeledMeter(title: "Gesamtfortschritt", detail: Fmt.percent(p), fraction: p, tint: Theme.rclone)
            }
            HStack(spacing: 14) {
                Label("\(st.deletes) gelöscht", systemImage: "trash")
                Label("\(st.renames) umbenannt", systemImage: "pencil")
                Label("\(st.serverSideCopies + st.serverSideMoves) serverseitig", systemImage: "server.rack")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let err = st.lastError {
                ErrorBanner(message: "Letzter Fehler: \(err)", tint: .orange)
            }
        }
    }

    private func transfersCard(_ s: RcloneSnapshot) -> some View {
        GlassCard {
            CardHeader(title: "Aktive Transfers", systemImage: "arrow.left.arrow.right", tint: .teal,
                       trailing: "\(s.stats.transferring.count)")
            if s.stats.transferring.isEmpty {
                EmptyHint(text: "Keine laufenden Transfers", systemImage: "checkmark.circle")
            }
            ForEach(s.stats.transferring) { t in
                TransferRow(transfer: t, detailed: true)
                if t.id != s.stats.transferring.last?.id { Divider() }
            }
            if !s.stats.checking.isEmpty {
                Divider()
                Text("Wird geprüft").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(Array(s.stats.checking.prefix(10).enumerated()), id: \.offset) { _, name in
                    Label(name, systemImage: "magnifyingglass")
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    private func mountsCard(_ s: RcloneSnapshot) -> some View {
        GlassCard {
            CardHeader(title: "Mounts & VFS", systemImage: "externaldrive.fill.badge.wifi", tint: .blue)
            ForEach(s.mounts) { m in
                VStack(alignment: .leading, spacing: 3) {
                    Label(m.mountPoint, systemImage: "folder.fill")
                        .font(.subheadline.weight(.medium))
                    HStack {
                        Text(m.fs)
                        Spacer()
                        if let since = m.mountedOn { Text("seit \(Fmt.relative(since))") }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            if !s.mounts.isEmpty && !s.vfs.isEmpty { Divider() }
            ForEach(s.vfs) { v in
                VFSBlock(vfs: v)
                if v.id != s.vfs.last?.id { Divider() }
            }
        }
    }

    private func remotesCard(_ s: RcloneSnapshot) -> some View {
        GlassCard {
            CardHeader(title: "Remotes", systemImage: "cloud.fill", tint: .cyan, trailing: "\(s.remotes.count)")
            ForEach(s.remotes, id: \.self) { remote in
                NavigationLink {
                    RemoteDetailView(remote: remote)
                } label: {
                    HStack {
                        Label(remote, systemImage: "cloud")
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    .font(.subheadline)
                    .contentShape(Rectangle())
                    .foregroundStyle(.primary)
                }
            }
        }
    }

    private func systemCard(_ s: RcloneSnapshot) -> some View {
        GlassCard {
            CardHeader(title: "System", systemImage: "cpu", tint: .gray)
            VStack(spacing: 8) {
                InfoRow(label: "Version", value: (s.version?.version ?? "–") + (s.version?.isBeta == true ? " (Beta)" : ""), systemImage: "tag")
                if let platform = s.version?.platform, !platform.isEmpty {
                    InfoRow(label: "Plattform", value: platform, systemImage: "desktopcomputer")
                }
                if let go = s.version?.goVersion {
                    InfoRow(label: "Go", value: go, systemImage: "chevron.left.forwardslash.chevron.right")
                }
                InfoRow(label: "Laufzeit (Stats)", value: Fmt.duration(s.stats.elapsedTime), systemImage: "clock")
                InfoRow(label: "Bandbreitenlimit", value: s.bwlimit?.label ?? "–", systemImage: "gauge.with.dots.needle.33percent")
                InfoRow(label: "Laufende Jobs", value: "\(s.runningJobs)", systemImage: "gearshape.2")
                InfoRow(label: "Antwortzeit", value: Fmt.latency(s.latency), systemImage: "timer")
            }
            if let mem = s.memory {
                Divider()
                VStack(spacing: 8) {
                    InfoRow(label: "Heap in Benutzung", value: Fmt.bytes(mem.heapInuse), systemImage: "memorychip")
                    InfoRow(label: "Vom OS belegt", value: Fmt.bytes(mem.sys), systemImage: "memorychip.fill")
                    InfoRow(label: "Heap-Objekte", value: Fmt.number(mem.heapObjects), systemImage: "square.stack.3d.up")
                    InfoRow(label: "Insgesamt alloziert", value: Fmt.bytes(mem.totalAlloc), systemImage: "sum")
                }
            }
        }
    }
}

// MARK: - Rows

struct TransferRow: View {
    let transfer: RcloneTransfer
    var detailed = false

    private var route: String {
        [transfer.srcFs, transfer.dstFs].compactMap { $0 }.joined(separator: " → ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Fmt.fileName(transfer.name))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(Fmt.percent(transfer.progress))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            MeterBar(fraction: transfer.progress, tint: Theme.rclone, height: 6)
            HStack(spacing: 10) {
                Text("\(Fmt.bytes(transfer.bytes)) / \(Fmt.bytes(transfer.size))")
                Spacer()
                Text(Fmt.speed(transfer.speed))
                Text("ETA \(Fmt.duration(transfer.eta))")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            if detailed, !route.isEmpty {
                Text(route)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }
}

struct VFSBlock: View {
    let vfs: RcloneVFS

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(vfs.name, systemImage: "cylinder.split.1x2.fill").font(.subheadline.weight(.medium))
                Spacer()
                if let mode = vfs.cacheMode {
                    Text("Cache: \(mode)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.blue.opacity(0.15), in: Capsule())
                }
            }
            if vfs.hasDiskCache {
                if let fill = vfs.cacheFill, let max = vfs.cacheMaxSize {
                    LabeledMeter(title: "Disk-Cache", detail: "\(Fmt.bytes(vfs.cacheBytes)) / \(Fmt.bytes(max))", fraction: fill, tint: .blue)
                } else {
                    InfoRow(label: "Disk-Cache", value: Fmt.bytes(vfs.cacheBytes))
                }
                TileGrid(minimum: 100) {
                    StatTile(title: "Cache-Dateien", value: Fmt.number(vfs.cacheFiles), systemImage: "doc.fill", tint: .blue)
                    StatTile(title: "Uploads", value: "\(vfs.uploadsInProgress) / \(vfs.uploadsQueued)", subtitle: "aktiv / wartend",
                             systemImage: "icloud.and.arrow.up.fill", tint: .indigo)
                    StatTile(title: "Geöffnet", value: Fmt.number(vfs.inUse), systemImage: "lock.open.fill", tint: .teal)
                }
                if vfs.outOfSpace {
                    ErrorBanner(message: "Cache-Datenträger ist voll!")
                }
                if vfs.cacheErrored > 0 {
                    ErrorBanner(message: "\(vfs.cacheErrored) Dateien mit Fehlern im Cache", tint: .orange)
                }
            } else {
                InfoRow(label: "Geöffnete Dateien", value: Fmt.number(vfs.inUse))
            }
            InfoRow(label: "Metadaten-Cache", value: "\(Fmt.number(vfs.metaDirs)) Ordner · \(Fmt.number(vfs.metaFiles)) Dateien")
        }
    }
}

// MARK: - Detail screens

struct RemoteDetailView: View {
    @Environment(MonitorStore.self) private var store
    let remote: String
    @State private var about: RcloneAbout?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                GlassCard {
                    CardHeader(title: remote, systemImage: "cloud.fill", tint: .cyan)
                    if loading {
                        ProgressView("Frage Speicherplatz ab…").frame(maxWidth: .infinity)
                    }
                    if let error {
                        ErrorBanner(message: error, tint: .orange)
                    }
                    if let about {
                        if let fill = about.fill {
                            LabeledMeter(title: "Belegt", detail: "\(Fmt.bytes(about.used)) / \(Fmt.bytes(about.total))", fraction: fill, tint: .cyan)
                        }
                        TileGrid {
                            StatTile(title: "Gesamt", value: Fmt.bytes(about.total), systemImage: "externaldrive", tint: .cyan)
                            StatTile(title: "Belegt", value: Fmt.bytes(about.used), systemImage: "chart.pie.fill", tint: .blue)
                            StatTile(title: "Frei", value: Fmt.bytes(about.free), systemImage: "checkmark.circle", tint: .green)
                            if let trashed = about.trashed {
                                StatTile(title: "Papierkorb", value: Fmt.bytes(trashed), systemImage: "trash", tint: .orange)
                            }
                            if let objects = about.objects {
                                StatTile(title: "Objekte", value: Fmt.number(objects), systemImage: "doc.on.doc", tint: .indigo)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal)
        }
        .background { AppBackground() }
        .navigationTitle(remote)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            about = try await store.rcloneClient.about(remote: remote)
            error = nil
        } catch {
            self.error = "Speicherplatz nicht verfügbar: \(error.localizedDescription)"
        }
    }
}

struct CompletedTransfersView: View {
    let items: [RcloneCompleted]
    @State private var search = ""

    private var filtered: [RcloneCompleted] {
        let sorted = items.sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
        guard !search.isEmpty else { return sorted }
        return sorted.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            if filtered.isEmpty {
                EmptyHint(text: "Keine abgeschlossenen Transfers").listRowBackground(Color.clear)
            }
            ForEach(filtered) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top) {
                        Image(systemName: item.error != nil ? "xmark.circle.fill" : (item.checked ? "checkmark.shield.fill" : "checkmark.circle.fill"))
                            .foregroundStyle(item.error != nil ? Color.red : Color.green)
                        Text(item.name).font(.subheadline).lineLimit(2).truncationMode(.middle)
                    }
                    HStack(spacing: 8) {
                        Text(Fmt.bytes(item.size))
                        if let d = item.duration, d > 0 {
                            Text(Fmt.duration(d))
                            Text(Fmt.speed(item.bytes / d))
                        }
                        if item.checked { Text("geprüft") }
                        Spacer()
                        Text(Fmt.relative(item.completedAt))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if let error = item.error {
                        Text(error).font(.caption2).foregroundStyle(.red)
                    }
                }
                .listRowBackground(Color.clear.background(.ultraThinMaterial))
            }
        }
        .searchable(text: $search, prompt: "Dateiname")
        .scrollContentBackground(.hidden)
        .background { AppBackground() }
        .navigationTitle("Abgeschlossen")
        .navigationBarTitleDisplayMode(.inline)
    }
}
