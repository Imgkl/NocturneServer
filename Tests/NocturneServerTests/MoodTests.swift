import FluentKit
import Foundation
import HummingbirdFluent
import Logging
import Testing

@testable import NocturneServer

private struct SilentNotes: NoteWriting {
    func write(textBlock: String, apiKey: String, context: CallContext) async throws -> (answer: NoteAnswer, model: String) {
        (NoteAnswer(feel: "A note.", touches: "", standing: "", known: .well), "test")
    }
}

private func has(_ mood: String, _ strength: Strength = .core) -> Verdict { Verdict(mood: mood, strength: strength, why: "\(strength) \(mood)") }

private final class ScriptedMoods: MoodReading, @unchecked Sendable {
    private let lock = NSLock()
    var verdicts: [String: [Verdict]] = [:]
    /// Films from best answer to worst. Any other comes after these, by its id.
    var standing: [String: [String]] = [:]
    /// Answered nothing the first time it is asked.
    var skipOnce: Set<String> = []
    var failReadsAfter = Int.max
    var failOrderOf: String?
    private var _read: [[String]] = [], _compared: [String: [[String]]] = [:]
    /// The moods each read asked about, and whether they were only some.
    private var _askedOf: [(moods: [String], part: Bool)] = []
    var askedOf: [(moods: [String], part: Bool)] { lock.withLock { _askedOf } }
    var reads: [[String]] { lock.withLock { _read } }
    /// The films each asking about a mood was given.
    var compared: [String: [[String]]] { lock.withLock { _compared } }

    func read(_ films: [FilmLine], moods: [MoodQuestion], part: Bool, apiKey: String, context: CallContext) async throws -> [String: [Verdict]] {
        try lock.withLock {
            guard _read.count < failReadsAfter else { throw MoodError.malformed("scripted") }
            _read.append(films.map(\.id))
            _askedOf.append((moods.map(\.slug), part))
            let skipped = Set(films.map(\.id)).intersection(skipOnce)
            skipOnce.subtract(skipped)
            return Dictionary(uniqueKeysWithValues: films.filter { !skipped.contains($0.id) }.map { ($0.id, verdicts[$0.id] ?? []) })
        }
    }

    func order(_ groups: [[Int]], of films: [FilmLine], for mood: MoodQuestion, apiKey: String, context: CallContext) async throws -> [[Int]] {
        try lock.withLock {
            _compared[mood.slug, default: []].append(films.map(\.id).sorted())
            if failOrderOf == mood.slug { throw MoodError.malformed("scripted") }
            let best = standing[mood.slug] ?? []
            func place(_ film: Int) -> (Int, String) { (best.firstIndex(of: films[film].id) ?? best.count, films[film].id) }
            return groups.map { $0.sorted { place($0) < place($1) } }
        }
    }
}

@Suite struct MoodTests {
    private func addFilm(_ id: String, _ fluent: Fluent) async throws {
        try await Movie(jellyfinId: id).save(on: fluent.db())
        guard try await MovieEnrichment.find(id, on: fluent.db()) == nil else { return }
        let row = MovieEnrichment(jellyfinId: id)
        row.source = "wikipedia"
        row.identityJson = "{\"title\":\"Film \(id)\",\"year\":2000}"
        row.textBlock = "text"
        row.inputHash = "h"
        try await row.save(on: fluent.db())
    }

    private func make(_ fluent: Fluent, films: [String], noted: Bool = true) async throws -> (MoodJob, ScriptedMoods, MoodRoutes) {
        let settings = SettingsStore(db: fluent.db(), logger: Logger(label: "test"))
        try await settings.ensureTable()
        for id in films {
            try await addFilm(id, fluent)
            if noted { try await FilmNote(jellyfinId: id, answer: NoteAnswer(feel: "Feels \(id).", touches: "", standing: "", known: .well), model: "m", inputHash: "h").create(on: fluent.db()) }
        }
        let runs = RunService(fluent: fluent), budget = BudgetGuard(fluent: fluent, settings: settings), reader = ScriptedMoods()
        let notes = NotesJob(fluent: fluent, runService: runs, enrichment: ScriptedEnricher(), writer: SilentNotes(), budget: budget, apiKey: { "sk-test" })
        let job = MoodJob(fluent: fluent, runService: runs, notes: notes, reader: reader, budget: budget)
        let outbound = OutboundClient(transport: FakeTransport([]), fluent: fluent, logger: Logger(label: "test"))
        return (job, reader, MoodRoutes(job: job, settings: settings, letterboxd: Letterboxd(outbound: outbound, settings: settings)))
    }

