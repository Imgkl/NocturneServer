import FluentKit
import Foundation
import HummingbirdFluent
import Logging
import Testing

@testable import NocturneServer

private final class ScriptedNotes: NoteWriting, @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    var error: Error?
    var calls: Int { lock.withLock { texts.count } }

    func write(textBlock: String, apiKey: String, context: CallContext) async throws -> (answer: NoteAnswer, model: String) {
        lock.withLock { texts.append(textBlock) }
        if let error { throw error }
        return (NoteAnswer(feel: "Silly spoof from start to finish.", touches: "", standing: "Plain hit.", known: .well), "test-model")
    }
}

@Suite struct FilmNotesTests {
    private func job(_ fluent: Fluent, films: [String], key: String? = "sk-test") async throws -> (NotesJob, ScriptedNotes, ScriptedEnricher, SettingsStore) {
        let settings = SettingsStore(db: fluent.db(), logger: Logger(label: "test"))
        try await settings.ensureTable()
        for id in films { try await Movie(jellyfinId: id).save(on: fluent.db()) }
        let writer = ScriptedNotes(), enricher = ScriptedEnricher()
        let job = NotesJob(
            fluent: fluent, runService: RunService(fluent: fluent), enrichment: enricher, writer: writer,
            budget: BudgetGuard(fluent: fluent, settings: settings), concurrency: 2, apiKey: { key })
        return (job, writer, enricher, settings)
    }

    private func drive(_ job: NotesJob, _ ids: [String]) async throws -> Run {
        let id = try (try await job.runService.start(kind: .notes, trigger: .manual, total: ids.count)).requireID()
        await job.run(runId: id, ids: ids)
        return try #require(try await job.runService.get(id))
    }

    @Test func writesOnceAndAgainOnlyWhenTheTextChanges() async throws {
        try await withTestFluent { fluent in
            let (job, writer, enricher, _) = try await job(fluent, films: ["a", "b", "c"])
            let run = try await drive(job, ["a", "b", "c"])
            #expect(run.status == "done")
            #expect(RunService.stats(of: run)["written"] == 3)
            #expect(try await FilmNote.query(on: fluent.db()).count() == 3)

            #expect(await job.note("a") == .current)
            #expect(writer.calls == 3)

            enricher.textBlock = "# Identity\nTitle: Heat (1995)\nA new plot."
            #expect(await job.note("a") == .written)
            #expect(writer.calls == 4)
            #expect(try await FilmNote.query(on: fluent.db()).count() == 3)
        }
    }

    @Test func candidatesSkipCurrentNotesAndFilmsOutsideTheLibrary() async throws {
        try await withTestFluent { fluent in
            let (job, _, enricher, _) = try await job(fluent, films: ["a", "b"])
            try await enricher.enrich(jellyfinId: "a", item: nil, force: false, context: .none).create(on: fluent.db())
            await job.note("a")
            #expect(try await job.candidates() == ["b"])
            #expect(try await job.candidates(ids: ["a", "gone"], force: true) == ["a"])
        }
    }

    @Test func stopsAtTheBudgetEvenWhenStartedByHand() async throws {
        try await withTestFluent { fluent in
            let (job, writer, _, settings) = try await job(fluent, films: ["a", "b"])
            try await settings.set(BudgetGuard.settingKey, "1")
            try await ApiCall(
                runId: nil, decisionId: nil, provider: "anthropic", endpoint: "/v1/messages", model: "m", attempt: 1,
                httpStatus: 200, durationMs: 1, unitsJson: "{}", costUsd: 1).save(on: fluent.db())
            let run = try await drive(job, ["a", "b"])
            #expect(run.status == "error")
            #expect(run.error == "budget")
            #expect(writer.calls == 0)
        }
    }

    @Test func oneBadFilmDoesNotStopTheRest() async throws {
        try await withTestFluent { fluent in
            let (job, writer, _, _) = try await job(fluent, films: ["a", "b"])
            writer.error = NoteError.stopped("refusal")
            let run = try await drive(job, ["a", "b"])
            #expect(run.status == "done")
            #expect(RunService.stats(of: run)["error"] == 2)
            #expect(try await job.candidates().count == 2)
        }
    }

    @Test func needsAKey() async throws {
        try await withTestFluent { fluent in
            let (job, _, _, _) = try await job(fluent, films: ["a"], key: nil)
            await #expect(throws: NoteError.self) { _ = try await job.start(trigger: .manual) }
        }
    }

    @Test func aMissingDriveDoesNotEmptyTheLibrary() {
        #expect(MovieService.plausibleRemoval(gone: 22, of: 701))
        #expect(MovieService.plausibleRemoval(gone: 3, of: 5))
        #expect(!MovieService.plausibleRemoval(gone: 701, of: 701))
        #expect(!MovieService.plausibleRemoval(gone: 200, of: 701))
    }

    // MARK: The writer

    private func reply(_ text: String, stop: String = "end_turn") throws -> FakeTransport.Outcome {
        let body: [String: Any] = [
            "content": [["type": "thinking", "thinking": ""], ["type": "text", "text": text]], "model": "claude-haiku-5-5",
            "stop_reason": stop, "usage": ["input_tokens": 3000, "output_tokens": 90],
        ]
        return .response(status: 200, body: String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self))
    }

    private func writer(_ fluent: Fluent, _ transport: FakeTransport) async throws -> NoteWriter {
        let settings = SettingsStore(db: fluent.db(), logger: Logger(label: "test"))
        try await settings.ensureTable()
        let outbound = OutboundClient(transport: transport, fluent: fluent, logger: Logger(label: "test"), sleeper: { _ in }, jitter: { 0 })
        return NoteWriter(anthropic: AnthropicClient(outbound: outbound), settings: settings)
    }

    private let good = #"{"feel":"Silly spoof,\nstart to finish.","touches":"","standing":"Quoted for years.","known":"well"}"#

    @Test func writerSendsTheFullTextAndReadsOneLineFields() async throws {
        try await withTestFluent { fluent in
            let transport = FakeTransport([try reply(good)])
            let (answer, model) = try await writer(fluent, transport).write(textBlock: "# Plot\nEverything.", apiKey: "sk-test", context: .none)
            #expect(answer == NoteAnswer(feel: "Silly spoof, start to finish.", touches: "", standing: "Quoted for years.", known: .well))
            #expect(model == NoteWriter.defaultModel)
            let body = try JSONSerialization.jsonObject(with: try #require(transport.requests.first?.body)) as! [String: Any]
            #expect((body["messages"] as! [[String: Any]])[0]["content"] as? String == "# Plot\nEverything.")
            #expect(((body["output_config"] as! [String: Any])["format"] as! [String: Any])["type"] as? String == "json_schema")
        }
    }

    @Test func writerRetriesABrokenAnswerOnceButNotARefusal() async throws {
        try await withTestFluent { fluent in
            let broken = FakeTransport([try reply("", stop: "schema_enforcement_failed"), try reply(good)])
            _ = try await writer(fluent, broken).write(textBlock: "x", apiKey: "sk-test", context: .none)
            #expect(broken.requestCount == 2)

            let refused = FakeTransport([try reply("", stop: "refusal"), try reply(good)])
            await #expect(throws: NoteError.self) { _ = try await writer(fluent, refused).write(textBlock: "x", apiKey: "sk-test", context: .none) }
            #expect(refused.requestCount == 1)
        }
    }
}
