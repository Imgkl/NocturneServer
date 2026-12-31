import AsyncHTTPClient
import FluentKit
import Foundation
import HummingbirdFluent
import Logging
import NIOCore

/// A film's counted awards. Kept apart from what the moods are read from, so a change here never has a film read again.
final class FilmAwards: Model, @unchecked Sendable {
    static let schema = "film_awards"

    @ID(custom: "jellyfin_id", generatedBy: .user) var id: String?
    @Field(key: "counts_json") var countsJson: String
    /// OMDb's summary in one line.
    @OptionalField(key: "summary") var summary: String?
    /// The article they were read from.
    @OptionalField(key: "page") var page: String?
    @Field(key: "checked_at") var checkedAt: Date

    init() {}

    init(jellyfinId: String) { id = jellyfinId }

    var counts: [AwardCount] { Self.counts(countsJson) }
    static func counts(_ json: String) -> [AwardCount] { (try? JSONDecoder().decode([AwardCount].self, from: Data(json.utf8))) ?? [] }
}

struct CreateFilmAwards: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(FilmAwards.schema)
            .field("jellyfin_id", .string, .identifier(auto: false))
            .field("counts_json", .string, .required)
            .field("summary", .string)
            .field("page", .string)
            .field("checked_at", .datetime, .required)
            .create()
    }

    func revert(on database: Database) async throws { try await database.schema(FilmAwards.schema).delete() }
}

/// Counts every film's awards from Wikipedia, Wikidata and OMDb. No AI, no cost.
actor AwardsJob {
    private static let day: TimeInterval = 86_400

    let fluent: Fluent
    let source: @Sendable (_ title: String) async throws -> String?
    let summary: @Sendable (_ imdbId: String) async throws -> String?
    let logger: Logger
    let now: @Sendable () -> Date
    private var running = false

    init(
        fluent: Fluent, source: @escaping @Sendable (String) async throws -> String?, summary: @escaping @Sendable (String) async throws -> String?,
        logger: Logger = Logger(label: "Awards"), now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fluent = fluent
        self.source = source
        self.summary = summary
        self.logger = logger
        self.now = now
    }

    /// Counts new films, and now and then the others again. Cheap when nothing is due; what fails is tried on the next call.
    func refresh() async {
        guard !running else { return }
        running = true
        defer { running = false }
        do {
            var failures = 0, counted = 0
            for film in try await due() {
                do {
                    try await count(film)
                    failures = 0
                    counted += 1
                } catch {
                    failures += 1
                    logger.warning("[\(film.jellyfinId)] awards could not be counted: \(error)")
                    if failures == 5 { break }
                }
            }
            if counted > 0 { logger.info("counted the awards of \(counted) film(s)") }
        } catch {
            logger.warning("awards could not be counted: \(error)")
        }
    }

    /// Films never counted, or whose article changed, or counted long ago. Prizes still come in for a film of the last two years.
    private func due() async throws -> [MovieEnrichment] {
        let db = fluent.db(), now = now(), thisYear = Calendar(identifier: .gregorian).component(.year, from: now)
        let library = Set(try await Movie.query(on: db).all().map(\.jellyfinId))
        let done = Dictionary(uniqueKeysWithValues: try await FilmAwards.query(on: db).all().map { ($0.id ?? "", $0) })
        return try await MovieEnrichment.query(on: db).all().filter { film in
            guard library.contains(film.jellyfinId) else { return false }
            guard let row = done[film.jellyfinId], row.page == Self.page(of: film) else { return true }
            let year = film.identityJson.flatMap { try? JSONDecoder().decode(EnrichmentService.Identity.self, from: Data($0.utf8)) }?.year ?? 0
            return now.timeIntervalSince(row.checkedAt) > (year >= thisYear - 2 ? 30 : 180) * Self.day
        }
    }

    private static func page(of film: MovieEnrichment) -> String? { film.wikiSite == "enwiki" ? film.wikiTitle : nil }

    private func count(_ film: MovieEnrichment) async throws {
        let page = Self.page(of: film)
        var tally = AwardTally()
        if let page, let article = try await source(page) {
            if let list = AwardTable.listPage(in: article, film: page), let text = try await source(list.page) {
                if !AwardTable.isSeries(list.page) {
                    tally = AwardTable.tally(text, section: list.section)
                } else if let section = AwardTable.section(for: page, hint: list.section, in: text) {
                    tally = AwardTable.tally(text, section: section)
                }
            }
            if tally.isEmpty { tally = AwardTable.tally(article) }
        }
        let known = try await FilmAwards.find(film.jellyfinId, on: fluent.db()), row = known ?? FilmAwards(jellyfinId: film.jellyfinId)
        // The first time round, what is already here will do.
        var line = known == nil ? film.omdbAwards : nil
        if line == nil, let imdb = film.imdbId { line = try await summary(imdb) }
        row.summary = line ?? row.summary ?? film.omdbAwards
        let wikidata = film.awardsJson.flatMap { try? JSONDecoder().decode([Award].self, from: Data($0.utf8)) } ?? []
        row.countsJson = EnrichmentService.json(AwardTally.combined(page: tally, wikidata: wikidata, omdb: row.summary))
        row.page = page
        row.checkedAt = now()
        try await row.save(on: fluent.db())
    }
}

extension WikipediaClient {
    /// An English article's source, following a moved page. Nil when there is none.
    func source(title: String, context: CallContext = .none) async throws -> String? {
        try await limiter.acquire()
        var components = URLComponents(string: endpoint("enwiki"))!
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "prop", value: "revisions"), URLQueryItem(name: "rvprop", value: "content"),
            URLQueryItem(name: "rvslots", value: "main"), URLQueryItem(name: "redirects", value: "1"), URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "formatversion", value: "2"), URLQueryItem(name: "titles", value: title),
        ]
        var request = HTTPClientRequest(url: components.url!.absoluteString)
        request.method = .GET
        request.headers.add(name: "User-Agent", value: userAgent)
        request.headers.add(name: "Accept", value: "application/json")
        let response = try await outbound.send(
            provider: "wikimedia", endpoint: "enwiki/source", request: request, timeout: .seconds(30), context: context
        ) { _ in CallUnits(calls: 1) }
        return try response.decode(SourceResponse.self).query?.pages?.first?.revisions?.first?.slots.main.content
    }

    struct SourceResponse: Decodable {
        struct Query: Decodable { let pages: [Page]? }
        struct Page: Decodable { let revisions: [Revision]? }
        struct Revision: Decodable { let slots: Slots }
        struct Slots: Decodable { let main: Slot }
        struct Slot: Decodable { let content: String }
        let query: Query?
    }
}

extension AwardsResolver {
    /// OMDb's summary, asked anew. Throws when today's calls are used up, so that the film is tried again later.
    func freshSummary(imdbId: String) async throws -> String? {
        guard let key = try await settings.get(Self.omdbKeySetting), !key.isEmpty else { return nil }
        guard try await omdbCallsToday() < dailyOmdbCap else { throw OmdbCapReached() }
        return try await omdb.fetch(imdbId: imdbId, apiKey: key)?.awards
    }

    struct OmdbCapReached: Error, CustomStringConvertible { var description: String { "enough OMDb calls for today" } }
}
