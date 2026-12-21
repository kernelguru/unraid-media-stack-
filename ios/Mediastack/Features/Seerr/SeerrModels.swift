import Foundation

// Modelle für die Seerr-API (/api/v1). Seerr ist der Nachfolger von
// Overseerr/Jellyseerr, die Antworten sind kompatibel.

enum SeerrMediaType: String, Codable, Hashable {
    case movie
    case tv
    case person
}

/// Verfügbarkeit eines Titels (MediaInfo.status).
enum SeerrMediaStatus: Int, Codable, Hashable {
    case unknown = 1
    case pending = 2
    case processing = 3
    case partiallyAvailable = 4
    case available = 5
    case deleted = 6

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(Int.self)
        self = SeerrMediaStatus(rawValue: raw) ?? .unknown
    }

    var label: String {
        switch self {
        case .unknown, .deleted: return "Nicht vorhanden"
        case .pending: return "Angefragt"
        case .processing: return "Wird geladen"
        case .partiallyAvailable: return "Teilweise verfügbar"
        case .available: return "Verfügbar"
        }
    }

    /// Ob man (noch) etwas anfragen kann.
    var canRequest: Bool {
        switch self {
        case .unknown, .deleted, .partiallyAvailable: return true
        case .pending, .processing, .available: return false
        }
    }
}

/// Status einer Anfrage (MediaRequest.status).
enum SeerrRequestStatus: Int, Codable, Hashable {
    case pendingApproval = 1
    case approved = 2
    case declined = 3
    case failed = 4
    case completed = 5

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(Int.self)
        self = SeerrRequestStatus(rawValue: raw) ?? .pendingApproval
    }

    var label: String {
        switch self {
        case .pendingApproval: return "Wartet auf Freigabe"
        case .approved: return "Freigegeben"
        case .declined: return "Abgelehnt"
        case .failed: return "Fehlgeschlagen"
        case .completed: return "Erledigt"
        }
    }
}

struct SeerrSeasonInfo: Codable, Hashable {
    let seasonNumber: Int
    let status: SeerrMediaStatus?
}

struct SeerrMediaInfo: Codable, Hashable {
    let id: Int?
    let tmdbId: Int?
    let tvdbId: Int?
    let status: SeerrMediaStatus?
    let seasons: [SeerrSeasonInfo]?
}

/// Ein Eintrag aus Suche oder Trending (Film, Serie oder Person).
struct SeerrResult: Codable, Hashable, Identifiable {
    let id: Int                 // TMDB-ID
    let mediaType: SeerrMediaType
    let title: String?          // Filme
    let name: String?           // Serien, Personen
    let posterPath: String?
    let backdropPath: String?
    let profilePath: String?    // Personen
    let overview: String?
    let releaseDate: String?    // Filme, "2024-05-01"
    let firstAirDate: String?   // Serien
    let voteAverage: Double?
    let mediaInfo: SeerrMediaInfo?

    var displayTitle: String { title ?? name ?? "Ohne Titel" }

    var year: String? {
        guard let date = releaseDate ?? firstAirDate, date.count >= 4 else { return nil }
        return String(date.prefix(4))
    }

    var status: SeerrMediaStatus { mediaInfo?.status ?? .unknown }

    var posterURL: URL? { SeerrImage.url(posterPath ?? profilePath, size: "w342") }
    var backdropURL: URL? { SeerrImage.url(backdropPath, size: "w780") }

    /// Stabile ID für Listen, weil Film und Serie dieselbe TMDB-ID haben können.
    var listID: String { "\(mediaType.rawValue)-\(id)" }
}

struct SeerrGenre: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
}

/// Sortierung beim Entdecken nach Genre.
enum SeerrDiscoverSort: String, CaseIterable, Identifiable, Hashable {
    case popular, rating, newest

    var id: String { rawValue }

    var label: String {
        switch self {
        case .popular: return "Beliebt"
        case .rating: return "Beste Bewertung"
        case .newest: return "Neueste"
        }
    }

    var systemImage: String {
        switch self {
        case .popular: return "flame"
        case .rating: return "star"
        case .newest: return "calendar"
        }
    }

    func value(for type: SeerrMediaType) -> String {
        switch self {
        case .popular: return "popularity.desc"
        case .rating: return "vote_average.desc"
        case .newest: return type == .tv ? "first_air_date.desc" : "primary_release_date.desc"
        }
    }
}

