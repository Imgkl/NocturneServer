import Foundation
import FluentKit
import FluentSQL

// Tagger schema. Every ALTER TABLE is guarded by a column check so a
// half-applied migration can be re-run safely (SQLite's ALTER TABLE ADD COLUMN is not idempotent).

/// SQLite column-existence check.
func sqliteColumnExists(_ sql: SQLDatabase, table: String, column: String) async throws -> Bool {
    let rows = try await sql.raw("PRAGMA table_info(\(ident: table))").all()
    for row in rows {
        if try row.decode(column: "name", as: String.self) == column {
            return true
        }
    }
    return false
}

/// Adds a column when it is missing. `definition` is the SQL after the column name.
func sqliteAddColumnIfMissing(_ sql: SQLDatabase, table: String, column: String, definition: String) async throws {
    if try await sqliteColumnExists(sql, table: table, column: column) { return }
    try await sql.raw("ALTER TABLE \(ident: table) ADD COLUMN \(ident: column) \(unsafeRaw: definition)").run()
}

struct CreateTaggerV2Tables: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(MovieEnrichment.schema)
            .field("jellyfin_id", .string, .identifier(auto: false))
            .field("imdb_id", .string)
            .field("tmdb_id", .string)
            .field("wikidata_qid", .string)
            .field("wiki_site", .string)
            .field("wiki_title", .string)
            .field("wiki_title_override", .string)
            .field("identity_json", .string)
            .field("overview_text", .string)
            .field("plot_text", .string)
            .field("reception_text", .string)
            .field("lead_text", .string)
            .field("awards_json", .string)
            .field("omdb_awards", .string)
            .field("text_block", .string)
            .field("input_hash", .string)
            .field("source", .string, .required)
            .field("unverified", .bool, .required)
            .field("plot_found", .bool, .required)
            .field("enrich_version", .int, .required)
            .field("jellyfin_last_saved", .string)
            .field("fetched_at", .datetime)
            .field("error", .string)
            .create()

        try await database.schema("decisions")
            .id()
            .field("jellyfin_id", .string, .required)
            .field("run_id", .uuid)
            .field("input_hash", .string)
            .field("enrich_version", .int, .required)
            .field("taxonomy_version", .int, .required)
            .field("guide_version", .int, .required)
            .field("policy_version", .string, .required)
            .field("classifier_provider", .string)
            .field("reader_json", .string)
            .field("classifier_json", .string)
            .field("applied_json", .string, .required)
            .field("suggested_json", .string, .required)
            .field("unsure", .bool, .required)
            .field("outcome", .string, .required)
            .field("reasons_json", .string, .required)
            .field("models_json", .string, .required)
            .field("cost_usd", .double, .required)
            .field("created_at", .datetime)
            .create()

        try await database.schema(ApiCall.schema)
            .id()
            .field("run_id", .uuid)
            .field("decision_id", .uuid)
            .field("provider", .string, .required)
            .field("endpoint", .string, .required)
            .field("model", .string)
            .field("attempt", .int, .required)
            .field("http_status", .int)
            .field("duration_ms", .int, .required)
            .field("units_json", .string, .required)
            .field("cost_usd", .double, .required)
            .field("created_at", .datetime)
            .create()

        try await database.schema(Run.schema)
            .id()
            .field("kind", .string, .required)
            .field("trigger", .string, .required)
            .field("status", .string, .required)
            .field("params_json", .string, .required)
            .field("stats_json", .string, .required)
            .field("cost_json", .string, .required)
            .field("cancel_requested", .bool, .required)
            .field("total", .int, .required)
            .field("processed", .int, .required)
            .field("error", .string)
            .field("started_at", .datetime)
            .field("finished_at", .datetime)
            .field("heartbeat_at", .datetime)
            .create()

        try await database.schema(WikidataLabel.schema)
            .field("qid", .string, .identifier(auto: false))
            .field("label", .string, .required)
            .field("fetched_at", .datetime)
            .create()

        guard let sql = database as? SQLDatabase else { return }
        try await sql.raw("CREATE INDEX IF NOT EXISTS decisions_jellyfin_id_idx ON decisions(jellyfin_id)").run()
        try await sql.raw("CREATE INDEX IF NOT EXISTS decisions_created_at_idx ON decisions(created_at)").run()
        try await sql.raw("CREATE INDEX IF NOT EXISTS api_calls_created_at_idx ON api_calls(created_at)").run()
        try await sql.raw("CREATE INDEX IF NOT EXISTS api_calls_provider_idx ON api_calls(provider)").run()
        try await sql.raw("CREATE INDEX IF NOT EXISTS api_calls_decision_id_idx ON api_calls(decision_id)").run()
        try await sql.raw("CREATE INDEX IF NOT EXISTS runs_status_idx ON runs(status)").run()
    }

    func revert(on database: Database) async throws {
        try await database.schema(WikidataLabel.schema).delete()
        try await database.schema(Run.schema).delete()
        try await database.schema(ApiCall.schema).delete()
        try await database.schema("decisions").delete()
        try await database.schema(MovieEnrichment.schema).delete()
    }
}

/// `movie_tags.label_source`: `auto` for rows the tagger wrote, `user` for rows a human wrote.
/// Backfilled from the legacy `added_by_auto_tag` flag.
struct AddLabelSourceToMovieTags: AsyncMigration {
    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sqliteAddColumnIfMissing(sql, table: "movie_tags", column: "label_source", definition: "TEXT NOT NULL DEFAULT 'auto'")
        try await sql.raw("UPDATE movie_tags SET label_source = CASE WHEN added_by_auto_tag = 1 THEN 'auto' ELSE 'user' END").run()
    }

    func revert(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try? await sql.raw("ALTER TABLE movie_tags DROP COLUMN label_source").run()
    }
}

