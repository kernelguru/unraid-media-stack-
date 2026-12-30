import Foundation

/// Aktionen, die der Agent über POST /api/run startet (Auswahl aus ACTIONS in agent.py).
enum AgentAction: String, CaseIterable, Identifiable, Sendable {
    case update
    case fullUpdate = "full-update"
    case doctor
    case selfUpdate = "self-update"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .update: "Update"
        case .fullUpdate: "Full-Update"
        case .doctor: "Doctor"
        case .selfUpdate: "Self-Update"
        }
    }

    var summary: String {
        switch self {
        case .update: "Geänderte Einstellungen übernehmen, ohne Image-Download."
        case .fullUpdate: "Alle Images neu laden und Container mit neuem Image neu anlegen."
        case .doctor: "Mount prüfen und automatisch reparieren."
        case .selfUpdate: "Neueste Version von mediastack.sh laden."
        }
    }

    var systemImage: String {
        switch self {
        case .update: "arrow.triangle.2.circlepath"
        case .fullUpdate: "square.and.arrow.down.on.square"
        case .doctor: "stethoscope"
        case .selfUpdate: "arrow.down.doc"
        }
    }

    /// Titel für eine Aktion aus job.action, auch für Aktionen, die die App nicht anbietet.
    static func title(for raw: String?) -> String {
        guard let raw else { return "Aktion" }
        return AgentAction(rawValue: raw)?.title ?? raw
    }
}

/// Zustand des letzten bzw. laufenden Script-Laufs (job_state() im Agent).
struct AgentJob: Decodable, Equatable, Sendable {
    var running: Bool
    var action: String?
    /// Container bei action "update-ct" (ab API 3)
    var target: String?
    /// Format "%Y-%m-%dT%H:%M:%S%z", z. B. 2026-12-18T22:33:04+0100
    var started: String?
    /// Exit-Code, nil solange der Lauf läuft oder es noch keinen gab; -1 = ohne Exit-Code beendet.
    var rc: Int?

    var startedDate: Date? {
        guard let started else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return f.date(from: started)
    }

    var succeeded: Bool? { running ? nil : rc.map { $0 == 0 } }

    /// Anzeigename, z. B. "Full-Update" oder "Update radarr".
    var title: String {
        if action == "update-ct" { return "Update " + (target ?? "Container") }
        if action == "infinidysk-version" { return "InfiniDysk " + (target ?? "Version") }
        return AgentAction.title(for: action)
    }
}

struct AgentContainer: Decodable, Identifiable, Equatable, Sendable {
    var name: String
    var running: Bool
    /// Docker-Status, z. B. "Up 3 hours"
    var status: String?
    var id: String { name }
}

struct AgentImageCheck: Decodable, Equatable, Sendable {
    var container: String
    var image: String
    /// true = neues Image verfügbar, nil = unklar
    var update: Bool?
}

/// Antwort von GET /api/info.
struct AgentInfo: Decodable, Equatable, Sendable {
    struct Images: Decodable, Equatable, Sendable {
        var checked: Double?
        var busy: Bool
        var items: [AgentImageCheck]
    }

    /// API-Version des Agents; fehlt bei Script-Versionen vor 4.8.0.
    var api: Int?
    var local: String?
    var remote: String?
    var update: Bool
    var job: AgentJob
    var authed: Bool
    /// InfiniDysk-Hauptversion (1 oder 2) auf dem Server.
    var nd_ver: Int?
    /// Ab API 3: einzelne Container per run "update-ct" aktualisieren.
    var canUpdateContainers: Bool { (api ?? 0) >= 3 }
    /// Ab API 4: InfiniDysk-2.x-Version wählen (GET /api/infinidysk, run "infinidysk-version").
    var canChooseInfinidysk: Bool { (api ?? 0) >= 4 && nd_ver == 2 }
    /// Ab API 2: vorhandene Container, die POST /api/restart kennt.
    var containers: [AgentContainer]?
    var images: Images?

    func imageUpdate(for container: String) -> Bool {
        images?.items.first { $0.container == container }?.update == true
    }
}

