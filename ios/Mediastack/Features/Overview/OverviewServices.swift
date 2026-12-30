import Foundation

enum OverviewServiceError: LocalizedError {
    case missingKey(String)
    case http(Int)
    case unreadable

    var errorDescription: String? {
        switch self {
        case .missingKey(let name): return "Kein API-Key für \(name) hinterlegt"
        case .http(401), .http(403): return "Zugriff verweigert (API-Key prüfen)"
        case .http(let code): return "Server antwortet mit HTTP \(code)"
        case .unreadable: return "Antwort nicht lesbar"
        }
    }
}

private var overviewSession: URLSession {
    AppNetwork.session(named: "overviewSession") {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return c
    }
}

private func fetch(_ request: URLRequest) async throws -> Data {
    let (data, response) = try await overviewSession.data(for: request)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(code) else { throw OverviewServiceError.http(code) }
    return data
}

// MARK: - Jellyfin / Emby: was gerade läuft

struct MediaServerClient: Sendable {
    var endpoint: OverviewEndpoint

    /// Basis-Pfad: Emby liegt unter /emby, Jellyfin direkt unter /.
    private var apiBase: URL {
        endpoint.kind == .emby ? endpoint.baseURL.appending(path: "emby") : endpoint.baseURL
    }

    func activeSessions() async throws -> [MediaSession] {
        guard let key = endpoint.apiKey, !key.isEmpty else { throw OverviewServiceError.missingKey(endpoint.name) }
        var url = apiBase.appending(path: "Sessions")
        url.append(queryItems: [URLQueryItem(name: "activeWithinSeconds", value: "960")])
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if endpoint.kind == .emby {
            req.setValue(key, forHTTPHeaderField: "X-Emby-Token")
        } else {
            // Jellyfin 10.11+: X-Emby-Token ist veraltet, Authorization-Header ist der offizielle Weg.
            req.setValue("MediaBrowser Token=\"\(key)\"", forHTTPHeaderField: "Authorization")
        }
        let data = try await fetch(req)
        guard let raw = try? JSONDecoder().decode([RawSession].self, from: data) else {
            throw OverviewServiceError.unreadable
        }
        return raw.compactMap(session(from:))
    }

    private func session(from s: RawSession) -> MediaSession? {
        guard let item = s.NowPlayingItem, let name = item.Name else { return nil }
        let isEpisode = item.type == "Episode"
        var subtitle: String?
        if isEpisode {
            let se = [item.ParentIndexNumber.map { String(format: "S%02d", $0) },
                      item.IndexNumber.map { String(format: "E%02d", $0) }].compactMap { $0 }.joined()
            subtitle = [se.isEmpty ? nil : se, name].compactMap { $0 }.joined(separator: " · ")
        } else if let year = item.ProductionYear {
            subtitle = String(year)
        }
        let title = isEpisode ? (item.SeriesName ?? name) : name

        var progress: Double?
        var remaining: TimeInterval?
        if let total = item.RunTimeTicks, total > 0 {
            let pos = s.PlayState?.PositionTicks ?? 0
            progress = min(max(Double(pos) / Double(total), 0), 1)
            remaining = Double(total - pos) / 10_000_000
        }

        let imageItem = isEpisode ? (item.SeriesId ?? item.Id) : item.Id
        var imageURL: URL?
        if let imageItem {
            var u = apiBase.appending(path: "Items/\(imageItem)/Images/Primary")
            u.append(queryItems: [URLQueryItem(name: "maxHeight", value: "180")])
            imageURL = u
        }

        let (method, detail) = playback(s)
        return MediaSession(
            id: s.Id ?? UUID().uuidString,
            user: s.UserName, client: s.Client, device: s.DeviceName,
            title: title, subtitle: subtitle, itemType: item.type, imageURL: imageURL,
            progress: progress, remaining: remaining,
            isPaused: s.PlayState?.IsPaused ?? false,
            method: method, detail: detail, server: endpoint.name)
    }