/// `tag_suggestions.resolved_by`, `decision_id`, `items_json`. Existing resolved rows are
/// retro-labelled in Swift (see `ResolvedBy.infer`) so the stored date format is irrelevant.
struct AddResolvedByToTagSuggestions: AsyncMigration {
    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sqliteAddColumnIfMissing(sql, table: "tag_suggestions", column: "resolved_by", definition: "TEXT")
        try await sqliteAddColumnIfMissing(sql, table: "tag_suggestions", column: "decision_id", definition: "TEXT")
        try await sqliteAddColumnIfMissing(sql, table: "tag_suggestions", column: "items_json", definition: "TEXT")

        let rows = try await TagSuggestion.query(on: database).all()
        for row in rows where row.resolvedBy == nil {
            guard let inferred = ResolvedBy.infer(status: row.status, createdAt: row.createdAt, resolvedAt: row.resolvedAt) else {
                continue
            }
            row.resolvedBy = inferred
            try await row.save(on: database)
        }
    }

    func revert(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try? await sql.raw("ALTER TABLE tag_suggestions DROP COLUMN resolved_by").run()
        try? await sql.raw("ALTER TABLE tag_suggestions DROP COLUMN decision_id").run()
        try? await sql.raw("ALTER TABLE tag_suggestions DROP COLUMN items_json").run()
    }
}

/// `movies.current_decision_id` points at the latest decision row for the film.
struct AddCurrentDecisionToMovies: AsyncMigration {
    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sqliteAddColumnIfMissing(sql, table: "movies", column: "current_decision_id", definition: "TEXT")
    }

    func revert(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try? await sql.raw("ALTER TABLE movies DROP COLUMN current_decision_id").run()
    }
}

/// `movies.played` + `movies.last_played_date`: Jellyfin's per-user watched state, filled on sync.
struct AddPlayedToMovies: AsyncMigration {
    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sqliteAddColumnIfMissing(sql, table: "movies", column: "played", definition: "INTEGER NOT NULL DEFAULT 0")
        try await sqliteAddColumnIfMissing(sql, table: "movies", column: "last_played_date", definition: "TEXT")
    }

    func revert(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try? await sql.raw("ALTER TABLE movies DROP COLUMN played").run()
        try? await sql.raw("ALTER TABLE movies DROP COLUMN last_played_date").run()
    }
}

struct AddPictureAndSeriesToMovies: AsyncMigration {
    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sqliteAddColumnIfMissing(sql, table: "movies", column: "backdrop_tag", definition: "TEXT")
        try await sqliteAddColumnIfMissing(sql, table: "movies", column: "in_series", definition: "INTEGER NOT NULL DEFAULT 0")
    }

    func revert(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try? await sql.raw("ALTER TABLE movies DROP COLUMN backdrop_tag").run()
        try? await sql.raw("ALTER TABLE movies DROP COLUMN in_series").run()
    }
}

/// See `SeedMoodTags`.
struct SeedMissingMoodTags: AsyncMigration {
    func prepare(on database: Database) async throws {}
    func revert(on database: Database) async throws {}
}

/// The Wikipedia lead paragraph joined the text block in version 2. Rows keep their plot and
/// reception; the next coverage run refetches the page and fills the column.
struct AddLeadTextToEnrichment: AsyncMigration {
    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sqliteAddColumnIfMissing(sql, table: MovieEnrichment.schema, column: "lead_text", definition: "TEXT")
    }

    func revert(on database: Database) async throws {}
}

/// Teach: one row per film and boundary with the owner's answer.
struct CreateTeachAnswers: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema("teach_answers")
            .id()
            .field("jellyfin_id", .string, .required)
            .field("boundary", .string, .required)
            .field("answer", .string, .required)
            .field("decision_id", .uuid)
            .field("created_at", .datetime)
            .unique(on: "jellyfin_id", "boundary")
            .create()
    }

    func revert(on database: Database) async throws {
        try await database.schema("teach_answers").delete()
    }
}

/// Moods the owner took off a film, recovered from the spot checks already done. A later run could
/// put those moods back, so any that returned come off again.
struct CreateMoodRejections: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(MoodRejection.schema)
            .id()
            .field("jellyfin_id", .string, .required)
            .field("slug", .string, .required)
            .field("created_at", .datetime)
            .unique(on: "jellyfin_id", "slug")
            .create()

        guard let sql = database as? SQLDatabase else { return }
        let rows = try await TagSuggestion.query(on: database).filter(\.$kind == "verify").all()
        var seen = Set<String>()
        for row in rows {
            for item in try row.items() where item.kind == "remove" && seen.insert(row.jellyfinId + "|" + item.slug).inserted {
                let onFilm = "movie_id IN (SELECT id FROM movies WHERE jellyfin_id = \(bind: row.jellyfinId)) AND tag_id IN (SELECT id FROM tags WHERE slug = \(bind: item.slug))" as SQLQueryString
                // The owner may have put it back by hand since; that wins.
                let kept = try await sql.raw("SELECT 1 FROM movie_tags WHERE label_source = 'user' AND \(onFilm) LIMIT 1").first()
                guard kept == nil else { continue }
                try await MoodRejection(jellyfinId: row.jellyfinId, slug: item.slug).save(on: database)
                try await sql.raw("DELETE FROM movie_tags WHERE label_source = 'auto' AND \(onFilm)").run()
            }
        }
    }

    func revert(on database: Database) async throws {
        try await database.schema(MoodRejection.schema).delete()
    }
}
