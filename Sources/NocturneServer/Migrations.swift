import Foundation
import FluentKit
import FluentSQL

struct CreateMovies: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema("movies")
            .id()
            .field("jellyfin_id", .string, .required)
            .field("last_seen_at", .datetime)
            .field("created_at", .datetime)
            .unique(on: "jellyfin_id")
            .create()
    }
    func revert(on database: Database) async throws {
        try await database.schema("movies").delete()
    }
}

struct CreateTags: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema("tags")
            .id()
            .field("slug", .string, .required)
            .field("title", .string, .required)
            .field("description", .string, .required)
            .field("usage_count", .int, .required)
            .field("created_at", .datetime)
            .unique(on: "slug")
            .create()
    }

    func revert(on database: Database) async throws {
        try await database.schema("tags").delete()
    }
}

struct CreateMovieTags: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema("movie_tags")
            .id()
            .field("movie_id", .uuid, .required, .references("movies", "id", onDelete: .cascade))
            .field("tag_id", .uuid, .required, .references("tags", "id", onDelete: .cascade))
            .field("added_by_auto_tag", .bool, .required)
            .field("created_at", .datetime)
            .unique(on: "movie_id", "tag_id")
            .create()
    }

    func revert(on database: Database) async throws {
        try await database.schema("movie_tags").delete()
    }
}

/// The first releases seeded a fixed list of moods here. The name stays so existing databases still
/// match their record; moods now live in `moods`.
struct SeedMoodTags: AsyncMigration {
    func prepare(on database: Database) async throws {}
    func revert(on database: Database) async throws {}
}

/// See `SeedMoodTags`.
struct UpdateRegionalGemsDescription: AsyncMigration {
    func prepare(on database: Database) async throws {}
    func revert(on database: Database) async throws {}
}

struct CreateTagSuggestions: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema("tag_suggestions")
            .id()
            .field("jellyfin_id", .string, .required)
            .field("suggested_tags", .array(of: .string), .required)
            .field("confidence", .double, .required)
            .field("reasoning", .string)
            .field("status", .string, .required)
            .field("created_at", .datetime)
            .field("resolved_at", .datetime)
            .create()
        guard let sql = database as? SQLDatabase else { return }
        try await sql.raw("CREATE INDEX IF NOT EXISTS tag_suggestions_jellyfin_id_idx ON tag_suggestions(jellyfin_id)").run()
        try await sql.raw("CREATE INDEX IF NOT EXISTS tag_suggestions_status_idx ON tag_suggestions(status)").run()
    }

    func revert(on database: Database) async throws {
        try await database.schema("tag_suggestions").delete()
    }
}

/// Adds `kind` + `removal_tag_slug` to `tag_suggestions` so per-tag refinement runs can queue
/// proposed removals alongside the existing additive suggestion flow. Existing rows default to
/// `additive` so the old review UI keeps working unchanged.
struct AddKindToTagSuggestions: AsyncMigration {
    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sql.raw("ALTER TABLE tag_suggestions ADD COLUMN kind TEXT NOT NULL DEFAULT 'additive'").run()
        try await sql.raw("ALTER TABLE tag_suggestions ADD COLUMN removal_tag_slug TEXT").run()
    }

    func revert(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        // SQLite ≥3.35 supports DROP COLUMN; older versions no-op safely.
        try? await sql.raw("ALTER TABLE tag_suggestions DROP COLUMN kind").run()
        try? await sql.raw("ALTER TABLE tag_suggestions DROP COLUMN removal_tag_slug").run()
    }
}
