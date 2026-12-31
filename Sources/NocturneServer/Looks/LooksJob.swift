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
    let fluent: Fluent
    let source: @Sendable () -> any LooksSource
    let looker: any Looker
    let pause: Duration
    let logger: Logger
    let now: @Sendable () -> Date
    private var queue: [Work] = []
    private var isStale = true, nextLook = Date.distantPast
    private var isReading = false, readAgain = false
    private var maker = ""

    init(
        fluent: Fluent, source: @escaping @Sendable () -> any LooksSource, looker: any Looker, pause: Duration = .seconds(3),
        logger: Logger = Logger(label: "Looks"), now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fluent = fluent
        self.source = source
        self.looker = looker
        self.pause = pause
        self.logger = logger
        self.now = now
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
            } catch {
                logger.warning("Jellyfin's pictures and files could not be read: \(error)")
            }
        }
    }

    func step() async -> Step {
        do {
            if isStale || now() >= nextLook {
                let looker = try await looker.can()
                maker = looker.maker
                isStale = false
                nextLook = now().addingTimeInterval(Self.hour / 4)
                queue = try await due(looker.parts)
            }
            guard let work = queue.first else { return .idle }
            guard try await !source().isAnybodyWatching() else { return .waiting }
            guard let seen = try await seen(work.id) else {
                queue.removeAll { $0 == work }
                return .did
            }
            do {
                if work.parts == [.film] { try await film(work, seen) } else { try await pictures(work, seen) }
            } catch LookerError.notNow(let why) {
                logger.info("later: \(why)")
                return .waiting
            } catch {
                for part in work.parts { try await failed(work.id, part, seen, "\(error)") }
                // The looker went away in the middle. Ask whether it is there before the next one goes the same way.
                if !(error is LookerError) { isStale = true }
            }
            queue.removeAll { $0 == work }
            return .did
        } catch {
            logger.debug("not now: \(error)")
            return .waiting
        }
    }

    // MARK: - What there is to do

    /// Pictures first, they take a second, then the films. Of both the newest first.
    private func due(_ possible: Set<Look.Part>) async throws -> [Work] {
        let db = fluent.db(), now = now()
        let looks = Dictionary(uniqueKeysWithValues: try await Look.query(on: db).field(\.$id).field(\.$origin).field(\.$foundJson).field(\.$againAt).all().map { ($0.id ?? "", $0) })
        let items = try await LibraryItem.all(on: db).sorted { ($0.value.added, $0.key) > ($1.value.added, $1.key) }
        func isDue(_ id: String, _ seen: Seen, _ part: Look.Part) -> Bool {
            guard possible.contains(part), let origin = seen.origin(of: part) else { return false }
            guard let look = looks[Look.key(id, part)], look.origin == origin else { return true }
            return look.foundJson == nil && (look.againAt ?? .distantPast) <= now
        }
        let pictures = items.compactMap { id, seen in
            let parts = Look.Part.allCases.filter { $0 != .film && isDue(id, seen, $0) }
            return parts.isEmpty ? nil : Work(id: id, parts: parts)
        }
        return pictures + items.filter { isDue($0.key, $0.value, .film) }.map { Work(id: $0.key, parts: [.film]) }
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
            case .film: break
            }
            if let result { try await save(work.id, part, seen, result) } else { try await failed(work.id, part, seen, answer.failed[part.rawValue] ?? "no sensible answer") }
        }
    }

    private func film(_ work: Work, _ seen: Seen) async throws {
        guard let file = seen.file else { return }
        let source = source(), looker = looker, pause = pause, began = ContinuousClock.now
        let found = try await withThrowingTaskGroup(of: Findings.Film?.self) { group in
            group.addTask { try await looker.film(file) }
            // Every few seconds: is still nobody watching? Not knowing counts as yes.
            group.addTask {
                while true {
                    try await Task.sleep(for: pause)
                    guard (try? await source.isAnybodyWatching()) == false else {
                        await looker.stop()
                        throw LookerError.notNow("somebody watches")
                    }
                    try? await looker.goOn()
                }
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
        guard let found, found.line.map({ $0.count == 768 }) ?? true, found.area.map(Findings.isPart) ?? true else { throw LookerError.cannot("no sensible answer") }
        let minutes = String(format: "%.1f", began.duration(to: .now) / .seconds(60)), area = found.area.map { $0 == [0, 0, 1, 1] ? "no bars" : "bars" } ?? "bars unknown"
        logger.info("[\(work.id)] film done in \(minutes) min, \(area)")
        guard try await isStillThere(work, seen) else { return }
        let result = ClientPictures.Film(source: file.source, size: file.size, ticks: file.ticks, area: found.area, line: found.line.map(ClientPictures.tag))
        try await save(work.id, .film, seen, result, line: found.line)
    }

    /// Right before writing: is it still the picture or the file this was made from? Jellyfin always gives the one it has now.
    private func isStillThere(_ work: Work, _ seen: Seen) async throws -> Bool {
        let after = try await source().seen(only: work.id)[work.id]
        if work.parts.allSatisfy({ after?.origin(of: $0) == seen.origin(of: $0) }) { return true }
        logger.info("[\(work.id)] changed meanwhile, thrown away")
        await readLibrary()
        return false
    }

    // MARK: - Writing it down

    private func save(_ id: String, _ part: Look.Part, _ seen: Seen, _ found: any Encodable, line: Data? = nil) async throws {
        try await write(id, part, seen) { look in
            look.foundJson = try LibraryItem.json(found)
            look.line = line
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
    }
}
