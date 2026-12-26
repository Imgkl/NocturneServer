import FluentKit
import Foundation
import HummingbirdFluent
import Logging

/// Writes the missing or outdated notes. Stops at the monthly budget however it was started.
final class NotesJob: Sendable {
    enum Outcome: String, Sendable { case written, current, error, auth, budget }

    let fluent: Fluent
    let runService: RunService
    let enrichment: Enriching
    let writer: NoteWriting
    let budget: BudgetGuard
    let apiKey: @Sendable () async throws -> String?
    let concurrency: Int
    let logger = Logger(label: "Notes")

    init(fluent: Fluent, runService: RunService, enrichment: Enriching, writer: NoteWriting, budget: BudgetGuard, concurrency: Int = 4, apiKey: @escaping @Sendable () async throws -> String?) {
        self.fluent = fluent
        self.runService = runService
        self.enrichment = enrichment
        self.writer = writer
        self.budget = budget
        self.concurrency = max(1, concurrency)
        self.apiKey = apiKey
    }

    /// Films without a current note, or exactly `ids` when given.
    func candidates(ids: [String]? = nil, force: Bool = false) async throws -> [String] {
        let db = fluent.db()
        let library = try await Movie.query(on: db).all().map(\.jellyfinId)
        let wanted = ids.map { ids in library.filter(Set(ids).contains) } ?? library
        if force { return wanted }
        var hashes: [String: String] = [:]
        for row in try await MovieEnrichment.query(on: db).field(\.$id).field(\.$inputHash).all() { hashes[row.jellyfinId] = row.inputHash }
        var notes: [String: FilmNote] = [:]
        for note in try await FilmNote.query(on: db).all() { if let id = note.id { notes[id] = note } }
        return wanted.filter { id in !(notes[id]?.isCurrent(for: hashes[id]) ?? false) }
    }

    func start(trigger: RunTrigger, ids: [String]? = nil, force: Bool = false) async throws -> Run {
        guard let key = try await apiKey(), !key.isEmpty else { throw NoteError.missingKey }
        let todo = try await candidates(ids: ids, force: force)
        let run = try await runService.start(kind: .notes, trigger: trigger, total: todo.count)
        let runId = try run.requireID()
        Task.detached { [self] in await self.run(runId: runId, ids: todo, force: force) }
        return run
    }

    func run(runId: UUID, ids: [String], force: Bool = false) async {
        var stats = ["written": 0, "current": 0, "error": 0]
        var processed = 0
        var stop: Outcome?
        await withTaskGroup(of: Outcome.self) { group in
            var next = ids.makeIterator()
            func claim() async {
                guard stop == nil, !((try? await runService.isCancelled(runId)) ?? true), let id = next.next() else { return }
                group.addTask { [self] in await self.note(id, force: force, context: CallContext(runId: runId)) }
            }
            for _ in 0..<concurrency { await claim() }
            while let outcome = await group.next() {
                if outcome == .auth || outcome == .budget {
                    stop = outcome
                } else {
                    processed += 1
                    stats[outcome.rawValue, default: 0] += 1
                    try? await runService.tick(runId, processed: processed, stats: stats)
                }
                await claim()
            }
        }
        if let stop {
            try? await runService.finish(runId, status: .error, error: stop.rawValue, stats: stats)
            return
        }
        let cancelled = (try? await runService.isCancelled(runId)) ?? false
        try? await runService.finish(runId, status: cancelled ? .cancelled : .done, stats: stats)
    }

    /// One film. Used by the run and when Jellyfin reports a new film.
    @discardableResult
    func note(_ id: String, force: Bool = false, context: CallContext = .none) async -> Outcome {
        do {
            let film = try await enrichment.enrich(jellyfinId: id, item: nil, force: false, context: context)
            let existing = try await FilmNote.find(id, on: fluent.db())
            if !force, let existing, existing.isCurrent(for: film.inputHash) { return .current }
            // `scheduled` because that is the verdict that stops at the cap.
            guard try await budget.allow(.scheduled).allowed else { return .budget }
            guard let key = try await apiKey(), !key.isEmpty else { return .auth }
            guard let text = film.textBlock, !text.isEmpty else { throw NoteError.noText(id) }
            let (answer, model) = try await writer.write(textBlock: text, apiKey: key, context: context)
            if let existing {
                existing.apply(answer, model: model, inputHash: film.inputHash)
                try await existing.save(on: fluent.db())
            } else {
                try await FilmNote(jellyfinId: id, answer: answer, model: model, inputHash: film.inputHash).create(on: fluent.db())
            }
            return .written
        } catch let error as OutboundError where error.isAuthFailure {
            logger.error("\(id): \(error)")
            return .auth
        } catch {
            logger.warning("\(id) got no note: \(error)")
            return .error
        }
    }
}
