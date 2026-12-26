import Foundation

/// Ein Grund, warum ein Dienst nicht „Läuft“ meldet. Der angezeigte Zustand wird aus
/// diesen Gründen abgeleitet, damit es keine Warnung ohne Erklärung gibt.
struct ServiceIssue: Identifiable, Equatable {
    /// .warning oder .error
    var severity: ServiceState
    /// Woher der Hinweis kommt, z. B. „InfiniDysk“
    var source: String
    var message: String

    var id: String { source + "|" + message }

    static func warning(_ source: String, _ message: String) -> ServiceIssue {
        ServiceIssue(severity: .warning, source: source, message: message)
    }

    static func error(_ source: String, _ message: String) -> ServiceIssue {
        ServiceIssue(severity: .error, source: source, message: message)
    }
}

extension Array where Element == ServiceIssue {
    /// Schwerster Zustand, ohne Einträge .ok
    var state: ServiceState {
        if contains(where: { $0.severity == .error }) { return .error }
        return isEmpty ? .ok : .warning
    }

    /// Störungen vor Warnungen, sonst in der ursprünglichen Reihenfolge
    var sortedBySeverity: [ServiceIssue] {
        filter { $0.severity == .error } + filter { $0.severity != .error }
    }
}

// MARK: - InfiniDysk 2.x

extension InfiniSnapshot {
    var issues: [ServiceIssue] {
        let source = "InfiniDysk"
        var list: [ServiceIssue] = []

        if status.mount.enabled && !status.mount.mounted {
            list.append(.error(source, "Mount nicht eingehängt" + (status.mount.reason.map { ": \($0)" } ?? "")))
        }
        if let error = live?.writerError {
            list.append(.error(source, "Schreibfehler: \(error)"))
        }
        for provider in providerStates {
            let name = live?.providers.first { $0.key == provider.id }?.name ?? "ohne Namen"
            let detail = provider.error.map { ": \($0)" } ?? ""
            switch provider.state {
            case "failing":
                list.append(.error(source, "Provider \(name) nicht erreichbar\(detail)"))
            case "login_rejected":
                list.append(.error(source, "Provider \(name) lehnt die Anmeldung ab\(detail)"))
            case "paused":
                list.append(.warning(source, "Provider \(name) nach Fehlern vorübergehend pausiert"))
            default:
                break
            }
        }
        if problemFiles > 0 {
            let parts = health.filter { $0.state.isProblem && $0.files > 0 }
                .map { "\($0.state.label): \(Fmt.number($0.files))" }
            list.append(.warning(source, "Bibliothek: \(Fmt.number(problemFiles)) \(problemFiles == 1 ? "Datei" : "Dateien") mit Problemen (\(parts.joined(separator: ", ")))"))
        }
        if let warning = status.backupWarning {
            list.append(.warning(source, "Backup: \(warning)"))
        }
        return list
    }
}

// MARK: - InfiniDysk 1.x

extension InfiniV1Snapshot {
    var issues: [ServiceIssue] {
        let source = "InfiniDysk"
        var list: [ServiceIssue] = []

        for provider in overview.providers {
            let detail = provider.lastFailure.map { ": \($0)" } ?? ""
            switch provider.circuit {
            case .error:
                list.append(.error(source, "Provider \(provider.name) nach Fehlern gesperrt\(detail)"))
            case .warning:
                list.append(.warning(source, "Provider \(provider.name) läuft nur probeweise\(detail)"))
            default:
                break
            }
        }
        if overview.errorsPerMinute > 0 && overview.articlesPerMinute == 0 {
            list.append(.error(source, "Alle Abrufe der letzten Minute sind fehlgeschlagen"))
        }
        for provider in usage where provider.overLimit {
            list.append(.warning(source, "Datenlimit von \(provider.nickname ?? provider.host) überschritten"))
        }
        if problemFiles > 0 {
            list.append(.warning(source, "Bibliothek: \(Fmt.number(problemFiles)) \(problemFiles == 1 ? "Datei" : "Dateien") mit Problemen"))
        }
        return list
    }
}

// MARK: - rclone

extension RcloneSnapshot {
    var issues: [ServiceIssue] {
        let source = "rclone"
        var list: [ServiceIssue] = []
        let detail = stats.lastError.map { ", zuletzt: \($0)" } ?? ""

        if stats.fatalError {
            list.append(.error(source, "Schwerer Fehler\(detail)"))
        } else if stats.errors > 0 {
            list.append(.warning(source, "\(Fmt.number(stats.errors)) Fehler seit dem Start\(detail)"))
        }
        for cache in vfs {
            if cache.outOfSpace {
                list.append(.warning(source, "Kein Speicherplatz mehr für den Cache von \(cache.name)"))
            }
            if cache.cacheErrored > 0 {
                list.append(.warning(source, "Cache von \(cache.name): \(Fmt.number(cache.cacheErrored)) \(cache.cacheErrored == 1 ? "Datei" : "Dateien") mit Fehlern"))
            }
        }
        return list
    }
}
