import FluentKit
import FluentSQL
import Foundation

/// A mood, said the way a person would say it.
final class Mood: Model, @unchecked Sendable {
    static let schema = "moods"

    @ID(custom: "slug", generatedBy: .user) var id: String?
    @Field(key: "title") var title: String
    @Field(key: "ask") var ask: String
    /// What a film must have to count, for moods that are easy to give away. Empty for the rest.
    @Field(key: "test") var test: String
    @Field(key: "position") var position: Int
    /// When every film was last read for it. Null for a mood added since.
    @OptionalField(key: "read_at") var readAt: Date?
    /// How many films it holds, counted from its best answer. Null until its films were compared.
    @OptionalField(key: "holds") var holds: Int?

    var slug: String { id ?? "" }

    init() {}

    init(slug: String, title: String, ask: String, test: String = "", position: Int) {
        self.id = slug
        self.title = title
        self.ask = ask
        self.test = test
        self.position = position
    }
}

/// How much of a film a mood is.
enum Strength: String, Codable, Sendable, CaseIterable {
    /// What the film is.
    case core
    /// A full second or third side of it.
    case strong
    /// Only there lightly. Kept with its reason so it can be seen why the film was left out; it
    /// never counts as a mood of the film.
    case trace

    var counts: Bool { self != .trace }
}

/// One film weighed for one mood, as a model that can be saved or only to be read.
protocol Weighed {
    var mood: String { get }
    var jellyfinId: String { get }
    var strength: Strength? { get }
    var rank: Int? { get }
    var fits: Bool? { get }
    var side: Int { get }
    var why: String { get }
    var owner: Bool { get }
}

extension Weighed {
    /// The AI's own answer, whatever the owner said.
    var found: Bool { (strength?.counts ?? false) && fits != false }
    var counts: Bool { owner || found }
}

/// One film weighed for one mood. The owner's word is kept apart from the AI's: `owner` holds a film
/// in whatever the AI thinks, and a `MoodRejection` keeps it out.
final class FilmMood: Model, Weighed, @unchecked Sendable {
    static let schema = "film_moods"

    @ID(key: .id) var id: UUID?
    @Field(key: "mood") var mood: String
    @Field(key: "jellyfin_id") var jellyfinId: String
    /// The AI's verdict, `Strength`. Nil when only the owner put the film here.
    @OptionalField(key: "strength") var strengthRaw: String?
    /// Where the film stands among all that were compared for the mood, from 0. Nil until then.
    @OptionalField(key: "rank") var rank: Int?
    /// Whether it stands high enough to be in the mood. Nil until the mood's films were compared.
    @OptionalField(key: "fits") var fits: Bool?
    /// Where the mood stands among the film's own moods, from 0, strongest first.
    @Field(key: "side") var side: Int
    @Field(key: "why") var why: String
    @Field(key: "owner") var owner: Bool

    var strength: Strength? {
        get { strengthRaw.flatMap(Strength.init(rawValue:)) }
        set { strengthRaw = newValue?.rawValue }
    }

    init() {}

    init(mood: String, jellyfinId: String, strength: Strength?, rank: Int? = nil, side: Int = 0, why: String = "", owner: Bool = false) {
        self.mood = mood
        self.jellyfinId = jellyfinId
        self.strength = strength
        self.rank = rank
        self.side = side
        self.why = why
        self.owner = owner
    }

    static func key(_ mood: String, _ id: String) -> String { mood + "|" + id }
}

/// A `FilmMood` only to be read. All answers about moods read all of them, and there are thousands.
struct ReadFilmMood: Weighed, Sendable {
    let mood: String
    let jellyfinId: String
    let strength: Strength?
    let rank: Int?
    let fits: Bool?
    let side: Int
    let why: String
    let owner: Bool

    static func all(on db: Database) async throws -> [ReadFilmMood] {
        try await db.rows("SELECT mood, jellyfin_id, strength, rank, fits, side, why, owner FROM film_moods") { row in
            ReadFilmMood(
                mood: try row.value("mood"), jellyfinId: try row.value("jellyfin_id"), strength: row.optional("strength").flatMap(Strength.init(rawValue:)),
                rank: row.optional("rank"), fits: row.optional("fits"), side: try row.value("side"), why: try row.value("why"), owner: try row.value("owner"))
        }
    }
}

