import FluentKit
import Foundation
import Hummingbird

/// Moods and the films that have them: what an app reads, and what the owner corrects.
struct MoodRoutes: Sendable {
    let job: MoodJob
    let settings: SettingsStore
    let letterboxd: Letterboxd

    struct MoodSummary: Codable {
        let slug: String
        let title: String
        let ask: String
        let test: String
        /// Films that have it, and how many of those the owner hasn't seen.
        let count: Int
        let unseen: Int
        /// The strongest few, for a cover.
        let top: [String]
        /// False for a new mood until every film was read for it.
        let read: Bool
    }
    struct MoodFilm: Codable {
        let id: String
        let title: String
        let year: Int?
        let played: Bool
        /// `core` or `strong`; `trace` when it only touches the mood; null when only the owner put it here.
        let strength: Strength?
        /// Its place among all films compared for the mood, from 1.
        let rank: Int?
        let why: String
        let owner: Bool
    }
    struct MoodDetail: Codable {
        let mood: MoodSummary
        /// Strongest first.
        let films: [MoodFilm]
        /// Considered and left out: first those that came closest (`core` or `strong`), then the traces.
        let traces: [MoodFilm]
        /// Taken off by the owner.
        let removed: [MoodFilm]
    }
    struct Held: Codable {
        let slug: String
        let strength: Strength?
        let owner: Bool
    }
    struct FilmSummary: Codable {
        let id: String
        let title: String
        let year: Int?
        let played: Bool
        /// Strongest first.
        let moods: [Held]
        /// False while the film still waits to be read.
        let read: Bool
        let corrected: Bool
    }
    struct FilmMoodDetail: Codable {
        let slug: String
        let title: String
        let strength: Strength?
        let rank: Int?
        let why: String
        let owner: Bool
    }
    struct FilmDetail: Codable {
        let id: String
        let title: String
        let year: Int?
        let played: Bool
        let read: Bool
        /// How it feels to watch, what is only there lightly, and how it is regarded.
        let feel: String
        let touches: String
        let standing: String
        /// False when there was too little to go on.
        let sure: Bool
        let moods: [FilmMoodDetail]
        let traces: [FilmMoodDetail]
        let removed: [FilmMoodDetail]
    }
    struct Moods: Codable { let moods: [MoodSummary] }
    struct Films: Codable { let films: [FilmSummary] }

    struct MoodBody: Codable {
        let title: String?
        let ask: String?
        let test: String?
    }

    struct Backup: Codable {
        struct Entry: Codable {
            let slug: String
            let title: String
            let ask: String
            let test: String
        }
        struct Correction: Codable {
            let film: String
            /// Only to make the file readable.
            let title: String
            let mood: String
            /// True when the owner gave the film this mood, false when they took it off.
            let has: Bool
        }
        let moods: [Entry]
        let corrections: [Correction]
    }

    struct RunBody: Codable {
        /// Only line up these moods. Leave out to read the whole library.
        let moods: [String]?
        let resume: Bool?
    }
    struct TasteBody: Codable { let letterboxd: String }
    struct Taste: Codable {
        struct Rated: Codable {
            let title: String
            let year: Int?
            let rating: Double?
        }
        /// Empty when no profile is followed.
        let letterboxd: String
        /// Films only, newest first.
        let films: [Rated]
        let lists: [String]
        let checkedAt: Date?

        init(_ taste: Letterboxd.Taste?) {
            letterboxd = taste?.user ?? ""
            films = (taste?.entries ?? []).filter(\.films.isEmpty).map { Rated(title: $0.title, year: $0.year, rating: $0.rating) }
            lists = (taste?.entries ?? []).filter { !$0.films.isEmpty }.map(\.title)
            checkedAt = taste?.checkedAt
        }
    }
    struct RunState: Codable {
        let running: Bool
        let status: String?
        let total: Int
        let processed: Int
        let error: String?
        /// The moods of a run that only lined up some.
        let moods: [String]?
        let finishedAt: Date?
        let costUsd: Double
    }
    struct Status: Codable {
        let films: Int
        let read: Int
        let withoutMood: Int
        let notesMissing: Int
        let run: RunState?
        /// A full run stopped halfway and can be carried on.
        let unfinished: Bool
        let canGoBack: Bool
        /// Moods the owner gave films, and how many of them the AI found without being told.
        let own: Int
        let ownAgreed: Int
        let removed: Int
        let budget: Double?
        let spent: Double
        /// About what it costs to read and compare the whole library, and to compare one mood's films.
        let fullCost: Double
        let oneCost: Double
        /// A new mood, for which every film is read first.
        let newCost: Double
    }

