import FluentKit
import FluentSQL
import Foundation
import HummingbirdFluent
import Logging

/// Gives every film its moods and keeps them current. Everything it writes gives way to the owner:
/// a mood they added stays, and one they took off stays off.
actor MoodJob {
    let fluent: Fluent
    let runService: RunService
    let notes: NotesJob
    let reader: MoodReading
    let budget: BudgetGuard
    let logger = Logger(label: "Moods")

    /// Films read in one request, and requests at once.
    static let readBatch = 24, readsAtOnce = 3
    /// Moods compared at once. Each asks twice, separately, so that one odd answer doesn't decide.
    static let moodsAtOnce = 2, askings = 2, rounds = 2
    static let previous = "film_moods_previous"

    private var running = false
    private var settling = false
    private var settleAgain = false
    var isIdle: Bool { !running && !settling }

    init(fluent: Fluent, runService: RunService, notes: NotesJob, reader: MoodReading, budget: BudgetGuard) {
        self.fluent = fluent
        self.runService = runService
        self.notes = notes
        self.reader = reader
        self.budget = budget
    }

    // MARK: A full run

    /// Reads every film and compares the films of every mood. With `slugs`, only those moods, after
    /// reading every film for the ones that are new. A run over everything that stopped halfway is
    /// carried on from where it was when `resume` is true.
    func start(moods slugs: [String]? = nil, resume: Bool = false) async throws -> Run {
        guard let key = try await notes.apiKey(), !key.isEmpty else { throw MoodError.missingKey }
        let moods = try await moods(slugs)
        let library = try await library()
        let missing = try await notes.candidates().count
        guard !library.isEmpty, missing <= max(5, library.count / 20) else { throw MoodError.notesMissing(missing) }

        var since = Date()
        var films: [FilmLine] = [], asked = moods.map(\.slug)
        if slugs != nil {
            asked = moods.filter { $0.readAt == nil }.map(\.slug)
            if !asked.isEmpty { films = library }
        } else {
            films = library
            if resume, let last = try await unfinished(), let start = RunService.params(of: last)["since"].flatMap(Double.init) {
                since = Date(timeIntervalSince1970: start)
                let done = Set(try await FilmNote.query(on: fluent.db()).filter(\.$readAt >= since).all().compactMap(\.id))
                films.removeAll { done.contains($0.id) }
                // A mood added since then was not asked about for the films already read.
                let known = Set(asked)
                if let before = RunService.params(of: last)["asked"] { asked = before.split(separator: ",").map(String.init).filter(known.contains) }
            }
        }
        var params = ["since": String(since.timeIntervalSince1970), "asked": asked.joined(separator: ",")]
        if let slugs { params["moods"] = slugs.joined(separator: ",") }
        let run = try await runService.start(kind: .moods, trigger: .manual, total: films.count + moods.count, params: params)
        let everything = try await self.moods().count
        if slugs == nil ? films.count == library.count : moods.count == everything { try await keepPrevious() }
        let id = try run.requireID()
        let ask = asked
        Task { await self.run(id, films: films, asked: ask, part: slugs != nil, moods: moods, key: key) }
        return run
    }

    /// The last full run, when it did not finish.
    func unfinished() async throws -> Run? {
        guard let run = try await runService.latest(kind: .moods), run.status != RunStatus.done.rawValue, run.status != RunStatus.running.rawValue,
              RunService.params(of: run)["moods"] == nil
        else { return nil }
        return run
    }

    func run(_ id: UUID, films: [FilmLine], asked: [String], part: Bool, moods: [Mood], key: String) async {
        running = true
        var status = RunStatus.done, reason: String?
        do {
            reason = try await readAll(films, for: asked, part: part, run: id, key: key)
            if reason == nil, !asked.isEmpty { try await Mood.query(on: fluent.db()).filter(\.$id ~~ asked).set(\.$readAt, to: Date()).update() }
            if reason == nil { reason = try await compareAll(moods, run: id, done: films.count, key: key) }
            if reason != nil { status = reason == "cancelled" ? .cancelled : .error }
        } catch {
            status = .error
            reason = String(describing: error)
        }
        do { try await leaveNoneBehind() } catch { logger.error("the ends of the moods could not be set: \(error)") }
        let check = try? await agreement()
        try? await runService.finish(id, status: status, error: status == .cancelled ? nil : reason, stats: ["own": check?.own ?? 0, "ownAgreed": check?.agreed ?? 0])
        running = false
        await settle()
    }

    /// Returns why it stopped, or nil when every film was read. What was read so far is kept.
    private func readAll(_ films: [FilmLine], for slugs: [String], part: Bool, run: UUID, key: String) async throws -> String? {
        guard !films.isEmpty else { return nil }
        let questions = try await questions(slugs), context = CallContext(runId: run)
        var queue = stride(from: 0, to: films.count, by: Self.readBatch).map { Array(films[$0..<min($0 + Self.readBatch, films.count)]) }
        var asked = Set<String>(), retried = Set<String>(), processed = 0, stop: String?
        let reader = self.reader

        try await withThrowingTaskGroup(of: ([FilmLine], Result<[String: [Verdict]], Error>).self) { group in
            var active = 0
            while true {
                while stop == nil, active < Self.readsAtOnce, !queue.isEmpty {
                    if try await runService.isCancelled(run) { stop = "cancelled"; break }
                    guard try await budget.allow(.scheduled).allowed else { stop = "budget"; break }
                    let batch = queue.removeFirst()
                    active += 1
                    group.addTask {
                        do { return (batch, .success(try await reader.read(batch, moods: questions, part: part, apiKey: key, context: context))) } catch { return (batch, .failure(error)) }
                    }
                    // The first request writes the cache the rest read from.
                    if processed == 0 { break }
                }
                guard active > 0, let (batch, result) = try await group.next() else { break }
                active -= 1
                switch result {
                case .success(let verdicts):
                    for film in batch { if let held = verdicts[film.id] { try await store(held, for: film.id, asked: part ? Set(slugs) : nil) } }
                    // A film the answer skipped is asked once more, with the others that were.
                    let skipped = batch.filter { verdicts[$0.id] == nil && asked.insert($0.id).inserted }
                    if !skipped.isEmpty { queue.append(skipped) }
                    processed += batch.count - skipped.count
                    try await runService.tick(run, processed: processed)
                case .failure(let error):
                    logger.error("reading \(batch.count) films failed: \(error)")
                    // One bad answer doesn't end a run; the same films failing twice does.
                    if (error as? OutboundError)?.isAuthFailure != true, let first = batch.first, retried.insert(first.id).inserted {
                        queue.append(batch)
                    } else {
                        stop = stop ?? String(describing: error)
                    }
                }
            }
        }
        return stop
    }

    private func compareAll(_ moods: [Mood], run: UUID, done: Int, key: String) async throws -> String? {
        let library = try await library(), context = CallContext(runId: run)
        let known = Dictionary(uniqueKeysWithValues: library.map { ($0.id, $0) })
        var queue = moods, processed = done, stop: String?, failed: String?
        let reader = self.reader

        try await withThrowingTaskGroup(of: (Mood, Result<[String], Error>).self) { group in
            var active = 0
            while true {
                while stop == nil, active < Self.moodsAtOnce, !queue.isEmpty {
                    if try await runService.isCancelled(run) { stop = "cancelled"; break }
                    guard try await budget.allow(.scheduled).allowed else { stop = "budget"; break }
                    let mood = queue.removeFirst(), films = try await contenders(mood.slug, known)
                    active += 1
                    group.addTask {
                        do { return (mood, .success(try await Self.order(films, for: MoodQuestion(mood), reader: reader, key: key, context: context))) } catch { return (mood, .failure(error)) }
                    }
                }
                guard active > 0, let (mood, result) = try await group.next() else { break }
                active -= 1
                switch result {
                case .success(let order):
                    do {
                        try await store(order, for: mood.slug, library: library.count)
                        processed += 1
                        try await runService.tick(run, processed: processed)
                    } catch {
                        logger.error("\(mood.slug) could not be saved: \(error)")
                        failed = String(describing: error)
                    }
                case .failure(let error):
                    // It leaves only its own mood as it was.
                    logger.error("comparing \(mood.slug) failed: \(error)")
                    failed = String(describing: error)
                    if (error as? OutboundError)?.isAuthFailure == true { stop = failed }
                }
            }
        }
        return stop ?? failed
    }

    /// The films read as having the mood, without the ones the owner took off.
    private func contenders(_ slug: String, _ known: [String: FilmLine]) async throws -> [Contender] {
        let rejected = try await rejections()
        return try await rows(slug).compactMap { row in
            guard let strength = row.strength, strength.counts, !rejected.contains(FilmMood.key(slug, row.jellyfinId)), let film = known[row.jellyfinId] else { return nil }
            return Contender(film: film, core: strength == .core)
        }
    }

    /// The films from best answer to worst, out of separate askings with different groups.
    private static func order(_ films: [Contender], for mood: MoodQuestion, reader: MoodReading, key: String, context: CallContext) async throws -> [String] {
        guard films.count > 1 else { return films.map(\.film.id) }
        let lines = films.map(\.film)
        let ordered = try await withThrowingTaskGroup(of: [[Int]].self) { group in
            for _ in 0..<askings {
                var random = SystemRandomNumberGenerator()
                let groups = Standing.groups(of: films.count, rounds: rounds, using: &random)
                group.addTask { try await reader.order(groups, of: lines, for: mood, apiKey: key, context: context) }
            }
            return try await group.reduce(into: []) { $0 += $1 }
        }
        return Standing.order(core: films.map(\.core), strengths: Standing.strengths(of: films.count, from: ordered)).map { lines[$0].id }
    }

    // MARK: Writing

    /// Replaces what the AI thought of one film. Ranks stay until the mood's films are compared again. When only some
    /// moods were asked about, the others stay as they are and come first.
    private func store(_ verdicts: [Verdict], for id: String, asked: Set<String>? = nil) async throws {
        try await fluent.db().writing { db in
            let rows = try await FilmMood.query(on: db).filter(\.$jellyfinId == id).all().filter { asked?.contains($0.mood) ?? true }
            var old = Dictionary(uniqueKeysWithValues: rows.map { ($0.mood, $0) })
            for (place, verdict) in verdicts.enumerated() {
                let side = asked == nil ? place : 50 + place
                let row = old.removeValue(forKey: verdict.mood) ?? FilmMood(mood: verdict.mood, jellyfinId: id, strength: nil)
                row.strength = verdict.strength
                row.why = verdict.why
                row.side = side
                if !verdict.strength.counts { row.rank = nil; row.fits = nil }
                try await row.save(on: db)
            }
            for row in old.values {
                if row.owner {
                    row.strength = nil
                    row.why = ""
                    row.rank = nil
                    row.fits = nil
                    row.side = 99
                    try await row.save(on: db)
                } else {
                    try await row.delete(on: db)
                }
            }
            if asked == nil { try await FilmNote.query(on: db).filter(\.$id == id).set(\.$readAt, to: Date()).update() }
        }
    }

    /// Writes the order of a mood's films, and which of them are in it.
    private func store(_ order: [String], for slug: String, library: Int) async throws {
        let place = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        try await fluent.db().writing { db in
            let rows = try await FilmMood.query(on: db).filter(\.$mood == slug).all()
            let compared = rows.filter { place[$0.jellyfinId] != nil }, core = compared.count { $0.strength == .core }
            let size = Standing.size(core: core, partly: compared.count - core, library: library)
            for row in rows {
                row.rank = place[row.jellyfinId]
                row.fits = row.rank.map { $0 < size }
                try await row.save(on: db)
            }
            try await Mood.query(on: db).filter(\.$id == slug).set(\.$holds, to: size).update()
        }
    }

    /// Says where each compared mood ends, and gives a film that is in none the one it came closest to.
    /// Works from the saved order alone, so it can be done at any time.
    private func leaveNoneBehind() async throws {
        let present = Set(try await Movie.query(on: fluent.db()).all().map(\.jellyfinId)), rejected = try await rejections()
        try await fluent.db().writing { db in
            let rows = try await FilmMood.query(on: db).all().filter { present.contains($0.jellyfinId) && !rejected.contains(FilmMood.key($0.mood, $0.jellyfinId)) }
            var fits: [UUID: Bool] = [:], sizes: [String: Int] = [:]
            for mood in try await Mood.query(on: db).all() { sizes[mood.slug] = mood.holds.map { max($0, Standing.smallest) } }
            for row in rows where row.strength?.counts == true {
                if let id = row.id, let rank = row.rank, let size = sizes[row.mood] { fits[id] = rank < size }
            }
            for (_, rows) in Dictionary(grouping: rows, by: \.jellyfinId) {
                let held = rows.contains { row in row.owner || ((row.strength?.counts ?? false) && row.id.flatMap { fits[$0] } != false) }
                guard !held else { continue }
                let near = rows.compactMap { row -> (id: UUID, miss: Double)? in
                    guard let id = row.id, let rank = row.rank, let size = sizes[row.mood], size > 0, row.strength?.counts == true else { return nil }
                    // How far past the end it stands, for the size of the mood.
                    return (id, Double(rank + 1) / Double(size))
                }
                if let nearest = near.min(by: { ($0.miss, $0.id.uuidString) < ($1.miss, $1.id.uuidString) }) { fits[nearest.id] = true }
            }
            for row in rows {
                guard let id = row.id, let now = fits[id], row.fits != now else { continue }
                row.fits = now
                try await row.save(on: db)
            }
        }
    }

    // MARK: Undoing a run

    private func keepPrevious() async throws {
        guard let sql = fluent.db() as? SQLDatabase else { return }
        try await sql.raw("DROP TABLE IF EXISTS \(ident: Self.previous)").run()
        // Before the first run there is nothing worth going back to.
        guard try await FilmMood.query(on: fluent.db()).filter(\.$strengthRaw != nil).count() > 0 else { return }
        try await sql.raw("CREATE TABLE \(ident: Self.previous) AS SELECT * FROM film_moods").run()
    }

    func hasPrevious() async throws -> Bool {
        guard let sql = fluent.db() as? SQLDatabase else { return false }
        return try await sql.raw("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = \(bind: Self.previous)").first() != nil
    }

    /// Puts back the AI's moods from before the last full run. What the owner added since stays.
    func restorePrevious() async throws {
        if let active = try await runService.running(), let id = active.id { throw RunError.busy(runningId: id, kind: active.kind) }
        guard try await hasPrevious() else { return }
        let added = try await FilmMood.query(on: fluent.db()).filter(\.$owner == true).all().map { ($0.mood, $0.jellyfinId) }
        try await fluent.db().writing { db in
            guard let sql = db as? SQLDatabase else { return }
            try await FilmMood.query(on: db).delete()
            try await sql.raw("INSERT INTO film_moods SELECT * FROM \(ident: Self.previous)").run()
            for (mood, id) in added {
                if let row = try await FilmMood.query(on: db).filter(\.$mood == mood).filter(\.$jellyfinId == id).first() {
                    row.owner = true
                    try await row.save(on: db)
                } else {
                    try await FilmMood(mood: mood, jellyfinId: id, strength: nil, side: 99, owner: true).create(on: db)
                }
            }
            try await sql.raw("DROP TABLE \(ident: Self.previous)").run()
        }
    }

    // MARK: New films

    /// Writes missing notes and gives new films their moods. Safe to call at any time and cheap when
    /// nothing is new; anything that fails is tried again on the next call.
    func settle() async {
        guard !settling, !running else { settleAgain = settling; return }
        settling = true
        defer { settling = false }
        repeat {
            settleAgain = false
            do {
                for id in try await notes.candidates() {
                    let outcome = await notes.note(id)
                    if outcome == .budget || outcome == .auth { break }
                }
                try await readNewFilms()
                if !running { try await leaveNoneBehind() }
            } catch {
                logger.warning("new films could not be read: \(error)")
            }
        } while settleAgain && !running
    }

    private func readNewFilms() async throws {
        let db = fluent.db()
        // Before the first full run every film is new, and an unfinished run is the owner's to carry on.
        guard try await FilmNote.query(on: db).filter(\.$readAt != nil).count() > 0, try await unfinished() == nil else { return }
        let fresh = Set(try await FilmNote.query(on: db).filter(\.$readAt == nil).all().compactMap(\.id))
        let library = try await library()
        let films = library.filter { fresh.contains($0.id) }
        let known = Dictionary(uniqueKeysWithValues: library.map { ($0.id, $0) })
        let questions = try await questions(nil)
        for start in stride(from: 0, to: films.count, by: Self.readBatch) {
            guard !running, try await budget.allow(.scheduled).allowed, let key = try await notes.apiKey(), !key.isEmpty else { return }
            let batch = Array(films[start..<min(start + Self.readBatch, films.count)])
            let read = try await reader.read(batch, moods: questions, part: false, apiKey: key, context: .none)
            guard !running else { return }
            for film in batch { if let verdicts = read[film.id] { try await store(verdicts, for: film.id) } }

            var placed = 0
            for question in questions {
                let new = batch.filter { film in (read[film.id] ?? []).contains { $0.mood == question.slug && $0.strength.counts } }
                guard !new.isEmpty else { continue }
                placed += try await place(new, in: question, known: known, key: key)
                guard !running else { return }
            }
            logger.info("read \(batch.count) new film(s) and found \(placed) place(s) for them")
        }
    }

    /// Holds new films against some that are already in order, and puts them where they belong.
    private func place(_ films: [FilmLine], in mood: MoodQuestion, known: [String: FilmLine], key: String) async throws -> Int {
        let rejected = try await rejections()
        let ranked = try await rows(mood.slug).filter { $0.rank != nil && known[$0.jellyfinId] != nil && !rejected.contains(FilmMood.key(mood.slug, $0.jellyfinId)) }
        // A mood whose films were never compared takes them as they were read.
        guard ranked.count > 1 else { return 0 }
        let measures = Standing.yardsticks(of: ranked.count)
        // Only the films it is held against are sent, not the whole mood.
        let used = Set(measures.flatMap { $0 }).sorted(), sent = Dictionary(uniqueKeysWithValues: used.enumerated().map { ($0.element, $0.offset) })
        let lines = used.compactMap { known[ranked[$0].jellyfinId] } + films
        let groups = films.indices.flatMap { film in measures.map { ($0.compactMap { sent[$0] } + [used.count + film]).shuffled() } }
        let ordered = try await reader.order(groups, of: lines, for: mood, apiKey: key, context: .none)
        guard !running else { return 0 }

        let places = films.enumerated().compactMap { index, film -> (id: String, at: Int)? in
            let neighbours = ordered.compactMap { group -> (above: Int?, below: Int?)? in
                group.firstIndex(of: used.count + index).map { ($0 > 0 ? used[group[$0 - 1]] : nil, $0 + 1 < group.count ? used[group[$0 + 1]] : nil) }
            }
            return neighbours.isEmpty ? nil : (film.id, Standing.place(among: ranked.count, between: neighbours))
        }
        // From the bottom up, so that one doesn't move the place of the next.
        for place in places.sorted(by: { $0.at > $1.at }) { try await insert(place.id, at: place.at, in: mood.slug) }
        return places.count
    }

    /// The film is in the mood when it goes above the last one that is, or when all of them are. It
    /// pushes nothing out.
    private func insert(_ id: String, at place: Int, in slug: String) async throws {
        try await fluent.db().writing { db in
            let rows = try await FilmMood.query(on: db).filter(\.$mood == slug).all()
            guard let row = rows.first(where: { $0.jellyfinId == id }), row.rank == nil else { return }
            var ranked = rows.filter { $0.rank != nil }.sorted { $0.rank! < $1.rank! }
            let at = min(place, ranked.count)
            guard let mood = try await Mood.find(slug, on: db) else { return }
            let holds = mood.holds ?? ranked.count
            row.fits = at < holds || holds >= ranked.count
            if row.fits == true { mood.holds = holds + 1 }
            try await mood.save(on: db)
            ranked.insert(row, at: at)
            for (rank, row) in ranked.enumerated() {
                row.rank = rank
                try await row.save(on: db)
            }
        }
    }

    // MARK: Reading

    /// Films that are in the library and have a note.
    func library() async throws -> [FilmLine] {
        let db = fluent.db()
        let present = Set(try await Movie.query(on: db).all().map(\.jellyfinId))
        let names = try await names()
        return try await FilmNote.query(on: db).all().compactMap { note in
            guard let id = note.id, present.contains(id), let name = names[id] else { return nil }
            var line = note.feel
            if !note.touches.isEmpty { line += " Only lightly: " + note.touches }
            if !note.standing.isEmpty { line += " Standing: " + note.standing }
            let brief = [String(note.feel.prefix(200)), String(note.standing.prefix(110))].filter { !$0.isEmpty }.joined(separator: " / ")
            return FilmLine(id: id, title: name.title, year: name.year, note: line, brief: brief)
        }.sorted { ($0.title, $0.id) < ($1.title, $1.id) }
    }

    func names(only id: String? = nil) async throws -> [String: (title: String, year: Int?)] { try await MovieEnrichment.names(only: id, on: fluent.db()) }

    func moods(_ slugs: [String]? = nil) async throws -> [Mood] {
        let all = try await Mood.query(on: fluent.db()).sort(\.$position).all()
        guard let slugs else { return all }
        if let unknown = slugs.first(where: { slug in !all.contains { $0.id == slug } }) { throw MoodError.unknownMood(unknown) }
        return all.filter { slugs.contains($0.slug) }
    }

    private func questions(_ slugs: [String]?) async throws -> [MoodQuestion] { try await moods(slugs).map(MoodQuestion.init) }

    /// Best first, then core before strong, then the owner's own and the traces.
    func rows(_ slug: String) async throws -> [FilmMood] { Self.sorted(try await FilmMood.query(on: fluent.db()).filter(\.$mood == slug).all()) }

    static func sorted<Row: Weighed>(_ rows: [Row]) -> [Row] {
        func order(_ row: Row) -> (Int, Int, Int, String) {
            let tier: Int = switch row.strength { case .core: 0; case .strong: 1; case nil: 2; case .trace: row.owner ? 2 : 3 }
            return (row.rank ?? Int.max, tier, row.side, row.jellyfinId)
        }
        return rows.sorted { order($0) < order($1) }
    }

    func rejections() async throws -> Set<String> { try await MoodRejection.keys(on: fluent.db()) }

    /// How many of the moods the owner gave a film the AI found by itself. It is never shown them.
    func agreement() async throws -> (own: Int, agreed: Int) {
        let present = Set(try await Movie.query(on: fluent.db()).all().map(\.jellyfinId)), rejected = try await rejections()
        let own = try await FilmMood.query(on: fluent.db()).filter(\.$owner == true).all().filter { present.contains($0.jellyfinId) && !rejected.contains(FilmMood.key($0.mood, $0.jellyfinId)) }
        return (own.count, own.count(where: \.found))
    }
}

