import Foundation
import FluentKit
import FluentSQL
import Logging
import Testing

@testable import NocturneServer

// MARK: - Legacy row shapes (pre-phase-1 schema), used to seed a database before the new migrations run.

private final class LegacyMovie: Model, @unchecked Sendable {
    static let schema = "movies"
    @ID(key: .id) var id: UUID?
    @Field(key: "jellyfin_id") var jellyfinId: String
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    init() {}
    init(jellyfinId: String) { self.jellyfinId = jellyfinId }
}

private final class LegacyMovieTag: Model, @unchecked Sendable {
    static let schema = "movie_tags"
    @ID(key: .id) var id: UUID?
    @Field(key: "movie_id") var movieId: UUID
    @Field(key: "tag_id") var tagId: UUID
    @Field(key: "added_by_auto_tag") var addedByAutoTag: Bool
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    init() {}
    init(movieId: UUID, tagId: UUID, addedByAutoTag: Bool) {
        self.movieId = movieId
        self.tagId = tagId
        self.addedByAutoTag = addedByAutoTag
    }
}

private final class LegacyTagSuggestion: Model, @unchecked Sendable {
    static let schema = "tag_suggestions"
    @ID(key: .id) var id: UUID?
    @Field(key: "jellyfin_id") var jellyfinId: String
    @Field(key: "suggested_tags") var suggestedTags: [String]
    @Field(key: "confidence") var confidence: Double
    @Field(key: "status") var status: String
    @Field(key: "kind") var kind: String
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @OptionalField(key: "resolved_at") var resolvedAt: Date?
    init() {}
    init(jellyfinId: String, status: String) {
        self.jellyfinId = jellyfinId
        self.suggestedTags = ["ha-ha-ha"]
        self.confidence = 0.9
        self.status = status
        self.kind = "additive"
    }
}

@Suite struct MigrationTests {

    @Test func newTablesAcceptRows() async throws {
        try await withTestFluent { fluent in
            let db = fluent.db()

            let enrichment = MovieEnrichment(jellyfinId: "jf-1")
            enrichment.plotText = "A thief and a cop."
            try await enrichment.save(on: db)

            let call = ApiCall(
                runId: nil, decisionId: nil, provider: "anthropic", endpoint: "/v1/messages",
                model: "claude-haiku-5-5", attempt: 1, httpStatus: 200, durationMs: 420,
                unitsJson: "{\"inputTokens\":1000}", costUsd: 0.0001)
            try await call.save(on: db)

            let run = Run(kind: "enrich-coverage", trigger: "manual", total: 10)
            try await run.save(on: db)

            try await WikidataLabel(qid: "Q102427", label: "Academy Award for Best Picture").save(on: db)

            let loaded = try await MovieEnrichment.find("jf-1", on: db)
            #expect(loaded?.plotText == "A thief and a cop.")
            #expect(loaded?.source == "none")
            #expect(try await ApiCall.query(on: db).count() == 1)
            #expect(try await Run.query(on: db).filter(\.$status == "running").count() == 1)
            #expect(try await WikidataLabel.find("Q102427", on: db)?.label == "Academy Award for Best Picture")
        }
    }

    @Test func labelSourceBackfillsFromLegacyFlag() async throws {
        try await withLegacyFluent { fluent in
            let db = fluent.db()

            let movie = LegacyMovie(jellyfinId: "jf-1")
            try await movie.save(on: db)
            let tagA = NocturneServer.Tag(slug: "heist-energy", title: "Heist", description: ""), tagB = NocturneServer.Tag(slug: "cult-chaos", title: "Cult", description: "")
            try await tagA.save(on: db)
            try await tagB.save(on: db)
            let movieId = try movie.requireID()
            try await LegacyMovieTag(movieId: movieId, tagId: try tagA.requireID(), addedByAutoTag: true).save(on: db)
            try await LegacyMovieTag(movieId: movieId, tagId: try tagB.requireID(), addedByAutoTag: false).save(on: db)

            try await applyMigrationsV2(fluent)

            let rows = try await MovieTag.query(on: db).with(\.$tag).all()
            let bySlug = Dictionary(uniqueKeysWithValues: rows.map { ($0.tag.slug, $0.labelSource) })
            #expect(bySlug["heist-energy"] == "auto")
            #expect(bySlug["cult-chaos"] == "user")
        }
    }