    func addRoutes(to api: RouterGroup<BasicRequestContext>) {
        let moods = api.group("moods")
        moods.get("") { _, _ in try jsonResponse(Moods(moods: try await self.snapshot().summaries())) }
        moods.get(":slug") { request, context in
            let slug = try context.parameters.require("slug")
            let query = request.uri.queryParameters
            return try jsonResponse(try await self.snapshot().mood(slug, unseen: query["unseen"].map(String.init) == "true", limit: query["limit"].flatMap { Int(String($0)) }))
        }
        moods.post("") { request, context in
            let body = try await request.decode(as: MoodBody.self, context: context)
            let title = Self.clean(body.title, 60), ask = Self.clean(body.ask, 300)
            guard !title.isEmpty, !ask.isEmpty else { throw MoodError.badMood("A mood needs a name and a sentence") }
            let slug = title.lowercased().filter { !"'’".contains($0) }.replacingOccurrences(of: "&", with: "and").split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
            let all = try await self.job.moods()
            guard !slug.isEmpty, !all.contains(where: { $0.slug == slug }) else { throw MoodError.badMood("There already is a mood called \(title)") }
            try await Mood(slug: slug, title: title, ask: ask, test: Self.clean(body.test, 300), position: (all.map(\.position).max() ?? -1) + 1).create(on: self.job.fluent.db())
            return try jsonResponse(try await self.snapshot().mood(slug).mood, status: .created)
        }
        moods.put(":slug") { request, context in
            let mood = try await self.mood(context), body = try await request.decode(as: MoodBody.self, context: context)
            if let title = body.title { mood.title = Self.clean(title, 60) }
            if let ask = body.ask { mood.ask = Self.clean(ask, 300) }
            if let test = body.test { mood.test = Self.clean(test, 300) }
            guard !mood.title.isEmpty, !mood.ask.isEmpty else { throw MoodError.badMood("A mood needs a name and a sentence") }
            try await mood.save(on: self.job.fluent.db())
            return try jsonResponse(try await self.snapshot().mood(mood.slug).mood)
        }
        moods.delete(":slug") { _, context in
            let mood = try await self.mood(context)
            try await self.job.fluent.db().writing { db in
                try await FilmMood.query(on: db).filter(\.$mood == mood.slug).delete()
                try await MoodRejection.query(on: db).filter(\.$slug == mood.slug).delete()
                try await mood.delete(on: db)
            }
            return Response(status: .noContent)
        }

        let films = api.group("films")
        films.get("") { _, _ in try jsonResponse(Films(films: try await self.snapshot().films())) }
        films.get(":id") { _, context in try jsonResponse(try await self.film(try context.parameters.require("id"))) }
        // The owner says the film has this mood, or puts back one they took off.
        films.put(":id/moods/:slug") { _, context in
            let (slug, id) = try await self.pair(context), db = self.job.fluent.db()
            let off = try await MoodRejection.query(on: db).filter(\.$slug == slug).filter(\.$jellyfinId == id).first()
            try await off?.delete(on: db)
            if let row = try await FilmMood.query(on: db).filter(\.$mood == slug).filter(\.$jellyfinId == id).first() {
                if !row.counts {
                    row.owner = true
                    try await row.save(on: db)
                }
            } else {
                try await FilmMood(mood: slug, jellyfinId: id, strength: nil, side: 99, owner: true).create(on: db)
            }
            return try jsonResponse(try await self.film(id))
        }
        // Takes the mood off this film for good, and changes nothing else.
        films.delete(":id/moods/:slug") { _, context in
            let (slug, id) = try await self.pair(context), db = self.job.fluent.db()
            let row = try await FilmMood.query(on: db).filter(\.$mood == slug).filter(\.$jellyfinId == id).first()
            if let row, row.owner, !row.found {
                // Only the owner had put it there, so there is nothing to keep off.
                row.owner = false
                if row.strength == nil { try await row.delete(on: db) } else { try await row.save(on: db) }
            } else if try await MoodRejection.query(on: db).filter(\.$slug == slug).filter(\.$jellyfinId == id).first() == nil {
                try await MoodRejection(jellyfinId: id, slug: slug).save(on: db)
            }
            return try jsonResponse(try await self.film(id))
        }

        // The owner's side of it in one file: the moods as worded, and every correction.
        api.get("data/export") { _, _ in try jsonResponse(try await self.backup()) }
        api.post("data/import") { request, context in
            try await self.restore(try await request.decode(as: Backup.self, context: context))
            return try jsonResponse(SuccessResponse(success: true))
        }

        let admin = api.group("admin").group("moods")
        admin.get("status") { _, _ in try jsonResponse(try await self.status()) }
        admin.post("run") { request, context in
            let body = try? await request.decode(as: RunBody.self, context: context)
            await self.letterboxd.refresh()
            _ = try await self.job.start(moods: body?.moods, resume: body?.resume ?? false)
            return try jsonResponse(try await self.status(), status: .accepted)
        }
        admin.post("cancel") { _, _ in
            if let run = try await self.job.runService.latest(kind: .moods), let id = run.id { _ = try await self.job.runService.requestCancel(id) }
            return try jsonResponse(try await self.status())
        }
        admin.post("go-back") { _, _ in
            try await self.job.restorePrevious()
            return try jsonResponse(try await self.status())
        }
        // What the owner thinks of films, so that the best of a mood are the best for them.
        admin.get("taste") { _, _ in try jsonResponse(Taste(try await Letterboxd.saved(in: self.settings))) }
        admin.post("taste") { request, context in
            let body = try await request.decode(as: TasteBody.self, context: context)
            return try jsonResponse(Taste(try await self.letterboxd.follow(body.letterboxd)))
        }
    }