extension MoodQuestion {
    init(_ mood: Mood) { self.init(slug: mood.slug, ask: mood.ask, test: mood.test) }
}

extension MovieEnrichment {
    static func names(only id: String? = nil, on db: Database) async throws -> [String: (title: String, year: Int?)] {
        struct Name: Decodable { let title: String; let year: Int? }
        var out: [String: (title: String, year: Int?)] = [:]
        // Only the name: the stories in the same rows are long.
        let rows: [(id: String, json: String?)]
        if let id {
            rows = try await query(on: db).field(\.$id).field(\.$identityJson).filter(\.$id == id).all().map { ($0.jellyfinId, $0.identityJson) }
        } else {
            rows = try await db.rows("SELECT jellyfin_id, identity_json FROM movie_enrichment") { (try $0.value("jellyfin_id"), $0.optional("identity_json")) }
        }
        let decoder = JSONDecoder()
        for row in rows {
            if let json = row.json, let name = try? decoder.decode(Name.self, from: Data(json.utf8)) { out[row.id] = (name.title, name.year) }
        }
        return out
    }
}

extension MoodRejection {
    static func keys(on db: Database) async throws -> Set<String> { Set(try await query(on: db).all().map { FilmMood.key($0.slug, $0.jellyfinId) }) }
}