    @Test func playedDefaultsToFalseOnLegacyRows() async throws {
        try await withLegacyFluent { fluent in
            try await LegacyMovie(jellyfinId: "jf-old").save(on: fluent.db())
            try await applyMigrationsV2(fluent)
            let row = try #require(try await Movie.query(on: fluent.db()).filter(\.$jellyfinId == "jf-old").first())
            #expect(row.played == false)
            #expect(row.lastPlayedDate == nil)
            row.played = true
            row.lastPlayedDate = "2026-05-10T06:46:04.7354903Z"
            try await row.save(on: fluent.db())
            #expect(try await Movie.query(on: fluent.db()).filter(\.$played == true).count() == 1)
        }
    }

    @Test func resolvedByIsInferredFromTimingAndStatus() async throws {
        try await withLegacyFluent { fluent in
            let db = fluent.db()

            let autoApproved = LegacyTagSuggestion(jellyfinId: "auto", status: "approved")
            try await autoApproved.save(on: db)
            autoApproved.resolvedAt = autoApproved.createdAt
            try await autoApproved.save(on: db)

            let humanApproved = LegacyTagSuggestion(jellyfinId: "human", status: "approved")
            try await humanApproved.save(on: db)
            humanApproved.resolvedAt = try #require(humanApproved.createdAt).addingTimeInterval(90)
            try await humanApproved.save(on: db)

            let rejected = LegacyTagSuggestion(jellyfinId: "rejected", status: "rejected")
            try await rejected.save(on: db)
            rejected.resolvedAt = try #require(rejected.createdAt).addingTimeInterval(5)
            try await rejected.save(on: db)

            let pending = LegacyTagSuggestion(jellyfinId: "pending", status: "pending")
            try await pending.save(on: db)

            try await applyMigrationsV2(fluent)

            let rows = try await TagSuggestion.query(on: db).all()
            func resolvedBy(_ film: String) throws -> String? {
                try #require(rows.first { $0.jellyfinId == film }).resolvedBy
            }
            #expect(try resolvedBy("auto") == "auto")
            #expect(try resolvedBy("human") == "user")
            #expect(try resolvedBy("rejected") == "user")
            #expect(try resolvedBy("pending") == nil)
        }
    }

    /// An install of the last release: tags placed by hand and moods taken off in the spot check.
    @Test func theOwnersWordSurvivesTheMoveToMoods() async throws {
        try await withLegacyFluent { fluent in
            let db = fluent.db()
            var tags: [String: NocturneServer.Tag] = [:]
            for slug in ["obsidian-noir", "crime-grit-style", "time-twists", "rainy-day-rewinds"] {
                let tag = NocturneServer.Tag(slug: slug, title: slug, description: "")
                try await tag.save(on: db)
                tags[slug] = tag
            }
            func tag(_ film: String, _ slug: String, auto: Bool) async throws {
                var movie = try await LegacyMovie.query(on: db).filter(\.$jellyfinId == film).first()
                if movie == nil { movie = LegacyMovie(jellyfinId: film); try await movie!.save(on: db) }
                try await LegacyMovieTag(movieId: movie!.requireID(), tagId: tags[slug]!.requireID(), addedByAutoTag: auto).save(on: db)
            }
            try await tag("x", "obsidian-noir", auto: false)
            try await tag("x", "crime-grit-style", auto: false)
            try await tag("y", "crime-grit-style", auto: true)
            try await tag("came-back", "rainy-day-rewinds", auto: true)
            try await tag("restored", "rainy-day-rewinds", auto: false)
            let sql = try #require(db as? SQLDatabase)
            try await sql.raw("ALTER TABLE tag_suggestions ADD COLUMN items_json TEXT").run()
            for film in ["came-back", "restored"] {
                let row = LegacyTagSuggestion(jellyfinId: film, status: "approved")
                row.kind = "verify"
                try await row.save(on: db)
            }
            try await sql.raw("UPDATE tag_suggestions SET items_json = '[{\"slug\":\"rainy-day-rewinds\",\"kind\":\"remove\",\"probability\":0,\"applied\":false,\"reason\":\"wrong\"}]'").run()

            try await applyMigrationsV2(fluent)

            let rows = try await FilmMood.query(on: db).all()
            #expect(Set(rows.map { "\($0.mood)/\($0.jellyfinId)" }) == ["crime-grit-style/x", "rainy-day-rewinds/restored"])
            #expect(rows.allSatisfy { $0.owner && $0.strength == nil && $0.counts })
            #expect(try await MoodRejection.query(on: db).all().map { "\($0.slug)/\($0.jellyfinId)" } == ["rainy-day-rewinds/came-back"])
            #expect(try await Mood.query(on: db).count() == MoodSeed.load().count)
        }
    }

