import FluentKit
import Foundation
import Hummingbird
import HummingbirdFluent
import Testing

@testable import NocturneServer

/// A Jellyfin whose library, pictures and viewers a test can change at any moment.
private final class LooksJellyfin: LooksSource, @unchecked Sendable {
    var items: [String: Seen] = [:]
    var watching: Bool? = false
    var fetched: [String] = []
    var onPicture: () -> Void = {}

    func seen(only id: String?) async throws -> [String: Seen] { items.filter { id == nil || $0.key == id } }
    func picture(_ part: Look.Part, of id: String) async throws -> Data {
        fetched.append("\(id) \(part.rawValue)")
        onPicture()
        return Data("\(id) \(part.rawValue)".utf8)
    }
    func opened() async throws -> Opened {
        guard let watching else { throw LookerError.cannot("Jellyfin is away") }
        return Opened(playing: watching ? ["something"] : [])
    }
    func begun() async throws -> Set<String> { [] }
    func cast(of ids: [String]?) async throws -> [String: [CastMember]] { [:] }
    func portrait(of person: String) async throws -> Data? { nil }
}

private final class FakeLooker: Looker, @unchecked Sendable {
    var parts: Set<Look.Part> = [.logo, .wall, .film]
    var pictures = #"{"found":{"logo":{"part":[0.1,0,0.5,1],"style":"white"},"wall":{"shade":0.7143,"style":"plain"}},"failed":{}}"#
    var film = Findings.Film(line: Data(repeating: 7, count: 768))
    var asked: [String] = [], middles: [Double?] = [], filmTakes = Duration.zero, stopped = 0, heard = 0
    var onFilm: () -> Void = {}, filmFails: (any Error)?
    var isAway = false

    func can() async throws -> (maker: String, parts: Set<Look.Part>) {
        if isAway { throw Away() }
        return ("test 1", parts)
    }
    func pictures(_ want: [Look.Part], _ pictures: [Look.Part: Data], shape: Double, middle: Double?) async throws -> Findings.Pictures {
        middles.append(middle)
        asked.append(want.map(\.rawValue).joined(separator: "+"))
        return try JSONDecoder().decode(Findings.Pictures.self, from: Data(self.pictures.utf8))
    }
    func film(_ file: Seen.File) async throws -> Findings.Film {
        asked.append(file.path)
        onFilm()
        try await Task.sleep(for: filmTakes)
        if let filmFails { throw filmFails }
        return film
    }
    func keys(_ file: Seen.File) async throws -> Findings.Keys { throw Away() }
    func people(faces: Data, cast: [Findings.Face]) async throws -> Findings.People { throw Away() }
    func look(at picture: Data, known: Data) async throws -> Findings.InPicture { throw Away() }
    func goOn() async throws { heard += 1 }
    func stop() async { stopped += 1 }
}

@Suite struct LooksTests {
    private func film(_ name: String, poster: String? = "p1", backdrop: String? = "b1", logo: String? = nil, size: Int64 = 10, added: String = "2026-01-01", width: Int? = 1920) -> Seen {
        Seen(
            kind: .movie, poster: poster, backdrop: backdrop, logo: logo,
            file: .init(source: name, size: size, ticks: 600_000_000, path: "/films/\(name)", width: width, height: 1080), added: added)
    }

    private func with(_ body: (Fluent, LooksJellyfin, FakeLooker, LooksJob) async throws -> Void) async throws {
        try await withTestFluent { fluent in
            let jellyfin = LooksJellyfin(), looker = FakeLooker()
            try await body(fluent, jellyfin, looker, LooksJob(fluent: fluent, source: { jellyfin }, looker: looker, files: FilmFiles(folder: URL(fileURLWithPath: "/nowhere")), pause: .milliseconds(5)))
        }
    }