    /// Runs to the end, the way the button does.
    @discardableResult
    private func run(_ job: MoodJob, moods: [String]? = nil, resume: Bool = false) async throws -> Run {
        let id = try (try await job.start(moods: moods, resume: resume)).requireID()
        for _ in 0..<2000 {
            if let run = try await job.runService.get(id), run.status != "running", await job.isIdle { return run }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw MoodError.stopped("the run never ended")
    }

    private func own(_ id: String, _ mood: String, _ fluent: Fluent) async throws {
        try await FilmMood(mood: mood, jellyfinId: id, strength: nil, side: 99, owner: true).create(on: fluent.db())
    }
    private func moods(_ routes: MoodRoutes, _ id: String) async throws -> [String] { try await routes.snapshot().moods(of: id).map(\.mood) }
    private func films(_ routes: MoodRoutes, _ mood: String) async throws -> [String] { try await routes.snapshot().films(having: mood).map(\.jellyfinId) }

    // MARK: Deciding

    /// The two films this exists for: an action film with jokes, and a funny heist romance.
    @Test func aTraceStaysOutAndARealMixKeepsEverySide() async throws {
        try await withTestFluent { fluent in
            let (job, reader, routes) = try await make(fluent, films: ["speed", "kannum"])
            reader.verdicts["speed"] = [has("cat-and-mouse"), Verdict(mood: "ha-ha-ha", strength: .trace, why: "a few one-liners")]
            reader.verdicts["kannum"] = [has("heist-energy"), has("ha-ha-ha", .strong), has("feel-good-romance", .strong)]
            let run = try await run(job)
            #expect(run.status == "done")
            let moodCount = try MoodSeed.load().count
            #expect(run.processed == run.total && run.total == 2 + moodCount)
            #expect(try await moods(routes, "speed") == ["cat-and-mouse"])
            #expect(try await moods(routes, "kannum") == ["heist-energy", "ha-ha-ha", "feel-good-romance"])
            let funny = try await routes.snapshot().mood("ha-ha-ha")
            #expect(funny.films.map(\.id) == ["kannum"])
            #expect(funny.traces.map(\.why) == ["a few one-liners"])
            #expect(funny.mood.count == 1)
        }
    }

    @Test func aMoodEndsWhereItsFilmsStopStandingOut() async throws {
        try await withTestFluent { fluent in
            let ids = (10..<80).map { "f\($0)" }
            let (job, reader, routes) = try await make(fluent, films: ids)
            // Four are nothing but funny and fifty-six are partly funny; the others are not. All of
            // them have another mood, so none is kept for want of one.
            for (place, id) in ids.enumerated() {
                if place < 60 { reader.verdicts[id] = [has("ha-ha-ha", place < 4 ? .core : .strong)] }
                try await own(id, "heist-energy", fluent)
            }
            // One that is only partly funny is funnier than all.
            reader.standing["ha-ha-ha"] = ["f50"] + ids
            try await run(job)
            #expect(reader.compared["ha-ha-ha"] == Array(repeating: Array(ids.prefix(60)), count: MoodJob.askings))
            let funny = try await routes.snapshot().mood("ha-ha-ha")
            #expect(funny.films.count == 20 && funny.mood.count == 20)
            #expect(funny.films.map(\.rank) == (1...20).map { $0 })
            #expect(funny.films.prefix(8).map(\.id).contains("f50"))
            #expect(funny.traces.count == 40 && funny.traces.first?.rank == 21)
        }
    }

    @Test func aFilmThatMissedEveryMoodKeepsTheNearest() async throws {
        try await withTestFluent { fluent in
            let ids = (10..<80).map { "f\($0)" }
            let (job, reader, routes) = try await make(fluent, films: ids)
            for (place, id) in ids.enumerated() {
                // The last two stand far past the end of the only mood they could have. The one
                // before has another by the owner's word, and the first of all has none at all.
                reader.verdicts[id] = place == 0 ? [] : [has("ha-ha-ha", place < 5 ? .core : .strong)]
                if place > 0, place < 68 { try await own(id, "heist-energy", fluent) }
            }
            try await run(job)
            let funny = try await films(routes, "ha-ha-ha")
            #expect(funny.count == 22 && funny.contains("f78") && funny.contains("f79"))
            #expect(try await moods(routes, "f79") == ["ha-ha-ha"])
            #expect(try await moods(routes, "f77") == ["heist-energy"])
            #expect(try await moods(routes, "f10").isEmpty)
            // Doing it again changes nothing, and a film taken off is not put back.
            for _ in 0..<3 { await job.settle() }
            #expect(try await films(routes, "ha-ha-ha") == funny)
            try await MoodRejection(jellyfinId: "f79", slug: "ha-ha-ha").save(on: fluent.db())
            await job.settle()
            #expect(try await moods(routes, "f79").isEmpty)
        }
    }

    @Test func theOwnersWordAlwaysWinsAndTheAINeverHearsIt() async throws {
        try await withTestFluent { fluent in
            let (job, reader, routes) = try await make(fluent, films: ["a", "b", "c", "d"])
            for id in ["c", "d"] { reader.verdicts[id] = [has("ha-ha-ha")] }
            try await own("a", "ha-ha-ha", fluent)
            try await MoodRejection(jellyfinId: "b", slug: "ha-ha-ha").save(on: fluent.db())
            reader.verdicts["a"] = [Verdict(mood: "ha-ha-ha", strength: .trace, why: "one joke")]
            reader.verdicts["b"] = [has("ha-ha-ha"), has("heist-energy")]
            let run = try await run(job)
            #expect(try await films(routes, "ha-ha-ha") == ["c", "d", "a"])
            #expect(try await moods(routes, "b") == ["heist-energy"])
            #expect(reader.compared["ha-ha-ha"]?.first == ["c", "d"])
            // Theirs, but the AI did not find it by itself.
            #expect(RunService.stats(of: run) == ["own": 1, "ownAgreed": 0])
            // A second opinion that drops it altogether leaves theirs in place.
            reader.verdicts["a"] = []
            try await self.run(job)
            #expect(try await films(routes, "ha-ha-ha") == ["c", "d", "a"])
        }
    }

    // MARK: Runs

    @Test func aSkippedFilmIsAskedOnceMore() async throws {
        try await withTestFluent { fluent in
            let (job, reader, routes) = try await make(fluent, films: ["a", "b"])
            for id in ["a", "b"] { reader.verdicts[id] = [has("ha-ha-ha")] }
            reader.skipOnce = ["b"]
            try await run(job)
            #expect(reader.reads == [["a", "b"], ["b"]])
            #expect(try await films(routes, "ha-ha-ha") == ["a", "b"])
        }
    }

    @Test func aBrokenRunIsCarriedOnWhereItStopped() async throws {
        try await withTestFluent { fluent in
            let ids = (100..<150).map { "f\($0)" }
            let (job, reader, routes) = try await make(fluent, films: ids)
            for id in ids { reader.verdicts[id] = [has("ha-ha-ha")] }
            reader.failReadsAfter = 1
            #expect(try await run(job).status == "error")
            #expect(try await job.unfinished() != nil)
            #expect(try await films(routes, "ha-ha-ha").count == MoodJob.readBatch)

            reader.failReadsAfter = .max
            #expect(try await run(job, resume: true).status == "done")
            #expect(reader.reads.flatMap { $0 }.sorted() == ids)
            #expect(try await job.unfinished() == nil)
            // More than a mood holds, but they are nothing else, so each keeps it.
            #expect(try await Mood.find("ha-ha-ha", on: fluent.db())?.holds == Standing.smallest)
            #expect(try await films(routes, "ha-ha-ha").count == 50)
        }
    }

    @Test func aFailedComparisonLeavesItsMoodAsItWasRead() async throws {
        try await withTestFluent { fluent in
            let (job, reader, routes) = try await make(fluent, films: ["a", "b"])
            for id in ["a", "b"] { reader.verdicts[id] = [has("ha-ha-ha"), has("regional-gems")] }
            reader.failOrderOf = "ha-ha-ha"
            #expect(try await run(job).status == "error")
            #expect(try await films(routes, "ha-ha-ha") == ["a", "b"])
            #expect(try await routes.snapshot().mood("ha-ha-ha").films.first?.rank == nil)
            #expect(try await routes.snapshot().mood("regional-gems").films.map(\.rank) == [1, 2])
        }
    }

    @Test func aRunCanBeUndoneAndKeepsWhatTheOwnerAddedSince() async throws {
        try await withTestFluent { fluent in
            let (job, reader, routes) = try await make(fluent, films: ["a", "b"])
            reader.verdicts = ["a": [has("ha-ha-ha")], "b": []]
            try await run(job)
            #expect(try await !job.hasPrevious())
            reader.verdicts = ["a": [], "b": [has("ha-ha-ha")]]
            try await run(job)
            #expect(try await films(routes, "ha-ha-ha") == ["b"])
            try await own("b", "heist-energy", fluent)
            try await job.restorePrevious()
            #expect(try await films(routes, "ha-ha-ha") == ["a"])
            #expect(try await moods(routes, "b") == ["heist-energy"])
            #expect(try await !job.hasPrevious())
        }
    }

    @Test func oneMoodCanBeCheckedAlone() async throws {
        try await withTestFluent { fluent in
            let (job, reader, routes) = try await make(fluent, films: ["a", "b"])
            reader.verdicts = ["a": [has("ha-ha-ha")], "b": [has("ha-ha-ha")]]
            try await run(job)
            let reads = reader.reads.count
            reader.standing["ha-ha-ha"] = ["b", "a"]
            let again = try await run(job, moods: ["ha-ha-ha"])
            #expect(again.total == 1 && reader.reads.count == reads)
            #expect(try await films(routes, "ha-ha-ha") == ["b", "a"])
            await #expect(throws: MoodError.self) { _ = try await job.start(moods: ["nope"]) }
        }
    }

    @Test func aNewMoodIsReadForEveryFilmOnceAndTouchesNothingElse() async throws {
        try await withTestFluent { fluent in
            let (job, reader, routes) = try await make(fluent, films: ["a", "b"])
            reader.verdicts = ["a": [has("ha-ha-ha")], "b": [has("heist-energy")]]
            try await run(job)
            try await Mood(slug: "new", title: "New", ask: "?", position: 99).create(on: fluent.db())
            #expect(try await routes.snapshot().summaries().filter { !$0.read }.map(\.slug) == ["new"])
            try await own("a", "new", fluent)
            reader.verdicts = ["a": [], "b": [has("new")]]
            #expect(try await run(job, moods: ["new"]).total == 3)
            #expect(reader.askedOf.last?.moods == ["new"] && reader.askedOf.last?.part == true)
            #expect(try await moods(routes, "a") == ["ha-ha-ha", "new"])
            #expect(try await moods(routes, "b") == ["heist-energy", "new"])
            #expect(try await job.unfinished() == nil)
            // From then on it is only compared, like the others.
            #expect(try await run(job, moods: ["new"]).total == 1)
        }
    }

    @Test func aNewMoodStaysNewWhenItsReadingFails() async throws {
        try await withTestFluent { fluent in
            let (job, reader, routes) = try await make(fluent, films: ["a"])
            reader.verdicts = ["a": [has("ha-ha-ha")]]
            try await run(job)
            try await Mood(slug: "new", title: "New", ask: "?", position: 99).create(on: fluent.db())
            reader.failReadsAfter = 1
            #expect(try await run(job, moods: ["new"]).status == "error")
            #expect(try await routes.snapshot().summaries().first { $0.slug == "new" }?.read == false)
            #expect(try await moods(routes, "a") == ["ha-ha-ha"])
        }
    }

    @Test func stopsAtTheBudgetAndWaitsForTheNotes() async throws {
        try await withTestFluent { fluent in
            let (job, reader, routes) = try await make(fluent, films: ["a"])
            try await routes.settings.set(BudgetGuard.settingKey, "1")
            try await ApiCall(
                runId: nil, decisionId: nil, provider: "anthropic", endpoint: "/v1/messages", model: "m", attempt: 1,
                httpStatus: 200, durationMs: 1, unitsJson: "{}", costUsd: 1).save(on: fluent.db())
            #expect(try await run(job).error == "budget")
            #expect(reader.reads.isEmpty)
        }
        try await withTestFluent { fluent in
            let (job, _, _) = try await make(fluent, films: (0..<10).map { "f\($0)" }, noted: false)
            await #expect(throws: MoodError.self) { _ = try await job.start() }
        }
    }

    // MARK: New films

    @Test func aNewFilmGetsItsMoodsAndItsPlaceOnce() async throws {
        try await withTestFluent { fluent in
            let ids = (10..<80).map { "f\($0)" }
            let (job, reader, routes) = try await make(fluent, films: ids)
            await job.settle()
            #expect(reader.reads.isEmpty)  // before the first run nothing is new
            for id in ids { reader.verdicts[id] = [has("cult-chaos"), has("ha-ha-ha", id < "f14" ? .core : .strong)] }
            for id in ["good", "poor"] { reader.verdicts[id] = [has("ha-ha-ha", .strong), has("heist-energy")] }
            reader.standing["ha-ha-ha"] = ["f10", "f11", "good"] + ids.dropFirst(2)
            try await run(job)
            let before = try await films(routes, "ha-ha-ha")
            // The groups are shuffled, so only the clear cases are certain.
            #expect(before.count >= 20 && before.count < 60 && Set(ids.prefix(4)).isSubset(of: before))

            for id in ["good", "poor"] { try await addFilm(id, fluent) }
            await job.settle()
            let after = try await films(routes, "ha-ha-ha")
            // It joins near the top and pushes nothing out; the other one doesn't get in.
            #expect(Array(after.filter { $0 != "good" }.prefix(20)) == Array(before.prefix(20)))
            #expect(try #require(after.firstIndex(of: "good")) < 14)
            #expect(try await routes.snapshot().mood("ha-ha-ha").traces.contains { $0.id == "poor" })
            #expect(try await films(routes, "heist-energy").sorted() == ["good", "poor"])
            // Held against a few, not against all of them.
            #expect(try #require(reader.compared["ha-ha-ha"]?.last).count <= 20)
            let asked = reader.compared["ha-ha-ha"]?.count
            await job.settle()
            #expect(reader.compared["ha-ha-ha"]?.count == asked)
        }
    }

    @Test func aFilmTheAILeavesOutStaysWhenTheOwnerPutItThere() async throws {
        try await withTestFluent { fluent in
            let ids = (10..<80).map { "f\($0)" }
            let (job, reader, routes) = try await make(fluent, films: ids)
            for id in ids { reader.verdicts[id] = [has("cult-chaos"), has("ha-ha-ha", id < "f14" ? .core : .strong)] }
            try await own("f79", "ha-ha-ha", fluent)
            let run = try await run(job)
            // Not always last: a film that is in no mood may have been put below it.
            #expect(try await films(routes, "ha-ha-ha").contains("f79"))
            // Counted against the AI: it did not find it by itself.
            #expect(RunService.stats(of: run) == ["own": 1, "ownAgreed": 0])
        }
    }

    // MARK: What apps read

    @Test func appsGetMoodsStrongestFirst() async throws {
        try await withTestFluent { fluent in
            let (job, reader, routes) = try await make(fluent, films: ["a", "b"])
            reader.verdicts["a"] = [has("heist-energy"), has("ha-ha-ha", .strong)]
            try await run(job)
            let snapshot = try await routes.snapshot(), entry = snapshot.clientEntry("a")
            #expect(entry.tags == ["heist-energy", "ha-ha-ha"])
            #expect(entry.strengths == ["heist-energy": 0.9, "ha-ha-ha": 0.6])
            #expect(snapshot.clientEntry("b").tags.isEmpty)
            #expect(snapshot.films().map(\.id) == ["a", "b"])
        }
    }

    @Test func anAppGetsTheWholeLibraryOnceAndThenOnlyChanges() async throws {
        try await withTestFluent { fluent in
            let (job, reader, routes) = try await make(fluent, films: ["a", "b", "c"])
            reader.verdicts["a"] = [has("heist-energy"), has("ha-ha-ha", .strong)]
            reader.verdicts["b"] = [has("heist-energy")]
            reader.standing["heist-energy"] = ["b", "a"]
            try await run(job)
            let cache = OmdbCacheStore(db: fluent.db(), logger: Logger(label: "test"))
            try await cache.ensureTable()
            try await cache.set(imdbId: "tt1", ratings: [
                OmdbRating(Source: "Internet Movie Database", Value: "8.4/10"), OmdbRating(Source: "Rotten Tomatoes", Value: "93%"), OmdbRating(Source: "Metacritic", Value: "84/100"),
            ])
            let row = try #require(try await MovieEnrichment.find("a", on: fluent.db()))
            row.imdbId = "tt1"
            row.omdbAwards = "Won 2 Oscars. 21 wins & 29 nominations total"
            try await row.save(on: fluent.db())
            let counted = FilmAwards(jellyfinId: "a")
            counted.countsJson = EnrichmentService.json([AwardCount(name: "Oscars", won: 2, nominated: 5), AwardCount(name: "Cannes", won: 1, atLeast: true)])
            counted.checkedAt = Date()
            try await counted.create(on: fluent.db())
            for (id, symbol) in ["a": "sailboat.fill", "b": nil] {
                let row = FilmSymbol(jellyfinId: id)
                (row.symbol, row.thing, row.film, row.model, row.symbolVersion) = (symbol, "", id, "test", 1)
                try await row.create(on: fluent.db())
            }
            func library() async throws -> ClientLibrary { try await ClientLibrary(try await routes.snapshot(), version: "test", db: fluent.db()) }

            let first = try await library(), heist = try #require(first.moods.first { $0.slug == "heist-energy" })
            #expect(heist.films == [.init(id: "b", why: "core heist-energy"), .init(id: "a", why: "core heist-energy")])
            #expect(first.films["a"]?.imdb == 8.4)
            #expect(first.films["a"]?.rottenTomatoes == 93)
            #expect(first.films["a"]?.metacritic == 84)
            #expect(first.films["a"]?.awards == "Won 2 Oscars")
            #expect(first.films["a"]?.awardsByName == [AwardCount(name: "Oscars", won: 2, nominated: 5), AwardCount(name: "Cannes", won: 1, atLeast: true)])
            #expect(first.films["b"]?.awardsByName == nil)
            #expect(first.films["a"]?.symbol == "sailboat.fill")
            #expect(first.films["b"]?.symbol == nil)
            #expect(first.films.count == 3)
            #expect(try await films(routes, "ha-ha-ha") == first.moods.first { $0.slug == "ha-ha-ha" }?.films.map(\.id))

            let answer = try first.response(knownTag: nil), tag = try #require(answer.headers[.eTag])
            #expect(answer.status == .ok)
            // Left out, not null, when there is none.
            let sent = try JSONSerialization.jsonObject(with: JSONEncoder().encode(first)) as? [String: Any], sentFilms = sent?["films"] as? [String: [String: Any]]
            #expect(sentFilms?["b"]?.keys.contains("symbol") == false && sentFilms?["a"]?["symbol"] as? String == "sailboat.fill")
            #expect(try await library().response(knownTag: tag).status == .notModified)
            #expect(try await library().response(knownTag: "\"other\", W/\(tag)").status == .notModified)

            // The owner adds a film by hand: the app sees it the next time it asks, without a reason.
            try await own("c", "ha-ha-ha", fluent)
            let second = try await library()
            #expect(second.moods.first { $0.slug == "ha-ha-ha" }?.films.contains(.init(id: "c", why: nil)) == true)
            #expect(try second.response(knownTag: tag).status == .ok)
        }
    }

    @Test func theLibraryOnlyHasTheCutoutOfThePictureThatIsThere() async throws {
        try await withTestFluent { fluent in
            let (_, _, routes) = try await make(fluent, films: ["somebody", "nobody", "new picture", "no picture", "not looked at", "alone"])
            try await OmdbCacheStore(db: fluent.db(), logger: Logger(label: "test")).ensureTable()
            func etag() async throws -> String? {
                try await ClientLibrary(try await routes.snapshot(), version: "test", db: fluent.db()).response(knownTag: nil).headers[.eTag]
            }
            for movie in try await Movie.query(on: fluent.db()).all() where movie.jellyfinId != "no picture" {
                (movie.backdropTag, movie.inSeries) = ("p1", movie.jellyfinId != "alone")
                try await movie.save(on: fluent.db())
            }
            let before = try await etag()
            for (id, picture, tag) in [("nobody", "p1", nil), ("new picture", "p0", "t1"), ("no picture", "p1", "t1"), ("somebody", "p1", "t1"), ("alone", "p1", "t1"), ("no such film", "p1", "t1")] as [(String, String, String?)] {
                let row = FilmCutout(jellyfinId: id)
                (row.picture, row.tag, row.middle, row.face, row.stencil, row.maker) = (picture, tag, 0.487_449, 0.1, tag == nil ? "" : "AAAA", "test")
                try await row.create(on: fluent.db())
            }
            let library = try await ClientLibrary(try await routes.snapshot(), version: "test", db: fluent.db())
            let sent = try JSONSerialization.jsonObject(with: JSONEncoder().encode(library)) as? [String: Any], films = try #require(sent?["films"] as? [String: [String: Any]])
            #expect(films.count == 6)
            let somebody = try #require(films["somebody"]?["cutout"] as? [String: Any])
            #expect(somebody["picture"] as? String == "p1" && somebody["tag"] as? String == "t1" && somebody["stencil"] as? String == "AAAA")
            #expect(somebody["middle"] as? Double == 0.4874 && somebody["face"] as? Double == 0.1)
            // Looked at and nobody there: said as null. Everything else: no field at all.
            let nobody = try #require(films["nobody"]?["cutout"] as? [String: Any])
            #expect(nobody["tag"] is NSNull && nobody["stencil"] as? String == "")
            for id in ["new picture", "no picture", "not looked at", "alone"] { #expect(films[id]?.keys.contains("cutout") == false, "\(id)") }
            #expect(try await etag() != before)

            // Jellyfin has another picture for both: the answer is what it was before there were cut-outs.
            try await Movie.query(on: fluent.db()).filter(\.$backdropTag == "p1").set(\.$backdropTag, to: "p2").update()
            #expect(try await etag() == before)
        }
    }

    @Test func awardsAreSaidShortly() {
        #expect(ClientLibrary.awards("Won 1 Oscar. 9 wins total") == "Won 1 Oscar")
        #expect(ClientLibrary.awards("Nominated for 3 Oscars. 7 wins & 63 nominations total") == "Nominated for 3 Oscars")
        #expect(ClientLibrary.awards("27 wins & 8 nominations total") == "Won 27 awards")
        #expect(ClientLibrary.awards("2 wins total") == nil)
        #expect(ClientLibrary.awards("N/A") == nil)
        #expect(ClientLibrary.number("N/A") == nil)
    }

    // MARK: Reading the answer

    @Test func aCodeMustAgreeWithItsTitle() {
        let index = FilmIndex([
            FilmLine(id: "aaaaaaaa1", title: "Lost Highway", year: 1997, note: ""),
            FilmLine(id: "bbbbbbbb1", title: "Lost in Translation", year: 2003, note: ""),
            FilmLine(id: "cccccccc1", title: "Dune", year: 1984, note: ""),
            FilmLine(id: "dddddddd1", title: "Dune", year: 2021, note: ""),
        ])
        #expect(index.resolve(code: "aaaaaaaa", title: "Lost Highway") == "aaaaaaaa1")
        #expect(index.resolve(code: "bbbbbbbb", title: "Lost Highway (1997)") == "aaaaaaaa1")
        #expect(index.resolve(code: "dddddddd", title: "Dune") == "dddddddd1")
        #expect(index.resolve(code: "aaaaaaaa", title: "Dune") == nil)
        #expect(index.resolve(code: "zzzzzzzz", title: "Heat") == nil)
    }

    private func reader(_ fluent: Fluent, _ replies: [String]) async throws -> (MoodReader, FakeTransport) {
        let settings = SettingsStore(db: fluent.db(), logger: Logger(label: "test"))
        try await settings.ensureTable()
        let transport = FakeTransport(try replies.map { text in
            let body: [String: Any] = [
                "content": [["type": "text", "text": text]], "model": "claude-opus-5-6", "stop_reason": "end_turn",
                "usage": ["input_tokens": 10, "output_tokens": 10],
            ]
            return .response(status: 200, body: String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self))
        })
        let outbound = OutboundClient(transport: transport, fluent: fluent, logger: Logger(label: "test"), sleeper: { _ in }, jitter: { 0 })
        return (MoodReader(anthropic: AnthropicClient(outbound: outbound), settings: settings), transport)
    }
    private let heat = FilmLine(id: "aaaaaaaa1", title: "Heat", year: 1995, note: "Tense.")

    @Test func readsMoodsAndTracesAndAsksAgainWhenTheAnswerIsBroken() async throws {
        try await withTestFluent { fluent in
            let good = #"{"films":[{"code":"aaaaaaaa","title":"Heat","moods":[{"mood":"s","strength":"core","why":"two  pros"},{"mood":"s","strength":"strong","why":"again"},{"mood":"made-up","strength":"core","why":""}],"traces":[{"mood":"s","why":"dup"},{"mood":"t","why":"one joke"}]},{"code":"x","title":"Not here","moods":[],"traces":[]}]}"#
            let (reader, transport) = try await reader(fluent, [#"{"films":[]}"#, good])
            let out = try await reader.read([heat], moods: [MoodQuestion(slug: "s", ask: "?"), MoodQuestion(slug: "t", ask: "?", test: "all of it")], part: false, apiKey: "k", context: .none)
            #expect(out == ["aaaaaaaa1": [Verdict(mood: "s", strength: .core, why: "two pros"), Verdict(mood: "t", strength: .trace, why: "one joke")]])
            #expect(transport.requests.count == 2)
            let body = String(decoding: try #require(transport.requests.first?.body), as: UTF8.self)
            #expect(body.contains("Its test: all of it"))
        }
    }

    @Test func aSlipInOneGroupDoesNotSpoilTheRest() async throws {
        try await withTestFluent { fluent in
            let films = (0..<20).map { FilmLine(id: "f\($0)", title: "Film \($0)", year: 2000, note: "long", brief: "note \($0)") }
            let groups = [Array(0..<10), Array(10..<20)]
            func answer(_ first: [Int], _ second: [Int]) -> String { #"{"groups":[{"group":1,"order":\#(first)},{"group":2,"order":\#(second)}]}"# }
            let one = Array((1...10).reversed()), two = Array(11...20)
            // First everything is mixed up, so it is asked again. Then one film is named twice and
            // another is missing, which costs only that film its place in that group.
            let (reader, transport) = try await reader(fluent, [answer(two, one), answer([10, 9, 8, 7, 6, 5, 4, 3, 2, 2], two)])
            let taste = Letterboxd.Taste(user: "me", entries: [.init(id: "1", title: "Superbad", year: 2007, rating: 4.5, words: "Funniest ever")], checkedAt: Date())
            try await reader.settings.set(Letterboxd.setting, String(decoding: try JSONEncoder().encode(taste), as: UTF8.self))
            let out = try await reader.order(groups, of: films, for: MoodQuestion(slug: "s", ask: "Funny?"), apiKey: "k", context: .none)
            #expect(out == [Array((1..<10).reversed()), Array(10..<20)])
            #expect(transport.requests.count == 2)
            let body = String(decoding: try #require(transport.requests.first?.body), as: UTF8.self)
            #expect(body.contains(#"Superbad (2007) 4.5\/5: \"Funniest ever\""#))
            #expect(body.contains(#"1 | Film 0 (2000) | note 0"#) && body.contains(#"2: 11 12 13"#))
        }
    }

}
