import Foundation
import HummingbirdFluent
import Logging
import Testing

@testable import NocturneServer

@Suite struct SymbolTests {
    // MARK: The list

    @Test func theListHasEachSymbolOnceAndNoLogos() throws {
        let lines = try SymbolPicker.list(), names = lines.map(SymbolPicker.name)
        #expect(names.count > 400)
        #expect(Set(names).count == names.count)
        #expect(Set(["airplane", "house.fill", "graduationcap.fill"]).isSubset(of: names))
        for name in names {
            #expect(name.wholeMatch(of: #/[a-z0-9]+(\.[a-z0-9]+)*/#) != nil, "\(name)")
            #expect(!name.contains("logo") && !name.hasPrefix("apple"), "\(name)")
            // The filled one is there instead.
            #expect(!names.contains(name + ".fill"), "\(name)")
        }
        #expect(lines.contains("rectangle.pattern.checkered a chessboard"))
    }

    // MARK: Asking

    private func picker(_ fluent: Fluent, _ replies: [String]) async throws -> (SymbolPicker, FakeTransport) {
        let settings = SettingsStore(db: fluent.db(), logger: Logger(label: "test"))
        try await settings.ensureTable()
        let transport = FakeTransport(try replies.map { text in
            let body: [String: Any] = [
                "content": [["type": "text", "text": text]], "model": "claude-opus-5-6", "stop_reason": "end_turn", "usage": ["input_tokens": 10, "output_tokens": 10],
            ]
            return .response(status: 200, body: String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self))
        })
        let outbound = OutboundClient(transport: transport, fluent: fluent, logger: Logger(label: "test"), sleeper: { _ in }, jitter: { 0 })
        return (SymbolPicker(anthropic: AnthropicClient(outbound: outbound), settings: settings), transport)
    }

    @Test func onlyRealSymbolsAreTaken() async throws {
        try await withTestFluent { fluent in
            let films = ["a", "b", "c", "d", "e"].map { SymbolQuestion(id: $0, name: "Film \($0) (1999)", about: "About \($0)") }
            let good = #"{"films":[{"number":1,"thing":"the  sailing boat","symbol":" sailboat.fill "},{"number":2,"thing":"the dragon","symbol":"dragon.fill"},{"number":3,"thing":"the sword","symbol":""},{"number":4,"thing":"the cat","symbol":"cat.fill"},{"number":9,"thing":"no such film","symbol":"cat.fill"}]}"#
            let (picker, transport) = try await picker(fluent, [#"{"films":[]}"#, good])
            let choices = try await picker.pick(for: films, apiKey: "k", context: .none)
            // The first answer had no films in it, so it was asked once more. The last film was forgotten.
            #expect(transport.requests.count == 2)
            #expect(choices == [
                "a": SymbolChoice(symbol: "sailboat.fill", thing: "the sailing boat"), "b": SymbolChoice(symbol: nil, thing: "the dragon"),
                "c": SymbolChoice(symbol: nil, thing: "the sword"), "d": SymbolChoice(symbol: "cat.fill", thing: "the cat"),
            ])
            let body = String(decoding: try #require(transport.requests.first?.body), as: UTF8.self)
            #expect(body.contains("2 | Film b (1999) | About b"))
            #expect(body.contains("cache_control"))
        }
    }

    // MARK: Film by film

    private final class FakePicker: SymbolPicking, @unchecked Sendable {
        var asked: [[String]] = []
        var about: [String: String] = [:]
        var symbols: [String: String] = [:]
        var failsAfter = Int.max
        func model() async throws -> String { "test" }
        func pick(for films: [SymbolQuestion], apiKey: String, context: CallContext) async throws -> [String: SymbolChoice] {
            guard asked.count < failsAfter else { throw Boom() }
            asked.append(films.map(\.id))
            for film in films { about[film.id] = film.name + " | " + film.about }
            return Dictionary(uniqueKeysWithValues: films.map { ($0.id, SymbolChoice(symbol: symbols[$0.id], thing: "a thing")) })
        }
    }

    private func add(_ id: String, title: String? = nil, inLibrary: Bool = true, _ fluent: Fluent) async throws {
        if inLibrary { try await Movie(jellyfinId: id).save(on: fluent.db()) }
        let row = MovieEnrichment(jellyfinId: id)
        row.identityJson = #"{"title": "\#(title ?? id)", "year": 1999, "genres": [], "cast": []}"#
        row.overviewText = "Somebody\nsails."
        row.plotText = String(repeating: "x", count: 900) + "THE END"
        try await row.create(on: fluent.db())
    }

    private func job(_ fluent: Fluent, _ picker: FakePicker, key: String? = "k") async throws -> (SymbolsJob, SettingsStore) {
        let settings = SettingsStore(db: fluent.db(), logger: Logger(label: "test"))
        try await settings.ensureTable()
        return (SymbolsJob(fluent: fluent, picker: picker, budget: BudgetGuard(fluent: fluent, settings: settings), apiKey: { key }), settings)
    }

    @Test func aFilmIsAskedForOnceAndAgainWhenItIsAnotherFilm() async throws {
        try await withTestFluent { fluent in
            let picker = FakePicker(), (job, _) = try await job(fluent, picker)
            picker.symbols = ["a": "sailboat.fill"]
            try await add("a", title: "The Boat", fluent)
            try await add("b", fluent)
            try await add("gone", inLibrary: false, fluent)
            await job.refresh()
            #expect(picker.asked.map(Set.init) == [["a", "b"]])
            // How the film ends isn't sent.
            #expect(picker.about["a"] == "The Boat (1999) | Somebody sails. | " + String(repeating: "x", count: 700))
            #expect(try await FilmSymbol.find("a", on: fluent.db())?.symbol == "sailboat.fill")
            // Finding none is an answer too.
            #expect(try #require(try await FilmSymbol.find("b", on: fluent.db())).symbol == nil)
            await job.refresh()
            #expect(picker.asked.count == 1)

            let row = try #require(try await MovieEnrichment.find("a", on: fluent.db()))
            row.identityJson = #"{"title": "The Goat", "year": 2001}"#
            try await row.save(on: fluent.db())
            picker.symbols = [:]
            await job.refresh()
            #expect(picker.asked.last == ["a"])
            #expect(try #require(try await FilmSymbol.find("a", on: fluent.db())).symbol == nil)
        }
    }

    @Test func whatFailsIsLeftForLater() async throws {
        try await withTestFluent { fluent in
            let picker = FakePicker(), (job, _) = try await job(fluent, picker)
            for index in 0..<(SymbolsJob.batch + 5) { try await add("f\(index)", fluent) }
            picker.failsAfter = 1
            await job.refresh()
            #expect(try await FilmSymbol.query(on: fluent.db()).count() == SymbolsJob.batch)
            picker.failsAfter = .max
            await job.refresh()
            #expect(picker.asked.map(\.count) == [SymbolsJob.batch, 5])
            #expect(try await FilmSymbol.query(on: fluent.db()).count() == SymbolsJob.batch + 5)
        }
    }

    @Test func nothingIsAskedWithoutAKeyOrAboveTheMonthlyLimit() async throws {
        try await withTestFluent { fluent in
            let picker = FakePicker()
            try await add("a", fluent)
            await (try await job(fluent, picker, key: nil)).0.refresh()
            let (job, settings) = try await job(fluent, picker)
            try await settings.set(BudgetGuard.settingKey, "1")
            try await ApiCall(
                runId: nil, decisionId: nil, provider: "anthropic", endpoint: "/v1/messages", model: "m", attempt: 1, httpStatus: 200, durationMs: 1, unitsJson: "{}", costUsd: 1
            ).save(on: fluent.db())
            await job.refresh()
            #expect(picker.asked.isEmpty)
        }
    }
}
