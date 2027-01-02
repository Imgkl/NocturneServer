import AsyncHTTPClient
import FluentKit
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdFluent
import NIOCore
import Testing

@testable import NocturneServer

private let ann = CastMember(id: "a1", name: "Ann Example", part: "The Captain / Herself", portrait: "p-ann")
private let bob = CastMember(id: "b2", name: "Bob Example", part: nil, portrait: "p-bob")
private let cat = CastMember(id: "c3", name: "Cat Example", part: "A Guest", portrait: nil)
private let film = String(repeating: "f", count: 32)

/// A Jellyfin whose cast, files and viewers a test can change at any moment.
private final class CastJellyfin: LooksSource, @unchecked Sendable {
    var items: [String: Seen] = [:], casts: [String: [CastMember]] = [:], open: Set<String>? = [], paused: Set<String> = [], until: Date?
    var portraits: [String] = [], castsAsked = 0, sessionsAsked = 0, begunOnes: Set<String>? = []
    var onPortrait: () -> Void = {}

    func seen(only id: String?) async throws -> [String: Seen] { items.filter { id == nil || $0.key == id } }
    func picture(_ part: Look.Part, of id: String) async throws -> Data { Data() }
    func opened() async throws -> Opened {
        sessionsAsked += 1
        guard let open else { throw LookerError.cannot("Jellyfin is away") }
        return Opened(playing: open, paused: paused, until: until)
    }
    func begun() async throws -> Set<String> {
        guard let begunOnes else { throw LookerError.cannot("Jellyfin doesn't know") }
        return begunOnes
    }
    func cast(of ids: [String]?) async throws -> [String: [CastMember]] {
        castsAsked += 1
        return casts.filter { ids?.contains($0.key) ?? true }
    }
    func portrait(of person: String) async throws -> Data? {
        portraits.append(person)
        onPortrait()
        return Data(person.utf8)
    }
}

/// Finds Ann in every film and never a face in Bob's picture.
private final class CastLooker: Looker, @unchecked Sendable {
    var asked: [String] = [], cast: [Findings.Face] = [], faces = Data("faces".utf8), onKeys: () -> Void = {}, hasStrip = true, takes = Duration.zero, fails: (any Error)?
    var sheets = [Data("RIFF 0".utf8), Data("RIFF 1".utf8)], times = (0..<31).map { Double($0) * 10 }
    var seen: [[Double]] = [[1, 2.5], [20, 30]]
    var found = Findings.InPicture(people: [.init(id: "a1", box: [0.1, 0.2, 0.3, 0.4])], unnamed: 2), looks = 0, looksTake = Duration.zero

    func can() async throws -> (maker: String, parts: Set<Look.Part>) { ("test 1", [.film, .keys, .people]) }
    func pictures(_ want: [Look.Part], _ pictures: [Look.Part: Data], shape: Double, middle: Double?) async throws -> Findings.Pictures { throw LookerError.cannot("") }
    func film(_ file: Seen.File) async throws -> Findings.Film {
        asked.append("film \(file.source)")
        return .init(line: Data(repeating: 7, count: 768))
    }
    func keys(_ file: Seen.File) async throws -> Findings.Keys {
        asked.append("keys \(file.source)")
        onKeys()
        try await Task.sleep(for: takes)
        if let fails { throw fails }
        guard hasStrip else { return .init(faces: faces, strip: nil, sheets: []) }
        return .init(faces: faces, strip: .init(width: 480, height: 270, across: 5, down: 6, times: times), sheets: sheets)
    }
    func people(faces: Data, cast: [Findings.Face]) async throws -> Findings.People {
        asked.append("people")
        self.cast = cast
        if let fails { throw fails }
        let new = cast.filter { $0.picture != nil }.map { ($0.id, $0.id == "a1" ? Data(repeating: 1, count: 512) : nil) }
        return .init(numbers: Dictionary(uniqueKeysWithValues: new), seen: cast.contains { $0.id == "a1" } ? ["a1": seen] : [:], known: Data("known".utf8))
    }
    func look(at picture: Data, known: Data) async throws -> Findings.InPicture {
        looks += 1
        try await Task.sleep(for: looksTake)
        if let fails { throw fails }
        return found
    }
    func goOn() async throws {}
    func stop() async { asked.append("stop") }
}

private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }

