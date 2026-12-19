import Charts
import SwiftUI

// Screens for infinidysk 1.x. The data model differs from 2.x, so these mirror the
// 2.x screens with what the 1.x API offers.

struct InfiniV1Content: View {
    @Environment(MonitorStore.self) private var store
    let s: InfiniV1Snapshot

    var body: some View {
        systemCard
        liveCard
        providersCard
        queueCard
        healthCard
        GlassCard {
            NavigationLink {
                InfiniV1HistoryView()
            } label: {
                navRow("Import-Verlauf", systemImage: "clock.arrow.circlepath", tint: .indigo)
            }
            Divider()
            NavigationLink {
                InfiniV1ArrView()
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

    private var systemCard: some View {
        GlassCard(tint: Theme.infini) {
            HStack {
                CardHeader(title: "System", systemImage: "cpu", tint: Theme.infini)
                StatusPill(state: store.infiniState)
            }
            VStack(spacing: 8) {
                InfoRow(label: "Version", value: s.version.map { "\($0) (1.x)" } ?? "1.x", systemImage: "tag")
                if let ws = s.workingSetBytes {
                    InfoRow(label: "Arbeitsspeicher", value: Fmt.bytes(ws), systemImage: "memorychip")
                }
                InfoRow(label: "Antwortzeit", value: Fmt.latency(s.latency), systemImage: "timer")
            }
            if let err = s.overview.metricsError {
                ErrorBanner(message: "Metriken: \(err)", tint: .orange)
            }
        }
    }

    private var liveCard: some View {
        let o = s.overview
        return GlassCard {
            CardHeader(title: "Live (letzte Minute)", systemImage: "waveform.path.ecg", tint: Theme.read)
            TileGrid {
                StatTile(title: "Wiedergabe", value: Fmt.speed(o.readBps),
                         subtitle: "\(o.activeReads) aktive Streams", systemImage: "play.fill", tint: Theme.read)
                StatTile(title: "Usenet-Download", value: Fmt.speed(o.fetchBps),
                         subtitle: "Spitze \(Fmt.speed(o.peakFetchBps))", systemImage: "arrow.down", tint: Theme.fetch)
                StatTile(title: "Artikel / Min", value: Fmt.number(o.articlesPerMinute), systemImage: "doc.text", tint: .blue)
                StatTile(title: "Fehler / Min", value: Fmt.number(o.errorsPerMinute), systemImage: "exclamationmark.triangle",
                         tint: o.errorsPerMinute > 0 ? .orange : .green)
            }
            if o.inFlightBudget > 0 {
                LabeledMeter(title: "Artikel-Puffer", detail: "\(Fmt.bytes(o.inFlightBytes)) / \(Fmt.bytes(o.inFlightBudget))",
                             fraction: o.inFlightBytes / o.inFlightBudget, tint: Theme.fetch)
            }
            ConnectionsSummary(s: s)
            let points = o.throughput
            if points.count > 1 {
                Chart(points) { p in
                    AreaMark(x: .value("Zeit", p.date), y: .value("Bytes", p.bytesFetched / (o.bucketMs / 1000)))
                        .foregroundStyle(LinearGradient(colors: [Theme.fetch.opacity(0.35), Theme.fetch.opacity(0)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Zeit", p.date), y: .value("Bytes", p.bytesFetched / (o.bucketMs / 1000)))
                        .foregroundStyle(Theme.fetch)
                        .interpolationMethod(.monotone)
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine().foregroundStyle(Color.secondary.opacity(0.2))
                        AxisValueLabel {
                            if let v = value.as(Double.self) { Text(Fmt.axisBytes(v) + "/s").font(.caption2) }
                        }
                    }
                }
                .frame(height: 110)
                Text("Usenet-Download, letzte Stunde").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var providersCard: some View {
        let providers = s.overview.providers
        return GlassCard {
            CardHeader(title: "Provider", systemImage: "antenna.radiowaves.left.and.right", tint: Theme.fetch,
                       trailing: s.hasPoolData ? "\(s.liveConnections)/\(s.maxConnections)" : nil)
            if providers.isEmpty && s.usage.isEmpty {
                EmptyHint(text: "Keine Provider-Daten", systemImage: "antenna.radiowaves.left.and.right.slash")
            }
            ForEach(providers) { p in
                V1ProviderRow(provider: p, usage: s.usage(for: p), pool: s.pool(for: p))
                if p.id != providers.last?.id { Divider() }
            }
            // Providers without traffic in the last hour only show up in the usage list.
            let unmatched = s.usage.filter { u in !providers.contains { s.usage(for: $0)?.id == u.id } }
            ForEach(unmatched) { u in
                Divider()
                V1UsageRow(usage: u)
            }
        }
    }

    private var queueCard: some View {
        GlassCard {
            CardHeader(title: "Warteschlange", systemImage: "tray.full.fill", tint: .indigo,
                       trailing: s.queue.paused ? "pausiert" : "\(s.queue.count)")
            if s.queue.slots.isEmpty {
                EmptyHint(text: "Warteschlange ist leer", systemImage: "checkmark.circle")
            }
            ForEach(s.queue.slots.prefix(15)) { slot in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(slot.name).font(.subheadline).lineLimit(2)
                        Spacer()
                        Text(Fmt.percent(slot.percent / 100)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    MeterBar(fraction: slot.percent / 100, tint: .indigo, height: 6)
                    HStack(spacing: 8) {
                        Text(slot.status)
                        if !slot.category.isEmpty { Text(slot.category) }
                        Text(Fmt.bytes(slot.sizeBytes))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            if s.queue.count > 15 {
                Text("+ \(s.queue.count - 15) weitere").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var healthCard: some View {
        let stats = s.healthStats.filter { $0.count > 0 }.sorted { $0.count > $1.count }
        return GlassCard {
            CardHeader(title: "Health-Checks", systemImage: "cross.case.fill", tint: Theme.health,
                       trailing: "\(Fmt.number(s.healthFiles)) geprüft")
            if let q = s.healthQueue {
                TileGrid {
                    StatTile(title: "Ungeprüft", value: Fmt.number(q.unchecked), systemImage: "questionmark.circle", tint: .gray)
                    StatTile(title: "Reparaturen offen", value: Fmt.number(q.pendingRepairs), systemImage: "wrench.fill",
                             tint: q.pendingRepairs > 0 ? .orange : Theme.health)
                    if let open = q.checksOpen {
                        StatTile(title: "Prüffenster", value: open ? "Offen" : "Geschlossen",
                                 subtitle: q.nextChecksChange.map { "Wechsel \(Fmt.relative($0))" }, systemImage: "calendar.badge.clock",
                                 tint: open ? Theme.health : .gray)
                    }
                }
                ForEach(q.active) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.name).font(.subheadline).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if let phase = item.phase { Text(phase).font(.caption2).foregroundStyle(.secondary) }
                        }
                        if let p = item.progress {
                            MeterBar(fraction: p > 1 ? p / 100 : p, tint: Theme.health, height: 6)
                        }
                    }
                }
            }
            if !stats.isEmpty {
                HStack(spacing: 20) {
                    Chart(stats) { st in
                        SectorMark(angle: .value("Dateien", st.count), innerRadius: .ratio(0.62), angularInset: 1.5)
                            .cornerRadius(4)
                            .foregroundStyle(color(st))
                    }
                    .frame(width: 110, height: 110)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(stats) { st in
                            HStack(spacing: 6) {
                                Circle().fill(color(st)).frame(width: 8, height: 8)
                                Text(st.label).font(.caption)
                                Spacer()
                                Text(Fmt.number(st.count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func color(_ st: InfiniV1HealthStat) -> Color {
        switch (st.result, st.repairStatus) {
        case (_, 1), (_, 4): return .blue
        case (_, 2): return .gray
        case (_, 3): return .red
        case (0, _): return Theme.health
        case (2, _): return .orange
        default: return .red
        }
    }
}

struct V1ProviderRow: View {
    let provider: InfiniV1ProviderRow
    let usage: InfiniV1ProviderUsage?
    var pool: InfiniV1Pool? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(provider.circuit.color).frame(width: 9, height: 9)
                Text(provider.name).font(.subheadline.weight(.medium))
                if let type = provider.providerType {
                    Text(type)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                }
                Spacer()
                Text(Fmt.speed(provider.speedBps)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let pool, pool.max > 0 {
                LabeledMeter(title: "Verbindungen",
                             detail: "\(pool.live) offen · \(pool.active) aktiv / \(pool.max)",
                             fraction: Double(pool.live) / Double(pool.max), tint: Theme.fetch)
            } else if let usage, let limit = usage.maxConnections, limit > 0 {
                InfoRow(label: "Max. Verbindungen", value: "\(limit)")
            }
            if let usage, let limit = usage.byteLimit, let fill = usage.fill {
                LabeledMeter(title: "Kontingent", detail: "\(Fmt.bytes(usage.bytesUsed)) / \(Fmt.bytes(limit))",
                             fraction: fill, tint: usage.overLimit ? .red : .indigo)
            }
            HStack(spacing: 10) {
                Text(provider.circuitLabel)
                Text("\(Fmt.bytes(provider.bytesFetched)) / 1 h")
                Text("Ø \(Fmt.milliseconds(provider.avgDurationMs))")
                if provider.errors > 0 { Text("\(Fmt.number(provider.errors)) Fehler").foregroundStyle(.orange) }
                if let cd = provider.cooldownSeconds, cd > 0 { Text("Pause \(Fmt.duration(Double(cd)))").foregroundStyle(.red) }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            if let reason = provider.lastFailure, provider.circuit != .ok {
                Text(reason).font(.caption2).foregroundStyle(.red).lineLimit(3)
            }
        }
    }
}

struct V1UsageRow: View {
    let usage: InfiniV1ProviderUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(Color.gray).frame(width: 9, height: 9)
                Text(usage.nickname ?? usage.host).font(.subheadline.weight(.medium))
                Spacer()
                Text("inaktiv").font(.caption2).foregroundStyle(.secondary)
            }
            if let limit = usage.byteLimit, let fill = usage.fill {
                LabeledMeter(title: "Kontingent", detail: "\(Fmt.bytes(usage.bytesUsed)) / \(Fmt.bytes(limit))",
                             fraction: fill, tint: usage.overLimit ? .red : .indigo)
            } else {
                InfoRow(label: "Verbraucht", value: Fmt.bytes(usage.bytesUsed))
            }
        }
    }
}

// MARK: - Overview card content

struct InfiniV1OverviewTiles: View {
    let s: InfiniV1Snapshot
    let sparkline: [MetricPoint]

    var body: some View {
        let o = s.overview
        TileGrid {
            StatTile(title: "Wiedergabe", value: Fmt.speed(o.readBps),
                     subtitle: "\(o.activeReads) aktive Streams", systemImage: "play.circle.fill", tint: Theme.read)
            StatTile(title: "Usenet", value: Fmt.speed(o.fetchBps),
                     subtitle: s.hasPoolData ? "\(s.liveConnections)/\(s.maxConnections) Verbindungen" : "\(Fmt.number(o.articlesPerMinute)) Artikel/Min",
                     systemImage: "antenna.radiowaves.left.and.right", tint: Theme.fetch)
            StatTile(title: "Warteschlange", value: Fmt.number(s.queue.count),
                     subtitle: s.queue.paused ? "pausiert" : nil, systemImage: "tray.full.fill", tint: .indigo)
            StatTile(title: "Gesundheit", value: s.problemFiles > 0 ? "\(s.problemFiles) Probleme" : "OK",
                     subtitle: "\(Fmt.number(s.healthQueue?.unchecked ?? 0)) ungeprüft", systemImage: "cross.case.fill",
                     tint: s.problemFiles > 0 ? .orange : Theme.health)
        }
        Sparkline(points: sparkline, tint: Theme.read)
        HStack(spacing: 16) {
            Label(s.openCircuits > 0 ? "\(s.openCircuits) Provider gesperrt" : "Provider OK",
                  systemImage: s.openCircuits > 0 ? "xmark.seal" : "checkmark.seal.fill")
                .foregroundStyle(s.openCircuits > 0 ? Color.red : Color.secondary)
            Label(s.version.map { "v\($0)" } ?? "1.x", systemImage: "tag")
            Spacer()
            Label(Fmt.latency(s.latency), systemImage: "timer")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

// MARK: - Server statistics

struct InfiniV1StatsSection: View {
    @Environment(MonitorStore.self) private var store
    @State private var window: InfiniWindow = .h24
    @State private var overview: InfiniV1Overview?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        VStack(spacing: 16) {
            Picker("Zeitraum", selection: $window) {
                ForEach(InfiniWindow.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if let error { ErrorBanner(message: error) }
            if let o = overview {
                totals(o)
                traffic(o)
                if !o.providers.isEmpty { providers(o) }
                if !o.errorSlices.isEmpty { errors(o) }
                if !o.indexers.isEmpty { indexers(o) }
                library(o)
            } else if loading {
                ProgressView("Lade Statistik…").padding(.top, 40)
            }
        }
        .task(id: window) { await load() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await load()
            }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            overview = try await store.infiniV1Client.overview(window: window)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func totals(_ o: InfiniV1Overview) -> some View {
        GlassCard(tint: Theme.infini) {
            CardHeader(title: "Kennzahlen", systemImage: "chart.bar.doc.horizontal.fill", tint: Theme.infini, trailing: window.label)
            TileGrid {
                StatTile(title: "Wiedergaben", value: Fmt.number(o.sessionCount), subtitle: "\(Fmt.bytes(o.sessionBytes)) geliefert",
                         systemImage: "play.fill", tint: Theme.read)
                StatTile(title: "Heruntergeladen", value: Fmt.bytes(o.totalBytesFetched), subtitle: "Spitze \(Fmt.speed(o.peakFetchBps))",
                         systemImage: "arrow.down.circle.fill", tint: Theme.fetch)
                StatTile(title: "Artikel", value: Fmt.number(o.totalArticles),
                         subtitle: "\(Fmt.number(o.totalClientArticles)) Stream · \(Fmt.number(o.totalQueueArticles)) Import",
                         systemImage: "doc.text.fill", tint: .blue)
                StatTile(title: "Fehlende Artikel", value: Fmt.number(o.totalMisses), subtitle: o.missRate.map { Fmt.percent($0) },
                         systemImage: "questionmark.square.dashed", tint: o.totalMisses > 0 ? .orange : .green)
                StatTile(title: "Fehler", value: Fmt.number(o.totalErrors), systemImage: "exclamationmark.triangle.fill",
                         tint: o.totalErrors > 0 ? .orange : .green)
                StatTile(title: "Durch Failover gerettet", value: Fmt.number(o.articlesRecovered),
                         systemImage: "arrow.triangle.branch", tint: .teal)
                StatTile(title: "Ø Sitzung", value: Fmt.durationMs(o.sessionAvgMs), subtitle: "längste \(Fmt.durationMs(o.sessionLongestMs))",
                         systemImage: "clock.fill", tint: .indigo)
                if let p50 = o.p50Ms {
                    StatTile(title: "Latenz p50 / p95", value: "\(Fmt.milliseconds(p50)) / \(Fmt.milliseconds(o.p95Ms))",
                             subtitle: "p99 \(Fmt.milliseconds(o.p99Ms))", systemImage: "bolt.fill", tint: .yellow)
                }
            }
        }
    }

    private struct Bar: Identifiable {
        let date: Date
        let kind: String
        let bytes: Double
        var id: String { "\(date.timeIntervalSince1970)-\(kind)" }
    }

    private func traffic(_ o: InfiniV1Overview) -> some View {
        let points = o.throughput
        let bars = points.flatMap { p in
            [Bar(date: p.date, kind: "Geliefert", bytes: p.bytesServed),
             Bar(date: p.date, kind: "Heruntergeladen", bytes: p.bytesFetched)]
        }
        let unit: Calendar.Component = o.bucketMs >= 86_400_000 ? .day : (o.bucketMs >= 3_600_000 ? .hour : .minute)
        return GlassCard {
            CardHeader(title: "Datenverkehr", systemImage: "chart.bar.fill", tint: Theme.fetch,
                       trailing: Fmt.bytes(o.totalBytesFetched))
            if bars.allSatisfy({ $0.bytes == 0 }) {
                EmptyHint(text: "Keine Aktivität im Zeitraum", systemImage: "chart.bar").frame(height: 120)
            } else {
                Chart(bars) { b in
                    BarMark(x: .value("Zeit", b.date, unit: unit), y: .value("Bytes", b.bytes))
                        .foregroundStyle(by: .value("Art", b.kind))
                        .position(by: .value("Art", b.kind))
                        .cornerRadius(2)
                }
                .chartForegroundStyleScale(["Geliefert": Theme.read, "Heruntergeladen": Theme.fetch])
                .chartLegend(position: .bottom, alignment: .leading)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine().foregroundStyle(Color.secondary.opacity(0.2))
                        AxisValueLabel {
                            if let v = value.as(Double.self) { Text(Fmt.axisBytes(v)).font(.caption2) }
                        }
                    }
                }
                .frame(height: 190)
            }
        }
    }

    private func providers(_ o: InfiniV1Overview) -> some View {
        let total = max(1, o.providers.reduce(0) { $0 + $1.bytesFetched })
        return GlassCard {
            CardHeader(title: "Provider-Leistung", systemImage: "antenna.radiowaves.left.and.right", tint: Theme.fetch)
            ForEach(o.providers) { p in
                VStack(alignment: .leading, spacing: 6) {
                    LabeledMeter(title: p.name, detail: "\(Fmt.bytes(p.bytesFetched)) · \(Fmt.percent(p.bytesFetched / total))",
                                 fraction: p.bytesFetched / total, tint: Theme.fetch)
                    HStack(spacing: 10) {
                        Text("Ø \(Fmt.milliseconds(p.avgDurationMs))")
                        if let peak = p.peakBps { Text("Spitze \(Fmt.speed(peak))") }
                        Text("Fehlerquote \(Fmt.percent(p.errorRate))")
                        if p.trips > 0 { Text("\(Fmt.number(p.trips))× gesperrt").foregroundStyle(.orange) }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func errors(_ o: InfiniV1Overview) -> some View {
        GlassCard {
            CardHeader(title: "Fehlerarten", systemImage: "exclamationmark.bubble.fill", tint: .orange)
            ForEach(Array(o.errorSlices.prefix(8).enumerated()), id: \.offset) { _, e in
                InfoRow(label: e.status, value: Fmt.number(e.count))
            }
        }
    }

    private func indexers(_ o: InfiniV1Overview) -> some View {
        GlassCard {
            CardHeader(title: "Indexer", systemImage: "magnifyingglass.circle.fill", tint: .purple)
            ForEach(o.indexers) { i in
                LabeledMeter(title: i.name,
                             detail: "\(Fmt.number(i.completed)) ok · \(Fmt.number(i.failed)) fehlgeschl. · \(Fmt.bytes(i.bytes))",
                             fraction: i.successRate > 1 ? i.successRate / 100 : i.successRate, tint: .purple)
            }
        }
    }

    private func library(_ o: InfiniV1Overview) -> some View {
        GlassCard {
            CardHeader(title: "Bibliothek & Rekorde", systemImage: "books.vertical.fill", tint: .brown)
            TileGrid {
                StatTile(title: "Dateien", value: Fmt.number(o.catalogueFiles), subtitle: "+\(Fmt.number(o.catalogueAdded7d)) in 7 Tagen",
                         systemImage: "doc.on.doc.fill", tint: .brown)
                StatTile(title: "Größe", value: Fmt.bytes(o.catalogueBytes), subtitle: "größte \(Fmt.bytes(o.catalogueLargest))",
                         systemImage: "externaldrive.fill", tint: .brown)
                if let day = o.bestDay {
                    StatTile(title: "Bester Tag", value: Fmt.bytes(day.bytes),
                             subtitle: day.date.formatted(date: .abbreviated, time: .omitted), systemImage: "calendar", tint: .orange)
                }
                if let hour = o.bestHour {
                    StatTile(title: "Beste Stunde", value: Fmt.bytes(hour.bytes),
                             subtitle: hour.date.formatted(date: .abbreviated, time: .shortened), systemImage: "clock.fill", tint: .orange)
                }
            }
            InfoRow(label: "Gesamt gelesen", value: Fmt.bytes(o.lifetimeRead), systemImage: "play.circle")
            InfoRow(label: "Gesamt heruntergeladen", value: Fmt.bytes(o.lifetimeFetched), systemImage: "arrow.down.circle")
            InfoRow(label: "Wiedergaben gesamt", value: Fmt.number(o.lifetimeSessions), systemImage: "number")
            InfoRow(label: "Wiedergabezeit gesamt", value: Fmt.duration(o.lifetimeReadSeconds), systemImage: "hourglass")
            if let since = o.lifetimeSince {
                InfoRow(label: "Aufzeichnung seit", value: Fmt.dateTime(since), systemImage: "calendar.badge.clock")
            }
        }
    }
}

// MARK: - Detail screens

struct InfiniV1HistoryView: View {
    @Environment(MonitorStore.self) private var store
    @State private var slots: [InfiniV1HistorySlot] = []
    @State private var total = 0
    @State private var error: String?
    @State private var loading = true
    @State private var failedOnly = false

    var body: some View {
        List {
            Picker("Filter", selection: $failedOnly) {
                Text("Alle").tag(false)
                Text("Fehlgeschlagen").tag(true)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            if let error { ErrorBanner(message: error).listRowBackground(Color.clear) }
            if loading && slots.isEmpty {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            } else if slots.isEmpty && error == nil {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Der Server meldet keine Einträge im Verlauf.", systemImage: "tray")
                        .font(.subheadline.weight(.medium))
                    Text("Sonarr/Radarr löschen abgeschlossene Downloads nach dem Import standardmäßig aus dem SABnzbd-Verlauf („Remove Completed“ beim Download-Client). Dann bleibt der Verlauf auch in der InfiniDysk-Weboberfläche leer. Fehlgeschlagene Importe bleiben meist erhalten.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
            } else if !slots.isEmpty {
                Text("\(slots.count) von \(total) Einträgen")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
            ForEach(slots) { slot in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top) {
                        Image(systemName: slot.failed ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(slot.failed ? Color.red : Color.green)
                        Text(slot.name).font(.subheadline).lineLimit(2)
                    }
                    HStack(spacing: 8) {
                        if !slot.category.isEmpty { Text(slot.category) }
                        Text(Fmt.bytes(slot.bytes))
                        if slot.downloadSeconds > 0 { Text(Fmt.duration(slot.downloadSeconds)) }
                        Spacer()
                        Text(Fmt.relative(slot.completedAt))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if let msg = slot.failMessage {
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
        .task(id: failedOnly) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let result = try await store.infiniV1Client.history(limit: 100, failedOnly: failedOnly)
            slots = result.slots
            total = result.total
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct InfiniV1ArrView: View {
    @Environment(MonitorStore.self) private var store
    @State private var arr: InfiniV1Arr?
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let error { ErrorBanner(message: error) }
                if loading && arr == nil { ProgressView().padding(.top, 40) }
                if let arr {
                    if !arr.configured || arr.instances.isEmpty {
                        ContentUnavailableView("Keine Arr-Instanzen", systemImage: "square.stack.3d.up.slash",
                                               description: Text("In InfiniDysk unter Einstellungen → Arrs hinzufügen."))
                    } else {
                        GlassCard {
                            CardHeader(title: "Zusammenfassung", systemImage: "square.stack.3d.up.fill", tint: .orange)
                            TileGrid {
                                StatTile(title: "Online", value: "\(arr.online) / \(arr.total)", systemImage: "wifi", tint: arr.online < arr.total ? .orange : .green)
                                StatTile(title: "Importe", value: Fmt.number(arr.imports), systemImage: "tray.and.arrow.down.fill", tint: .indigo)
                                StatTile(title: "Warten auf Import", value: Fmt.number(arr.awaiting), systemImage: "hourglass", tint: arr.awaiting > 0 ? .orange : .green)
                                if let h = arr.medianHandoffMs {
                                    StatTile(title: "Ø Übergabe", value: Fmt.durationMs(h), systemImage: "arrow.right.circle", tint: .blue)
                                }
                            }
                        }
                        ForEach(arr.instances) { i in
                            GlassCard {
                                HStack {
                                    CardHeader(title: i.name, systemImage: "app.badge", tint: .orange)
                                    StatusPill(state: i.state)
                                }
                                if !i.appType.isEmpty { InfoRow(label: "Typ", value: i.appType, systemImage: "tag") }
                                if !i.host.isEmpty { InfoRow(label: "Host", value: i.host, systemImage: "network") }
                                InfoRow(label: "Importe", value: "\(i.imports)", systemImage: "tray.and.arrow.down")
                                InfoRow(label: "In der Queue", value: "\(i.queueCount)", systemImage: "list.bullet")
                                InfoRow(label: "Warten auf Import", value: "\(i.awaitingCount)", systemImage: "hourglass")
                                if let last = i.lastImport { InfoRow(label: "Letzter Import", value: Fmt.relative(last), systemImage: "clock") }
                                if let err = i.lastError { ErrorBanner(message: err, tint: i.hasErrors ? .red : .orange) }
                            }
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
            arr = try await store.infiniV1Client.arrHealth()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Connection pool summary; needs a web UI login because `/metrics` is session-protected.
struct ConnectionsSummary: View {
    let s: InfiniV1Snapshot

    var body: some View {
        if s.hasPoolData, s.maxConnections > 0 {
            LabeledMeter(title: "Verbindungen",
                         detail: "\(s.liveConnections) offen · \(s.activeConnections) aktiv / \(s.maxConnections)",
                         fraction: Double(s.liveConnections) / Double(s.maxConnections), tint: Theme.fetch)
        } else {
            Label("Für Live-Verbindungen in den Einstellungen Benutzer & Passwort der Weboberfläche eintragen.",
                  systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
