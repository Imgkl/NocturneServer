import FluentKit
import FluentSQLiteDriver
import Foundation

/// All an app needs to know about the moods, in one small answer it can keep on the device.
/// Pictures, stories and playing stay with Jellyfin.
struct ClientLibrary: Codable, Equatable {
    struct Mood: Codable, Equatable {
        let slug: String
        let title: String
        let description: String
        /// Best first.
        let films: [Held]
    }
    struct Held: Codable, Equatable {
        let id: String
        /// What earned it the place. Missing when only the owner put it there.
        let why: String?
    }
    struct Film: Codable, Equatable {
        /// The reason from the mood it does best in.
        let line: String?
        let imdb: Double?
        let rottenTomatoes: Int?
        let metacritic: Int?
        let awards: String?
        /// The big awards, each with how often it was won and nominated. Missing when there are none.
        let awardsByName: [AwardCount]?
        /// The name of an SF Symbol in iOS 26 that shows a thing from the film. Missing when none fits.
        let symbol: String?
        /// Who stands out in the wide picture of a film in a series. Missing until that picture was looked at.
        let cutout: Cutout?
    }
    struct Cutout: Codable, Equatable {
        /// Jellyfin's tag of the picture it belongs to.
        let picture: String
        /// For its address, `cutouts/{id}?tag=`. Null when nobody stands out.
        let tag: String?
        let middle: Double
        let face: Double
        let stencil: String

        init(_ row: FilmCutout) {
            picture = row.picture
            tag = row.tag
            middle = Self.short(row.middle)
            face = Self.short(row.face)
            stencil = row.stencil
        }

        /// Four digits, so that the answer only changes when something did.
        private static func short(_ value: Double) -> Double { (value * 10_000).rounded() / 10_000 }

        /// "Nobody" is sent as null: a missing tag would look like an answer that is cut short.
        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(picture, forKey: .picture)
            try fields.encode(tag, forKey: .tag)
            try fields.encode(middle, forKey: .middle)
            try fields.encode(face, forKey: .face)
            try fields.encode(stencil, forKey: .stencil)
        }
    }
    let version: String
    let moods: [Mood]
    /// By Jellyfin id.
    let films: [String: Film]

    static func read(_ db: Database, version: String) async throws -> ClientLibrary {
        // In one go, so that nothing is written between the first and the last thing read. Only reading, since nobody can write meanwhile.
        let (snapshot, facts) = try await db.transaction { (try await MoodSnapshot($0), try await Facts($0)) }
        return ClientLibrary(snapshot, facts, version: version)
    }

    private init(_ snapshot: MoodSnapshot, _ facts: Facts, version: String) {
        self.version = version
        moods = snapshot.moods.map { mood in
            Mood(
                slug: mood.slug, title: mood.title, description: mood.ask,
                films: snapshot.films(having: mood.slug).map { Held(id: $0.jellyfinId, why: $0.why.isEmpty ? nil : $0.why) })
        }
        let decoder = JSONDecoder()
        films = Dictionary(uniqueKeysWithValues: snapshot.library.keys.map { id in
            let best = snapshot.moods(of: id).filter { !$0.why.isEmpty }.min { ($0.rank ?? .max) < ($1.rank ?? .max) }
            let known = facts.known[id], counted = facts.counted[id]
            let ratings = known?.imdb.flatMap { facts.ratings[$0] }.flatMap { try? decoder.decode([OmdbRating].self, from: Data($0.utf8)) } ?? []
            func score(_ source: String) -> Double? { Self.number(ratings.first { $0.Source == source }?.Value) }
            let counts = counted.map { FilmAwards.counts($0.counts) } ?? []
            return (id, Film(
                line: best?.why, imdb: score("Internet Movie Database"), rottenTomatoes: score("Rotten Tomatoes").map { Int($0) },
                metacritic: score("Metacritic").map { Int($0) }, awards: (counted?.summary ?? known?.awards).flatMap(Self.awards),
                awardsByName: counts.isEmpty ? nil : counts, symbol: facts.symbols[id], cutout: facts.cutouts[id]))
        })
    }

    /// What is known of the films besides their moods, as the database has it.
    private struct Facts: Sendable {
        /// By IMDb id. All else is by Jellyfin id.
        let ratings: [String: String]
        let known: [String: (imdb: String?, awards: String?)]
        let counted: [String: (summary: String?, counts: String)]
        let symbols: [String: String]
        let cutouts: [String: Cutout]

        init(_ db: Database) async throws {
            func byId<T>(_ sql: String, _ read: (SQLiteRow) throws -> T) async throws -> [String: T] {
                Dictionary(uniqueKeysWithValues: try await db.rows(sql) { (try $0.value("id"), try read($0)) })
            }
            ratings = try await byId("SELECT imdb_id AS id, ratings_json FROM omdb_cache") { try $0.value("ratings_json") }
            known = try await byId("SELECT jellyfin_id AS id, imdb_id, omdb_awards FROM movie_enrichment") { ($0.optional("imdb_id"), $0.optional("omdb_awards")) }
            counted = try await byId("SELECT jellyfin_id AS id, summary, counts_json FROM film_awards") { ($0.optional("summary"), try $0.value("counts_json")) }
            symbols = try await byId("SELECT jellyfin_id AS id, symbol FROM film_symbols WHERE symbol IS NOT NULL") { try $0.value("symbol") }
            cutouts = try await FilmCutout.current(on: db).mapValues(Cutout.init)
        }
    }

    /// "8.4/10", "93%" and "84/100" as the number they start with.
    static func number(_ value: String?) -> Double? { value.flatMap { Double($0.prefix { $0.isNumber || $0 == "." }) } }

    // Made once: that takes longer than using them.
    private nonisolated(unsafe) static let big = #/^(Won|Nominated for) (\d+) (Oscar|BAFTA|Golden Globe|Primetime Emmy)/#
    private nonisolated(unsafe) static let wins = #/(\d+) wins?/#

    /// The big prizes by name, otherwise a count worth mentioning.
    static func awards(_ text: String) -> String? {
        if let big = text.firstMatch(of: big) {
            return "\(big.1) \(big.2) \(big.3)\(big.2 == "1" ? "" : "s")"
        }
        guard let wins = text.firstMatch(of: wins).flatMap({ Int($0.1) }), wins >= 5 else { return nil }
        return "Won \(wins) awards"
    }
}
