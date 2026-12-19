import Foundation

/// Display formatting. Sizes and speeds use decimal units (KB, MB, GB), like the
/// infinidysk web UI does.
enum Fmt {
    static func bytes(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "–" }
        if value < 0 { return "∞" }
        return ByteCountFormatter.string(fromByteCount: Int64(min(value, 9e18)), countStyle: .decimal)
    }

    static func bytes(_ value: Int?) -> String {
        bytes(value.map(Double.init))
    }

    static func speed(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "–" }
        return bytes(max(0, value)) + "/s"
    }

    /// Compact axis label like "12 MB".
    static func axisBytes(_ value: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var n = abs(value)
        var i = 0
        while n >= 1000 && i < units.count - 1 {
            n /= 1000
            i += 1
        }
        let s = n >= 10 || i == 0 ? String(format: "%.0f", n) : String(format: "%.1f", n)
        return "\(value < 0 ? "-" : "")\(s) \(units[i])"
    }

    static func duration(_ seconds: Double?) -> String {
        guard let s = seconds, s.isFinite, s >= 0 else { return "–" }
        if s < 1 { return "< 1 s" }
        let f = DateComponentsFormatter()
        f.allowedUnits = s >= 86_400 ? [.day, .hour, .minute] : [.hour, .minute, .second]
        f.unitsStyle = .abbreviated
        f.maximumUnitCount = 2
        return f.string(from: s) ?? "–"
    }

    static func durationMs(_ ms: Double?) -> String {
        duration(ms.map { $0 / 1000 })
    }

    static func milliseconds(_ ms: Double?) -> String {
        guard let ms, ms.isFinite else { return "–" }
        if ms >= 10_000 { return duration(ms / 1000) }
        return ms >= 100 ? String(format: "%.0f ms", ms) : String(format: "%.1f ms", ms)
    }

    static func latency(_ seconds: TimeInterval?) -> String {
        milliseconds(seconds.map { $0 * 1000 })
    }

    static func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "–" }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = abs(value) < 10 && value.rounded() != value ? 2 : 0
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func number(_ value: Int?) -> String {
        number(value.map(Double.init))
    }

    static func percent(_ fraction: Double?) -> String {
        guard let fraction, fraction.isFinite else { return "–" }
        return fraction.formatted(.percent.precision(.fractionLength(fraction < 0.1 && fraction > 0 ? 1 : 0)))
    }

    /// A date from Unix milliseconds.
    static func date(ms: Double?) -> Date? {
        guard let ms, ms > 0, ms.isFinite else { return nil }
        return Date(timeIntervalSince1970: ms / 1000)
    }

    static func relative(_ date: Date?) -> String {
        guard let date else { return "–" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }

    static func dateTime(_ date: Date?) -> String {
        guard let date else { return "–" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Parses rclone's RFC 3339 timestamps, which carry up to nine fractional digits.
    static func parseRFC3339(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: string) { return d }
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = frac.date(from: string) { return d }
        // Cut the fraction to milliseconds: "…:05.123456789+01:00" -> "…:05.123+01:00"
        if let dot = string.firstIndex(of: ".") {
            let rest = string[string.index(after: dot)...]
            let digits = rest.prefix(while: \.isNumber)
            let tail = rest.dropFirst(digits.count)
            let trimmed = String(string[..<dot]) + "." + String(digits.prefix(3)) + String(tail)
            if let d = frac.date(from: trimmed) { return d }
            if let d = plain.date(from: String(string[..<dot]) + String(tail)) { return d }
        }
        return nil
    }

    static func fileName(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return "–" }
        return (path as NSString).lastPathComponent
    }

    static func directory(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return "" }
        return (path as NSString).deletingLastPathComponent
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension Double {
    var clamped01: Double {
        guard isFinite else { return 0 }
        return Swift.min(1, Swift.max(0, self))
    }
}
