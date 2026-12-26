import FluentKit
import Testing

@testable import NocturneServer

@Suite struct SmokeTests {
    @Test func migrationsRunOnEmptyDatabase() async throws {
        let fluent = try await makeTestFluent()
        let movies = try await Movie.query(on: fluent.db()).count()
        #expect(movies == 0)
        #expect(try await Mood.query(on: fluent.db()).count() == MoodSeed.load().count)
        try await fluent.shutdown()
    }
}