/// The moods a new install starts with. After that the table is the source of truth.
struct MoodSeed: Decodable, Sendable {
    let slug: String
    let title: String
    let ask: String
    let test: String
    /// Older moods this one took over; the owner's tags for them land here.
    let absorbs: [String]

    static func load(bundle: Bundle = .module) throws -> [MoodSeed] {
        guard let url = bundle.url(forResource: "moods", withExtension: "json", subdirectory: "Resources") else {
            throw MoodError.badMood("Resources/moods.json is missing")
        }
        return try JSONDecoder().decode([MoodSeed].self, from: Data(contentsOf: url))
    }
}

/// Creates the moods and carries over every film the owner tagged by hand.
struct CreateMoods: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(Mood.schema)
            .field("slug", .string, .identifier(auto: false))
            .field("title", .string, .required)
            .field("ask", .string, .required)
            .field("test", .string, .required)
            .field("position", .int, .required)
            .field("read_at", .datetime)
            .field("holds", .int)
            .create()
        try await database.schema(FilmMood.schema)
            .id()
            .field("mood", .string, .required)
            .field("jellyfin_id", .string, .required)
            .field("strength", .string)
            .field("rank", .int)
            .field("side", .int, .required)
            .field("why", .string, .required)
            .field("owner", .bool, .required)
            .field("fits", .bool)
            .unique(on: "mood", "jellyfin_id")
            .create()
        // Null until the film has been weighed against the moods.
        try await database.schema(FilmNote.schema).field("read_at", .datetime).update()

        let own = try await MovieTag.query(on: database).filter(\.$labelSource == "user").with(\.$movie).with(\.$tag).all()
        for (index, seed) in try MoodSeed.load().enumerated() {
            try await Mood(slug: seed.slug, title: seed.title, ask: seed.ask, test: seed.test, position: index).create(on: database)
            let slugs = Set([seed.slug] + seed.absorbs)
            for id in Set(own.filter { slugs.contains($0.tag.slug) }.map(\.movie.jellyfinId)).sorted() {
                try await FilmMood(mood: seed.slug, jellyfinId: id, strength: nil, owner: true).create(on: database)
            }
        }
    }

    func revert(on database: Database) async throws {
        try await database.schema(FilmMood.schema).delete()
        try await database.schema(Mood.schema).delete()
        try await database.schema(FilmNote.schema).deleteField("read_at").update()
    }
}

/// For a database that got its moods before they kept track of having been read.
struct AddReadAtToMoods: AsyncMigration {
    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sqliteAddColumnIfMissing(sql, table: Mood.schema, column: "read_at", definition: "REAL")
        try await sql.raw("""
            UPDATE moods SET read_at = (SELECT MAX(read_at) FROM film_notes)
            WHERE read_at IS NULL AND slug IN (SELECT mood FROM film_moods WHERE strength IS NOT NULL)
            """).run()
    }

    func revert(on database: Database) async throws {}
}

/// For a database from before moods were built on the order of their films. The copy a run can be
/// undone from gets the column too, so the two stay alike.
struct AddFitsToFilmMoods: AsyncMigration {
    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sqliteAddColumnIfMissing(sql, table: Mood.schema, column: "holds", definition: "INTEGER")
        try await sqliteAddColumnIfMissing(sql, table: FilmMood.schema, column: "fits", definition: "INTEGER")
        if try await sql.raw("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = \(bind: MoodJob.previous)").first() != nil {
            try await sqliteAddColumnIfMissing(sql, table: MoodJob.previous, column: "fits", definition: "INTEGER")
        }
    }

    func revert(on database: Database) async throws {}
}

/// The same column, for a database that had `fits` before moods wrote down how many films they hold.
struct AddHoldsToMoods: AsyncMigration {
    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sqliteAddColumnIfMissing(sql, table: Mood.schema, column: "holds", definition: "INTEGER")
        try await sql.raw("""
            UPDATE moods SET holds = (SELECT COUNT(*) FROM film_moods WHERE mood = moods.slug AND fits = 1 AND rank IS NOT NULL)
            WHERE holds IS NULL AND slug IN (SELECT mood FROM film_moods WHERE fits IS NOT NULL)
            """).run()
    }

    func revert(on database: Database) async throws {}
}