    /// PlayMethod und TranscodingInfo: Transcode nur, wenn das Video umgerechnet wird.
    private func playback(_ s: RawSession) -> (PlaybackMethod, String?) {
        let raw = s.PlayState?.PlayMethod ?? ""
        let t = s.TranscodingInfo
        var notes: [String] = []
        let method: PlaybackMethod
        if raw == "Transcode" && t?.IsVideoDirect != true {
            method = .transcode
            if let c = t?.VideoCodec { notes.append(c.uppercased()) }
            if let h = t?.Height { notes.append("\(h)p") }
            let hw = t?.VideoEncoderIsHardware == true || !((t?.HardwareAccelerationType ?? "none").lowercased() == "none")
            notes.append(hw ? "Hardware" : "Software")
        } else if raw == "Transcode" || raw == "DirectStream" {
            method = .directStream
            if t?.IsAudioDirect == false, let a = t?.AudioCodec { notes.append("Audio → " + a.uppercased()) }
            else { notes.append("Container wird umgepackt") }
        } else {
            method = .directPlay
        }
        if let b = t?.Bitrate, b > 0 { notes.append(Fmt.bitrate(kbps: b / 1000)) }
        let reasons = (t?.TranscodeReasons ?? []).compactMap { Self.reasonText[$0] }
        if !reasons.isEmpty, method != .directPlay { notes.append(reasons.joined(separator: ", ")) }
        return (method, notes.isEmpty ? nil : notes.joined(separator: " · "))
    }

    private static let reasonText: [String: String] = [
        "ContainerNotSupported": "Container", "VideoCodecNotSupported": "Videocodec", "AudioCodecNotSupported": "Audiocodec",
        "ContainerBitrateExceedsLimit": "Bitrate zu hoch", "VideoBitrateNotSupported": "Bitrate zu hoch",
        "AudioChannelsNotSupported": "Audiokanäle", "SubtitleCodecNotSupported": "Untertitel", "VideoResolutionNotSupported": "Auflösung",
        "VideoLevelNotSupported": "Video-Level", "VideoProfileNotSupported": "Video-Profil", "VideoRangeTypeNotSupported": "HDR",
        "DirectPlayError": "Direct Play fehlgeschlagen",
    ]

    // Feldnamen wie in der Jellyfin/Emby-API (PascalCase)
    private struct RawSession: Decodable {
        var Id: String?
        var UserName: String?
        var Client: String?
        var DeviceName: String?
        var NowPlayingItem: RawItem?
        var PlayState: RawPlayState?
        var TranscodingInfo: RawTranscoding?
    }
    private struct RawItem: Decodable {
        var Id: String?
        var Name: String?
        var SeriesName: String?
        var SeriesId: String?
        var type: String?
        var ParentIndexNumber: Int?
        var IndexNumber: Int?
        var ProductionYear: Int?
        var RunTimeTicks: Int64?

        enum CodingKeys: String, CodingKey {
            case Id, Name, SeriesName, SeriesId, ParentIndexNumber, IndexNumber, ProductionYear, RunTimeTicks
            case type = "Type"
        }
    }
    private struct RawPlayState: Decodable {
        var PositionTicks: Int64?
        var IsPaused: Bool?
        var PlayMethod: String?
    }
    private struct RawTranscoding: Decodable {
        var IsVideoDirect: Bool?
        var IsAudioDirect: Bool?
        var VideoCodec: String?
        var AudioCodec: String?
        var Bitrate: Int?
        var Height: Int?
        var TranscodeReasons: [String]?
        var VideoEncoderIsHardware: Bool?        // Emby
        var HardwareAccelerationType: String?    // Jellyfin
    }
}

// MARK: - Plex: was gerade läuft

struct PlexSessionsClient: Sendable {
    var endpoint: OverviewEndpoint

