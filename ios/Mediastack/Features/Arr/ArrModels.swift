import Foundation

// Modelle für Radarr/Sonarr (/api/v3). Fast alles optional, weil sich die Felder
// zwischen Radarr 5/6 und Sonarr 3/4 leicht unterscheiden.

struct ArrQualityProfile: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
}

struct ArrRootFolder: Codable, Hashable, Identifiable {
    let id: Int
    let path: String
    let freeSpace: Int64?
}

struct ArrImage: Codable, Hashable {
    let coverType: String?
    let remoteUrl: String?
}

extension Array where Element == ArrImage {
    /// Poster direkt von TMDB/TVDB (remoteUrl), damit kein API-Key in Bild-URLs nötig ist.
    var posterURL: URL? {
        guard let raw = first(where: { $0.coverType == "poster" })?.remoteUrl else { return nil }
        return URL(string: raw)
    }

    var fanartURL: URL? {
        guard let raw = first(where: { $0.coverType == "fanart" })?.remoteUrl else { return nil }
        return URL(string: raw)
    }
}

struct ArrQualityName: Codable, Hashable {
    let name: String?
}

/// {"quality": {"name": "Bluray-1080p"}, "revision": ...}
struct ArrQuality: Codable, Hashable {
    let quality: ArrQualityName?

    var name: String { quality?.name ?? "Unbekannt" }
}

struct ArrLanguage: Codable, Hashable {
    let name: String?
}

struct ArrMovieFile: Codable, Hashable {
    let relativePath: String?
    let size: Int64?
    let quality: ArrQuality?
}

struct ArrMovie: Codable, Hashable, Identifiable {
    let id: Int
    let title: String
    let year: Int?
    let tmdbId: Int?
    let overview: String?
    let monitored: Bool
    let hasFile: Bool?
    let sizeOnDisk: Int64?
    let qualityProfileId: Int?
    let status: String?
    let runtime: Int?
    let path: String?
    let images: [ArrImage]?
    let movieFile: ArrMovieFile?

    var posterURL: URL? { images?.posterURL }
    var isAvailable: Bool { hasFile ?? (movieFile != nil) }
}

struct ArrSeasonStatistics: Codable, Hashable {
    let episodeFileCount: Int?
    let episodeCount: Int?
    let totalEpisodeCount: Int?
    let sizeOnDisk: Int64?
    let percentOfEpisodes: Double?
}

struct ArrSeason: Codable, Hashable, Identifiable {
    let seasonNumber: Int
    let monitored: Bool
    let statistics: ArrSeasonStatistics?

    var id: Int { seasonNumber }
    var title: String { seasonNumber == 0 ? "Specials" : "Staffel \(seasonNumber)" }
}

struct ArrSeriesStatistics: Codable, Hashable {
    let seasonCount: Int?
    let episodeFileCount: Int?
    let episodeCount: Int?
    let totalEpisodeCount: Int?
    let sizeOnDisk: Int64?
    let percentOfEpisodes: Double?
}

struct ArrSeries: Codable, Hashable, Identifiable {
    let id: Int
    let title: String
    let year: Int?
    let tvdbId: Int?
    let overview: String?
    let monitored: Bool
    let qualityProfileId: Int?
    let status: String?
    let network: String?
    let path: String?
    let images: [ArrImage]?
    let seasons: [ArrSeason]?
    let statistics: ArrSeriesStatistics?

    var posterURL: URL? { images?.posterURL }

    /// Folgen vorhanden / erwartet (ohne Specials, wie in Sonarr).
    var episodeText: String? {
        guard let have = statistics?.episodeFileCount, let total = statistics?.episodeCount else { return nil }
        return "\(have)/\(total) Folgen"
    }

    var isComplete: Bool {
        guard let have = statistics?.episodeFileCount, let total = statistics?.episodeCount else { return false }
        return total > 0 && have >= total
    }
}

struct ArrEpisodeFile: Codable, Hashable {
    let size: Int64?
    let quality: ArrQuality?
}

/// Eine Folge aus Sonarr (GET /api/v3/episode?seriesId=…).
struct ArrEpisode: Codable, Hashable, Identifiable {
    let id: Int
    let seriesId: Int?
    let seasonNumber: Int
    let episodeNumber: Int
    let title: String?
    let airDateUtc: String?
    let hasFile: Bool?
    let monitored: Bool
    let episodeFile: ArrEpisodeFile?