@Suite struct PeopleTests {
    private func file(_ name: String, size: Int64 = 10, kind: Seen.Kind = .movie, added: String = "2020-01-01T00:00:00.0000000Z") -> Seen {
        Seen(kind: kind, poster: nil, backdrop: nil, logo: nil, file: .init(source: name, size: size, ticks: 3_100_000_000, path: "/films/\(name)", width: 1920, height: 1080), added: added)
    }

    private struct Parts { let fluent: Fluent; let jellyfin: CastJellyfin; let looker: CastLooker; let job: LooksJob; let files: FilmFiles; let clock: Clock }

    private func with(_ learning: Learning? = nil, _ body: (Parts) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await withTestFluent { fluent in
            let jellyfin = CastJellyfin(), looker = CastLooker(), files = FilmFiles(folder: folder), clock = Clock()
            jellyfin.items = [film: file("x")]
            jellyfin.casts = [film: [ann, bob, cat]]
            let job = LooksJob(
                fluent: fluent, source: { jellyfin }, looker: looker, files: files, learning: learning ?? .only([film]), pause: .milliseconds(5), now: { clock.now })
            await job.readLibrary()
            try await body(Parts(fluent: fluent, jellyfin: jellyfin, looker: looker, job: job, files: files, clock: clock))
        }
    }

    private func finish(_ job: LooksJob) async { while await job.step() == .did {} }
    private func sent(_ fluent: Fluent, _ id: String = film) async throws -> ClientPictures.Film? { try await ClientPictures(fluent.db()).items[id]?.film }
    private func body(_ response: Response) async throws -> Data {
        final class Collector: ResponseBodyWriter, @unchecked Sendable {
            var data = Data()
            func write(_ buffer: ByteBuffer) async throws { data.append(contentsOf: buffer.readableBytesView) }
            func finish(_ trailingHeaders: HTTPFields?) async throws {}
        }
        let all = Collector()
        try await response.body.write(all)
        return all.data
    }
    private func left(_ files: FilmFiles) -> [String] {
        ["faces", "strips"].flatMap { (try? FileManager.default.contentsOfDirectory(atPath: files.folder.appendingPathComponent($0).path)) ?? [] }.sorted()
    }

    // MARK: - Learning

