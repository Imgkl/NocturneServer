import Foundation
import FluentKit
import FluentSQLiteDriver
import Hummingbird

// MARK: - Movie Model (slim FK stub to Jellyfin)
final class Movie: Model, @unchecked Sendable {
    static let schema = "movies"

    @ID(key: .id)
    var id: UUID?

    @Field(key: "jellyfin_id")
    var jellyfinId: String

    @OptionalField(key: "last_seen_at")
    var lastSeenAt: Date?

    /// Jellyfin's per-user watched flag, refreshed on every sync.
    @Field(key: "played")
    var played: Bool

    @OptionalField(key: "last_played_date")
    var lastPlayedDate: String?

    /// Jellyfin's tag of the wide picture. Changes with the picture.
    @OptionalField(key: "backdrop_tag")
    var backdropTag: String?

    /// In a Jellyfin collection with at least one other film.
    @Field(key: "in_series")
    var inSeries: Bool

    @Timestamp(key: "created_at", on: .create)
    var createdAt: Date?

    init() {}

    init(id: UUID? = nil, jellyfinId: String, lastSeenAt: Date? = nil, played: Bool = false) {
        self.id = id
        self.jellyfinId = jellyfinId
        self.lastSeenAt = lastSeenAt
        self.played = played
        self.inSeries = false
    }
}

// MARK: - Client DTOs (ID-only)
struct ClientTagEntry: Codable, Sendable {
    let jellyfinId: String
    /// Strongest first.
    let tags: [String]
    let needsReview: Bool
    /// Mood slug to strength, 0 to 1. Moods without a score are left out.
    let strengths: [String: Double]?
}

struct ClientTagsListResponse: Codable, Sendable {
    let items: [ClientTagEntry]
}

struct ClientMoodMoviesResponse: Codable, Sendable {
    let slug: String
    let jellyfinIds: [String]
}

// MARK: - OMDb DTOs
struct OmdbCacheEntry: Codable, Sendable {
    let imdbId: String
    let ratings: [OmdbRating]
    /// OMDb's `Awards` summary string, for example "Won 4 Oscars. 309 wins & 271 nominations total".
    let awards: String?
    let fetchedAt: Date
}

struct OmdbRating: Codable, Sendable { let Source: String; let Value: String }

struct SuccessResponse: Codable, Sendable { let success: Bool }