    private static func clean(_ text: String?, _ limit: Int) -> String {
        String((text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(limit))
    }

    private func mood(_ context: BasicRequestContext) async throws -> Mood {
        let slug = try context.parameters.require("slug")
        guard let mood = try await Mood.find(slug, on: job.fluent.db()) else { throw MoodError.unknownMood(slug) }
        return mood
    }

    /// The mood and film a request names, checked to exist.
    private func pair(_ context: BasicRequestContext) async throws -> (String, String) {
        let slug = try await mood(context).slug, id = try context.parameters.require("id")
        guard try await Movie.query(on: job.fluent.db()).filter(\.$jellyfinId == id).count() > 0 else { throw HTTPError(.notFound, message: "That film is not in the library") }
        return (slug, id)
    }

    private func backup() async throws -> Backup {
        let db = job.fluent.db(), names = try await job.names()
        let own = try await FilmMood.query(on: db).filter(\.$owner == true).all().map { ($0.jellyfinId, $0.mood, true) }
        let off = try await MoodRejection.query(on: db).all().map { ($0.jellyfinId, $0.slug, false) }
        return Backup(
            moods: try await job.moods().map { .init(slug: $0.slug, title: $0.title, ask: $0.ask, test: $0.test) },
            corrections: (own + off).map { .init(film: $0.0, title: names[$0.0]?.title ?? "", mood: $0.1, has: $0.2) }.sorted { ($0.title, $0.film, $0.mood) < ($1.title, $1.film, $1.mood) })
    }

    /// Adds what the file has and changes nothing else. Films that are not here yet are kept for later.
    private func restore(_ backup: Backup) async throws {
        try await job.fluent.db().writing { db in
            var known = Dictionary(uniqueKeysWithValues: try await Mood.query(on: db).all().map { ($0.slug, $0) })
            for entry in backup.moods {
                let mood = known[entry.slug] ?? Mood(slug: entry.slug, title: "", ask: "", position: (known.values.map(\.position).max() ?? -1) + 1)
                (mood.title, mood.ask, mood.test) = (entry.title, entry.ask, entry.test)
                if known[entry.slug] == nil { try await mood.create(on: db) } else { try await mood.update(on: db) }
                known[entry.slug] = mood
            }
            for item in backup.corrections where known[item.mood] != nil {
                let row = try await FilmMood.query(on: db).filter(\.$mood == item.mood).filter(\.$jellyfinId == item.film).first()
                let off = try await MoodRejection.query(on: db).filter(\.$slug == item.mood).filter(\.$jellyfinId == item.film).first()
                if item.has {
                    try await off?.delete(on: db)
                    let row = row ?? FilmMood(mood: item.mood, jellyfinId: item.film, strength: nil, side: 99)
                    row.owner = true
                    try await row.save(on: db)
                } else if off == nil {
                    try await MoodRejection(jellyfinId: item.film, slug: item.mood).create(on: db)
                }
            }
        }
    }

    func snapshot() async throws -> MoodSnapshot { try await MoodSnapshot.read(job.fluent.db()) }

    /// Reads only what belongs to this film: it is asked for with every swipe.
    private func film(_ id: String) async throws -> FilmDetail {
        let db = job.fluent.db()
        guard let movie = try await Movie.query(on: db).filter(\.$jellyfinId == id).first() else { throw HTTPError(.notFound, message: "That film is not in the library") }
        let name = try await job.names(only: id)[id], note = try await FilmNote.find(id, on: db)
        let titles = Dictionary(uniqueKeysWithValues: try await job.moods().map { ($0.slug, $0.title) }), rejected = try await job.rejections()
        let rows = MoodSnapshot.ownOrder(try await FilmMood.query(on: db).filter(\.$jellyfinId == id).all()).compactMap { row in
            titles[row.mood].map { title in
                (row, FilmMoodDetail(slug: row.mood, title: title, strength: row.strength, rank: row.rank.map { $0 + 1 }, why: row.why, owner: row.owner))
            }
        }
        func off(_ row: FilmMood) -> Bool { rejected.contains(FilmMood.key(row.mood, id)) }
        return FilmDetail(
            id: id, title: name?.title ?? "Untitled", year: name?.year, played: movie.played, read: note?.readAt != nil,
            feel: note?.feel ?? "", touches: note?.touches ?? "", standing: note?.standing ?? "", sure: note?.known != NoteAnswer.Known.guess.rawValue,
            moods: rows.filter { $0.0.counts && !off($0.0) }.map(\.1), traces: rows.filter { !$0.0.counts && !off($0.0) }.map(\.1), removed: rows.filter { off($0.0) }.map(\.1))
    }

    private func status() async throws -> Status {
        let films = try await snapshot().films(), run = try await job.runService.latest(kind: .moods)
        let check = try await job.agreement()
        var state: RunState?
        if let run, let id = run.id {
            state = RunState(
                running: run.status == RunStatus.running.rawValue, status: run.status, total: run.total, processed: run.processed, error: run.error,
                moods: RunService.params(of: run)["moods"]?.split(separator: ",").map(String.init), finishedAt: run.finishedAt,
                costUsd: try await job.runService.costByProvider(runId: id).values.reduce(0, +))
        }
        return Status(
            films: films.count, read: films.count { $0.read }, withoutMood: films.count { $0.read && $0.moods.isEmpty },
            notesMissing: try await job.notes.candidates().count, run: state,
            unfinished: try await job.unfinished() != nil, canGoBack: try await job.hasPrevious(),
            own: check.own, ownAgreed: check.agreed, removed: try await job.rejections().count,
            budget: try await job.budget.cap(), spent: try await job.budget.monthToDateSpend(),
            fullCost: Double(films.count) * 0.014, oneCost: Double(films.count) * 0.0004, newCost: Double(films.count) * 0.004)
    }
}

/// Everything about films and moods read once, so one answer never mixes two moments.
struct MoodSnapshot: Sendable {
    let moods: [Mood]
    let library: [String: (title: String, year: Int?, played: Bool)]
    let byMood: [String: [ReadFilmMood]]
    let byFilm: [String: [ReadFilmMood]]
    let rejected: Set<String>
    let read: Set<String>

