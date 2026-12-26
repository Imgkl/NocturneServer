import Foundation
import FluentKit

// MARK: - Enrichment (what is known about each film)

enum EnrichmentSource: String, Codable, Sendable {
    case wikipedia
    case wikipediaOtherLang = "wikipedia_other_lang"
    case model
    case none
}

/// Per-film story source: the resolved page, the fetched plot and reception text, structured
/// awards, the canonical text block every model reads, and its hash. Input for the notes only;
/// client endpoints never return any of it.
final class MovieEnrichment: Model, @unchecked Sendable {
    static let schema = "movie_enrichment"

    @ID(custom: "jellyfin_id", generatedBy: .user)
    var id: String?

    @OptionalField(key: "imdb_id") var imdbId: String?
    @OptionalField(key: "tmdb_id") var tmdbId: String?
    @OptionalField(key: "wikidata_qid") var wikidataQid: String?
    @OptionalField(key: "wiki_site") var wikiSite: String?
    @OptionalField(key: "wiki_title") var wikiTitle: String?
    @OptionalField(key: "wiki_title_override") var wikiTitleOverride: String?
    @OptionalField(key: "identity_json") var identityJson: String?
    @OptionalField(key: "overview_text") var overviewText: String?
    @OptionalField(key: "plot_text") var plotText: String?
    @OptionalField(key: "reception_text") var receptionText: String?
    @OptionalField(key: "lead_text") var leadText: String?
    @OptionalField(key: "awards_json") var awardsJson: String?
    @OptionalField(key: "omdb_awards") var omdbAwards: String?
    @OptionalField(key: "text_block") var textBlock: String?
    @OptionalField(key: "input_hash") var inputHash: String?
    @Field(key: "source") var source: String
    @Field(key: "unverified") var unverified: Bool
    @Field(key: "plot_found") var plotFound: Bool
    @Field(key: "enrich_version") var enrichVersion: Int
    @OptionalField(key: "jellyfin_last_saved") var jellyfinLastSaved: String?
    @OptionalField(key: "fetched_at") var fetchedAt: Date?
    @OptionalField(key: "error") var error: String?

    init() {}

    init(jellyfinId: String) {
        self.id = jellyfinId
        self.source = EnrichmentSource.none.rawValue
        self.unverified = false
        self.plotFound = false
        self.enrichVersion = 0
    }

    var jellyfinId: String { id ?? "" }
    var enrichmentSource: EnrichmentSource { EnrichmentSource(rawValue: source) ?? .none }
}

// MARK: - Outbound call metering

/// One attempt of one outbound HTTP call. Never stores bodies, headers or keys.
final class ApiCall: Model, @unchecked Sendable {
    static let schema = "api_calls"

    @ID(key: .id) var id: UUID?
    @OptionalField(key: "run_id") var runId: UUID?
    @OptionalField(key: "decision_id") var decisionId: UUID?
    @Field(key: "provider") var provider: String
    @Field(key: "endpoint") var endpoint: String
    @OptionalField(key: "model") var model: String?
    @Field(key: "attempt") var attempt: Int
    @OptionalField(key: "http_status") var httpStatus: Int?
    @Field(key: "duration_ms") var durationMs: Int
    @Field(key: "units_json") var unitsJson: String
    @Field(key: "cost_usd") var costUsd: Double
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(
        runId: UUID?, decisionId: UUID?, provider: String, endpoint: String, model: String?,
        attempt: Int, httpStatus: Int?, durationMs: Int, unitsJson: String, costUsd: Double
    ) {
        self.runId = runId
        self.decisionId = decisionId
        self.provider = provider
        self.endpoint = endpoint
        self.model = model
        self.attempt = attempt
        self.httpStatus = httpStatus
        self.durationMs = durationMs
        self.unitsJson = unitsJson
        self.costUsd = costUsd
    }
}

// MARK: - Long-running jobs

/// A persisted job (`RunKind`).
/// Progress and cancellation live here, so a restart never loses them.
final class Run: Model, @unchecked Sendable {
    static let schema = "runs"

    @ID(key: .id) var id: UUID?
    @Field(key: "kind") var kind: String
    @Field(key: "trigger") var trigger: String
    /// `running`, `done`, `cancelled`, `error`
    @Field(key: "status") var status: String
    @Field(key: "params_json") var paramsJson: String
    @Field(key: "stats_json") var statsJson: String
    @Field(key: "cost_json") var costJson: String
    @Field(key: "cancel_requested") var cancelRequested: Bool
    @Field(key: "total") var total: Int
    @Field(key: "processed") var processed: Int
    @OptionalField(key: "error") var error: String?
    @OptionalField(key: "started_at") var startedAt: Date?
    @OptionalField(key: "finished_at") var finishedAt: Date?
    @OptionalField(key: "heartbeat_at") var heartbeatAt: Date?

    init() {}

    init(kind: String, trigger: String, total: Int, paramsJson: String = "{}") {
        self.kind = kind
        self.trigger = trigger
        self.status = "running"
        self.paramsJson = paramsJson
        self.statsJson = "{}"
        self.costJson = "{}"
        self.cancelRequested = false
        self.total = total
        self.processed = 0
        let now = Date()
        self.startedAt = now
        self.heartbeatAt = now
    }
}

// MARK: - Wikidata label cache

final class WikidataLabel: Model, @unchecked Sendable {
    static let schema = "wikidata_labels"

    @ID(custom: "qid", generatedBy: .user) var id: String?
    @Field(key: "label") var label: String
    @OptionalField(key: "fetched_at") var fetchedAt: Date?

    init() {}

    init(qid: String, label: String) {
        self.id = qid
        self.label = label
        self.fetchedAt = Date()
    }
}

/// A mood the owner took off a film. Kept so no later run puts it back; it says nothing about any
/// other film.
final class MoodRejection: Model, @unchecked Sendable {
    static let schema = "mood_rejections"

    @ID(key: .id) var id: UUID?
    @Field(key: "jellyfin_id") var jellyfinId: String
    @Field(key: "slug") var slug: String
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(jellyfinId: String, slug: String) {
        self.jellyfinId = jellyfinId
        self.slug = slug
    }
}
