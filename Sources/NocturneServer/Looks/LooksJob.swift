import FluentKit
import Foundation
import HummingbirdFluent
import Logging

/// Looks at every picture and every film once: one at a time, never while somebody watches. What is done is kept, so
/// it goes on where it was after a restart.
actor LooksJob {
    enum Step: Equatable { case did, idle, waiting }
    struct Work: Equatable { let id: String; let parts: [Look.Part] }

    private static let hour: TimeInterval = 3600
    /// The parts one pass over a film is needed for. Each is a work of its own and stops when somebody watches.
    private static let long: Set<Look.Part> = [.film, .keys, .people]
    let fluent: Fluent
    let source: @Sendable () -> any LooksSource
    let looker: any Looker
    let files: FilmFiles
    let learning: Learning
    let pause: Duration
    let logger: Logger
    let now: @Sendable () -> Date
    private var queue: [Work] = []
    private var isStale = true, nextLook = Date.distantPast
    private var isReading = false, readAgain = false
    private var maker = ""
    /// What the looker said it can do. Nil: not asked yet.
    private(set) var possible: Set<Look.Part>?
    private(set) var doing: Doing
    /// Goes up with everything that is written down, so that it is counted again.
    var changes = 0
    var counted: (changes: Int, at: Date, films: LooksCount, episodes: LooksCount)?
    /// Films with another cast than the one they were learned with.
    var recast: Set<String> = []
    var castsCompared = Date.distantPast

    init(
        fluent: Fluent, source: @escaping @Sendable () -> any LooksSource, looker: any Looker, files: FilmFiles, learning: Learning = .off, pause: Duration = .seconds(3),
        logger: Logger = Logger(label: "Looks"), now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fluent = fluent
        self.source = source
        self.looker = looker
        self.files = files
        self.learning = learning
        self.pause = pause
        self.logger = logger
        self.now = now
        doing = Doing(.starting, since: now())
    }

    /// For as long as the server runs.
    func run() async {
        while !Task.isCancelled {
            let step = await step()
            if step != .did { try? await Task.sleep(for: .seconds(step == .idle ? 10 : 20)) }
        }
    }

    /// Takes over what Jellyfin has now. From then on, what belongs to an old picture is gone.
    func readLibrary() async {
        readAgain = true
        guard !isReading else { return }
        isReading = true
        defer { isReading = false }
        while readAgain {
            readAgain = false
            do {
                try await LibraryItem.replace(with: try await source().seen(only: nil), on: fluent.db())
                isStale = true
                changes += 1
                // There may be something new. Until that is known, it isn't true that nothing is left to do.
                if doing.state == .idle { say(.starting) }
            } catch {
                logger.warning("Jellyfin's pictures and files could not be read: \(error)")
            }
        }
    }

    func step() async -> Step {
        do {
            if isStale || now() >= nextLook {
                guard let looker = try? await looker.can() else { throw NotNow(why: .looker) }
                maker = looker.maker
                possible = looker.parts
                isStale = false
                nextLook = now().addingTimeInterval(Self.hour / 4)
                try await sweep()
                queue = try await due(looker.parts)
            }
            let isTimeToCompare = learning != .off && now().timeIntervalSince(castsCompared) > 20 * Self.hour
            guard isTimeToCompare || !queue.isEmpty else {
                say(.idle)
                return .idle
            }
            try await Self.nobodyWatches(source())
            if isTimeToCompare {
                say(.working, on: .init(id: nil, kind: nil, part: .casts))
                do { try await compareCasts() } catch {
                    logger.warning("the casts could not be compared: \(error)")
                    throw NotNow(why: .jellyfin)
                }
                isStale = true
                return .did
            }
            let work = queue[0]
            guard let seen = try await seen(work.id) else {
                queue.removeAll { $0 == work }
                return .did
            }
            say(.working, on: .init(id: work.id, kind: seen.kind, part: .init(work.parts)))
            do {
                switch work.parts {
                case [.film]: try await film(work, seen)
                case [.keys]: try await keys(work, seen)
                case [.people]: try await people(work, seen)
                default: try await pictures(work, seen)
                }
                // The next part of the same film may be waiting for this one.
                if learning != .off && Self.long.contains(work.parts[0]) { isStale = true }
            } catch LookerError.notNow(let why) {
                logger.info("later: \(why)")
                throw NotNow(why: .busy)
            } catch let notNow as NotNow {
                throw notNow
            } catch where Task.isCancelled {
                // The server is being stopped. That says nothing about the film.
                return .waiting
            } catch {
                // With another cast the names are still right for the old one, and stay until there are new ones.
                if work.parts == [.people], recast.remove(work.id) != nil { logger.warning("[\(work.id)] people: \(error)") } else {
                    for part in work.parts { try await failed(work.id, part, seen, "\(error)") }
                }
                // The looker went away in the middle. Ask whether it is there before the next one goes the same way.
                if !(error is LookerError) { isStale = true }
            }
            queue.removeAll { $0 == work }
            return .did
        } catch let notNow as NotNow {
            say(.waiting, why: notNow.why, until: notNow.until)
            return .waiting
        } catch {
            if doing.why != .trouble { logger.warning("not now: \(error)") }
            say(.waiting, why: .trouble)
            return .waiting
        }
    }

    private func say(_ state: Doing.State, on work: Doing.Work? = nil, why: Doing.Why? = nil, until: Date? = nil) {
        let isTheSame = (state, work, why) == (doing.state, doing.work, doing.why)
        if !isTheSame, let why { logger.info("waiting: \(why.rawValue)") }
        doing = Doing(state, work: work, why: why, until: until, since: isTheSame ? doing.since : now())
    }

    /// Throws when somebody watches, when a film is paused, and when that can't be found out.
    private static func nobodyWatches(_ source: any LooksSource) async throws {
        guard let opened = try? await source.opened() else { throw NotNow(why: .jellyfin) }
        guard opened.playing.isEmpty else { throw NotNow(why: .playing) }
        guard opened.paused.isEmpty else { throw NotNow(why: .paused, until: opened.until) }
    }

    // MARK: - What there is to do

    /// What was looked at until now, and with what result.
    struct Done {
        let looks: [String: Look]
        let possible: Set<Look.Part>
        let now: Date

        /// Found or failed, as long as it is about what Jellyfin has now.
        func look(_ id: String, _ seen: Seen, _ part: Look.Part) -> Look? { looks[Look.key(id, part)].flatMap { $0.origin == seen.origin(of: part) ? $0 : nil } }

        func isDue(_ id: String, _ seen: Seen, _ part: Look.Part) -> Bool {
            guard possible.contains(part), seen.origin(of: part) != nil else { return false }
            guard let look = look(id, seen, part) else { return true }
            return look.foundJson == nil && (look.againAt ?? .distantPast) <= now
        }
    }

    func done(_ possible: Set<Look.Part>) async throws -> Done {
        let looks = try await Look.query(on: fluent.db()).field(\.$id).field(\.$origin).field(\.$foundJson).field(\.$againAt).all()
        return Done(looks: Dictionary(uniqueKeysWithValues: looks.map { ($0.id ?? "", $0) }), possible: possible, now: now())
    }

    /// Pictures first, they take a second, then the films, then what takes longest. Of each the newest first.
    private func due(_ possible: Set<Look.Part>) async throws -> [Work] {
        let done = try await done(possible), items = try await LibraryItem.all(on: fluent.db()).sorted { ($0.value.added, $0.key) > ($1.value.added, $1.key) }
        let pictures = items.compactMap { id, seen in
            let parts = Look.Part.allCases.filter { !Self.long.contains($0) && done.isDue(id, seen, $0) }
            return parts.isEmpty ? nil : Work(id: id, parts: parts)
        }
        let films = items.filter { done.isDue($0.key, $0.value, .film) }.map { Work(id: $0.key, parts: [.film]) }
        return pictures + films + (await toLearn(items, done))
    }

    private func seen(_ id: String) async throws -> Seen? {
        try await LibraryItem.find(id, on: fluent.db()).map { try JSONDecoder().decode(Seen.self, from: Data($0.seenJson.utf8)) }
    }

    // MARK: - Doing it

    private func pictures(_ work: Work, _ seen: Seen) async throws {
        let source = source()
        var pictures: [Look.Part: Data] = [:]
        if work.parts.contains(.poster) { pictures[.poster] = try await source.picture(.poster, of: work.id) }
        if work.parts.contains(where: { $0 == .backdrop || $0 == .wall }) { pictures[.backdrop] = try await source.picture(.backdrop, of: work.id) }
        if work.parts.contains(.logo) || (work.parts.contains(.wall) && seen.logo != nil) { pictures[.logo] = try await source.picture(.logo, of: work.id) }
        var middle: Double?
        if work.parts.contains(.backdrop), let cutout = try await FilmCutout.find(work.id, on: fluent.db()), cutout.tag != nil, cutout.picture == seen.backdrop {
            middle = cutout.middle
        }
        let answer = try await looker.pictures(work.parts, pictures, shape: seen.wallShape, middle: middle), found = answer.found
        guard try await isStillThere(work, seen) else { return }
        for part in work.parts {
            var result: (any Encodable)?
            switch part {
            case .poster:
                if let it = found.poster, Data(base64Encoded: it.colours)?.count == 72 {
                    result = ClientPictures.Poster(picture: seen.poster ?? "", colours: it.colours, corner: it.corner)
                }
            case .backdrop:
                if let it = found.backdrop, Findings.isShare(it.focus), Findings.isShare(it.top) {
                    result = ClientPictures.Backdrop(picture: seen.backdrop ?? "", focus: it.focus, top: it.top)
                }
            case .logo:
                if let it = found.logo, Findings.isPart(it.part) { result = ClientPictures.Logo(picture: seen.logo ?? "", part: it.part, style: it.style) }
            case .wall:
                if let it = found.wall, Findings.isShare(it.shade), (it.style == nil) == (seen.logo == nil) {
                    result = ClientPictures.Wall(backdrop: seen.backdrop ?? "", logo: seen.logo, shade: it.shade, style: it.style)
                }
            case .film, .keys, .people: break
            }
            if let result { try await save(work.id, part, seen, result) } else { try await failed(work.id, part, seen, answer.failed[part.rawValue] ?? "no sensible answer") }
        }
    }

    private func film(_ work: Work, _ seen: Seen) async throws {
        guard let file = seen.file else { return }
        let looker = looker, began = ContinuousClock.now
        let found = try await whileNobodyWatches { try await looker.film(file) }
        guard found.line.map({ $0.count == 768 }) ?? true else { throw LookerError.cannot("no sensible answer") }
        logger.info("[\(work.id)] the colours in \(minutes(since: began)) min")
        guard try await isStillThere(work, seen) else { return }
        let result = ClientPictures.Film(source: file.source, size: file.size, ticks: file.ticks, line: found.line.map(ClientPictures.tag))
        try await save(work.id, .film, seen, result, line: found.line)
    }

    /// Stops the looker within seconds when somebody begins to watch.
    func whileNobodyWatches<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let source = source(), looker = looker, pause = pause
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask(operation: work)
            // Every few seconds: is still nobody watching?
            group.addTask {
                while true {
                    try await Task.sleep(for: pause)
                    do { try await Self.nobodyWatches(source) } catch {
                        await looker.stop()
                        throw error
                    }
                    try? await looker.goOn()
                }
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    /// Right before writing: is it still the picture or the file this was made from? Jellyfin always gives the one it has now.
    func isStillThere(_ work: Work, _ seen: Seen) async throws -> Bool {
        let after = try await source().seen(only: work.id)[work.id]
        if work.parts.allSatisfy({ after?.origin(of: $0) == seen.origin(of: $0) }) { return true }
        logger.info("[\(work.id)] changed meanwhile, thrown away")
        await readLibrary()
        return false
    }

    // MARK: - Writing it down

    func save(_ id: String, _ part: Look.Part, _ seen: Seen, _ found: any Encodable, line: Data? = nil, known: Data? = nil) async throws {
        try await write(id, part, seen) { look in
            look.foundJson = try LibraryItem.json(found)
            look.line = line
            look.known = known
            look.maker = self.maker
            look.tries = 0
            look.againAt = nil
        }
    }

    /// Tried again later, each time after twice as long, at most a week.
    private func failed(_ id: String, _ part: Look.Part, _ seen: Seen, _ why: String) async throws {
        logger.warning("[\(id)] \(part.rawValue): \(why)")
        try await write(id, part, seen) { look in
            look.foundJson = nil
            look.line = nil
            look.tries += 1
            look.againAt = self.now().addingTimeInterval(min(Self.hour * pow(2, Double(look.tries - 1)), 168 * Self.hour))
        }
    }

    private func write(_ id: String, _ part: Look.Part, _ seen: Seen, _ change: (Look) throws -> Void) async throws {
        guard let origin = seen.origin(of: part), try await self.seen(id)?.origin(of: part) == origin else { return }
        let known = try await Look.find(Look.key(id, part), on: fluent.db()), look = known ?? Look(id, part)
        if known?.origin != origin { look.tries = 0 }
        look.origin = origin
        try change(look)
        try await look.save(on: fluent.db())
        changes += 1
    }
}