    private func sent(_ fluent: Fluent) async throws -> [String: [String: [String: Any]]] {
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(await ClientPictures(fluent.db()))) as? [String: Any]
        #expect(body?.count == 1)
        return try #require(body?["items"] as? [String: [String: [String: Any]]])
    }

    private func finish(_ job: LooksJob) async { while await job.step() == .did {} }

    @Test func everyPartSaysWhatItWasMadeFrom() async throws {
        try await with { fluent, jellyfin, looker, job in
            jellyfin.items = ["a": film("a", logo: "l1"), "bare": film("bare")]
            await job.readLibrary()
            do { let now = try await sent(fluent); #expect(now.isEmpty) }
            looker.pictures = looker.pictures.replacingOccurrences(of: #""plain""#, with: #""glowing""#)
            await finish(job)
            let a = try #require(try await sent(fluent)["a"])
            #expect(a["logo"]?["picture"] as? String == "l1" && a["logo"]?["style"] as? String == "white" && a["logo"]?["part"] as? [Double] == [0.1, 0, 0.5, 1])
            #expect(a["wall"]?["backdrop"] as? String == "b1" && a["wall"]?["logo"] as? String == "l1" && a["wall"]?["shade"] as? Double == 0.7143)
            #expect(a["film"]?["source"] as? String == "a" && a["film"]?["size"] as? Int == 10 && a["film"]?["ticks"] as? Int == 600_000_000)
            #expect(a["film"]?.keys.sorted() == ["line", "size", "source", "ticks"])
            #expect(a["film"]?["line"] as? String == ClientPictures.tag(Data(repeating: 7, count: 768)))
            // Nobody can do these yet, so they are missing.
            #expect(a["poster"] == nil && a["backdrop"] == nil)
            // A logo style for a film that has no logo makes no sense.
            do { let now = try await sent(fluent); #expect(now["bare"]?["wall"] == nil) }
        }
    }

    @Test func withoutALogoTheWallSaysSo() async throws {
        try await with { fluent, jellyfin, looker, job in
            jellyfin.items = ["bare": film("bare")]
            looker.pictures = #"{"found":{"wall":{"shade":1,"style":null}},"failed":{}}"#
            await job.readLibrary()
            await finish(job)
            let wall = try #require(try await sent(fluent)["bare"]?["wall"])
            #expect(wall["logo"] is NSNull && wall["style"] is NSNull && wall["shade"] as? Double == 1)
            #expect(jellyfin.fetched == ["bare backdrop"])
        }
    }

    @Test func theMiddleComesFromACutoutOfTheSamePicture() async throws {
        try await with { fluent, jellyfin, looker, job in
            jellyfin.items = ["a": film("a", added: "3"), "other picture": film("b", added: "2"), "none": film("c", added: "1")]
            looker.parts = [.backdrop]
            looker.pictures = #"{"found":{"backdrop":{"focus":0.4312,"top":0.3127}},"failed":{}}"#
            for (id, picture) in [("a", "b1"), ("other picture", "b0")] {
                let row = FilmCutout(jellyfinId: id)
                (row.picture, row.tag, row.middle, row.face, row.stencil, row.maker) = (picture, "t", 0.25, 0, "", "test")
                try await row.create(on: fluent.db())
            }
            await job.readLibrary()
            await finish(job)
            #expect(looker.middles == [0.25, nil, nil])
            let now = try await sent(fluent)
            #expect(now["a"]?["backdrop"]?["focus"] as? Double == 0.4312 && now["a"]?["backdrop"]?["top"] as? Double == 0.3127)
        }
    }

    @Test func anotherPictureOnlyTakesWhatHungOnIt() async throws {
        try await with { fluent, jellyfin, looker, job in
            jellyfin.items = ["a": film("a", logo: "l1")]
            await job.readLibrary()
            await finish(job)
            for (new, left) in [
                (film("a", poster: "p2", logo: "l1"), ["film", "logo", "wall"]), (film("a", logo: "l2"), ["film"]), (film("a", backdrop: "b2", logo: "l1"), ["film", "logo"]),
                (film("a", logo: "l1", size: 11), ["logo", "wall"]), (film("a", logo: "l1", width: 1440), ["film", "logo"]),
            ] {
                jellyfin.items = ["a": new]
                await job.readLibrary()
                do { let now = try await sent(fluent); #expect(now["a"]?.keys.sorted() == left) }
            }
            jellyfin.items = [:]
            await job.readLibrary()
            do { let now = try await sent(fluent); #expect(now.isEmpty) }
        }
    }

    @Test func aResultIsThrownAwayWhenThePictureChangedMeanwhile() async throws {
        try await with { fluent, jellyfin, looker, job in
            jellyfin.items = ["a": film("a", logo: "l1")]
            await job.readLibrary()
            let other = film("a", logo: "l2", size: 11)
            jellyfin.onPicture = { jellyfin.items = ["a": other]; jellyfin.onPicture = {} }
            #expect(await job.step() == .did)
            do { let now = try await sent(fluent); #expect(now.isEmpty) }
            // The library was read again, and the new ones come right after.
            await finish(job)
            do { let now = try await sent(fluent); #expect(now["a"]?["logo"]?["picture"] as? String == "l2") }

            let third = film("a", logo: "l2", size: 12)
            jellyfin.items = ["a": film("a", logo: "l2", size: 13)]
            await job.readLibrary()
            looker.onFilm = { jellyfin.items = ["a": third]; looker.onFilm = {} }
            #expect(await job.step() == .did)
            do { let now = try await sent(fluent); #expect(now["a"]?["film"] == nil) }
            await finish(job)
            do { let now = try await sent(fluent); #expect(now["a"]?["film"]?["size"] as? Int == 12) }
        }
    }

    @Test func nothingIsBegunWhileSomebodyWatches() async throws {
        try await with { fluent, jellyfin, looker, job in
            jellyfin.items = ["a": film("a", logo: "l1")]
            await job.readLibrary()
            for watching in [true, nil] as [Bool?] {
                jellyfin.watching = watching
                #expect(await job.step() == .waiting)
            }
            #expect(looker.asked.isEmpty && jellyfin.fetched.isEmpty)
            jellyfin.watching = false
            #expect(await job.step() == .did)
            // Somebody starts while a film is looked at: it stops, isn't a failure, and is the next one again.
            looker.filmTakes = .seconds(30)
            looker.onFilm = { jellyfin.watching = true }
            #expect(await job.step() == .waiting)
            #expect(looker.stopped == 1)
            let row = try await Look.find("a film", on: fluent.db())
            #expect(row == nil)
            looker.filmTakes = .milliseconds(60)
            looker.onFilm = {}
            jellyfin.watching = false
            #expect(await job.step() == .did)
            #expect(looker.heard > 0)
            do { let now = try await sent(fluent); #expect(now["a"]?["film"] != nil) }
            #expect(await job.step() == .idle)
        }
    }

    @Test func picturesComeBeforeFilmsAndTheNewestFirst() async throws {
        try await with { fluent, jellyfin, looker, job in
            jellyfin.items = ["old": film("old", backdrop: nil, logo: "l", added: "2020-05-01"), "new": film("new", backdrop: nil, logo: "l", added: "2026-05-01")]
            await job.readLibrary()
            await finish(job)
            #expect(jellyfin.fetched == ["new logo", "old logo"] && looker.asked == ["logo", "logo", "/films/new", "/films/old"])
        }
    }

    @Test func aFailureIsTriedAgainLaterAndNotInALoop() async throws {
        try await withTestFluent { fluent in
            let jellyfin = LooksJellyfin(), looker = FakeLooker(), clock = Clock()
            let job = LooksJob(fluent: fluent, source: { jellyfin }, looker: looker, files: FilmFiles(folder: URL(fileURLWithPath: "/nowhere")), now: { clock.now })
            jellyfin.items = ["a": film("a", backdrop: nil, logo: "l1")]
            looker.parts = [.logo]
            // Beyond the edge, an unknown word, nothing at all.
            for (bad, hours) in [(#"{"found":{"logo":{"part":[0.6,0,0.5,1],"style":"white"}},"failed":{}}"#, 1.0), (#"{"found":{"logo":{"part":[0,0,1,1],"style":"red"}},"failed":{}}"#, 2), (#"{"found":{},"failed":{"logo":"broken"}}"#, 4)] {
                looker.pictures = bad
                await job.readLibrary()
                #expect(await job.step() == .did)
                #expect(await job.step() == .idle)
                do { let now = try await sent(fluent); #expect(now.isEmpty) }
                clock.now += hours * 3600 - 60
                await job.readLibrary()
                #expect(await job.step() == .idle)
                clock.now += 120
            }
            looker.pictures = #"{"found":{"logo":{"part":[0,0,1,1],"style":"plain"}},"failed":{}}"#
            await job.readLibrary()
            await finish(job)
            do { let now = try await sent(fluent); #expect(now["a"]?["logo"]?["style"] as? String == "plain") }
            let row = try await Look.find("a logo", on: fluent.db())
            #expect(row?.tries == 0)
        }
    }

    @Test func aLookerThatWentAwayCostsOneFilmAndNotAll() async throws {
        try await with { fluent, jellyfin, looker, job in
            jellyfin.items = Dictionary(uniqueKeysWithValues: (0..<4).map { ("f\($0)", film("f\($0)", poster: nil, backdrop: nil)) })
            await job.readLibrary()
            looker.onFilm = { looker.isAway = true }
            looker.filmFails = Away()
            #expect(await job.step() == .did)
            #expect(await job.step() == .waiting)
            #expect(await job.step() == .waiting)
            looker.onFilm = {}
            looker.filmFails = nil
            looker.isAway = false
            await finish(job)
            let now = try await sent(fluent)
            #expect(now.count == 3)
            #expect(looker.asked.count == 4)
        }
    }

    @Test func theLineIsOnlyAtItsOwnAddress() async throws {
        try await with { fluent, jellyfin, looker, job in
            jellyfin.items = ["a": film("a"), "b": film("b")]
            await job.readLibrary()
            await finish(job)
            let db = fluent.db(), tag = ClientPictures.tag(Data(repeating: 7, count: 768)), answer = try await ClientPictures.line("a", tag: tag, on: db)
            #expect(tag.count == 16 && answer.status == .ok && answer.body.contentLength == 768)
            #expect(answer.headers[.contentType] == "application/octet-stream" && answer.headers[.cacheControl] == "public, max-age=31536000, immutable")
            func isMissing(_ id: String, _ tag: String?) async throws -> Bool {
                let answer = try await ClientPictures.line(id, tag: tag, on: db)
                return answer.status == .notFound && answer.headers[.cacheControl] == "no-store"
            }
            for (id, tag) in [("a", nil), ("a", ""), ("a", "0000000000000000"), ("c", tag)] as [(String, String?)] { do { let missing = try await isMissing(id, tag); #expect(missing) } }
            jellyfin.items["a"] = film("a", size: 11)
            await job.readLibrary()
            do { let missing = try await isMissing("a", tag); #expect(missing) }
        }
    }

    @Test func aFilmThatSaysNothingIsLeftOut() async throws {
        try await with { fluent, jellyfin, looker, job in
            jellyfin.items = ["a": film("a", backdrop: nil)]
            looker.film = .init(line: nil)
            await job.readLibrary()
            await finish(job)
            do { let now = try await sent(fluent); #expect(now.isEmpty) }
            #expect(looker.asked.count == 1)
        }
    }

    @Test func theAnswerOnlyChangesWithWhatIsInIt() async throws {
        try await with { fluent, jellyfin, looker, job in
            func etag() async throws -> String? { try FinishedAnswer(await ClientPictures(fluent.db())).response(knownTag: nil).headers[.eTag] }
            jellyfin.items = ["a": film("a", logo: "l1")]
            await job.readLibrary()
            await finish(job)
            let first = try await etag()
            let again = try FinishedAnswer(await ClientPictures(fluent.db())).response(knownTag: first)
            #expect(again.status == .notModified)
            jellyfin.items["b"] = film("b", backdrop: nil)
            await job.readLibrary()
            do { let tag = try await etag(); #expect(tag == first) }
            await finish(job)
            do { let tag = try await etag(); #expect(tag != first) }
        }
    }

    /// What an older version found about black bars goes, and nothing else. An app that has the old answer gets the new one.
    @Test func blackBarsAreForgottenAndNothingIsDoneAgain() async throws {
        struct Former: Encodable { let items: [String: [String: FormerFilm]] }
        struct FormerFilm: Codable { let source: String, size: Int64, ticks: Int64, area: [Double]?, line: String? }
        try await with { fluent, jellyfin, looker, job in
            looker.parts = [.film]
            jellyfin.items = ["a": film("a"), "b": film("b"), "c": film("c")]
            await job.readLibrary()
            await finish(job)
            let db = fluent.db(), before = try #require(try await Look.find("b film", on: db)).foundJson
            func former(_ area: [Double]?) -> FormerFilm { FormerFilm(source: "a", size: 10, ticks: 600_000_000, area: area, line: ClientPictures.tag(Data(repeating: 7, count: 768))) }
            for (id, area) in [("a", [0, 0.1281, 1, 0.7438]), ("c", [0, 0, 1, 1])] {
                let row = try #require(try await Look.find("\(id) film", on: db))
                row.foundJson = try LibraryItem.json(former(area))
                try await row.save(on: db)
            }
            let old = try FinishedAnswer(Former(items: ["a": ["film": former([0, 0.1281, 1, 0.7438])]]))
            try await ForgetBlackBars().prepare(on: db)
            let rows = try await Look.query(on: db).all()
            #expect(rows.count == 3 && rows.allSatisfy { $0.line?.count == 768 && $0.foundJson?.contains("area") == false })
            #expect(rows.first { $0.id == "a film" }?.foundJson == (try LibraryItem.json(former(nil))) && rows.first { $0.id == "b film" }?.foundJson == before)
            let now = try FinishedAnswer(await ClientPictures(db)).response(knownTag: old.tag)
            #expect(now.status == .ok && now.headers[.eTag] != old.tag)
            looker.asked = []
            await job.readLibrary()
            await finish(job)
            #expect(looker.asked.isEmpty)
        }
    }

    @Test func aMissingDriveDoesNotEmptyTheLibrary() async throws {
        try await with { fluent, jellyfin, looker, job in
            jellyfin.items = Dictionary(uniqueKeysWithValues: (0..<60).map { ("f\($0)", film("f\($0)")) })
            await job.readLibrary()
            jellyfin.items = ["f0": film("f0", poster: "p2")]
            await job.readLibrary()
            let left = try await LibraryItem.all(on: fluent.db())
            #expect(left.count == 60 && left["f0"]?.poster == "p2")
        }
    }

    @Test func jellyfinsAnswerIsReadAsItIs() throws {
        let items = try JSONDecoder().decode([SeenDto].self, from: Data(#"""
            [{"Id":"a","Type":"Movie","LocationType":"FileSystem","DateCreated":"2026-01-02","ImageTags":{"Primary":"p","Logo":"l"},"BackdropImageTags":["b","b2"],
              "MediaSources":[{"Id":"a","Path":"/films/a.mkv","Size":8123456789,"RunTimeTicks":64800000000,"MediaStreams":[{"Type":"Audio"},{"Type":"Video","Width":1920,"Height":800}]},{"Id":"other","Path":"/x","Size":1,"RunTimeTicks":1}]},
             {"Id":"s","Type":"Season","LocationType":"Virtual","ImageTags":{"Primary":"p"},"BackdropImageTags":[]},
             {"Id":"e","Type":"Episode","LocationType":"FileSystem","ImageTags":{"Primary":"p"},"MediaSources":[{"Id":"e","Path":"/tv/e.mkv","Size":5,"RunTimeTicks":6}]},
             {"Id":"soon","Type":"Episode","LocationType":"Virtual","ImageTags":{},"MediaSources":[{"Id":"soon"}]},{"Id":"m","Type":"Audio"}]
            """#.utf8)).map(\.seen)
        let film = try #require(items[0]), season = try #require(items[1]), episode = try #require(items[2]), soon = try #require(items[3])
        #expect(items[4] == nil)
        #expect(Look.Part.allCases.map { film.origin(of: $0) } == ["p", "b", "l", "b l 1920x800"] + Array(repeating: "a 8123456789 64800000000", count: 3) && film.wallShape == 2.4)
        #expect(Look.Part.allCases.map { season.origin(of: $0) } == ["p", nil, nil, nil, nil, nil, nil])
        #expect(Look.Part.allCases.map { episode.origin(of: $0) } == [nil, nil, nil, nil, "e 5 6", "e 5 6", "e 5 6"])
        #expect(Look.Part.allCases.allSatisfy { soon.origin(of: $0) == nil })
        let show = Seen(kind: .series, poster: "p", backdrop: "b", logo: nil, file: nil, added: "")
        #expect(Look.Part.allCases.map { show.origin(of: $0) } == ["p", "b", nil, "b - 16x9", nil, nil, nil] && show.wallShape == 16.0 / 9)
    }
}

private struct Away: Error {}
private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }
