import Foundation

// Datenmodelle der Übersicht. Alles, was aus ServerStore kommt (apps.json,
// status.json), wird in OverviewServerStoreAdapter.swift auf
// OverviewServerSnapshot abgebildet, damit die Kacheln nur diese Typen kennen.

// MARK: - Eingaben aus dem Grundgerüst

struct OverviewEndpoint: Sendable, Equatable {
    enum Kind: String, Sendable { case jellyfin, emby, plex, infinidysk }
    var kind: Kind
    var name: String          // Anzeigename aus apps.json ("Jellyfin", "Emby", "InfiniDysk")
    var baseURL: URL          // z.B. http://192.168.1.10:8096/ oder https://jellyfin.example.lan/
    var apiKey: String?       // aus apps.json "key"
    var adminKey: String? = nil   // aus apps.json "admin_key" (InfiniDysk 2.x, Admin-API)
    var ndVersion: Int? = nil     // aus apps.json "nd_ver" (2 = InfiniDysk 2.x)
}

struct OverviewServiceState: Sendable, Equatable, Identifiable {
    var name: String
    var up: Bool
    var id: String { name }
}

struct OverviewServerSnapshot: Sendable, Equatable {
    var serverName: String?
    var services: [OverviewServiceState] = []
    var checked: Date?
    var isStale = false
    var mountOK: Bool?
    var mountDetail: String?
    var mountPath: String?
    var mediaServer: OverviewEndpoint?
    /// Plex als zweiter Mediaserver (nur mit Plex-Anmeldung in der App)
    var plex: OverviewEndpoint?
    var infiniDysk: OverviewEndpoint?

    var onlineCount: Int { services.filter(\.up).count }
    func isUp(_ name: String) -> Bool? { services.first { $0.name == name }?.up }
}

// MARK: - Ladezustand je Kachel

enum OverviewLoad<Value> {
    case idle
    case loading
    case loaded(Value)
    case failed(String)

    var value: Value? {
        if case .loaded(let v) = self { return v }
        return nil
    }
}

extension OverviewLoad: Sendable where Value: Sendable {}

// MARK: - Log (mediastack-agent /api/log)

struct OverviewJobState: Sendable, Equatable {
    var running: Bool
    var action: String?
    var started: String?
    var rc: Int?
}

struct OverviewLogSnapshot: Sendable, Equatable {
    var lines: [String]
    var job: OverviewJobState?
}

enum OverviewLogError: Error {
    /// Kein gültiges Agent-Token (401) – Admin-Login nötig.
    case notLoggedIn
}

/// Liefert die letzten Log-Zeilen. Wird vom AgentClient des Admin-Bereichs
/// implementiert (siehe Adapter-Extension), damit es nur einen Agent-Client gibt.
protocol OverviewLogSource: Sendable {
    func recentLog(maxLines: Int) async throws -> OverviewLogSnapshot
}

// MARK: - Streams (Jellyfin/Emby /Sessions)

struct MediaSession: Sendable, Identifiable, Equatable {
    var id: String
    var user: String?
    var client: String?
    var device: String?
    var title: String
    var subtitle: String?          // z.B. "S01E03 · Pilot" oder Jahr
    var itemType: String?
    var imageURL: URL?
    var progress: Double?          // 0...1
    var remaining: TimeInterval?
    var isPaused: Bool
    var method: PlaybackMethod
    /// z. B. "HEVC → H.264 · 720p · Hardware · 6,2 Mbit/s"
    var detail: String? = nil
    /// Mediaserver, wenn mehrere laufen ("Emby", "Plex")
    var server: String? = nil

    var isTranscoding: Bool { method == .transcode }
}

enum PlaybackMethod: String, Sendable, Equatable {
    case directPlay, directStream, transcode

    var label: String {
        switch self {
        case .directPlay: return "Direct Play"
        case .directStream: return "Direct Stream"
        case .transcode: return "Transcode"
        }
    }
}

// MARK: - InfiniDysk (SABnzbd-kompatible API auf Port 3000)

struct InfiniDyskQueueItem: Sendable, Identifiable, Equatable {
    var id: String
    var name: String
    var category: String?
    var status: String?
    var progress: Double?          // 0...1
    var timeLeft: String?
}

struct InfiniDyskHistoryItem: Sendable, Identifiable, Equatable {
    var id: String
    var name: String
    var category: String?
    var failed: Bool
    var failMessage: String?
    var completed: Date?
}

struct InfiniDyskStatus: Sendable, Equatable {
    var paused: Bool
    var queue: [InfiniDyskQueueItem]
    var history: [InfiniDyskHistoryItem]
}

// MARK: - Hilfen fürs lockere Dekodieren (SABnzbd liefert Zahlen oft als String)

struct LossyNumber: Decodable, Sendable {
    var value: Double?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let d = try? c.decode(Double.self) { value = d }
        else if let s = try? c.decode(String.self) { value = Double(s.trimmingCharacters(in: .whitespaces)) }
        else { value = nil }
    }
}

struct LossyString: Decodable, Sendable {
    var value: String?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = s }
        else if let i = try? c.decode(Int.self) { value = String(i) }
        else if let d = try? c.decode(Double.self) { value = String(d) }
        else { value = nil }
    }
}

enum OverviewText {
    /// Entfernt ANSI-Farbcodes, die mediastack.sh in die Ausgabe schreibt.
    static func stripANSI(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
    }
}
