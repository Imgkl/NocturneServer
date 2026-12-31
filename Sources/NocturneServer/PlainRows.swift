import FluentKit
import FluentSQLiteDriver

extension Database {
    /// Rows as SQLite has them, for what is read whole and often: Fluent makes a model of each, which takes ten times as long.
    func rows<T>(_ sql: String, _ read: (SQLiteRow) throws -> T) async throws -> [T] {
        guard let sqlite = self as? any SQLiteDatabase else { throw SQLiteRow.Unreadable(what: "\(type(of: self))") }
        return try await sqlite.query(sql).get().map(read)
    }
}

extension SQLiteRow {
    struct Unreadable: Error { let what: String }

    /// Nil when there is nothing in it.
    func optional<T: SQLiteDataConvertible>(_ name: String, as type: T.Type = T.self) -> T? { column(name).flatMap(T.init(sqliteData:)) }

    func value<T: SQLiteDataConvertible>(_ name: String, as type: T.Type = T.self) throws -> T {
        guard let value = optional(name, as: type) else { throw Unreadable(what: name) }
        return value
    }
}
