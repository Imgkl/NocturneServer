import FluentKit
import FluentSQLiteDriver
import Foundation
import Hummingbird
import Testing

@testable import NocturneServer

@Suite struct ReadyAnswerTests {
    /// Stands in for the database: a state, and an answer that is slow to make.
    private actor Source {
        private var number = 1, isBroken = false, isHeld = false
        private(set) var made = 0
        func change() { number += 1 }
        func broken(_ now: Bool) { isBroken = now }
        func held(_ now: Bool) { isHeld = now }
        func state() throws -> Int {
            if isBroken { throw MoodError.stopped("no database") }
            return number
        }
        func make() async throws -> FinishedAnswer {
            made += 1
            let number = number
            repeat { try await Task.sleep(for: .milliseconds(20)) } while isHeld
            return try FinishedAnswer(["number": number])
        }
    }
    private func ready(_ source: Source, limit: Duration = .seconds(60)) -> ReadyAnswer {
        ReadyAnswer(limit: limit, state: { try await source.state() }, make: { _ in try await source.make() })
    }
    private func text(_ answer: FinishedAnswer) -> String { String(buffer: answer.plain) }
    /// Waits for what has to happen by itself, but not for ever.
    private func soon(_ what: () async throws -> Bool) async throws -> Bool {
        for _ in 0..<500 {
            if try await what() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    // MARK: Keeping

    @Test func manyRequestsWaitForTheSameAnswer() async throws {
        let source = Source(), ready = ready(source)
        let all = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<50 { group.addTask { try await self.text(ready.current()) } }
            return try await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(all == [#"{"number":1}"#])
        #expect(await source.made == 1)
        // Nothing changed: nothing is made.
        for _ in 0..<5 { try await ready.refresh() }
        #expect(await source.made == 1)
    }

    @Test func theLastAnswerIsSentUntilTheNextIsReady() async throws {
        let source = Source(), ready = ready(source)
        _ = try await ready.current()
        let watching = Task { await ready.run(every: .milliseconds(5), rest: .milliseconds(5)) }
        defer { watching.cancel() }
        await source.held(true)
        await source.change()
        #expect(try await soon { await source.made == 2 })
        for _ in 0..<20 { #expect(try await text(ready.current()) == #"{"number":1}"#) }
        await source.held(false)
        #expect(try await soon { try await text(ready.current()) == #"{"number":2}"# })
    }

    /// A change while an answer is being made isn't in it for sure, so it counts for the next one.
    @Test func aChangeInTheMiddleIsNotForgotten() async throws {
        let source = Source(), ready = ready(source)
        await source.held(true)
        async let first = ready.refresh()
        #expect(try await soon { await source.made == 1 })
        await source.change()
        await source.held(false)
        #expect(try await text(first) == #"{"number":1}"#)
        #expect(try await text(ready.refresh()) == #"{"number":2}"#)
    }

    @Test func anAnswerNobodyCouldCheckIsNotSent() async throws {
        let source = Source(), ready = ready(source, limit: .milliseconds(50))
        _ = try await ready.current()
        await source.broken(true)
        await source.change()
        try await Task.sleep(for: .milliseconds(80))
        await #expect(throws: MoodError.self) { try await ready.current() }
        await source.broken(false)
        #expect(try await text(ready.current()) == #"{"number":2}"#)
    }

    // MARK: Sending

    @Test func anAnswerIsPackedOnlyForWhoWantsIt() async throws {
        let value = ["words": String(repeating: "Dreams within dreams. ", count: 400)]
        let answer = try FinishedAnswer(value, packed: true), gzipped = try #require(answer.gzipped)
        #expect(gzipped.readableBytes < answer.plain.readableBytes / 10)
        let plain = answer.response(knownTag: nil), packed = answer.response(knownTag: nil, accepted: "gzip, deflate, br")
        #expect(plain.headers[.contentEncoding] == nil && plain.body.contentLength == answer.plain.readableBytes)
        #expect(packed.headers[.contentEncoding] == "gzip" && packed.body.contentLength == gzipped.readableBytes)
        for headers in [plain.headers, packed.headers] {
            #expect(headers[.eTag] == answer.tag && headers[.cacheControl] == "no-cache" && headers[.vary] == "Accept-Encoding")
            #expect(headers[.contentType] == "application/json; charset=utf-8")
        }
        // The tag is the same for both, so either is known again.
        let known = answer.response(knownTag: packed.headers[.eTag], accepted: "gzip")
        #expect(known.status == .notModified && known.headers[.contentEncoding] == nil && known.body.contentLength == 0)

        for yes in ["gzip", "GZIP;q=0.5, br", "br;q=1.0, gzip", "*"] { #expect(FinishedAnswer.takesGzip(yes), "\(yes)") }
        for no in [nil, "", "identity", "br, deflate", "gzip;q=0, *", "gzip; q=0.0", "*;q=0"] { #expect(!FinishedAnswer.takesGzip(no), "\(no ?? "nil")") }
    }

    @Test func whatIsPackedUnpacksToTheSame() throws {
        for size in [0, 1, 70_000, 1_000_000] {
            let plain = Data((0..<size).map { UInt8(truncatingIfNeeded: ($0 &* $0) >> 7) })
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gz")
            defer { try? FileManager.default.removeItem(at: file) }
            try #require(plain.gzipped()).write(to: file)
            let gzip = Process(), out = Pipe()
            gzip.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            gzip.arguments = ["gzip", "-dc", file.path]
            gzip.standardOutput = out
            try gzip.run()
            #expect(out.fileHandleForReading.readDataToEndOfFile() == plain, "\(size) bytes")
            gzip.waitUntilExit()
            #expect(gzip.terminationStatus == 0)
        }
    }

    // MARK: The database

    @Test func whoeverWritesIsNoticed() async throws {
        try await withFileFluent { fluent, path in
            let changes = try await DatabaseChanges(path: path), other = try await SQLiteConnection.open(storage: .file(path: path)).get()
            var last = try await changes.state()
            #expect(try await changes.state() == last)
            _ = try await FilmMood.query(on: fluent.db()).all()
            #expect(try await changes.state() == last)

            try await FilmMood(mood: "m", jellyfinId: "a", strength: .core).create(on: fluent.db())
            #expect(try await changes.state() != last)
            last = try await changes.state()
            _ = try await other.query("DELETE FROM film_moods").get()
            #expect(try await changes.state() != last)
            last = try await changes.state()

            // Only what counts: not before it is finished, and not when it is taken back.
            _ = try await other.query("BEGIN IMMEDIATE").get()
            _ = try await other.query("DELETE FROM movies").get()
            #expect(try await changes.state() == last)
            _ = try await other.query("ROLLBACK").get()
            #expect(try await changes.state() == last)
            try await other.close()
            try await changes.close()
        }
    }

    /// Two tables always change together. An answer that has one of the new and one of the old was read in between.
    @Test func anAnswerIsNeverHalfOfOneStateAndHalfOfAnother() async throws {
        try await withFileFluent { fluent, path in
            try await OmdbCacheStore(db: fluent.db(), logger: fluent.logger).ensureTable()
            let films = (0..<30).map { "f\($0)" }
            for id in films {
                try await Movie(jellyfinId: id).create(on: fluent.db())
                try await FilmMood(mood: "ha-ha-ha", jellyfinId: id, strength: .core, why: "0").create(on: fluent.db())
                let row = FilmSymbol(jellyfinId: id)
                (row.symbol, row.thing, row.film, row.model, row.symbolVersion) = ("0", "", id, "test", 1)
                try await row.create(on: fluent.db())
            }
            let changes = try await DatabaseChanges(path: path)
            let ready = ReadyAnswer(state: { try await changes.state() }, make: { try FinishedAnswer(try await ClientLibrary.read(fluent.db(), version: "test"), last: $0) })
            let writing = Task {
                for round in 1...40 {
                    try await fluent.db().writing { db in
                        try await FilmMood.query(on: db).set(\.$why, to: "\(round)").update()
                        try await FilmSymbol.query(on: db).set(\.$symbol, to: "\(round)").update()
                    }
                }
            }
            var rounds: Set<String> = []
            for _ in 0..<2000 where !rounds.contains("40") {
                let library = try JSONDecoder().decode(ClientLibrary.self, from: Data(buffer: try await ready.refresh().plain))
                #expect(library.films.count == films.count)
                let words = Set(library.films.values.flatMap { [$0.line, $0.symbol] })
                #expect(words.count == 1, "\(words)")
                rounds.formUnion(words.compactMap { $0 })
            }
            try await writing.value
            #expect(rounds.contains("40") && rounds.count > 2)
            try await changes.close()
        }
    }

    /// Everybody at once, for a while: those who write, those who read several things in one go, and the one who looks for
    /// changes. If somebody waited in the way of the one who holds the lock, this would never end.
    @Test func whoWaitsIsNeverInTheWay() async throws {
        try await withFileFluent { fluent, path in
            try await OmdbCacheStore(db: fluent.db(), logger: fluent.logger).ensureTable()
            for id in 0..<20 { try await FilmMood(mood: "m", jellyfinId: "f\(id)", strength: .core).create(on: fluent.db()) }
            let changes = try await DatabaseChanges(path: path), end = ContinuousClock.now.advanced(by: .seconds(3))
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<4 {
                    group.addTask { while .now < end { try await fluent.db().writing { try await FilmMood.query(on: $0).set(\.$why, to: UUID().uuidString).update() } } }
                    group.addTask { while .now < end { _ = try await ClientLibrary.read(fluent.db(), version: "test") } }
                    group.addTask { while .now < end { _ = try await changes.state() } }
                }
                try await group.waitForAll()
            }
            try await changes.close()
        }
    }
}
