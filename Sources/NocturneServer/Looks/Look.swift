import Crypto
import FluentKit
import Foundation
import HTTPTypes
import Hummingbird

/// What was found in one picture or one film, or that it failed and when to try again.
final class Look: Model, @unchecked Sendable {
    static let schema = "looks"
    /// `keys`: one pass over the key pictures of a film. `people`: who the faces in them are.
    enum Part: String, Codable, CaseIterable, Sendable { case poster, backdrop, logo, wall, film, keys, people }

    /// The Jellyfin id, a space, the part.
    @ID(custom: "id", generatedBy: .user) var id: String?
    /// `Seen.origin` of what it was made from.
    @Field(key: "origin") var origin: String
    /// As an app gets it. Nil after a failure.
    @OptionalField(key: "found_json") var foundJson: String?
    /// What is sent at an address of its own: the colours of a film (768 bytes), the list of its sheets, its people.
    @OptionalField(key: "line") var line: Data?
    /// What the looker has to know to name somebody in a new picture of this film. Only it can read that.
    @OptionalField(key: "known") var known: Data?
    @OptionalField(key: "maker") var maker: String?
    @Field(key: "tries") var tries: Int
    @OptionalField(key: "again_at") var againAt: Date?

    init() {}

    init(_ id: String, _ part: Part) {
        self.id = Self.key(id, part)
        tries = 0
    }

    static func key(_ id: String, _ part: Part) -> String { "\(id) \(part.rawValue)" }

    func found<T: Decodable>(_ type: T.Type) throws -> T? { try foundJson.map { try JSONDecoder().decode(T.self, from: Data($0.utf8)) } }
}

/// `clients/pictures`: everything about pictures and films that has to be worked out, so that an app only draws.
/// What isn't known is missing.
struct ClientPictures: Encodable {
    enum Corner: String, Codable { case lowerRight, upperRight, lowerLeft, upperLeft }
    enum Style: String, Codable { case plain, glowing, white }

    struct Poster: Codable, Equatable {
        let picture: String
        let colours: String
        let corner: Corner
    }
    struct Backdrop: Codable, Equatable {
        let picture: String
        let focus: Double
        let top: Double
    }
    struct Logo: Codable, Equatable {
        let picture: String
        let part: [Double]
        let style: Style
    }
    struct Wall: Codable, Equatable {
        let backdrop: String
        let logo: String?
        let shade: Double
        let style: Style?

        /// Without a logo both are said as null.
        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(backdrop, forKey: .backdrop)
            try fields.encode(logo, forKey: .logo)
            try fields.encode(shade, forKey: .shade)
            try fields.encode(style, forKey: .style)
        }
    }
    struct Film: Codable, Equatable {
        let source: String
        let size: Int64
        let ticks: Int64
        let area: [Double]?
        /// Tag of the colours, for `clients/lines/{id}?tag=`.
        let line: String?
        /// Tag of who is in it and when, for `clients/people/{id}?tag=`.
        var people: String?
        /// Tag of its small pictures, for `clients/strips/{id}?tag=`.
        var strip: String?
    }
    /// What `keys` leaves: where the numbers of the faces are, and the tag of the sheets.
    struct Keys: Codable, Equatable {
        let faces: String
        let strip: String?
    }
    struct People: Codable, Equatable {
        let people: String
        /// `CastMember.digest` of the cast it was made with.
        let cast: String
    }
    struct Item: Encodable {
        var poster: Poster?
        var backdrop: Backdrop?
        var logo: Logo?
        var wall: Wall?
        var film: Film?
    }

    private(set) var items: [String: Item] = [:]

    static func read(_ db: Database) async throws -> ClientPictures { try await db.transaction { try await ClientPictures($0) } }

    /// Only what was made from what Jellyfin has now.
    /// - Parameter db: in a transaction, so that nothing is written between the first and the last thing read.
    init(_ db: Database) async throws {
        let rows = try await db.rows("SELECT id, origin, found_json FROM looks WHERE found_json IS NOT NULL") {
            (try $0.value("id", as: String.self), (origin: try $0.value("origin", as: String.self), json: try $0.value("found_json", as: String.self)))
        }
        let looks = Dictionary(uniqueKeysWithValues: rows)
        let decoder = JSONDecoder()
        for (id, seen) in try await LibraryItem.all(on: db) {
            func found<T: Decodable>(_ part: Look.Part) throws -> T? {
                guard let look = looks[Look.key(id, part)], look.origin == seen.origin(of: part) else { return nil }
                return try decoder.decode(T.self, from: Data(look.json.utf8))
            }
            var item = Item(poster: try found(.poster), backdrop: try found(.backdrop), logo: try found(.logo), wall: try found(.wall), film: try found(.film))
            let people: People? = try found(.people), keys: Keys? = try found(.keys)
            if (people != nil || keys?.strip != nil), let file = seen.file {
                if item.film == nil { item.film = Film(source: file.source, size: file.size, ticks: file.ticks, area: nil, line: nil) }
                item.film?.people = people?.people
                item.film?.strip = keys?.strip
            }
            if let film = item.film, film.area == nil && film.line == nil && film.people == nil && film.strip == nil { item.film = nil }
            if item.poster != nil || item.backdrop != nil || item.logo != nil || item.wall != nil || item.film != nil { items[id] = item }
        }
    }

    /// The colours of a film behind their address. Another tag, or another file by now: not there.
    static func line(_ id: String, tag: String?, on db: Database) async throws -> Response {
        guard let tag, let line = try await look(id, .film, on: db)?.line, Self.tag(line) == tag else { return try missing("line") }
        return forEver(line, "application/octet-stream")
    }

    /// Who is in a film and when. The very bytes the tag was made of.
    static func people(_ id: String, tag: String?, on db: Database) async throws -> Response {
        guard let tag, let people = try await look(id, .people, on: db)?.line, Self.tag(people) == tag else { return try missing("people") }
        return forEver(people, "application/json; charset=utf-8")
    }

    /// The list of a film's sheets, or one of them.
    static func strip(_ id: String, tag: String?, sheet: Int? = nil, files: FilmFiles, on db: Database) async throws -> Response {
        guard let tag, let look = try await look(id, .keys, on: db), let list = look.line, try look.found(Keys.self)?.strip == tag else { return try missing("strip") }
        guard let sheet else { return forEver(list, "application/json; charset=utf-8") }
        guard let data = files.readSheet(id, tag, sheet) else { return try missing("sheet") }
        return forEver(data, "image/webp")
    }

    /// What was found, unless it belongs to a file that Jellyfin has no longer.
    static func look(_ id: String, _ part: Look.Part, on db: Database) async throws -> Look? {
        guard let look = try await Look.find(Look.key(id, part), on: db), look.foundJson != nil, let item = try await LibraryItem.find(id, on: db),
            try JSONDecoder().decode(Seen.self, from: Data(item.seenJson.utf8)).origin(of: part) == look.origin
        else { return nil }
        return look
    }

    /// There may be something at this address soon, so nobody should remember that there was nothing.
    private static func missing(_ what: String) throws -> Response {
        var none = try jsonResponse(ErrorResponse(error: "HTTP Error", message: "No such \(what)", status: 404), status: .notFound)
        none.headers[.cacheControl] = "no-store"
        return none
    }

    private static func forEver(_ data: Data, _ type: String) -> Response {
        Response(status: .ok, headers: [.contentType: type, .cacheControl: "public, max-age=31536000, immutable"], body: responseBody(from: data))
    }

    static func tag(_ data: Data) -> String { SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined() }
}
