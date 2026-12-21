import Charts
import SwiftUI

// MARK: - State

enum ServiceState {
    case ok, warning, error, disabled, unknown

    var color: Color {
        switch self {
        case .ok: return .green
        case .warning: return .orange
        case .error: return .red
        case .disabled: return .gray
        case .unknown: return .secondary
        }
    }

    var label: String {
        switch self {
        case .ok: return "Läuft"
        case .warning: return "Warnung"
        case .error: return "Störung"
        case .disabled: return "Deaktiviert"
        case .unknown: return "Verbinde…"
        }
    }

    var symbol: String {
        switch self {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        case .disabled: return "pause.circle.fill"
        case .unknown: return "circle.dotted"
        }
    }
}

// MARK: - Theme

enum Theme {
    static let infini = Color(red: 0.42, green: 0.36, blue: 0.98)
    static let rclone = Color(red: 0.10, green: 0.72, blue: 0.80)
    static let read = Color(red: 0.25, green: 0.55, blue: 1.0)
    static let fetch = Color(red: 0.62, green: 0.38, blue: 1.0)
    static let health = Color(red: 0.20, green: 0.78, blue: 0.55)
    static let warn = Color.orange
    static let memory = Color.pink
}

struct AppBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let base = dark ? Color(red: 0.04, green: 0.05, blue: 0.10) : Color(red: 0.95, green: 0.96, blue: 0.99)
        let a = Theme.infini.opacity(dark ? 0.45 : 0.22)
        let b = Theme.rclone.opacity(dark ? 0.35 : 0.20)
        let c = Color.blue.opacity(dark ? 0.25 : 0.12)
        MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.6, 0.4], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ],
            colors: [
                a, base, b,
                base, c, base,
                b, base, a,
            ]
        )
        .background(base)
        .ignoresSafeArea()
    }
}

struct CardBackground: ViewModifier {
    var cornerRadius: CGFloat = 24
    var tint: Color? = nil

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            glass(content)
        } else {
            legacy(content)
        }
        #else
        legacy(content)
        #endif
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private func glass(_ content: Content) -> some View {
        var style = Glass.regular
        if let tint { style = style.tint(tint.opacity(0.18)) }
        return content.glassEffect(style, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
    #endif

    private func legacy(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.25), .white.opacity(0.04)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }
}

extension View {
    func card(cornerRadius: CGFloat = 24, tint: Color? = nil) -> some View {
        modifier(CardBackground(cornerRadius: cornerRadius, tint: tint))
    }

    /// Standard screen chrome: background, pull to refresh, refresh button.
    func screen(_ title: String, store: MonitorStore) -> some View {
        self
            .scrollContentBackground(.hidden)
            .background { AppBackground() }
            .navigationTitle(title)
            .refreshable { await store.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    RefreshIndicator()
                }
            }
    }
}

struct RefreshIndicator: View {
    @Environment(MonitorStore.self) private var store

    var body: some View {
        Button {
            Task { await store.refresh() }
        } label: {
            if store.isRefreshing {
                ProgressView()
            } else {
                Image(systemName: "arrow.clockwise")
            }
        }
        .accessibilityLabel("Aktualisieren")
    }
}

// MARK: - Building blocks

struct GlassCard<Content: View>: View {
    var tint: Color? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(tint: tint)
    }
}

struct CardHeader: View {
    let title: String
    let systemImage: String
    var tint: Color = .accentColor
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text(title)
                .font(.headline)
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct StatTile: View {
    let title: String
    let value: String
    var subtitle: String? = nil
    var systemImage: String
    var tint: Color = .accentColor

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct TileGrid<Content: View>: View {
    var minimum: CGFloat = 140
    @ViewBuilder var content: Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 10)], spacing: 10) {
            content
        }
    }
}

struct StatusPill: View {
    let state: ServiceState

    var body: some View {
        Label(state.label, systemImage: state.symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(state.color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(state.color.opacity(0.14), in: Capsule())
            .symbolEffect(.pulse, isActive: state == .unknown)
    }
}

struct ErrorBanner: View {
    let message: String
    var systemImage = "exclamationmark.triangle.fill"
    var tint: Color = .red

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(message)
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(12)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct InfoRow: View {
    let label: String
    let value: String
    var systemImage: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            if let systemImage {
                Image(systemName: systemImage)
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
            }
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .textSelection(.enabled)
        }
        .font(.subheadline)
    }
}

struct MeterBar: View {
    let fraction: Double
    var tint: Color = .accentColor
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.15))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(height, geo.size.width * fraction.clamped01))
                    .opacity(fraction > 0 ? 1 : 0)
            }
        }
        .frame(height: height)
        .animation(.smooth, value: fraction)
    }
}

struct LabeledMeter: View {
    let title: String
    let detail: String
    let fraction: Double
    var tint: Color = .accentColor

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            MeterBar(fraction: fraction, tint: fraction > 0.9 ? .orange : tint)
        }
    }
}

struct EmptyHint: View {
    let text: String
    var systemImage = "tray"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
            Text(text)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 8)
    }
}

// MARK: - Charts