    @Test func inferenceRuleEdgeCases() {
        let now = Date()
        #expect(ResolvedBy.infer(status: "approved", createdAt: now, resolvedAt: now.addingTimeInterval(1.9)) == "auto")
        #expect(ResolvedBy.infer(status: "approved", createdAt: now, resolvedAt: now.addingTimeInterval(2.1)) == "user")
        #expect(ResolvedBy.infer(status: "approved", createdAt: nil, resolvedAt: now) == "user")
        #expect(ResolvedBy.infer(status: "rejected", createdAt: now, resolvedAt: now) == "user")
        #expect(ResolvedBy.infer(status: "superseded", createdAt: now, resolvedAt: now) == nil)
        #expect(ResolvedBy.infer(status: "pending", createdAt: now, resolvedAt: nil) == nil)
    }

    @Test func migrationsAreRerunnable() async throws {
        try await withLegacyFluent { fluent in
            // Simulate a half-applied state: some columns exist but the migration never recorded.
            let db = fluent.db()
            let sql = try #require(db as? SQLDatabase)
            try await sql.raw("ALTER TABLE movie_tags ADD COLUMN label_source TEXT NOT NULL DEFAULT 'auto'").run()
            try await sql.raw("ALTER TABLE tag_suggestions ADD COLUMN resolved_by TEXT").run()

            try await applyMigrationsV2(fluent)

            #expect(try await sqliteColumnExists(sql, table: "tag_suggestions", column: "items_json"))
            #expect(try await sqliteColumnExists(sql, table: "movies", column: "current_decision_id"))
            #expect(try await sqliteColumnExists(sql, table: "movie_enrichment", column: "lead_text"))
        }
    }

    @Test func omdbCacheGainsAwardsColumnAndRoundTrips() async throws {
        try await withTestFluent { fluent in
            let db = fluent.db()
            let sql = try #require(db as? SQLDatabase)
            // Pre-existing table from an older release, without `awards`.
            try await sql.raw("CREATE TABLE IF NOT EXISTS omdb_cache (imdb_id TEXT PRIMARY KEY, ratings_json TEXT NOT NULL, fetched_at INTEGER NOT NULL)").run()
            try await sql.raw("INSERT INTO omdb_cache(imdb_id, ratings_json, fetched_at) VALUES('tt0000001', '[]', 1)").run()

            let store = OmdbCacheStore(db: db, logger: Logger(label: "test"))
            try await store.ensureTable()
            try await store.ensureTable()  // idempotent

            let legacy = try await store.get(imdbId: "tt0000001")
            #expect(legacy?.awards == nil)

            try await store.set(
                imdbId: "tt0113277",
                ratings: [OmdbRating(Source: "Internet Movie Database", Value: "8.3/10")],
                awards: "Nominated for 1 BAFTA Award. 12 wins & 15 nominations total")
            let entry = try await store.get(imdbId: "tt0113277")
            #expect(entry?.awards == "Nominated for 1 BAFTA Award. 12 wins & 15 nominations total")
            #expect(entry?.ratings.first?.Value == "8.3/10")
        }
    }
}
