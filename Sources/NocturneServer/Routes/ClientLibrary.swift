import Crypto
import FluentKit
import FluentSQL
import Foundation
import HTTPTypes
import Hummingbird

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

    init(_ snapshot: MoodSnapshot, version: String, db: Database) async throws {
        self.version = version
        moods = snapshot.moods.map { mood in
            Mood(
                slug: mood.slug, title: mood.title, description: mood.ask,
                films: snapshot.films(having: mood.slug).map { Held(id: $0.jellyfinId, why: $0.why.isEmpty ? nil : $0.why) })
        }
        let scores = try await Self.scores(db)
        let known = try await MovieEnrichment.query(on: db).field(\.$id).field(\.$imdbId).field(\.$omdbAwards).all()
        let facts = Dictionary(uniqueKeysWithValues: known.map { ($0.jellyfinId, (imdb: $0.imdbId, awards: $0.omdbAwards)) })
        let counted = Dictionary(uniqueKeysWithValues: try await FilmAwards.query(on: db).all().map { ($0.id ?? "", $0) })
        let symbols = Dictionary(uniqueKeysWithValues: try await FilmSymbol.query(on: db).all().map { ($0.id ?? "", $0.symbol) })
        let cutouts = try await FilmCutout.current(on: db).mapValues(Cutout.init)
        films = Dictionary(uniqueKeysWithValues: snapshot.library.keys.map { id in
            let best = snapshot.moods(of: id).filter { !$0.why.isEmpty }.min { ($0.rank ?? .max) < ($1.rank ?? .max) }
            let score = facts[id]?.imdb.flatMap { scores[$0] } ?? [:]
            return (id, Film(
                line: best?.why, imdb: Self.number(score["Internet Movie Database"]), rottenTomatoes: Self.number(score["Rotten Tomatoes"]).map { Int($0) },
                metacritic: Self.number(score["Metacritic"]).map { Int($0) }, awards: (counted[id]?.summary ?? facts[id]?.awards).flatMap(Self.awards),
                awardsByName: counted[id].map(\.counts).flatMap { $0.isEmpty ? nil : $0 },
                symbol: symbols[id] ?? nil, cutout: cutouts[id]))
        })
    }

    private static func scores(_ db: Database) async throws -> [String: [String: String]] {
        guard let sql = db as? SQLDatabase else { return [:] }
        var out: [String: [String: String]] = [:]
        for row in try await sql.raw("SELECT imdb_id, ratings_json FROM omdb_cache").all() {
            let json = try row.decode(column: "ratings_json", as: String.self)
            guard let ratings = try? JSONDecoder().decode([OmdbRating].self, from: Data(json.utf8)) else { continue }
            out[try row.decode(column: "imdb_id", as: String.self)] = Dictionary(ratings.map { ($0.Source, $0.Value) }, uniquingKeysWith: { first, _ in first })
        }
        return out
    }

    /// "8.4/10", "93%" and "84/100" as the number they start with.
    static func number(_ value: String?) -> Double? { value.flatMap { Double($0.prefix { $0.isNumber || $0 == "." }) } }

    /// The big prizes by name, otherwise a count worth mentioning.
    static func awards(_ text: String) -> String? {
        if let big = text.firstMatch(of: #/^(Won|Nominated for) (\d+) (Oscar|BAFTA|Golden Globe|Primetime Emmy)/#) {
            return "\(big.1) \(big.2) \(big.3)\(big.2 == "1" ? "" : "s")"
        }
        guard let wins = text.firstMatch(of: #/(\d+) wins?/#).flatMap({ Int($0.1) }), wins >= 5 else { return nil }
        return "Won \(wins) awards"
    }

    /// The whole answer, or just "nothing changed" to an app that already has it.
    func response(knownTag: String?) throws -> Response {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        let tag = "\"\(SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined())\""
        var headers: HTTPFields = [.eTag: tag, .cacheControl: "no-cache"]
        if let knownTag, knownTag.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "W/", with: "") == tag }) {
            return Response(status: .notModified, headers: headers)
        }
        headers[.contentType] = "application/json; charset=utf-8"
        return Response(status: .ok, headers: headers, body: responseBody(from: data))
    }
}