    @Test func aFilmGetsItsPeopleAndItsSheets() async throws {
        try await with { it in
            await finish(it.job)
            #expect(it.looker.asked == ["film x", "keys x", "people"])
            let now = try #require(try await sent(it.fluent)), db = it.fluent.db()
            #expect(now.line?.count == 16 && now.size == 10)

            let people = try await ClientPictures.people(film, tag: now.people, on: db), bytes = try await body(people)
            #expect(people.headers[.cacheControl] == "public, max-age=31536000, immutable" && ClientPictures.tag(bytes) == now.people)
            // Bob's picture has no face in it and Cat has no picture: nobody could ever find them.
            #expect(try JSONDecoder().decode(FilmPeople.self, from: bytes) == FilmPeople(people: [.init(id: "a1", name: ann.name, part: ann.part, portrait: "p-ann", seen: [[1, 2.5], [20, 30]])]))

            let strip = try await ClientPictures.strip(film, tag: now.strip, files: it.files, on: db), list = try await body(strip)
            #expect(FilmFiles.tag(list, it.looker.sheets) == now.strip)
            #expect(try JSONDecoder().decode(FilmStrip.self, from: list).times.count == 31)
            let second = try await ClientPictures.strip(film, tag: now.strip, sheet: 1, files: it.files, on: db)
            #expect(second.headers[.contentType] == "image/webp")
            do { let data = try await body(second); #expect(data == it.looker.sheets[1]) }

            for (tag, sheet) in [(nil, nil), ("0000000000000000", nil), (now.strip, 2), (now.strip, -1), (now.people, 0)] as [(String?, Int?)] {
                let none = try await ClientPictures.strip(film, tag: tag, sheet: sheet, files: it.files, on: db)
                #expect(none.status == .notFound && none.headers[.cacheControl] == "no-store")
            }
            for tag in [nil, now.strip] {
                let none = try await ClientPictures.people(film, tag: tag, on: db)
                #expect(none.status == .notFound && none.headers[.cacheControl] == "no-store")
            }
        }
    }

    @Test func twoCopiesWithTheSameTimesDontShareATag() {
        let list = Data("[]".utf8)
        #expect(FilmFiles.tag(list, [Data([1]), Data([2])]) != FilmFiles.tag(list, [Data([1]), Data([3])]))
    }

    @Test func nothingIsLearnedUnlessSomebodyWantsIt() async throws {
        for learning in [Learning.off, .only(["another"])] {
            try await with(learning) { it in
                await finish(it.job)
                #expect(it.looker.asked == ["film x"])
                let now = try await sent(it.fluent)
                #expect(now?.people == nil && now?.strip == nil)
            }
        }
        #expect(Learning(nil) == .off && Learning(" Off ") == .off && Learning("on") == .on && Learning("night") == .on && Learning("AB-cd, ef") == .only(["abcd", "ef"]))
    }

    @Test func everyFilmAndEpisodeIsLearnedAtAnyHour() async throws {
        let show = Seen(kind: .series, poster: nil, backdrop: nil, logo: nil, file: nil, added: ""), announced = Seen(kind: .episode, poster: nil, backdrop: nil, logo: nil, file: nil, added: "")
        #expect([file("x"), show, announced].map { Learning.on.allows("x", $0) } == [true, false, false])
        // Every three hours of a day, for a film that came long ago.
        for hour in stride(from: 0, to: 24, by: 3) {
            try await with(.on) { it in
                it.clock.now += Double(hour) * 3600
                await finish(it.job)
                #expect(it.looker.asked == ["film x", "keys x", "people"])
            }
        }
    }

    @Test func whatIsNewComesFirstThenWhatWasBegunThenFilmsThenEpisodes() async throws {
        for (begun, order) in [(["begun", "part"], ["new", "begun", "part", "late", "early", "episode"]), (nil, ["new", "late", "begun", "early", "episode", "part"])] as [(Set<String>?, [String])] {
            try await with(.only(["new", "begun", "part", "late", "early", "episode"])) { it in
                it.jellyfin.begunOnes = begun
                it.jellyfin.items = [
                    "early": file("early", added: "2020-01-01T00:00:00.0000000Z"), "begun": file("begun", added: "2021-01-01T00:00:00.0000000Z"), "late": file("late", added: "2022-01-01T00:00:00.0000000Z"),
                    "part": file("part", kind: .episode, added: "2019-01-01T00:00:00.0000000Z"), "episode": file("episode", kind: .episode, added: "2023-01-01T00:00:00.0000000Z"),
                    "new": file("new", kind: .episode, added: "2027-01-14T00:00:00.0000000Z"),
                ]
                await it.job.readLibrary()
                await finish(it.job)
                #expect(it.looker.asked.filter { $0.hasPrefix("keys") } == order.map { "keys \($0)" })
            }
        }
    }

    @Test func aNewCastOnlyNeedsTheNumbersThatAreKept() async throws {
        try await with { it in
            await finish(it.job)
            let first = try await sent(it.fluent)
            #expect(it.jellyfin.portraits == ["a1", "b2"])
            (it.looker.asked, it.jellyfin.portraits) = ([], [])
            // Somebody gets another picture and another place. Jellyfin doesn't say so, it is found out within a day.
            let other = CastMember(id: "b2", name: bob.name, part: "The Cook", portrait: "p-bob-2")
            it.jellyfin.casts = [film: [other, ann]]
            await finish(it.job)
            #expect(it.looker.asked.isEmpty)
            it.clock.now += 21 * 3600
            await finish(it.job)
            #expect(it.looker.asked == ["people"] && it.jellyfin.portraits == ["b2"])
            #expect(it.looker.cast.map(\.id) == ["b2", "a1"] && it.looker.cast[1].numbers?.count == 512 && it.looker.cast[1].picture == nil)
            // Nothing in the answer changed: Bob still has no face, and Ann is the same.
            do { let now = try await sent(it.fluent); #expect(now?.people == first?.people) }
            it.clock.now += 21 * 3600
            await finish(it.job)
            #expect(it.looker.asked == ["people"])
        }
    }

    @Test func theOldNamesStayWhenNewOnesCantBeMade() async throws {
        try await with { it in
            await finish(it.job)
            let first = try await sent(it.fluent)
            it.jellyfin.casts = [film: [bob]]
            it.looker.fails = LookerError.cannot("broken")
            it.clock.now += 21 * 3600
            await finish(it.job)
            do { let now = try await sent(it.fluent); #expect(now?.people != nil && now?.people == first?.people) }
        }
    }

    @Test func anotherCastMeanwhileThrowsItAway() async throws {
        try await with { it in
            it.jellyfin.onPortrait = { it.jellyfin.casts = [film: [ann]]; it.jellyfin.onPortrait = {} }
            while it.looker.asked.last != "people" { _ = await it.job.step() }
            do { let now = try await sent(it.fluent); #expect(now?.people == nil && now?.strip != nil) }
            let kept = try await Portrait.query(on: it.fluent.db()).count()
            #expect(kept == 0)
            await finish(it.job)
            do { let now = try await sent(it.fluent); #expect(now?.people != nil) }
        }
    }

    @Test func anotherFileMeanwhileThrowsItAwayAndAnOldOneIsCleanedUp() async throws {
        try await with { it in
            it.looker.onKeys = { it.jellyfin.items = [film: self.file("y", size: 11)]; it.looker.onKeys = {} }
            while it.looker.asked.last != "keys x" { _ = await it.job.step() }
            #expect(left(it.files).isEmpty)
            await finish(it.job)
            #expect(it.looker.asked == ["film x", "keys x", "film y", "keys y", "people"])
            let first = left(it.files)
            #expect(first.count == 2)
            // A newer copy: until it is done there is nothing, and then only its own.
            it.jellyfin.items = [film: file("z", size: 12)]
            (it.looker.faces, it.looker.sheets) = (Data("others".utf8), [Data("RIFF 2".utf8), Data("RIFF 3".utf8)])
            await it.job.readLibrary()
            do { let now = try await sent(it.fluent); #expect(now == nil) }
            await finish(it.job)
            #expect(left(it.files).count == 2 && Set(left(it.files)).isDisjoint(with: first))
        }
    }

    @Test func whatWasLearnedGoesWithTheFilm() async throws {
        try await with { it in
            await finish(it.job)
            it.jellyfin.items = ["other": file("other")]
            await it.job.readLibrary()
            await finish(it.job)
            #expect(left(it.files).isEmpty)
            let rows = try await Look.query(on: it.fluent.db()).all().compactMap(\.id)
            #expect(!rows.contains("\(film) keys") && !rows.contains("\(film) people"))
        }
    }

    @Test func facesThatAreGoneAreMadeAgain() async throws {
        try await with { it in
            await finish(it.job)
            try it.files.sweep(keep: [])
            it.jellyfin.casts = [film: [ann]]
            it.clock.now += 21 * 3600
            await finish(it.job)
            #expect(it.looker.asked == ["film x", "keys x", "people", "keys x", "people"])
            do { let now = try await sent(it.fluent); #expect(now?.people != nil && now?.strip != nil) }
        }
    }

    /// Somebody plays, somebody pauses, and Jellyfin doesn't answer any more: each time the pass stops, and goes on afterwards.
    @Test func aPassStopsWhenSomebodyWatchesOrPausesOrNobodyKnows() async throws {
        for (why, change) in [
            (.playing, { $0.open = ["something"] }), (.paused, { $0.paused = ["something"] }), (.jellyfin, { $0.open = nil }),
        ] as [(Doing.Why, (CastJellyfin) -> Void)] {
            try await with { it in
                it.looker.takes = .seconds(30)
                it.looker.onKeys = { change(it.jellyfin) }
                while it.looker.asked.last != "keys x" && it.looker.asked.last != "stop" { _ = await it.job.step() }
                #expect(it.looker.asked == ["film x", "keys x", "stop"])
                let row = try await Look.find("\(film) keys", on: it.fluent.db())
                #expect(row == nil)
                (it.looker.takes, it.looker.onKeys) = (.zero, {})
                for _ in 0..<3 {
                    #expect(await it.job.step() == .waiting)
                    it.clock.now += 20
                }
                #expect(it.looker.asked.count == 3)
                let doing = await it.job.doing
                #expect(doing.state == .waiting && doing.why == why && doing.work == nil && it.clock.now.timeIntervalSince(doing.since) == 60)
                (it.jellyfin.open, it.jellyfin.paused) = ([], [])
                await finish(it.job)
                do { let now = try await sent(it.fluent); #expect(now?.people != nil) }
                #expect(await it.job.doing.state == .idle)
            }
        }
    }

    // MARK: - Saying what it does

    private func session(_ id: String = "one", _ film: String? = nil, isPaused: Bool = false, active: String = "06:20:00.5", heard: String = "06:20:00.5", paused: String? = "06:20:00.4") -> String {
        func at(_ time: String?) -> String { time.map { "\"2027-01-02T\($0)Z\"" } ?? "null" }
        return """
            {"Id":"\(id)",\(film.map { #""NowPlayingItem":{"Id":"\#($0)","Name":"Example"},"# } ?? "")"PlayState":{"IsPaused":\(isPaused),"CanSeek":false},
            "LastActivityDate":\(at(active)),"LastPlaybackCheckIn":\(at(heard)),"LastPausedDate":\(at(paused)),"Client":"Example"}
            """
    }

    @Test func aPausedFilmIsRememberedWhenJellyfinForgetsIt() async throws {
        let pauses = Pauses(), start = try Date("2027-01-02T06:20:00Z", strategy: .iso8601)
        func opened(_ sessions: [String], after minutes: Double = 0) async throws -> Opened {
            await pauses.opened(try JSONDecoder().decode([Pauses.Session].self, from: Data("[\(sessions.joined(separator: ","))]".utf8)), at: start + minutes * 60)
        }
        let until = start + Pauses.longest
        #expect(try await opened([]) == Opened())
        #expect(try await opened([session("one", "AB-cd", paused: nil), session("two", "ef", isPaused: true)]) == Opened(playing: ["abcd"], paused: ["ef"]))
        // Said once that it is paused, then nothing. After five minutes Jellyfin has no film there any more.
        #expect(try await opened([session("one", "AB-cd", isPaused: true)]) == Opened(paused: ["abcd"]))
        #expect(try await opened([session()], after: 8) == Opened(paused: ["abcd"], until: until))
        #expect(try await opened([session()], after: 179) == Opened(paused: ["abcd"], until: until))
        #expect(try await opened([session()], after: 181) == Opened())
        // Another one that still says something: then there is no end to it.
        #expect(try await opened([session("one"), session("two", "ef", isPaused: true)], after: 9).until == nil)
        // A server that started meanwhile doesn't know which film it was, but that there is one.
        #expect(try await opened([session("three")], after: 9) == Opened(paused: [""], until: until))
        // Whoever goes on or leaves says so.
        #expect(try await opened([session("one", "AB-cd", active: "06:40:00", heard: "06:40:00", paused: nil)], after: 20) == Opened(playing: ["abcd"]))
        #expect(try await opened([session("one", active: "06:20:00.51")], after: 20) == Opened())
        // An app that went away while it played, and one that never played anything.
        #expect(try await opened([session("one", paused: nil)], after: 20) == Opened())
        #expect(try await opened([#"{"Id":"x","LastActivityDate":"2027-01-02T06:20:00Z","LastPlaybackCheckIn":"0001-01-01T00:00:00"}"#]) == Opened())
        // The digits after the second are as many as there are.
        #expect(try await opened([session("one", active: "06:20:00.338", heard: "06:20:00.3380001")], after: 8).paused.count == 1)
        #expect(try await opened([session("one", active: "06:20:00.3380001", heard: "06:20:00.338")], after: 8).paused.isEmpty)
    }

    @Test func theJobSaysWhatItDoesAndHowMuchIsReady() async throws {
        try await with(.on) { it in
            it.jellyfin.items = [
                film: file("x"), "second": file("second", added: "2019-01-01T00:00:00.0000000Z"), "episode": file("episode", kind: .episode),
                "soon": Seen(kind: .episode, poster: nil, backdrop: nil, logo: nil, file: nil, added: ""), "show": Seen(kind: .series, poster: nil, backdrop: nil, logo: nil, file: nil, added: ""),
            ]
            await it.job.readLibrary()
            var status = try await it.job.status()
            #expect(status.doing?.state == .starting && status.isLearning)
            #expect(status.films == LooksCount(total: 2, people: .init(inLine: 2), previews: .init(inLine: 2)) && status.episodes == LooksCount(total: 1, people: .init(inLine: 1), previews: .init(inLine: 1)))

            // In the middle of the first film.
            let inside = AsyncStream<Void>.makeStream()
            it.looker.takes = .milliseconds(300)
            it.looker.onKeys = { inside.continuation.yield() }
            let working = Task { while it.looker.asked.last != "people" { _ = await it.job.step() } }
            for await _ in inside.stream { break }
            status = try await it.job.status()
            #expect(status.doing?.state == .working && status.doing?.work == .init(id: film, kind: .movie, part: .previews) && status.doing?.why == nil)
            await working.value
            (it.looker.takes, it.looker.onKeys) = (.zero, {})
            status = try await it.job.status()
            #expect(status.films == LooksCount(total: 2, people: .init(ready: 1, inLine: 1), previews: .init(ready: 1, inLine: 1)) && status.episodes.previews.ready == 0)

            // One that can't be read, and then one without small pictures.
            it.looker.fails = LookerError.cannot("broken")
            while it.looker.asked.last != "keys second" { _ = await it.job.step() }
            status = try await it.job.status()
            #expect(status.films == LooksCount(total: 2, people: .init(ready: 1, later: 1), previews: .init(ready: 1, later: 1)))
            it.looker.fails = nil
            it.looker.hasStrip = false
            await finish(it.job)
            status = try await it.job.status()
            #expect(status.doing?.state == .idle && status.episodes == LooksCount(total: 1, people: .init(ready: 1), previews: .init(none: 1)))
            #expect(status.films.previews == .init(ready: 1, later: 1))
            // An hour later it is in line again.
            it.clock.now += 2 * 3600
            status = try await it.job.status()
            #expect(status.films.previews == .init(ready: 1, inLine: 1))
            await it.job.readLibrary()
            #expect(await it.job.doing.state == .starting)
            let text = String(decoding: try status.toJSON(), as: UTF8.self)
            #expect(text.contains("\"inLine\"") && text.contains("\"isLearning\""))
        }
        // Whoever doesn't want it has nothing in line.
        try await with(.off) { it in
            await finish(it.job)
            let status = try await it.job.status()
            #expect(!status.isLearning && status.films == LooksCount(total: 1) && status.doing?.state == .idle)
        }
    }

    @Test func aServerThatIsStoppedInTheMiddleGoesOnWithTheFilmLater() async throws {
        try await with { it in
            it.looker.takes = .seconds(30)
            let begun = AsyncStream<Void>.makeStream()
            it.looker.onKeys = { begun.continuation.yield() }
            let server = Task { await finish(it.job) }
            for await _ in begun.stream { break }
            server.cancel()
            await server.value
            let row = try await Look.find(Look.key(film, .keys), on: it.fluent.db())
            #expect(it.looker.asked.last == "keys x" && row == nil)
            (it.looker.takes, it.looker.onKeys) = (.zero, {})
            await finish(it.job)
            do { let now = try await sent(it.fluent); #expect(now?.people != nil) }
        }
    }

    @Test func nonsenseIsntKept() async throws {
        let strip = FilmStrip(width: 480, height: 270, across: 5, down: 6, times: [0, 10]), webp = Data("RIFF".utf8), faces = Data([1])
        #expect(Findings.Keys(faces: faces, strip: strip, sheets: [webp]).isSensible && Findings.Keys(faces: faces, strip: nil, sheets: []).isSensible)
        for (strip, sheets) in [(strip, [webp, webp]), (strip, []), (strip, [Data("JPEG".utf8)]), (nil, [webp]), (.init(width: 480, height: 270, across: 5, down: 6, times: [10, 0]), [webp])] as [(FilmStrip?, [Data])] {
            #expect(!Findings.Keys(faces: faces, strip: strip, sheets: sheets).isSensible)
        }
        for spans in [[[3, 2]], [[1, 5], [4, 6]], [[1]], [[-1, 2]], [[1, .infinity]]] as [[[Double]]] { #expect(!Findings.People(numbers: [:], seen: ["a": spans], known: faces).isSensible) }
        #expect(!Findings.People(numbers: ["a": Data([1])], seen: [:], known: faces).isSensible)
    }

    @Test func jellyfinsCastIsReadAsItIs() throws {
        let items = try JSONDecoder().decode([CastDto].self, from: Data(#"""
            [{"Id":"F","People":[{"Id":"A-1","Name":"Ann","Role":"Captain","Type":"Actor","PrimaryImageTag":"t"},{"Id":"D","Name":"Dir","Type":"Director","PrimaryImageTag":"t"},
              {"Id":"g","Name":"Guest","Role":"","Type":"GuestStar"},{"Id":"a1","Name":"Ann","Role":"Twin","Type":"Actor","PrimaryImageTag":"t"}]},{"Id":"g"}]
            """#.utf8))
        #expect(items[0].cast == [.init(id: "a1", name: "Ann", part: "Captain", portrait: "t"), .init(id: "g", name: "Guest", part: nil, portrait: nil)] && items[1].cast.isEmpty)
    }

    // MARK: - Who is in this very picture

    private static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 1, 2, 0xFF, 0xC0, 0, 11, 8, 0x02, 0xD0, 0x05, 0x00, 1, 1, 0x11, 0, 0xFF, 0xDA])

    private func ask(
        _ look: LookAt, _ tag: String?, id: String = film, at: String? = "4704.5", from address: String? = "192.168.1.5", _ body: Data = jpeg, type: String? = "image/jpeg", more: HTTPFields = [:],
        length: Int? = nil, slowly: Bool = false
    ) async throws -> (status: Int, headers: HTTPFields, body: Data) {
        var headers = more
        headers[.contentType] = type
        headers[.contentLength] = length.map(String.init)
        let path = "/people?" + [tag.map { "tag=\($0)" }, at.map { "at=\($0)" }].compactMap { $0 }.joined(separator: "&")
        let (stream, source) = RequestBody.makeStream()
        let sending = Task {
            await source.yield(ByteBuffer(bytes: body))
            if slowly { try? await Task.sleep(for: .seconds(20)) }
            source.finish()
        }
        defer { sending.cancel(); source.finish() }
        let request = Request(head: .init(method: .post, scheme: "http", authority: "x", path: path, headerFields: headers), body: stream)
        let response = try await look.response(id, request, from: address) {}
        #expect(response.headers[.cacheControl] == "no-store")
        return (response.status.code, response.headers, try await self.body(response))
    }

    /// A film that is open and that the server knows.
    private func withLook(_ body: (LookAt, String, Parts) async throws -> Void) async throws {
        try await with { it in
            await finish(it.job)
            it.jellyfin.open = [film]
            let tag = try #require(try await sent(it.fluent)?.people)
            try await body(LookAt(fluent: it.fluent, source: { it.jellyfin }, looker: it.looker), tag, it)
        }
    }

    @Test func aPictureGetsItsNames() async throws {
        try await withLook { look, tag, it in
            let answer = try await ask(look, tag), said = try #require(try JSONSerialization.jsonObject(with: answer.body) as? [String: Any])
            #expect(answer.status == 200 && said["at"] as? Double == 4704.5 && said["unnamed"] as? Int == 2)
            let people = try #require(said["people"] as? [[String: Any]])
            #expect(people.count == 1 && people[0]["id"] as? String == "a1" && people[0]["box"] as? [Double] == [0.1, 0.2, 0.3, 0.4])
        }
    }

    @Test func whoMayntAskIsToldSoBeforeAnythingIsRead() async throws {
        try await withLook { look, tag, it in
            func refused(_ status: Int, _ answer: (status: Int, headers: HTTPFields, body: Data)) { #expect(answer.status == status) }
            refused(403, try await ask(look, tag, from: "8.8.8.8"))
            refused(403, try await ask(look, tag, from: nil))
            refused(403, try await ask(look, tag, more: [.origin: "http://192.168.1.5"]))
            refused(403, try await ask(look, tag, more: [.secFetchSite: "same-origin"]))
            refused(415, try await ask(look, tag, type: "image/png"))
            refused(415, try await ask(look, tag, type: nil))
            refused(400, try await ask(look, tag, at: nil))
            refused(400, try await ask(look, tag, at: "nan"))
            refused(413, try await ask(look, tag, length: LookAt.most + 1))
            #expect(it.looker.looks == 0 && it.jellyfin.sessionsAsked < 20)
        }
    }

    @Test func onlyForAFilmThatIsOpenAndWithItsTag() async throws {
        try await withLook { look, tag, it in
            for tag in [nil, "0000000000000000"] { do { let answer = try await ask(look, tag, from: "10.0.0.1"); #expect(answer.status == 404) } }
            it.jellyfin.open = ["another"]
            do { let answer = try await ask(look, tag, from: "10.0.0.2"); #expect(answer.status == 403) }
            (it.jellyfin.open, it.jellyfin.paused) = (["another"], [film])
            do { let answer = try await ask(look, tag, from: "10.0.0.4"); #expect(answer.status == 200) }
            it.jellyfin.open = nil
            do { let answer = try await ask(LookAt(fluent: it.fluent, source: { it.jellyfin }, looker: it.looker), tag, from: "10.0.0.3"); #expect(answer.status == 503) }
            #expect(it.looker.looks == 1)
        }
    }

    @Test func aPictureThatIsntOneDoesntReachTheLooker() async throws {
        func with(_ bytes: [UInt8]) -> Data { Data([0xFF, 0xD8] + bytes) }
        let progressive = with([0xFF, 0xC2, 0, 11, 8, 2, 0xD0, 5, 0, 1, 1, 0x11, 0]), wide = with([0xFF, 0xC0, 0, 11, 8, 0, 9, 5, 1, 1, 1, 0x11, 0])
        #expect(JPEG.size(Self.jpeg).map { [$0.width, $0.height] } == [1280, 720])
        for bad in [Data(), Data("GIF89a and more".utf8), Self.jpeg.prefix(12), progressive, with([0xFF, 0xE0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), with(Array(repeating: 0xFF, count: 40))] { #expect(JPEG.size(bad) == nil) }
        try await withLook { look, tag, it in
            do { let answer = try await ask(look, tag, from: "10.0.0.1", progressive); #expect(answer.status == 415) }
            do { let answer = try await ask(look, tag, from: "10.0.0.2", wide); #expect(answer.status == 413) }
            // More than was announced, and something that never ends.
            do { let answer = try await ask(look, tag, from: "10.0.0.3", Self.jpeg + Data(count: LookAt.most), length: 100); #expect(answer.status == 413) }
            var hasty = look
            hasty.patience = .milliseconds(50)
            do { let answer = try await ask(hasty, tag, from: "10.0.0.4", slowly: true); #expect(answer.status == 408) }
            #expect(it.looker.looks == 0)
        }
    }

    @Test func aLookerWithoutAnAnswer() async throws {
        try await withLook { look, tag, it in
            it.looker.fails = LookerError.cannot("cut off")
            do { let answer = try await ask(look, tag, from: "10.0.0.1"); #expect(answer.status == 415) }
            it.looker.fails = LookerError.notNow("busy")
            do { let answer = try await ask(look, tag, from: "10.0.0.2"); #expect(answer.status == 503) }
            it.looker.fails = nil
            // Somebody who isn't in the cast can't be in the picture.
            it.looker.found = .init(people: [.init(id: "stranger", box: [0, 0, 1, 1])], unnamed: 0)
            do { let answer = try await ask(look, tag, from: "10.0.0.3"); #expect(answer.status == 503) }
            do { let answer = try await ask(LookAt(fluent: it.fluent, source: { it.jellyfin }, looker: nil), tag); #expect(answer.status == 503) }
        }
    }

    @Test func oneIsLookedAtAndOneMayWait() async throws {
        let limits = LookLimits()
        #expect(await limits.enter())
        let second = Task { await limits.enter() }
        while await !limits.isSomebodyWaiting { await Task.yield() }
        #expect(await !limits.enter())
        await limits.leave()
        #expect(await second.value)
        #expect(await !limits.isSomebodyWaiting)
        await limits.leave()
        #expect(await limits.enter())
    }

    @Test func nobodyMayAskTooOften() async {
        let limits = LookLimits(), start = ContinuousClock.now + .seconds(1)
        func admit(_ address: String, _ bytes: Int = 1000, after seconds: Double) async -> Int? { await limits.admit(address, bytes: bytes, at: start + .seconds(seconds)) }
        // Three at once, then one a second.
        for _ in 0..<3 { #expect(await admit("a", after: 0) == nil) }
        #expect(await admit("a", after: 0.1) == 1)
        #expect(await admit("a", after: 1.1) == nil)
        // Everybody together: two a second.
        var through = 0
        for tenth in 0..<100 { if await admit("other \(tenth % 20)", after: 20 + Double(tenth) / 10) == nil { through += 1 } }
        #expect((20...25).contains(through))
        // 20 MB in a minute.
        var halves = 0
        for second in 0..<60 { if await admit("much", 500_000, after: 100 + Double(second)) == nil { halves += 1 } }
        #expect(halves == 40)
        #expect(await admit("much", 500_000, after: 150.5) == 10)
        #expect(await admit("much", 500_000, after: 160.5) == nil)
        #expect(await admit("huge", 30_000_000, after: 170) == 60)
    }

    @Test func onlyAddressesAtHome() {
        for address in ["192.168.0.7", "10.1.2.3", "172.16.0.1", "172.31.9.9", "127.0.0.1", "100.101.102.103", "169.254.1.1", "::1", "fd7a:115c::1", "fe80::1%eth0", "::ffff:192.168.0.7"] {
            #expect(LookLimits.isPrivate(address), "\(address)")
        }
        for address in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "192.169.0.1", "2001:db8::1", "::ffff:8.8.8.8", "", "home"] { #expect(!LookLimits.isPrivate(address), "\(address)") }
    }
}