/// Filme oder Serien, optional auf ein Genre beschränkt.
struct SeerrDiscoverFilter: Hashable {
    var type: SeerrMediaType
    var genre: SeerrGenre?
    var sort: SeerrDiscoverSort = .popular
}

struct SeerrPage<Item: Codable & Hashable>: Codable, Hashable {
    let page: Int
    let totalPages: Int
    let totalResults: Int
    let results: [Item]
}

struct SeerrSeason: Codable, Hashable, Identifiable {
    let id: Int
    let seasonNumber: Int
    let name: String?
    let episodeCount: Int?
}

struct SeerrMovieDetails: Codable, Hashable {
    let id: Int
    let title: String
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let releaseDate: String?
    let runtime: Int?
    let voteAverage: Double?
    let mediaInfo: SeerrMediaInfo?
}

struct SeerrTvDetails: Codable, Hashable {
    let id: Int
    let name: String
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let firstAirDate: String?
    let voteAverage: Double?
    let seasons: [SeerrSeason]
    let mediaInfo: SeerrMediaInfo?
    let externalIds: ExternalIds?

    struct ExternalIds: Codable, Hashable {
        let tvdbId: Int?
    }

    /// Staffeln ohne "Specials" (Staffel 0).
    var requestableSeasons: [SeerrSeason] { seasons.filter { $0.seasonNumber > 0 } }

    func status(ofSeason number: Int) -> SeerrMediaStatus {
        mediaInfo?.seasons?.first { $0.seasonNumber == number }?.status ?? .unknown
    }
}

struct SeerrUser: Codable, Hashable {
    let id: Int
    let displayName: String?
}

struct SeerrRequestMedia: Codable, Hashable {
    let id: Int
    let tmdbId: Int?
    let mediaType: SeerrMediaType?
    let status: SeerrMediaStatus?
}

struct SeerrRequest: Codable, Hashable, Identifiable {
    let id: Int
    let status: SeerrRequestStatus
    let type: SeerrMediaType?
    let createdAt: String?
    let media: SeerrRequestMedia
    let requestedBy: SeerrUser?
    let seasons: [SeerrRequestSeason]?

    struct SeerrRequestSeason: Codable, Hashable {
        let seasonNumber: Int
    }
}

struct SeerrPageInfo: Codable, Hashable {
    let pages: Int
    let pageSize: Int
    let results: Int
    let page: Int
}

struct SeerrRequestList: Codable, Hashable {
    let pageInfo: SeerrPageInfo
    let results: [SeerrRequest]
}

/// Body für POST /request.
struct SeerrNewRequest: Encodable {
    enum Seasons: Encodable {
        case all
        case list([Int])

        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .all: try c.encode("all")
            case .list(let numbers): try c.encode(numbers)
            }
        }
    }

    let mediaType: SeerrMediaType
    let mediaId: Int
    var tvdbId: Int?
    var seasons: Seasons?
    /// Optional: Radarr/Sonarr-Server, Qualitätsprofil und Stammordner (nur für Admins/API-Key).
    var serverId: Int?
    var profileId: Int?
    var rootFolder: String?
    var is4k: Bool?
}

/// Ein in Seerr eingetragener Radarr- bzw. Sonarr-Server (GET /service/radarr).
struct SeerrArrServer: Codable, Hashable, Identifiable {
    let id: Int
    let name: String?
    let is4k: Bool?
    let isDefault: Bool?
    let activeProfileId: Int?
    let activeDirectory: String?
}

struct SeerrQualityProfile: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
}

struct SeerrRootFolder: Codable, Hashable {
    let path: String
}

/// GET /service/radarr/{id}: Server samt Qualitätsprofilen und Stammordnern.
struct SeerrArrServerDetails: Codable, Hashable {
    let server: SeerrArrServer
    let profiles: [SeerrQualityProfile]
    let rootFolders: [SeerrRootFolder]?
}

/// Einstellungen, die man vor dem Anfragen wählen kann.
struct SeerrRequestOptions: Equatable {
    var serverId: Int
    var profiles: [SeerrQualityProfile]
    var profileId: Int?
    var rootFolder: String?
}

enum SeerrImage {
    /// Seerr liefert nur Pfade; die Bilder kommen direkt vom TMDB-CDN.
    static func url(_ path: String?, size: String) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/\(size)\(path)")
    }
}

extension SeerrNewRequest {
    mutating func apply(_ options: SeerrRequestOptions?) {
        guard let options else { return }
        serverId = options.serverId
        profileId = options.profileId
        rootFolder = options.rootFolder
        is4k = false
    }
}
