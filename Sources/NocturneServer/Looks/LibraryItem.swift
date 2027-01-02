import FluentKit
import Foundation
import FluentSQL

/// A film, show, season or episode as Jellyfin describes it now: which pictures it has and which file.
struct Seen: Codable, Equatable, Sendable {
    enum Kind: String, Codable { case movie = "Movie", series = "Series", season = "Season", episode = "Episode" }
    struct File: Codable, Equatable, Sendable {
        let source: String
        let size: Int64
        let ticks: Int64
        let path: String
        /// Of the stored picture. Missing when Jellyfin doesn't know.
        let width: Int?
        let height: Int?
    }
    let kind: Kind
    let poster: String?
    let backdrop: String?
    let logo: String?
    let file: File?
    /// When it came into the library, in Jellyfin's writing, which sorts by itself.
    let added: String

    /// What a part is made from. Another one means that the part belongs to something else. Nil: this has no such part.
    func origin(of part: Look.Part) -> String? {
        switch part {
        case .poster: return kind == .episode ? nil : poster
        case .backdrop: return kind == .movie || kind == .series ? backdrop : nil
        case .logo: return kind == .movie || kind == .series ? logo : nil
        case .wall:
            guard let backdrop = origin(of: .backdrop) else { return nil }
            return "\(backdrop) \(logo ?? "-") \(shape.map { "\($0.width)x\($0.height)" } ?? "16x9")"
        case .film, .keys, .people:
            guard kind == .movie || kind == .episode, let file else { return nil }
            return "\(file.source) \(file.size) \(file.ticks)"
        }
    }

    private var shape: (width: Int, height: Int)? {
        guard kind == .movie, let width = file?.width, let height = file?.height, width > 0, height > 0 else { return nil }
        return (width, height)
    }
    /// Width by height of the film's stored picture, for the picture behind its logo.
    var wallShape: Double { shape.map { Double($0.width) / Double($0.height) } ?? 16.0 / 9 }
}

/// What Jellyfin had at the last look. Films, shows, seasons and episodes; `movies` only knows films.
final class LibraryItem: Model, @unchecked Sendable {
    static let schema = "library_items"

    @ID(custom: "jellyfin_id", generatedBy: .user) var id: String?
    @Field(key: "seen_json") var seenJson: String

    init() {}

    init(_ id: String, _ seen: Seen) throws {
        self.id = id
        seenJson = try Self.json(seen)
    }

    static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static func all(on db: Database) async throws -> [String: Seen] {
        let decoder = JSONDecoder()
        let rows = try await db.rows("SELECT jellyfin_id, seen_json FROM library_items") { (id: try $0.value("jellyfin_id", as: String.self), json: try $0.value("seen_json", as: String.self)) }
        return Dictionary(uniqueKeysWithValues: try rows.map { ($0.id, try decoder.decode(Seen.self, from: Data($0.json.utf8))) })
    }

    /// Takes over what Jellyfin has now. Like the film list, it keeps everything when too much is gone at once.
    static func replace(with now: [String: Seen], on db: Database) async throws {
        let known = Dictionary(uniqueKeysWithValues: try await query(on: db).all().map { ($0.id ?? "", $0) })
        let gone = known.keys.filter { now[$0] == nil }
        try await db.transaction { db in
            for (id, seen) in now {
                let json = try Self.json(seen)
                guard let row = known[id] else { try await LibraryItem(id, seen).create(on: db); continue }
                if row.seenJson != json {
                    row.seenJson = json
                    try await row.save(on: db)
                }
            }
            if MovieService.plausibleRemoval(gone: gone.count, of: known.count) {
                for id in gone { try await known[id]?.delete(on: db) }
            }
        }
    }
}

struct CreateLooks: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(LibraryItem.schema)
            .field("jellyfin_id", .string, .identifier(auto: false))
            .field("seen_json", .string, .required)
            .create()
        try await database.schema(Look.schema)
            .field("id", .string, .identifier(auto: false))
            .field("origin", .string, .required)
            .field("found_json", .string)
            .field("line", .data)
            .field("maker", .string)
            .field("tries", .int, .required)
            .field("again_at", .datetime)
            .create()
    }

    func revert(on database: Database) async throws {
        try await database.schema(Look.schema).delete()
        try await database.schema(LibraryItem.schema).delete()
    }
}

/// Until v2027.01.0 a film also had `area`, the part of its picture without black bars. Everything else about it stays.
struct ForgetBlackBars: AsyncMigration {
    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sql.raw("UPDATE looks SET found_json = json_remove(found_json, '$.area') WHERE id LIKE '% film' AND found_json LIKE '%\"area\"%'").run()
    }

    /// An older version reads what there is now as well.
    func revert(on database: Database) async throws {}
}