/// Antwort von GET /api/log?offset=N.
struct AgentLogChunk: Decodable, Sendable {
    var data: String
    var offset: Int
    var job: AgentJob
}

/// Die letzten Zeilen des Protokolls, für Kacheln und Vorschauen.
struct AgentLogTail: Sendable {
    var lines: [String]
    var job: AgentJob
}

enum AgentText {
    /// Entfernt Farbcodes und Wagenrückläufe wie das Web-Dashboard.
    static func clean(_ text: String) -> String {
        let ansi = try! NSRegularExpression(pattern: "\u{1B}\\[[0-9;?]*[A-Za-z]")
        let range = NSRange(text.startIndex..., in: text)
        return ansi.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .replacingOccurrences(of: "\r", with: "")
    }
}

// MARK: InfiniDysk-Versionsauswahl (GET /api/infinidysk, ab API 4)

/// Eine wählbare Version: Kanal (latest, nightly) oder Release-Tag.
struct NDVersionOption: Decodable, Identifiable, Equatable, Sendable {
    var tag: String
    /// "channel", "release" oder "pre" (Vorabversion)
    var kind: String
    var digest: String?
    /// Bei Kanälen: das Release mit demselben Image, z. B. latest -> v2.3.0
    var resolves: String?
    /// "ok" = lief stabil, "bad" = startete nicht (Rollback), nil = noch nie probiert
    var status: String?
    var tested: String?
    var why: String?
    var running: Bool
    var stable: Bool

    var id: String { tag }

    var title: String {
        switch tag {
        case "latest": "latest" + (resolves.map { " (\($0))" } ?? "")
        case "nightly": "nightly"
        default: kind == "pre" ? "\(tag) (Vorabversion)" : tag
        }
    }

    var subtitle: String {
        switch tag {
        case "latest": "Neuestes Release"
        case "nightly": "Täglicher Build, kann wackeln"
        default: kind == "pre" ? "Vorabversion" : "Release"
        }
    }

    /// Vorab-/Nightly-Builds können die Datenbank umbauen.
    var risky: Bool { tag == "nightly" || kind == "pre" }
}

struct NDHistoryEntry: Decodable, Identifiable, Equatable, Sendable {
    var at: String
    var tag: String
    var version: String
    var ok: Bool
    var why: String?
    var id: String { at + tag }
}

struct NDImageInfo: Decodable, Equatable, Sendable {
    var version: String?
    var digest: String?
    var running: Bool?
    var since: String?
}

struct NDVersions: Decodable, Equatable, Sendable {
    var target: String?
    var image_fixed: Bool?
    var auto_update: Bool?
    var platform: String?
    var running: NDImageInfo?
    var stable: NDImageInfo?
    var history: [NDHistoryEntry]
    var options: [NDVersionOption]
    var checked: Double?
    var error: String?
    var job: AgentJob?
}


/// system["plex-watchlist"] aus GET /api/info.
struct WatchlistBridge: Decodable, Sendable, Equatable {
    var running: Bool?
    var summary: Summary?

    struct Summary: Decodable, Sendable, Equatable {
        var t: Double?
        var count: Int?
        var requested: Int?
        var error: String?
        var recent: [String]?
        var interval: Int?
    }

    var lastSync: Date? { summary?.t.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil } }
}

/// GET /api/indexerstats?days=N (Prowlarr, über den Agent).
struct IndexerStats: Decodable, Sendable, Equatable {
    var days: Int
    var tiers_on: Bool?
    var indexers: [Indexer]

    struct Indexer: Decodable, Sendable, Equatable, Identifiable {
        var id: Int?
        var name: String
        var queries: Int
        var grabs: Int
        var rss: Int
        var failed: Int
        var avg_ms: Double
        var tier: Int?

        var stableID: Int { id ?? abs(name.hashValue) }
        /// Aufrufe = Suchen + RSS (Prowlarr zählt sie getrennt)
        var calls: Int { queries + rss }
    }
}
