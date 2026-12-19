import Charts
import SwiftUI

struct StatsView: View {
    @Environment(MonitorStore.self) private var store
    @State private var source: Source = .server

    enum Source: String, CaseIterable, Identifiable {
        case server, local
        var id: String { rawValue }
        var label: String { self == .server ? "InfiniDysk" : "Live-Verlauf" }
    }

    var body: some View {
        // Navigation kommt von StreamingView
        Group {
            ScrollView {
                VStack(spacing: 16) {
                    Picker("Quelle", selection: $source) {
                        ForEach(Source.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch source {
                    case .server:
                        if store.isInfiniV1 {
                            InfiniV1StatsSection()
                        } else {
                            ServerStatsSection()
                        }
                    case .local: LocalStatsSection()
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .screen("Statistik", store: store)
        }
    }
}

// MARK: - Local history recorded by the app

struct LocalStatsSection: View {
    @Environment(MonitorStore.self) private var store
    @State private var range: Range = .h1

    enum Range: Double, CaseIterable, Identifiable {
        case m15 = 900, h1 = 3600, h6 = 21_600, h24 = 86_400
        var id: Double { rawValue }
        var label: String {
            switch self {
            case .m15: return "15 Min"
            case .h1: return "1 Std"
            case .h6: return "6 Std"
            case .h24: return "24 Std"
            }
        }
    }

    private var window: [StreamSample] {
        let cutoff = Date().addingTimeInterval(-range.rawValue)
        return store.samples.filter { $0.date >= cutoff }
    }

    var body: some View {
        let samples = window
        VStack(spacing: 16) {
            Picker("Zeitraum", selection: $range) {
                ForEach(Range.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)

            if samples.count < 2 {
                ContentUnavailableView("Noch kein Verlauf", systemImage: "chart.line.uptrend.xyaxis",
                                       description: Text("Die App zeichnet Messwerte auf, solange sie geöffnet ist."))
            } else {
                summary(samples)
                if store.config.infiniEnabled {
                    TimeSeriesCard(title: "InfiniDysk Durchsatz", systemImage: "play.circle.fill",
                                   series: [
                                       ChartSeries(name: "Wiedergabe", color: Theme.read, points: series(samples, \.infiniReadBps)),
                                       ChartSeries(name: "Usenet", color: Theme.fetch, points: series(samples, \.infiniFetchBps)),
                                   ],
                                   format: { Fmt.speed($0) }, axisFormat: { Fmt.axisBytes($0) })
                    TimeSeriesCard(title: "Streams & Verbindungen", systemImage: "antenna.radiowaves.left.and.right",
                                   series: [
                                       ChartSeries(name: "Verbindungen", color: Theme.fetch, points: seriesBy(samples) { $0.infiniConnections.map(Double.init) }),
                                       ChartSeries(name: "Streams", color: Theme.read, points: seriesBy(samples) { $0.infiniReads.map(Double.init) }),
                                   ])
                    TimeSeriesCard(title: "Anfragen & Fehler / Min", systemImage: "arrow.triangle.swap",
                                   series: [
                                       ChartSeries(name: "Anfragen", color: .blue, points: series(samples, \.infiniRequestsMinute)),
                                       ChartSeries(name: "Fehler", color: .orange, points: series(samples, \.infiniFailuresMinute)),
                                   ])
                    TimeSeriesCard(title: "InfiniDysk Speicher", systemImage: "memorychip.fill",
                                   series: [
                                       ChartSeries(name: "Prozess", color: Theme.memory, points: series(samples, \.infiniMemory)),
                                       ChartSeries(name: "Segment-Cache", color: .purple, points: series(samples, \.infiniSegmentCache)),
                                   ],
                                   format: { Fmt.bytes($0) }, axisFormat: { Fmt.axisBytes($0) })
                }
                if store.config.rcloneEnabled {
                    TimeSeriesCard(title: "rclone Durchsatz", systemImage: "speedometer",
                                   series: [ChartSeries(name: "Geschwindigkeit", color: Theme.rclone, points: series(samples, \.rcloneSpeed))],
                                   format: { Fmt.speed($0) }, axisFormat: { Fmt.axisBytes($0) })
                    TimeSeriesCard(title: "rclone aktive Transfers", systemImage: "arrow.left.arrow.right",
                                   series: [ChartSeries(name: "Transfers", color: .teal, points: seriesBy(samples) { $0.rcloneActive.map(Double.init) })])
                    TimeSeriesCard(title: "rclone Speicher & VFS-Cache", systemImage: "memorychip",
                                   series: [
                                       ChartSeries(name: "Heap", color: Theme.memory, points: series(samples, \.rcloneHeap)),
                                       ChartSeries(name: "VFS-Cache", color: .blue, points: series(samples, \.rcloneVfsCache)),
                                   ],
                                   format: { Fmt.bytes($0) }, axisFormat: { Fmt.axisBytes($0) })
                }
                TimeSeriesCard(title: "Antwortzeiten", systemImage: "timer",
                               series: [
                                   ChartSeries(name: "InfiniDysk", color: Theme.infini, points: seriesBy(samples) { $0.infiniLatency.map { $0 * 1000 } }),
                                   ChartSeries(name: "rclone", color: Theme.rclone, points: seriesBy(samples) { $0.rcloneLatency.map { $0 * 1000 } }),
                               ].filter { !$0.points.isEmpty },
                               format: { Fmt.milliseconds($0) }, axisFormat: { String(format: "%.0f ms", $0) })
            }
        }
    }

    private func summary(_ samples: [StreamSample]) -> some View {
        let reads = samples.compactMap(\.infiniReadBps)
        let fetch = samples.compactMap(\.infiniFetchBps)
        let speeds = samples.compactMap(\.rcloneSpeed)
        let bytes = samples.compactMap(\.rcloneBytes)
        let rcloneDelta = bytes.count > 1 ? max(0, (bytes.last ?? 0) - (bytes.first ?? 0)) : nil
        let readVolume = integrate(samples, \.infiniReadBps)
        return GlassCard {
            CardHeader(title: "Zusammenfassung", systemImage: "sum", tint: .indigo, trailing: "\(samples.count) Messungen")
            TileGrid {
                if store.config.infiniEnabled {
                    StatTile(title: "Ø Wiedergabe", value: Fmt.speed(average(reads)), subtitle: "Spitze \(Fmt.speed(reads.max()))",
                             systemImage: "play.fill", tint: Theme.read)
                    StatTile(title: "Ø Usenet", value: Fmt.speed(average(fetch)), subtitle: "Spitze \(Fmt.speed(fetch.max()))",
                             systemImage: "arrow.down", tint: Theme.fetch)
                    StatTile(title: "Gestreamt (ca.)", value: Fmt.bytes(readVolume), systemImage: "play.rectangle.fill", tint: Theme.read)
                }
                if store.config.rcloneEnabled {
                    StatTile(title: "Ø rclone", value: Fmt.speed(average(speeds)), subtitle: "Spitze \(Fmt.speed(speeds.max()))",
                             systemImage: "speedometer", tint: Theme.rclone)
                    StatTile(title: "rclone übertragen", value: Fmt.bytes(rcloneDelta), systemImage: "externaldrive.fill", tint: .blue)
                }
            }
        }
    }

    private func average(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Approximate volume: rate × time between samples, skipping gaps (app in background).
    private func integrate(_ samples: [StreamSample], _ key: KeyPath<StreamSample, Double?>) -> Double? {
        var total = 0.0
        var any = false
        for (a, b) in zip(samples, samples.dropFirst()) {
            let dt = b.date.timeIntervalSince(a.date)
            guard dt > 0, dt < 120, let v = b[keyPath: key] else { continue }
            total += v * dt
            any = true
        }
        return any ? total : nil
    }

    private func series(_ samples: [StreamSample], _ key: KeyPath<StreamSample, Double?>) -> [MetricPoint] {
        seriesBy(samples) { $0[keyPath: key] }
    }

    /// Downsamples to at most ~240 points by averaging buckets, so long ranges stay smooth.
    private func seriesBy(_ samples: [StreamSample], _ value: (StreamSample) -> Double?) -> [MetricPoint] {
        let raw = samples.compactMap { s in value(s).map { MetricPoint(date: s.date, value: $0) } }
        let limit = 240
        guard raw.count > limit else { return raw }
        let size = Int((Double(raw.count) / Double(limit)).rounded(.up))
        return stride(from: 0, to: raw.count, by: size).map { start in
            let chunk = raw[start..<min(start + size, raw.count)]
            let avg = chunk.map(\.value).reduce(0, +) / Double(chunk.count)
            return MetricPoint(date: chunk[chunk.startIndex + chunk.count / 2].date, value: avg)
        }
    }
}

// MARK: - Statistics computed by infinidysk itself

struct ServerStatsSection: View {
    @Environment(MonitorStore.self) private var store
    @State private var window: InfiniWindow = .h24
    @State private var overview: InfiniOverview?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        VStack(spacing: 16) {
            if !store.config.infiniEnabled {
                ContentUnavailableView("InfiniDysk ist deaktiviert", systemImage: "pause.circle")
            } else {
                Picker("Zeitraum", selection: $window) {
                    ForEach(InfiniWindow.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if let error { ErrorBanner(message: error) }
                if let o = overview {
                    content(o)
                } else if loading {
                    ProgressView("Lade Statistik…").padding(.top, 40)
                }
            }
        }
        .task(id: window) { await load() }
        .task {
            // Refresh along with the live data, but less often.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await load()
            }
        }
    }

    private func load() async {
        guard store.config.infiniEnabled else { return }
        loading = true
        defer { loading = false }
        do {
            overview = try await store.infiniClient.overview(window: window)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    @ViewBuilder
    private func content(_ o: InfiniOverview) -> some View {
        totalsCard(o.totals)
        trafficCard(o)
        if !o.providers.isEmpty { providersCard(o) }
        if !o.apps.isEmpty { appsCard(o) }
        if !o.topReads.isEmpty { topReadsCard(o) }
        libraryCard(o)
    }

    private func totalsCard(_ t: InfiniTotals) -> some View {
        GlassCard(tint: Theme.infini) {
            CardHeader(title: "Kennzahlen", systemImage: "chart.bar.doc.horizontal.fill", tint: Theme.infini, trailing: window.label)
            TileGrid {
                StatTile(title: "Wiedergaben", value: Fmt.number(t.reads), subtitle: "\(Fmt.bytes(t.served)) geliefert",
                         systemImage: "play.fill", tint: Theme.read)
                StatTile(title: "Heruntergeladen", value: Fmt.bytes(t.fetched), subtitle: "Spitze \(Fmt.speed(t.peakFetchBps))",
                         systemImage: "arrow.down.circle.fill", tint: Theme.fetch)
                StatTile(title: "Cache-Trefferquote", value: Fmt.percent(t.cacheHitRate),
                         subtitle: "\(Fmt.number(t.cacheHits)) Treffer", systemImage: "target", tint: .teal)
                StatTile(title: "Erstes Byte (Ø)", value: Fmt.milliseconds(t.firstByteAvgMs), systemImage: "bolt.fill", tint: .yellow)
                StatTile(title: "Stalls", value: Fmt.number(t.stalls), subtitle: "\(Fmt.durationMs(t.stallMs)) gesamt",
                         systemImage: "pause.circle.fill", tint: t.stalls > 0 ? .orange : .green)
                StatTile(title: "Imports", value: Fmt.number(t.imports),
                         subtitle: t.importFailures > 0 ? "\(Fmt.number(t.importFailures)) fehlgeschlagen" : "keine Fehler",
                         systemImage: "tray.and.arrow.down.fill", tint: .indigo)
                StatTile(title: "Anfragen", value: Fmt.number(t.requests),
                         subtitle: "\(Fmt.number(t.failures)) Fehler · \(Fmt.number(t.missing)) fehlend",
                         systemImage: "arrow.triangle.swap", tint: .blue)
                StatTile(title: "Health-Checks", value: Fmt.number(t.healthy + t.unhealthy),
                         subtitle: "\(Fmt.number(t.unhealthy)) defekt · \(Fmt.number(t.repaired)) repariert",
                         systemImage: "cross.case.fill", tint: Theme.health)
            }
        }
    }

    private struct TrafficBar: Identifiable {
        let date: Date
        let kind: String
        let bytes: Double
        var id: String { "\(date.timeIntervalSince1970)-\(kind)" }
    }

    private func trafficCard(_ o: InfiniOverview) -> some View {
        let bars = o.points.flatMap { p in
            [
                TrafficBar(date: p.date, kind: "Wiedergabe", bytes: p.streamBytes),
                TrafficBar(date: p.date, kind: "Imports", bytes: p.queueBytes),
                TrafficBar(date: p.date, kind: "Health-Checks", bytes: p.healthBytes),
            ]
        }
        let unit: Calendar.Component = o.bucketMs >= 86_400_000 ? .day : (o.bucketMs >= 3_600_000 ? .hour : .minute)
        let errors = o.points.map { MetricPoint(date: $0.date, value: $0.errors) }
        return GlassCard {
            CardHeader(title: "Download-Aktivität", systemImage: "chart.bar.fill", tint: Theme.fetch,
                       trailing: Fmt.bytes(o.points.reduce(0) { $0 + $1.fetched }))
            if bars.allSatisfy({ $0.bytes == 0 }) {
                EmptyHint(text: "Keine Aktivität im Zeitraum", systemImage: "chart.bar")
                    .frame(height: 120)
            } else {
                Chart(bars) { b in
                    BarMark(x: .value("Zeit", b.date, unit: unit), y: .value("Bytes", b.bytes))
                        .foregroundStyle(by: .value("Art", b.kind))
                        .cornerRadius(2)
                }
                .chartForegroundStyleScale(["Wiedergabe": Theme.read, "Imports": Color.indigo, "Health-Checks": Theme.health])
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
            if errors.contains(where: { $0.value > 0 }) {
                Text("Fehler pro Intervall").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Chart(errors) { p in
                    BarMark(x: .value("Zeit", p.date, unit: unit), y: .value("Fehler", p.value))
                        .foregroundStyle(Color.orange.gradient)
                }
                .chartYAxis(.hidden)
                .frame(height: 60)
            }
        }
    }

    private func providersCard(_ o: InfiniOverview) -> some View {
        let total = max(1, o.providers.reduce(0) { $0 + $1.bytes })
        return GlassCard {
            CardHeader(title: "Provider-Leistung", systemImage: "antenna.radiowaves.left.and.right", tint: Theme.fetch)
            ForEach(o.providers) { p in
                VStack(alignment: .leading, spacing: 6) {
                    LabeledMeter(title: p.name, detail: "\(Fmt.bytes(p.bytes)) · \(Fmt.percent(p.bytes / total))",
                                 fraction: p.bytes / total, tint: Theme.fetch)
                    HStack(spacing: 10) {
                        Text("p50 \(Fmt.milliseconds(p.p50Ms))")
                        Text("p95 \(Fmt.milliseconds(p.p95Ms))")
                        Text("Spitze \(Fmt.speed(p.peakBps))")
                        if p.failures > 0 { Text("\(Fmt.number(p.failures)) Fehler").foregroundStyle(.orange) }
                        if p.missing > 0 { Text("\(Fmt.number(p.missing)) fehlend").foregroundStyle(.orange) }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func appsCard(_ o: InfiniOverview) -> some View {
        GlassCard {
            CardHeader(title: "Wiedergabe nach App", systemImage: "app.connected.to.app.below.fill", tint: Theme.read)
            Chart(o.apps.prefix(8)) { a in
                BarMark(x: .value("Bytes", a.served), y: .value("App", a.app))
                    .foregroundStyle(Theme.read.gradient)
                    .cornerRadius(4)
                    .annotation(position: .trailing) {
                        Text(Fmt.bytes(a.served)).font(.caption2).foregroundStyle(.secondary)
                    }
            }
            .chartXAxis(.hidden)
            .frame(height: CGFloat(min(o.apps.count, 8)) * 34 + 10)
        }
    }

    private func topReadsCard(_ o: InfiniOverview) -> some View {
        GlassCard {
            CardHeader(title: "Meistgelesen", systemImage: "flame.fill", tint: .orange)
            ForEach(Array(o.topReads.prefix(10).enumerated()), id: \.offset) { index, r in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(index + 1)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .frame(width: 22, height: 22)
                        .background(Color.orange.opacity(0.15), in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Fmt.fileName(r.path)).font(.subheadline).lineLimit(1).truncationMode(.middle)
                        Text("\(Fmt.number(r.reads))× · \(Fmt.bytes(r.served)) · \(Fmt.relative(r.lastReadAt))")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func libraryCard(_ o: InfiniOverview) -> some View {
        GlassCard {
            CardHeader(title: "Bibliothek & Rekorde", systemImage: "books.vertical.fill", tint: .brown)
            TileGrid {
                StatTile(title: "Dateien", value: Fmt.number(o.catalogueFiles), subtitle: "+\(Fmt.number(o.catalogueAdded7d)) in 7 Tagen",
                         systemImage: "doc.on.doc.fill", tint: .brown)
                StatTile(title: "Größe", value: Fmt.bytes(o.catalogueBytes), subtitle: "größte \(Fmt.bytes(o.catalogueLargest))",
                         systemImage: "externaldrive.fill", tint: .brown)
                if let day = o.busiestDay {
                    StatTile(title: "Aktivster Tag", value: Fmt.bytes(day.bytes),
                             subtitle: day.date.formatted(date: .abbreviated, time: .omitted), systemImage: "calendar", tint: .orange)
                }
                if let hour = o.busiestHour {
                    StatTile(title: "Aktivste Stunde", value: Fmt.bytes(hour.bytes),
                             subtitle: hour.date.formatted(date: .abbreviated, time: .shortened), systemImage: "clock.fill", tint: .orange)
                }
            }
            let life = o.lifetime
            InfoRow(label: "Gesamt geliefert", value: Fmt.bytes(life.served), systemImage: "play.circle")
            InfoRow(label: "Gesamt heruntergeladen", value: Fmt.bytes(life.fetched), systemImage: "arrow.down.circle")
            InfoRow(label: "Wiedergaben gesamt", value: Fmt.number(life.reads), systemImage: "number")
            if let since = o.recordsSince {
                InfoRow(label: "Aufzeichnung seit", value: Fmt.dateTime(since), systemImage: "calendar.badge.clock")
            }
        }
    }
}
