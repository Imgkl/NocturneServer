import FluentKit
import Foundation
import HTTPTypes
import Hummingbird

/// Who stands out in the wide picture of a film, cut out of it, so that an app can lay something behind them.
final class FilmCutout: Model, @unchecked Sendable {
    static let schema = "film_cutouts"

    @ID(custom: "jellyfin_id", generatedBy: .user) var id: String?
    /// Jellyfin's tag of the picture it was made from. Another one there means that this is out of date.
    @Field(key: "picture") var picture: String
    /// Made of the bytes of the file. Nil when nobody stands out.
    @OptionalField(key: "tag") var tag: String?
    /// The middle of the largest face, or else of everybody, 0 to 1 from the left.
    @Field(key: "middle") var middle: Double
    /// Width of the largest face, 0 to 1.
    @Field(key: "face") var face: Double
    /// 64 x 36 dots where somebody is, a bit each, as base64.
    @Field(key: "stencil") var stencil: String
    /// What cut them out, so that all of them can be made again some day.
    @Field(key: "maker") var maker: String

    init() {}

    init(jellyfinId: String) { id = jellyfinId }
}

struct CreateFilmCutouts: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(FilmCutout.schema)
            .field("jellyfin_id", .string, .identifier(auto: false))
            .field("picture", .string, .required)
            .field("tag", .string)
            .field("middle", .double, .required)
            .field("face", .double, .required)
            .field("stencil", .string, .required)
            .field("maker", .string, .required)
            .create()
    }

    func revert(on database: Database) async throws { try await database.schema(FilmCutout.schema).delete() }
}

extension FilmCutout {
    /// Those that belong to the picture Jellyfin has now, of films that are in a series.
    static func current(on db: Database) async throws -> [String: FilmCutout] {
        let pictures = Dictionary(uniqueKeysWithValues: try await Movie.query(on: db).filter(\.$inSeries == true).all().map { ($0.jellyfinId, $0.backdropTag) })
        return Dictionary(uniqueKeysWithValues: try await query(on: db).all().filter { pictures[$0.id ?? ""] == $0.picture }.map { ($0.id ?? "", $0) })
    }
}

/// The cut-outs themselves: one WebP a film, named after the film and its tag, so that a new one never changes an old one.
struct CutoutFiles: Sendable {
    let folder: URL

    func url(_ id: String, _ tag: String) -> URL { folder.appendingPathComponent("\(id)-\(tag).webp") }

    /// The file behind an address. Nil unless `tag` is the film's current one: an app keeps what it gets here for ever.
    func file(_ id: String, tag: String, on db: Database) async throws -> Data? {
        guard let row = try await FilmCutout.find(id, on: db), row.tag == tag,
            let film = try await Movie.query(on: db).filter(\.$jellyfinId == id).first(), film.inSeries, film.backdropTag == row.picture
        else { return nil }
        return try? Data(contentsOf: url(id, tag))
    }

    func response(_ id: String, tag: String?, on db: Database) async throws -> Response {
        guard let tag, let data = try await file(id, tag: tag, on: db) else {
            // There may be one at this address soon, so nobody should remember that there was none.
            var none = try jsonResponse(ErrorResponse(error: "HTTP Error", message: "No such cut-out", status: 404), status: .notFound)
            none.headers[.cacheControl] = "no-store"
            return none
        }
        return Response(
            status: .ok, headers: [.contentType: "image/webp", .cacheControl: "public, max-age=31536000, immutable"], body: responseBody(from: data))
    }
}