    static func read(_ db: Database) async throws -> MoodSnapshot { try await db.transaction { try await MoodSnapshot($0) } }

    /// - Parameter db: in a transaction, so that nothing is written between the first and the last thing read.
    init(_ db: Database) async throws {
        moods = try await Mood.query(on: db).sort(\.$position).all()
        rejected = try await MoodRejection.keys(on: db)
        let names = try await MovieEnrichment.names(on: db)
        library = Dictionary(uniqueKeysWithValues: try await db.rows("SELECT jellyfin_id, played FROM movies") { movie in
            let id: String = try movie.value("jellyfin_id")
            return (id, (names[id]?.title ?? "Untitled", names[id]?.year, try movie.value("played")))
        })
        let known = Set(moods.map(\.slug)), present = library
        let rows = try await ReadFilmMood.all(on: db).filter { present[$0.jellyfinId] != nil && known.contains($0.mood) }
        byMood = Dictionary(grouping: rows, by: \.mood).mapValues(MoodJob.sorted)
        byFilm = Dictionary(grouping: rows, by: \.jellyfinId).mapValues(Self.ownOrder)
        read = Set(try await db.rows("SELECT jellyfin_id FROM film_notes WHERE read_at IS NOT NULL") { try $0.value("jellyfin_id") })
    }

