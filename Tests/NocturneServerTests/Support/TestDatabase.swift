import Foundation
import FluentKit
import FluentSQLiteDriver
import HummingbirdFluent
import Logging
import NIOPosix

@testable import NocturneServer

/// Runs `body` against a fresh in-memory SQLite Fluent with every production migration applied,
/// and always shuts Fluent down afterwards. Fluent asserts at deinit when `shutdown()` was
/// skipped, which would crash the test process and hide the real failure.
func withTestFluent<T>(_ body: (Fluent) async throws -> T) async throws -> T {
    try await withFluent(migrations: legacyMigrations + migrationsV2, body)
}

/// Same as `withTestFluent` but with a real file, for what is about several connections: a database in memory has only one.
///
/// It has threads of its own, as many as connections, like the server. Whoever waits for a locked file keeps a thread
/// busy, so tests that share theirs could leave none for the one that holds the lock.
func withFileFluent(_ body: (_ fluent: Fluent, _ path: String) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = folder.appendingPathComponent("t.sqlite").path, logger = Logger(label: "test")
    let loops = MultiThreadedEventLoopGroup(numberOfThreads: 3), threads = NIOThreadPool(numberOfThreads: 3)
    threads.start()
    let fluent = Fluent(eventLoopGroupProvider: .shared(loops), threadPool: threads, logger: logger)
    fluent.databases.use(.sqlite(.file(path)), as: .sqlite)
    let result: Result<Void, any Error>
    do {
        try await runMigrations(fluent: fluent, logger: logger)
        result = .success(try await body(fluent, path))
    } catch {
        result = .failure(error)
    }
    try await fluent.shutdown()
    try await threads.shutdownGracefully()
    try await loops.shutdownGracefully()
    try result.get()
}

/// Same as `withTestFluent` but with only the migrations of the first releases applied, so a test can
/// seed legacy rows and then apply the rest with `applyMigrationsV2`.
func withLegacyFluent<T>(_ body: (Fluent) async throws -> T) async throws -> T {
    try await withFluent(migrations: legacyMigrations, body)
}

func applyMigrationsV2(_ fluent: Fluent) async throws {
    for migration in migrationsV2 {
        await fluent.migrations.add(migration)
    }
    try await fluent.migrate()
}

private func withFluent<T>(migrations: [any AsyncMigration], _ body: (Fluent) async throws -> T) async throws -> T {
    let fluent = Fluent(logger: Logger(label: "test"))
    fluent.databases.use(.sqlite(.memory), as: .sqlite)
    for migration in migrations {
        await fluent.migrations.add(migration)
    }
    do {
        try await fluent.migrate()
        let result = try await body(fluent)
        try await fluent.shutdown()
        return result
    } catch {
        try? await fluent.shutdown()
        throw error
    }
}

/// Builds an in-memory Fluent with every migration applied. The caller must call `shutdown()`.
/// Prefer `withTestFluent`.
func makeTestFluent() async throws -> Fluent {
    let logger = Logger(label: "test")
    let fluent = Fluent(logger: logger)
    fluent.databases.use(.sqlite(.memory), as: .sqlite)
    try await runMigrations(fluent: fluent, logger: logger)
    return fluent
}

/// Loads a fixture file from `Tests/NocturneServerTests/Fixtures`.
func fixtureData(_ relativePath: String) throws -> Data {
    guard let base = Bundle.module.resourceURL else { throw FixtureError.missing(relativePath) }
    let url = base.appendingPathComponent("Fixtures").appendingPathComponent(relativePath)
    guard FileManager.default.fileExists(atPath: url.path) else { throw FixtureError.missing(relativePath) }
    return try Data(contentsOf: url)
}

enum FixtureError: Error, CustomStringConvertible {
    case missing(String)
    var description: String {
        switch self {
        case .missing(let path): return "Fixture not found: \(path)"
        }
    }
}