    /// "E03" bzw. "S01E03".
    var code: String { String(format: "E%02d", episodeNumber) }
    var fullCode: String { String(format: "S%02dE%02d", seasonNumber, episodeNumber) }

    var airDate: Date? {
        guard let raw = airDateUtc else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: raw) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: raw)
    }

    var isAvailable: Bool { hasFile ?? (episodeFile != nil) }

    /// Noch nicht ausgestrahlt (oder ohne Datum).
    var isUpcoming: Bool { airDate.map { $0 > Date() } ?? true }

    /// Lieber eine Kopie mit neuem Überwachungsstatus als ein var-Feld.
    func with(monitored: Bool) -> ArrEpisode {
        ArrEpisode(id: id, seriesId: seriesId, seasonNumber: seasonNumber, episodeNumber: episodeNumber,
                   title: title, airDateUtc: airDateUtc, hasFile: hasFile, monitored: monitored,
                   episodeFile: episodeFile)
    }
}

/// Eintrag der Download-Warteschlange (nur die Felder, die wir zum Ersetzen brauchen).
struct ArrQueueItem: Decodable, Hashable, Identifiable {
    let id: Int
    let movieId: Int?
    let seriesId: Int?
    let seasonNumber: Int?
    let episodeId: Int?
    let episode: Episode?
    let title: String?

    struct Episode: Decodable, Hashable {
        let id: Int?
        let seasonNumber: Int?
    }

    var season: Int? { seasonNumber ?? episode?.seasonNumber }
    var episodeID: Int? { episodeId ?? episode?.id }
}

/// Ein Treffer der manuellen Suche.
struct ArrRelease: Decodable, Hashable, Identifiable {
    let guid: String
    let indexerId: Int
    let title: String
    let indexer: String?
    let size: Int64?
    let quality: ArrQuality?
    let ageHours: Double?
    let age: Int?
    let seeders: Int?
    let leechers: Int?
    let downloadProtocol: String?
    let approved: Bool?
    let rejected: Bool?
    let rejections: [ArrRejection]?
    let languages: [ArrLanguage]?
    let customFormatScore: Int?
    let fullSeason: Bool?
    let episodeNumbers: [Int]?
    let seasonNumber: Int?

    enum CodingKeys: String, CodingKey {
        case guid, indexerId, title, indexer, size, quality, ageHours, age, seeders, leechers
        case downloadProtocol = "protocol"
        case approved, rejected, rejections, languages, customFormatScore, fullSeason, episodeNumbers, seasonNumber
    }

    var id: String { "\(indexerId)|\(guid)" }

    var isRejected: Bool { rejected ?? !(approved ?? true) }

    var isTorrent: Bool { downloadProtocol?.lowercased() == "torrent" }

    /// Alter in Stunden (Radarr/Sonarr liefern ageHours, ältere Versionen nur age in Tagen).
    var hoursOld: Double? { ageHours ?? age.map { Double($0) * 24 } }

    var ageText: String? {
        guard let hours = hoursOld else { return nil }
        if hours < 1 { return "< 1 Std." }
        if hours < 48 { return "\(Int(hours)) Std." }
        let days = Int(hours / 24)
        if days < 60 { return "\(days) Tage" }
        return "\(days / 30) Mon."
    }

    var languageText: String? {
        let names = (languages ?? []).compactMap(\.name).filter { $0 != "Unknown" }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    /// Bei Serien: "Staffelpaket" oder "S01E03".
    var episodeLabel: String? {
        if fullSeason == true { return "Staffelpaket" }
        guard let numbers = episodeNumbers, !numbers.isEmpty else { return nil }
        let season = seasonNumber.map { String(format: "S%02d", $0) } ?? ""
        return season + numbers.map { String(format: "E%02d", $0) }.joined()
    }
}

/// Ablehnungsgrund. Ältere Versionen liefern Texte, neuere Objekte mit "reason".
struct ArrRejection: Decodable, Hashable {
    let text: String

    init(from decoder: Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            self.text = text
            return
        }
        let container = try decoder.container(keyedBy: Keys.self)
        text = (try? container.decode(String.self, forKey: .reason))
            ?? (try? container.decode(String.self, forKey: .message))
            ?? "Abgelehnt"
    }

    private enum Keys: String, CodingKey { case reason, message }
}