    /// A film's own order: what it is most first.
    static func ownOrder<Row: Weighed>(_ rows: [Row]) -> [Row] {
        rows.sorted { ($0.strength == .core ? 0 : 1, $0.side, $0.mood) < ($1.strength == .core ? 0 : 1, $1.side, $1.mood) }
    }

    /// The films that have a mood, strongest first.
    func films(having slug: String) -> [ReadFilmMood] {
        (byMood[slug] ?? []).filter { $0.counts && !rejected.contains(FilmMood.key(slug, $0.jellyfinId)) }
    }
    /// The moods a film has, strongest first.
    func moods(of id: String) -> [ReadFilmMood] {
        (byFilm[id] ?? []).filter { $0.counts && !rejected.contains(FilmMood.key($0.mood, id)) }
    }

    /// The shape released apps read.
    func clientEntry(_ id: String) -> ClientTagEntry {
        let held = moods(of: id)
        return ClientTagEntry(
            jellyfinId: id, tags: held.map(\.mood), needsReview: false,
            strengths: Dictionary(uniqueKeysWithValues: held.map { ($0.mood, $0.strength == .core ? 0.9 : 0.6) }))
    }

    func summaries() -> [MoodRoutes.MoodSummary] { moods.map(summary) }

    private func summary(_ mood: Mood) -> MoodRoutes.MoodSummary {
        let films = films(having: mood.slug)
        return .init(
            slug: mood.slug, title: mood.title, ask: mood.ask, test: mood.test, count: films.count,
            unseen: films.count { library[$0.jellyfinId]?.played == false }, top: films.prefix(5).map(\.jellyfinId), read: mood.readAt != nil)
    }

    func mood(_ slug: String, unseen: Bool = false, limit: Int? = nil) throws -> MoodRoutes.MoodDetail {
        guard let mood = moods.first(where: { $0.slug == slug }) else { throw MoodError.unknownMood(slug) }
        func film(_ row: ReadFilmMood) -> MoodRoutes.MoodFilm {
            let film = library[row.jellyfinId]
            return .init(
                id: row.jellyfinId, title: film?.title ?? "", year: film?.year, played: film?.played ?? false,
                strength: row.strength, rank: row.rank.map { $0 + 1 }, why: row.why, owner: row.owner)
        }
        func isOff(_ row: ReadFilmMood) -> Bool { rejected.contains(FilmMood.key(slug, row.jellyfinId)) }
        let rows = byMood[slug] ?? []
        let kept = films(having: slug).map(film).filter { !unseen || !$0.played }
        return .init(
            mood: summary(mood), films: Array(kept.prefix(max(0, limit ?? kept.count))),
            traces: rows.filter { !$0.counts && !isOff($0) }.map(film).sorted { ($0.rank ?? Int.max, $0.title) < ($1.rank ?? Int.max, $1.title) }, removed: rows.filter(isOff).map(film))
    }

    func films() -> [MoodRoutes.FilmSummary] {
        library.map { id, film in
            .init(
                id: id, title: film.title, year: film.year, played: film.played,
                moods: moods(of: id).map { .init(slug: $0.mood, strength: $0.strength, owner: $0.owner) }, read: read.contains(id),
                corrected: (byFilm[id] ?? []).contains { $0.owner || rejected.contains(FilmMood.key($0.mood, id)) })
        }.sorted { ($0.title.lowercased(), $0.id) < ($1.title.lowercased(), $1.id) }
    }
}