struct Sparkline: View {
    let points: [MetricPoint]
    var tint: Color = .accentColor
    var height: CGFloat = 44

    var body: some View {
        Chart(points) { p in
            AreaMark(x: .value("Zeit", p.date), y: .value("Wert", p.value))
                .foregroundStyle(LinearGradient(colors: [tint.opacity(0.35), tint.opacity(0)], startPoint: .top, endPoint: .bottom))
                .interpolationMethod(.monotone)
            LineMark(x: .value("Zeit", p.date), y: .value("Wert", p.value))
                .foregroundStyle(tint)
                .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round))
                .interpolationMethod(.monotone)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: .automatic(includesZero: true))
        .frame(height: height)
    }
}

struct ChartSeries: Identifiable {
    let name: String
    let color: Color
    let points: [MetricPoint]
    var id: String { name }
}

/// A time series chart card with touch selection.
struct TimeSeriesCard: View {
    let title: String
    let systemImage: String
    let series: [ChartSeries]
    var format: (Double) -> String = { Fmt.number($0) }
    var axisFormat: (Double) -> String = { Fmt.number($0) }
    @State private var selection: Date? = nil

    private var tint: Color { series.first?.color ?? .accentColor }
    private var enoughData: Bool { series.contains { $0.points.count >= 2 } }

    var body: some View {
        GlassCard {
            CardHeader(title: title, systemImage: systemImage, tint: tint,
                       trailing: series.first?.points.last.map { format($0.value) })
            if !enoughData {
                EmptyHint(text: "Noch zu wenige Messpunkte", systemImage: "chart.line.uptrend.xyaxis")
                    .frame(height: 150)
            } else {
                chart
                if series.count > 1 {
                    HStack(spacing: 14) {
                        ForEach(series) { s in
                            HStack(spacing: 5) {
                                Circle().fill(s.color).frame(width: 8, height: 8)
                                Text(s.name).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private var chart: some View {
        Chart {
            ForEach(series) { s in
                ForEach(s.points) { p in
                    LineMark(x: .value("Zeit", p.date), y: .value("Wert", p.value), series: .value("Reihe", s.name))
                        .foregroundStyle(s.color)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        .interpolationMethod(.monotone)
                }
            }
            if series.count == 1, let s = series.first {
                ForEach(s.points) { p in
                    AreaMark(x: .value("Zeit", p.date), y: .value("Wert", p.value))
                        .foregroundStyle(LinearGradient(colors: [s.color.opacity(0.3), s.color.opacity(0)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                }
            }
            if let selection {
                RuleMark(x: .value("Zeit", selection))
                    .foregroundStyle(Color.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        selectionLabel(at: selection)
                    }
            }
        }
        .chartXSelection(value: $selection)
        .chartYScale(domain: .automatic(includesZero: true))
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.2))
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(axisFormat(v)).font(.caption2)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                AxisValueLabel(format: .dateTime.hour().minute())
            }
        }
        .frame(height: 170)
    }

    private func selectionLabel(at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(date.formatted(date: .omitted, time: .standard))
                .font(.caption2)
                .foregroundStyle(.secondary)
            ForEach(series) { s in
                if let p = s.points.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }) {
                    Text(format(p.value))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(s.color)
                }
            }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Mediastack

extension View {
    /// Listen, Formulare und Scroll-Ansichten im InfiniStream-Look:
    /// Farbverlauf statt grauem Hintergrund.
    func appBackground() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background { AppBackground() }
    }
}

// MARK: - Glas für Listen, Chips und Badges

/// Zeilenhintergrund im Glas-Look statt der grau-schwarzen Standardzellen.
struct GlassRowBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay(Color.white.opacity(scheme == .dark ? 0.05 : 0.30))
    }
}

/// Kapsel aus Glas, optional eingefärbt. Ab iOS 26 echtes Liquid Glass.
struct GlassCapsule: ViewModifier {
    var tint: Color? = nil
    var interactive = false

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            glass(content)
        } else {
            legacy(content)
        }
        #else
        legacy(content)
        #endif
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private func glass(_ content: Content) -> some View {
        var style = Glass.regular
        if let tint { style = style.tint(tint.opacity(0.35)) }
        if interactive { style = style.interactive() }
        return content.glassEffect(style, in: Capsule())
    }
    #endif

    private func legacy(_ content: Content) -> some View {
        content
            .background {
                Capsule().fill(.ultraThinMaterial)
                    .overlay { if let tint { Capsule().fill(tint.opacity(0.25)) } }
            }
            .overlay {
                Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.06)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.75)
            }
    }
}

extension View {
    /// Für alle Zeilen darunter (Section, Group oder einzelne Zeile) den Glas-Hintergrund setzen.
    func glassRows() -> some View {
        listRowBackground(GlassRowBackground())
    }

    func glassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(GlassCapsule(tint: tint, interactive: interactive))
    }
}

/// Auswahl-Chip im Glas-Look (z. B. Genres).
struct GlassChip: View {
    let title: String
    var systemImage: String? = nil
    var selected = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                } else {
                    Text(title)
                }
            }
            .font(.subheadline.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassCapsule(tint: selected ? .accentColor : nil, interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
