import SwiftUI

// Karten aus InfiniStream für die Übersicht: Kopf mit Gesamtzustand, InfiniDysk 1.x
// (2.x zeigt die Live-Kachel) und rclone. Daten aus MonitorStore.

/// Kopf: Server, letzte Aktualisierung, Gesamtzustand aller Dienste.
struct OverviewHeaderCard: View {
    var server: OverviewServerSnapshot
    var lastRefresh: Date?
    var streamingStates: [ServiceState] = []

    /// Gründe von InfiniDysk/rclone aus der Überwachung
    var streamingIssues: [ServiceIssue] = []

    private var issues: [ServiceIssue] {
        (server.issues + streamingIssues).sortedBySeverity
    }

    private func overallState(_ issues: [ServiceIssue]) -> ServiceState {
        if !issues.isEmpty { return issues.state }
        let states = streamingStates.filter { $0 != .disabled }
        if states.contains(.unknown) || (states.isEmpty && server.services.isEmpty) { return .unknown }
        return .ok
    }

    var body: some View {
        let issues = self.issues
        let state = overallState(issues)
        GlassCard {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [Theme.infini, Theme.rclone],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "server.rack")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(server.serverName ?? "Medienserver")
                        .font(.title3.weight(.bold))
                        .lineLimit(1)
                    if let lastRefresh {
                        Text("Aktualisiert \(lastRefresh, style: .relative)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Warte auf erste Daten…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    Image(systemName: state.symbol)
                        .font(.title)
                        .foregroundStyle(state.color)
                        .symbolEffect(.bounce, value: state.label)
                        .contentTransition(.symbolEffect(.replace))
                    Text(state.label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(state.color)
                }
                .accessibilityElement(children: .combine)
            }
            if !issues.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(issues) { OverviewIssueRow(issue: $0) }
                }
            }
        }
    }
}

/// Eine Zeile „wovor gewarnt wird“ im Kopf der Übersicht.
private struct OverviewIssueRow: View {
    let issue: ServiceIssue

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: issue.severity.symbol)
                .font(.footnote)
                .foregroundStyle(issue.severity.color)
                .accessibilityLabel(issue.severity.label)
            VStack(alignment: .leading, spacing: 2) {
                Text(issue.source)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(issue.message)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

extension OverviewServerSnapshot {
    /// Probleme laut status.json: Dienste offline, Mount fehlt, Status veraltet.
    var issues: [ServiceIssue] {
        var list: [ServiceIssue] = []
        let offline = services.filter { !$0.up }.map(\.name)
        if !offline.isEmpty {
            let allDown = offline.count == services.count
            list.append(ServiceIssue(severity: allDown ? .error : .warning, source: "Dienste",
                                     message: allDown ? "Kein Dienst ist online" : "Offline: " + offline.joined(separator: ", ")))
        }
        if mountOK == false {
            list.append(.error("rclone-Mount", mountDetail ?? "Mount ist nicht in Ordnung"))
        }
        if isStale {
            let since = checked.map { ", zuletzt geprüft " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
            list.append(.warning("Serverstatus", "Status ist veraltet\(since)"))
        }
        return list
    }
}

/// InfiniDysk 1.x: Live-Kacheln der letzten Minute (2.x hat die eigene Live-Kachel).
struct OverviewInfiniV1Card: View {
    @Environment(MonitorStore.self) private var store

    var body: some View {
        GlassCard(tint: Theme.infini) {
            HStack {
                CardHeader(title: "InfiniDysk live", systemImage: "gauge.with.dots.needle.67percent", tint: Theme.infini)
                StatusPill(state: store.infiniState)
            }
            if let error = store.infiniError {
                ErrorBanner(message: error)
            }
            if let v1 = store.infiniV1 {
                InfiniV1OverviewTiles(s: v1, sparkline: store.points(\.infiniReadBps))
            } else if store.infiniError == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }
}

/// rclone (Remote Control): Durchsatz, Transfers, VFS-Cache.
struct OverviewRcloneCard: View {
    @Environment(MonitorStore.self) private var store

    var body: some View {
        GlassCard(tint: Theme.rclone) {
            HStack {
                CardHeader(title: "rclone", systemImage: "arrow.up.arrow.down.circle", tint: Theme.rclone)
                StatusPill(state: store.rcloneState)
            }
            if let error = store.rcloneError {
                ErrorBanner(message: error)
            }
            if let s = store.rclone {
                TileGrid {
                    StatTile(title: "Durchsatz", value: Fmt.speed(s.stats.speed),
                             subtitle: s.stats.eta.map { "ETA " + Fmt.duration($0) }, systemImage: "speedometer", tint: Theme.rclone)
                    StatTile(title: "Transfers", value: "\(s.stats.transferring.count) aktiv",
                             subtitle: "\(Fmt.number(s.stats.transfers)) fertig", systemImage: "arrow.left.arrow.right", tint: .teal)
                    StatTile(title: "Übertragen", value: Fmt.bytes(s.stats.bytes),
                             subtitle: "seit \(Fmt.duration(s.stats.elapsedTime))", systemImage: "externaldrive.fill", tint: .blue)
                    StatTile(title: "Fehler", value: Fmt.number(s.stats.errors),
                             subtitle: s.stats.lastError ?? "keine", systemImage: "exclamationmark.triangle.fill",
                             tint: s.stats.errors > 0 ? .orange : .green)
                }
                let spark = store.points(\.rcloneSpeed)
                if spark.count >= 2 {
                    Sparkline(points: spark, tint: Theme.rclone)
                }
                ForEach(s.vfs) { vfs in
                    LabeledMeter(title: vfs.name,
                                 detail: vfs.cacheMaxSize.map { "\(Fmt.bytes(vfs.cacheBytes)) / \(Fmt.bytes($0))" } ?? "Cache \(Fmt.bytes(vfs.cacheBytes))",
                                 fraction: vfs.cacheFill ?? 0, tint: Theme.rclone)
                }
                if !s.stats.transferring.isEmpty {
                    VStack(spacing: 10) {
                        ForEach(s.stats.transferring.prefix(3)) { t in
                            TransferRow(transfer: t)
                        }
                    }
                }
                HStack(spacing: 16) {
                    Label(s.version?.version ?? "rclone", systemImage: "tag")
                    Label("\(s.mounts.count) Mounts", systemImage: "folder")
                    Spacer()
                    Label(Fmt.latency(s.latency), systemImage: "timer")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else if store.rcloneError == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }
}

extension MonitorStore {
    /// Messreihe aus dem Live-Verlauf, z. B. für Sparklines.
    func points(_ key: KeyPath<StreamSample, Double?>, last count: Int = 120) -> [MetricPoint] {
        samples.suffix(count).compactMap { s in s[keyPath: key].map { MetricPoint(date: s.date, value: $0) } }
    }
}
