import FluentKit
import Foundation
import Hummingbird

/// Admin routes for the film notes: start, progress, cancel, list.
struct NotesRoutes: Sendable {
    let job: NotesJob

    struct StartBody: Codable {
        let ids: [String]?
        let force: Bool?
    }
    struct Status: Codable {
        let running: Bool
        let status: String?
        let total: Int
        let processed: Int
        let stats: [String: Int]
        let error: String?
        /// Films still without a current note.
        let missing: Int
    }
    struct Note: Codable {
        let jellyfinId: String
        let feel: String
        let touches: String
        let standing: String
        let known: String
        let model: String
    }
    struct Notes: Codable { let items: [Note] }

    func addRoutes(to api: RouterGroup<BasicRequestContext>) {
        let group = api.group("admin").group("notes")

        group.post("run") { request, context in
            let body = try? await request.decode(as: StartBody.self, context: context)
            do {
                _ = try await self.job.start(trigger: .manual, ids: body?.ids, force: body?.force ?? false)
            } catch let error as RunError {
                throw HTTPError(.conflict, message: error.description)
            } catch let error as NoteError {
                throw HTTPError(.badRequest, message: error.description)
            }
            return try jsonResponse(try await self.status(), status: .accepted)
        }

        group.get("status") { _, _ in try jsonResponse(try await self.status()) }

        group.post("cancel") { _, _ in
            if let run = try await self.job.runService.latest(kind: .notes), let id = run.id {
                _ = try await self.job.runService.requestCancel(id)
            }
            return try jsonResponse(try await self.status())
        }

        group.get("") { _, _ in
            let rows = try await FilmNote.query(on: self.job.fluent.db()).all()
            return try jsonResponse(Notes(items: rows.map {
                Note(jellyfinId: $0.id ?? "", feel: $0.feel, touches: $0.touches, standing: $0.standing, known: $0.known, model: $0.model)
            }))
        }
    }

    private func status() async throws -> Status {
        let run = try await job.runService.latest(kind: .notes)
        return Status(
            running: run?.status == RunStatus.running.rawValue, status: run?.status, total: run?.total ?? 0, processed: run?.processed ?? 0,
            stats: run.map(RunService.stats(of:)) ?? [:], error: run?.error, missing: try await job.candidates().count)
    }
}
