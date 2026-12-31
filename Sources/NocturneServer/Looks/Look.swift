import Crypto
import FluentKit
import Foundation
import HTTPTypes
import Hummingbird

/// What was found in one picture or one film, or that it failed and when to try again.
final class Look: Model, @unchecked Sendable {
    static let schema = "looks"
    enum Part: String, Codable, CaseIterable, Sendable { case poster, backdrop, logo, wall, film }

    /// The Jellyfin id, a space, the part.
    @ID(custom: "id", generatedBy: .user) var id: String?
    /// `Seen.origin` of what it was made from.
    @Field(key: "origin") var origin: String
    /// As an app gets it. Nil after a failure.
    @OptionalField(key: "found_json") var foundJson: String?
    /// The colours of a film, 768 bytes.
    @OptionalField(key: "line") var line: Data?
    @OptionalField(key: "maker") var maker: String?
    @Field(key: "tries") var tries: Int
    @OptionalField(key: "again_at") var againAt: Date?

    init() {}

    init(_ id: String, _ part: Part) {
        self.id = Self.key(id, part)
        tries = 0
    }

    static func key(_ id: String, _ part: Part) -> String { "\(id) \(part.rawValue)" }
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
    }
    struct Item: Encodable {
        var poster: Poster?
        var backdrop: Backdrop?
        var logo: Logo?
        var wall: Wall?
        var film: Film?
    }

    private(set) var items: [String: Item] = [:]

    /// Only what was made from what Jellyfin has now.
    init(_ db: Database) async throws {
        let looks = Dictionary(uniqueKeysWithValues: try await Look.query(on: db).filter(\.$foundJson != nil).all().map { ($0.id ?? "", $0) })
        let decoder = JSONDecoder()
        for (id, seen) in try await LibraryItem.all(on: db) {
            func found<T: Decodable>(_ part: Look.Part) throws -> T? {
                guard let look = looks[Look.key(id, part)], look.origin == seen.origin(of: part), let json = look.foundJson else { return nil }
                return try decoder.decode(T.self, from: Data(json.utf8))
            }
            var item = Item(poster: try found(.poster), backdrop: try found(.backdrop), logo: try found(.logo), wall: try found(.wall), film: try found(.film))
            if item.film?.area == nil && item.film?.line == nil { item.film = nil }
            if item.poster != nil || item.backdrop != nil || item.logo != nil || item.wall != nil || item.film != nil { items[id] = item }
        }
    }

    /// The colours of a film behind their address. Another tag, or another file by now: not there.
    static func line(_ id: String, tag: String?, on db: Database) async throws -> Response {
        guard let tag, let look = try await Look.find(Look.key(id, .film), on: db), let line = look.line, Self.tag(line) == tag,
            let item = try await LibraryItem.find(id, on: db), try JSONDecoder().decode(Seen.self, from: Data(item.seenJson.utf8)).origin(of: .film) == look.origin
        else {
            var none = try jsonResponse(ErrorResponse(error: "HTTP Error", message: "No such line", status: 404), status: .notFound)
            none.headers[.cacheControl] = "no-store"
            return none
        }
        return Response(
            status: .ok, headers: [.contentType: "application/octet-stream", .cacheControl: "public, max-age=31536000, immutable"], body: responseBody(from: line))
    }

    static func tag(_ data: Data) -> String { SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined() }
}

/// An answer an app keeps: all of it, or just "nothing changed" to one that already has it.
func keptAnswer(_ value: some Encodable, knownTag: String?) throws -> Response {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(value)
    let tag = "\"\(SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined())\""
    var headers: HTTPFields = [.eTag: tag, .cacheControl: "no-cache"]
    if let knownTag, knownTag.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "W/", with: "") == tag }) {
        return Response(status: .notModified, headers: headers)
    }
    headers[.contentType] = "application/json; charset=utf-8"
    return Response(status: .ok, headers: headers, body: responseBody(from: data))
}
