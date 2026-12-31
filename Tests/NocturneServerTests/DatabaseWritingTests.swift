import FluentKit
import Foundation
import Testing

@testable import NocturneServer

@Suite struct DatabaseWritingTests {
    /// The way a run saves a mood while the cost of other requests is written down.
    @Test func savingWaitsItsTurnInsteadOfFailing() async throws {
        try await withFileFluent { fluent, _ in
            for film in 0..<20 { try await FilmMood(mood: "m", jellyfinId: "f\(film)", strength: .core).create(on: fluent.db()) }
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<12 {
                    group.addTask {
                        try await fluent.db().writing { db in
                            for row in try await FilmMood.query(on: db).all() {
                                row.rank = (row.rank ?? 0) + 1
                                try await row.save(on: db)
                            }
                        }
                    }
                    group.addTask {
                        for _ in 0..<5 {
                            try await ApiCall(
                                runId: nil, decisionId: nil, provider: "p", endpoint: "/", model: nil, attempt: 1,
                                httpStatus: 200, durationMs: 1, unitsJson: "{}", costUsd: 1).save(on: fluent.db())
                        }
                    }
                }
                try await group.waitForAll()
            }
            // Nothing failed, and no save wrote over another.
            #expect(try await FilmMood.query(on: fluent.db()).all().allSatisfy { $0.rank == 12 })
            #expect(try await ApiCall.query(on: fluent.db()).count() == 60)

            // All or nothing.
            struct Stop: Error {}
            await #expect(throws: Stop.self) {
                try await fluent.db().writing { db in
                    try await FilmMood.query(on: db).delete()
                    throw Stop()
                }
            }
            #expect(try await FilmMood.query(on: fluent.db()).count() == 20)
        }
    }
}