    func activeSessions() async throws -> [MediaSession] {
        guard let token = endpoint.apiKey, !token.isEmpty else { throw OverviewServiceError.missingKey(endpoint.name) }
        let client = PlexServerClient(baseURL: endpoint.baseURL, token: token)
        return try await client.sessions().map { item in
            let (method, detail) = item.playback
            var remaining: TimeInterval?
            if let d = item.duration { remaining = Double(d - (item.viewOffset ?? 0)) / 1000 }
            return MediaSession(
                id: "plex-" + item.id, user: item.User?.title,
                client: item.Player?.product, device: item.Player?.title ?? item.Player?.device,
                title: item.mainTitle, subtitle: item.subtitle,
                itemType: item.isEpisode ? "Episode" : (item.isTrack ? "Audio" : "Movie"),
                imageURL: client.imageURL(item.posterPath, width: 80, height: 120),
                progress: item.progress, remaining: remaining,
                isPaused: item.Player?.state == "paused",
                method: method, detail: detail, server: endpoint.name)
        }
    }
}

// MARK: - InfiniDysk: Warteschlange und Verlauf (SABnzbd-kompatibel)

struct InfiniDyskClient: Sendable {
    var endpoint: OverviewEndpoint

    func status(historyLimit: Int = 5) async throws -> InfiniDyskStatus {
        guard let key = endpoint.apiKey, !key.isEmpty else { throw OverviewServiceError.missingKey(endpoint.name) }
        async let q = fetch(request(mode: "queue", key: key, extra: []))
        async let h = fetch(request(mode: "history", key: key, extra: [URLQueryItem(name: "limit", value: String(historyLimit))]))
        let (qData, hData) = try await (q, h)

        guard let queue = try? JSONDecoder().decode(QueueResponse.self, from: qData) else {
            throw OverviewServiceError.unreadable
        }
        // Verlauf ist ein Zusatz – wenn er nicht lesbar ist, trotzdem die Queue zeigen.
        let history = (try? JSONDecoder().decode(HistoryResponse.self, from: hData))?.history?.slots ?? []

        return InfiniDyskStatus(
            paused: queue.queue?.paused ?? false,
            queue: (queue.queue?.slots ?? []).enumerated().map { i, s in
                InfiniDyskQueueItem(
                    id: s.nzo_id ?? "q\(i)",
                    name: s.filename ?? "Unbenannt",
                    category: s.cat,
                    status: s.status,
                    progress: s.percentage?.value.map { min(max($0 / 100, 0), 1) },
                    timeLeft: s.timeleft)
            },
            history: history.prefix(historyLimit).enumerated().map { i, s in
                InfiniDyskHistoryItem(
                    id: s.nzo_id ?? "h\(i)",
                    name: s.name ?? s.nzb_name ?? "Unbenannt",
                    category: s.category,
                    failed: (s.status ?? "").lowercased() == "failed",
                    failMessage: (s.fail_message?.isEmpty ?? true) ? nil : s.fail_message,
                    completed: s.completed?.value.map { Date(timeIntervalSince1970: $0) })
            })
    }

    private func request(mode: String, key: String, extra: [URLQueryItem]) -> URLRequest {
        var url = endpoint.baseURL.appending(path: "api")
        url.append(queryItems: [URLQueryItem(name: "mode", value: mode),
                                URLQueryItem(name: "output", value: "json"),
                                URLQueryItem(name: "apikey", value: key)] + extra)
        return URLRequest(url: url)
    }

    private struct QueueResponse: Decodable {
        var queue: Queue?
        struct Queue: Decodable {
            var paused: Bool?
            var slots: [Slot]?
        }
        struct Slot: Decodable {
            var nzo_id: String?
            var filename: String?
            var cat: String?
            var status: String?
            var percentage: LossyNumber?
            var timeleft: String?
        }
    }

    private struct HistoryResponse: Decodable {
        var history: History?
        struct History: Decodable { var slots: [Slot]? }
        struct Slot: Decodable {
            var nzo_id: String?
            var name: String?
            var nzb_name: String?
            var category: String?
            var status: String?
            var fail_message: String?
            var completed: LossyNumber?
        }
    }
}
