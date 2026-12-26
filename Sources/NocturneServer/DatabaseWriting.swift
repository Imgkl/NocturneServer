import FluentKit
import FluentSQL

extension Database {
    /// Several reads and writes that count as one. It takes its turn to write before it reads.
    ///
    /// `transaction` only asks to write at its first write. When another connection has started
    /// writing since it read, SQLite can't let either finish and fails at once, without waiting.
    func writing(_ body: @escaping @Sendable (any Database) async throws -> Void) async throws {
        try await withConnection { db in
            guard let sql = db as? SQLDatabase else { return try await db.transaction(body) }
            try await sql.raw("BEGIN IMMEDIATE").run()
            do {
                try await body(db)
                try await sql.raw("COMMIT").run()
            } catch {
                try? await sql.raw("ROLLBACK").run()
                throw error
            }
        }
    }
}
