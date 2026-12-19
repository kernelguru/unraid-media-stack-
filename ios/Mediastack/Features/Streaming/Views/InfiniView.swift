import Charts
import SwiftUI

struct InfiniView: View {
    @Environment(MonitorStore.self) private var store

    var body: some View {
        // Navigation kommt von StreamingView
        Group {
            ScrollView {
                VStack(spacing: 16) {
                    if !store.config.infiniEnabled {
                        ContentUnavailableView("InfiniDysk nicht gefunden", systemImage: "externaldrive.badge.questionmark",
                                               description: Text(store.settings.autoConfigure
                                                   ? "InfiniDysk steht nicht in apps.json des Dashboards. Ziehe in der Übersicht nach unten, um neu zu laden."
                                                   : "Aktiviere die Überwachung in den Streaming-Einstellungen (Zahnrad)."))
                    } else {
                        if let error = store.infiniError {
                            ErrorBanner(message: error)
                        }
                        if let v1 = store.infiniV1 {
                            InfiniV1Content(s: v1)
                        } else if let s = store.infini {
                            content(s)
                        } else if store.infiniError == nil {
                            ProgressView("Lade InfiniDysk…").padding(.top, 60)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .screen("InfiniDysk", store: store)
        }
    }

    @ViewBuilder
    private func content(_ s: InfiniSnapshot) -> some View {
        systemCard(s)
        if let live = s.live {
            liveCard(live)
            readsCard(live)
            providersCard(s, live: live)
        }
        queueCard(s)
        healthCard(s)
        if let cache = s.status.diskCache {
            cacheCard(cache)
        }
        if let res = s.live?.resources {
            resourcesCard(res)
        }
        GlassCard {
            NavigationLink {
                InfiniHistoryView()
            } label: {
                navRow("Import-Verlauf", systemImage: "clock.arrow.circlepath", tint: .indigo)
            }
            Divider()
            NavigationLink {
                InfiniArrView()
            } label: {
                navRow("Arr-Instanzen", systemImage: "square.stack.3d.up.fill", tint: .orange)
            }
        }
    }

    private func navRow(_ title: String, systemImage: String, tint: Color) -> some View {
        HStack {
            CardHeader(title: title, systemImage: systemImage, tint: tint)
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .foregroundStyle(.primary)
    }

    // MARK: Cards

    private func systemCard(_ s: InfiniSnapshot) -> some View {
        GlassCard(tint: Theme.infini) {
            HStack {
                CardHeader(title: "System", systemImage: "cpu", tint: Theme.infini)
                StatusPill(state: store.infiniState)
            }
            VStack(spacing: 8) {
                InfoRow(label: "Version", value: s.status.version + (s.status.commit.map { " (\($0.prefix(7)))" } ?? ""), systemImage: "tag")
                InfoRow(label: "Laufzeit", value: Fmt.duration(s.status.uptime), systemImage: "clock")
                InfoRow(label: "Mount", value: s.status.mount.enabled ? (s.status.mount.mounted ? "Aktiv" : "Nicht eingehängt") : "Deaktiviert",
                        systemImage: "externaldrive")
                InfoRow(label: "Pfad", value: s.status.mount.dir, systemImage: "folder")
                InfoRow(label: "Antwortzeit", value: Fmt.latency(s.latency), systemImage: "timer")
            }
            if let reason = s.status.mount.reason {
                ErrorBanner(message: reason)
            }
            if let warning = s.status.backupWarning {
                ErrorBanner(message: warning, tint: .orange)
            }
            if let error = s.live?.writerError {
                ErrorBanner(message: error)
            }
            if let update = s.status.updateVersion {
                if let url = s.status.updateURL {
                    Link(destination: url) {
                        Label("Update \(update) verfügbar", systemImage: "arrow.down.circle.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                } else {
                    Label("Update \(update) verfügbar", systemImage: "arrow.down.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.blue)
                }
            }
            if let m = s.live?.maintenance {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Wartung: \(m.job)\(m.dryRun ? " (Probelauf)" : "")", systemImage: "wrench.and.screwdriver.fill")
                        .font(.subheadline.weight(.medium))
                    if let p = m.progress {
                        MeterBar(fraction: p, tint: .indigo)
                    }
                    Text(m.step).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func liveCard(_ live: InfiniLive) -> some View {
        GlassCard {
            CardHeader(title: "Live", systemImage: "waveform.path.ecg", tint: Theme.read)
            TileGrid {
                StatTile(title: "Wiedergabe", value: Fmt.speed(live.readBps), systemImage: "play.fill", tint: Theme.read)
                StatTile(title: "Usenet-Download", value: Fmt.speed(live.fetchBps), systemImage: "arrow.down", tint: Theme.fetch)
                StatTile(title: "Anfragen / Min", value: Fmt.number(live.requestsMinute), systemImage: "arrow.triangle.swap", tint: .blue)
                StatTile(title: "Fehler / Min", value: Fmt.number(live.failuresMinute), systemImage: "exclamationmark.triangle",
                         tint: live.failuresMinute > 0 ? .orange : .green)
            }
            if live.articleCap > 0 {
                LabeledMeter(title: "Artikel-Puffer",
                             detail: "\(Fmt.bytes(live.articleBytes)) / \(Fmt.bytes(live.articleCap))",
                             fraction: live.articleBytes / live.articleCap, tint: Theme.fetch)
            }
            if live.budgetWaiters > 0 {
                InfoRow(label: "Warten auf Puffer", value: "\(live.budgetWaiters)", systemImage: "hourglass")
            }
        }
    }

    private func readsCard(_ live: InfiniLive) -> some View {
        GlassCard {
            CardHeader(title: "Aktive Wiedergaben", systemImage: "play.rectangle.on.rectangle.fill", tint: Theme.read,
                       trailing: "\(live.reads.count)")
            if live.reads.isEmpty {
                EmptyHint(text: "Gerade wird nichts gelesen", systemImage: "moon.zzz")
            } else {
                ForEach(live.reads) { read in
                    InfiniLiveReadRow(read: read, detailed: true)
                    if read.id != live.reads.last?.id { Divider() }
                }
            }
        }
    }

    private func providersCard(_ s: InfiniSnapshot, live: InfiniLive) -> some View {
        GlassCard {
            CardHeader(title: "Provider", systemImage: "antenna.radiowaves.left.and.right", tint: Theme.fetch,
                       trailing: "\(live.activeConnections)/\(live.maxConnections)")
            if live.providers.isEmpty {
                EmptyHint(text: "Keine Provider eingerichtet", systemImage: "antenna.radiowaves.left.and.right.slash")
            }
            ForEach(live.providers) { p in
                ProviderRow(provider: p, state: s.state(forProvider: p.key), usage: s.usage.usage(for: p.key))
                if p.id != live.providers.last?.id { Divider() }
            }
        }
    }

    private func queueCard(_ s: InfiniSnapshot) -> some View {
        GlassCard {
            CardHeader(title: "Warteschlange", systemImage: "tray.full.fill", tint: .indigo, trailing: "\(s.queue.count)")
            if let imports = s.live?.imports, !imports.isEmpty {
                ForEach(imports) { imp in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(imp.step.isEmpty ? "Import" : imp.step).font(.subheadline)
                            Spacer()
                            Text(Fmt.percent(imp.percent / 100)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        MeterBar(fraction: imp.percent / 100, tint: .indigo)
                        if let eta = imp.etaMs {
                            Text("Noch \(Fmt.durationMs(eta))").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if s.queue.isEmpty {
                EmptyHint(text: "Warteschlange ist leer", systemImage: "checkmark.circle")
            }
            ForEach(s.queue.prefix(15)) { job in
                VStack(alignment: .leading, spacing: 3) {
                    Text(job.name).font(.subheadline).lineLimit(2)
                    HStack(spacing: 8) {
                        Text(job.statusLabel).foregroundStyle(job.status == "importing" ? Color.indigo : Color.secondary)
                        if !job.category.isEmpty { Text(job.category) }
                        Text(Fmt.bytes(job.totalBytes))
                        if job.attempts > 1 { Text("Versuch \(job.attempts)") }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if let err = job.lastError {
                        Text(err).font(.caption2).foregroundStyle(.orange).lineLimit(3)
                    }
                }
            }
            if s.queue.count > 15 {
                Text("+ \(s.queue.count - 15) weitere").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func healthCard(_ s: InfiniSnapshot) -> some View {
        let counts = s.health.filter { $0.files > 0 }.sorted { $0.files > $1.files }
        return GlassCard {
            CardHeader(title: "Gesundheit der Bibliothek", systemImage: "cross.case.fill", tint: Theme.health,
                       trailing: "\(Fmt.number(s.healthFiles)) Dateien")
            if counts.isEmpty {
                EmptyHint(text: "Noch keine Dateien geprüft", systemImage: "stethoscope")
            } else {
                HStack(spacing: 20) {
                    Chart(counts) { c in
                        SectorMark(angle: .value("Dateien", c.files), innerRadius: .ratio(0.62), angularInset: 1.5)
                            .cornerRadius(4)
                            .foregroundStyle(healthColor(c.state))
                    }
                    .frame(width: 120, height: 120)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(counts) { c in
                            HStack(spacing: 6) {
                                Circle().fill(healthColor(c.state)).frame(width: 8, height: 8)
                                Text(c.state.label).font(.caption)
                                Spacer()
                                Text(Fmt.number(c.files)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func healthColor(_ state: ItemHealth) -> Color {
        switch state {
        case .healthy: return Theme.health
        case .unchecked: return .gray
        case .degraded: return .orange
        case .suspect: return .yellow
        case .repairing: return .blue
        case .hidden: return .secondary
        case .action_needed: return .red
        case .ignored: return .brown
        }
    }

    private func cacheCard(_ c: InfiniDiskCache) -> some View {
        GlassCard {
            CardHeader(title: "Disk-Cache", systemImage: "internaldrive.fill", tint: .teal,
                       trailing: c.indexing ? "indiziert…" : nil)
            LabeledMeter(title: "Belegt", detail: "\(Fmt.bytes(c.used)) / \(Fmt.bytes(c.limit))", fraction: c.fill, tint: .teal)
            TileGrid {
                StatTile(title: "Treffer", value: Fmt.number(c.hits), systemImage: "target", tint: .teal)
                StatTile(title: "Segmente", value: Fmt.number(c.segments), systemImage: "square.grid.3x3.fill", tint: .teal)
                StatTile(title: "Geschrieben", value: Fmt.bytes(c.written), systemImage: "square.and.arrow.down", tint: .teal)
                StatTile(title: "Verdrängt", value: Fmt.bytes(c.evicted), systemImage: "arrow.uturn.left", tint: .teal)
            }
            if let free = c.free {
                InfoRow(label: "Frei auf Datenträger", value: Fmt.bytes(free), systemImage: "externaldrive")
            }
            InfoRow(label: "Verzeichnis", value: c.dir, systemImage: "folder")
            if c.failedWrites > 0 {
                ErrorBanner(message: "\(Fmt.number(c.failedWrites)) fehlgeschlagene Schreibvorgänge", tint: .orange)
            }
            if let reason = c.reason {
                ErrorBanner(message: reason, tint: .orange)
            }
        }
    }

    private func resourcesCard(_ r: InfiniResources) -> some View {
        GlassCard {
            CardHeader(title: "Ressourcen", systemImage: "memorychip.fill", tint: Theme.memory)
            if r.memoryLimit > 0 {
                LabeledMeter(title: "Prozess-Speicher", detail: "\(Fmt.bytes(r.processBytes)) / \(Fmt.bytes(r.memoryLimit))",
                             fraction: r.processBytes / r.memoryLimit, tint: Theme.memory)
            } else {
                InfoRow(label: "Prozess-Speicher", value: Fmt.bytes(r.processBytes), systemImage: "memorychip")
            }
            if r.segmentCacheLimit > 0 {
                LabeledMeter(title: "Segment-Cache (RAM)", detail: "\(Fmt.bytes(r.segmentCache)) / \(Fmt.bytes(r.segmentCacheLimit))",
                             fraction: r.segmentCache / r.segmentCacheLimit, tint: .purple)
            }
            InfoRow(label: "Kernel-Cache", value: Fmt.bytes(r.kernelCache), systemImage: "square.stack")
            if let peak = r.rssPeak {
                InfoRow(label: "RSS-Spitze", value: Fmt.bytes(peak), systemImage: "arrow.up.to.line")
            }
            if let threads = r.threads {
                InfoRow(label: "Threads", value: "\(threads)", systemImage: "point.3.connected.trianglepath.dotted")
            }
            if r.cpuLimit > 0 || r.cpuCores != nil {
                InfoRow(label: "CPU", value: r.cpuLimit > 0 ? "\(Fmt.number(r.cpuLimit)) Kerne (Limit)" : "\(Fmt.number(r.cpuCores)) Kerne",
                        systemImage: "cpu")
            }
        }
    }
}

// MARK: - Rows

struct InfiniLiveReadRow: View {
    let read: InfiniLiveRead
    var detailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: read.delivery == "webdav" ? "globe" : "externaldrive.fill")
                    .foregroundStyle(Theme.read)
                    .font(.caption)
                Text(Fmt.fileName(read.path))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(Fmt.speed(read.bps))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            MeterBar(fraction: read.progress, tint: read.stalls > 0 ? .orange : Theme.read, height: 6)
            HStack(spacing: 10) {
                Text(read.client)
                Text("\(Fmt.bytes(read.position)) / \(Fmt.bytes(read.size))")
                if read.stalls > 0 {
                    Label("\(read.stalls) Stalls", systemImage: "pause.circle").foregroundStyle(.orange)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            if detailed {
                HStack(spacing: 10) {
                    if let fb = read.firstByteMs { Text("Erstes Byte \(Fmt.milliseconds(fb))") }
                    Text("\(read.seeks) Sprünge")
                    Text("\(Fmt.bytes(read.served)) geliefert")
                    if let opened = read.openedAt { Text("seit \(Fmt.relative(opened))") }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
        }
    }
}

struct ProviderRow: View {
    let provider: InfiniLiveProvider
    let state: InfiniProviderState?
    let usage: InfiniProviderUsage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill((state?.serviceState ?? .unknown).color)
                    .frame(width: 9, height: 9)
                Text(provider.name).font(.subheadline.weight(.medium))
                Text("P\(provider.priority)")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                Spacer()
                Text(Fmt.speed(provider.bps)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if provider.maxConnections > 0 {
                LabeledMeter(title: "Verbindungen",
                             detail: "\(provider.workingConnections) aktiv · \(provider.live)/\(provider.maxConnections) offen"
                                + (provider.workingConnections == 0 && provider.isFetching ? " · lädt" : ""),
                             fraction: Double(provider.workingConnections) / Double(provider.maxConnections), tint: Theme.fetch)
            }
            if let usage, let cap = usage.cap, let fill = usage.fill {
                LabeledMeter(title: "Kontingent",
                             detail: "\(Fmt.bytes(usage.used)) / \(Fmt.bytes(cap))",
                             fraction: fill, tint: usage.exhausted ? .red : .indigo)
                if let reset = usage.resetsAt {
                    Text("Zurückgesetzt \(Fmt.relative(reset))").font(.caption2).foregroundStyle(.secondary)
                }
            } else if let usage, usage.used > 0 {
                InfoRow(label: "Verbraucht", value: Fmt.bytes(usage.used))
            }
            HStack(spacing: 10) {
                Text(state?.label ?? "Unbekannt")
                Text("\(Fmt.number(provider.requests)) Anfragen")
                if provider.failures > 0 { Text("\(provider.failures) Fehler").foregroundStyle(.orange) }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            if let error = state?.error {
                Text(error).font(.caption2).foregroundStyle(.red).lineLimit(3)
            }
        }
    }
}

// MARK: - Detail screens

struct InfiniHistoryView: View {
    @Environment(MonitorStore.self) private var store
    @State private var jobs: [InfiniHistoryJob] = []
    @State private var error: String?
    @State private var loading = true
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable, Identifiable {
        case all, completed, failed
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return "Alle"
            case .completed: return "Fertig"
            case .failed: return "Fehlgeschlagen"
            }
        }
    }

    var body: some View {
        List {
            Picker("Filter", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            if let error {
                ErrorBanner(message: error).listRowBackground(Color.clear)
            }
            if loading && jobs.isEmpty {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            } else if jobs.isEmpty {
                EmptyHint(text: "Keine Einträge").listRowBackground(Color.clear)
            }
            ForEach(jobs) { job in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top) {
                        Image(systemName: job.failed ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(job.failed ? Color.red : Color.green)
                        Text(job.name).font(.subheadline).lineLimit(2)
                    }
                    HStack(spacing: 8) {
                        if !job.category.isEmpty { Text(job.category) }
                        Text(Fmt.bytes(job.totalBytes))
                        if job.seconds > 0 { Text(Fmt.duration(job.seconds)) }
                        Spacer()
                        Text(Fmt.relative(job.createdAt))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if let msg = job.failMessage {
                        Text(msg).font(.caption2).foregroundStyle(.red)
                    }
                }
                .listRowBackground(Color.clear.background(.ultraThinMaterial))
            }
        }
        .scrollContentBackground(.hidden)
        .background { AppBackground() }
        .navigationTitle("Import-Verlauf")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: filter) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            jobs = try await store.infiniClient.history(limit: 100, status: filter == .all ? nil : filter.rawValue)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct InfiniArrView: View {
    @Environment(MonitorStore.self) private var store
    @State private var instances: [InfiniArrInstance] = []
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let error { ErrorBanner(message: error) }
                if loading && instances.isEmpty { ProgressView().padding(.top, 40) }
                if !loading && instances.isEmpty && error == nil {
                    ContentUnavailableView("Keine Arr-Instanzen", systemImage: "square.stack.3d.up.slash",
                                           description: Text("In InfiniDysk unter Einstellungen → Arr hinzufügen."))
                }
                ForEach(instances) { arr in
                    GlassCard {
                        HStack {
                            CardHeader(title: arr.name, systemImage: "square.stack.3d.up.fill", tint: .orange)
                            StatusPill(state: arr.problems.isEmpty ? .ok : (arr.error != nil ? .error : .warning))
                        }
                        if let v = arr.version { InfoRow(label: "Version", value: v, systemImage: "tag") }
                        if let checked = arr.checkedAt { InfoRow(label: "Geprüft", value: Fmt.relative(checked), systemImage: "clock") }
                        InfoRow(label: "Queue-Probleme", value: "\(arr.queueIssues)", systemImage: "exclamationmark.bubble")
                        ForEach(Array(arr.problems.enumerated()), id: \.offset) { _, problem in
                            ErrorBanner(message: problem, tint: .orange)
                        }
                    }
                }
            }
            .padding(.horizontal)
        }
        .background { AppBackground() }
        .navigationTitle("Arr-Instanzen")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            instances = try await store.infiniClient.arrStatus()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
