import FluentSQLiteDriver
import Foundation
import HummingbirdFluent
import Logging
import NIOPosix

/// The answers an app keeps a copy of and asks for at every start.
struct ReadyAnswers: Sendable {
    let library: ReadyAnswer
    let pictures: ReadyAnswer
    private let changes: DatabaseChanges

    /// - Parameter path: the file behind `fluent`.
    init(fluent: Fluent, path: String, version: String) async throws {
        let changes = try await DatabaseChanges(path: path), state = { @Sendable in try await changes.state() }
        self.changes = changes
        library = ReadyAnswer(state: state) { try FinishedAnswer(try await ClientLibrary.read(fluent.db(), version: version), packed: true, last: $0) }
        pictures = ReadyAnswer(state: state) { try FinishedAnswer(try await ClientPictures.read(fluent.db()), packed: true, last: $0) }
    }

    /// For as long as the server runs.
    func run() async {
        async let library: Void = library.run()
        async let pictures: Void = pictures.run()
        _ = await (library, pictures)
        try? await changes.close()
    }
}

/// Keeps an answer that takes long to make, so that asking for it takes no time.
///
/// It is made again beside the requests, soon after something in the database changed. Until then the last one is
/// sent, but never one that is older than `limit`: then a request waits for a new one.
actor ReadyAnswer {
    private let state: @Sendable () async throws -> Int
    private let make: @Sendable (FinishedAnswer?) async throws -> FinishedAnswer
    private let limit: Duration
    private let logger: Logger
    private var made: (answer: FinishedAnswer, state: Int)?
    /// When `made` was last known to be what the database says.
    private var seen = ContinuousClock.now
    private var making: Task<FinishedAnswer, any Error>?

    /// - Parameters:
    ///   - state: another number whenever something was written since the last call.
    ///   - make: gets the last answer, to keep it when it is still the same.
    init(
        limit: Duration = .seconds(10), logger: Logger = Logger(label: "Answers"), state: @escaping @Sendable () async throws -> Int,
        make: @escaping @Sendable (FinishedAnswer?) async throws -> FinishedAnswer
    ) {
        self.limit = limit
        self.logger = logger
        self.state = state
        self.make = make
    }

    func current() async throws -> FinishedAnswer {
        if let made, seen.duration(to: .now) < limit { return made.answer }
        return try await refresh()
    }

    /// Makes it again if something changed. Everybody who asks meanwhile waits for the same one.
    @discardableResult
    func refresh() async throws -> FinishedAnswer {
        let task = making ?? Task { try await self.look() }
        making = task
        return try await task.value
    }

    private func look() async throws -> FinishedAnswer {
        defer { making = nil }
        // The state comes first: what is written from here on counts as new the next time.
        let began = ContinuousClock.now, now = try await state()
        if made?.state != now { made = (try await make(made?.answer), now) }
        seen = began
        return made!.answer
    }

    /// For as long as the server runs. A pause follows each new answer, so many changes in a row make one of them.
    func run(every pause: Duration = .milliseconds(500), rest: Duration = .seconds(2)) async {
        var isFailing = false
        while !Task.isCancelled {
            let before = made?.state
            do {
                try await refresh()
                isFailing = false
            } catch {
                if !isFailing { logger.warning("An answer could not be made ready: \(error)") }
                isFailing = true
            }
            try? await Task.sleep(for: isFailing || made?.state != before ? rest : pause)
        }
    }
}

/// Tells that something in the database changed, no matter who wrote it.
///
/// SQLite counts for each connection what the others wrote. So this is one of its own, and it never writes.
///
/// It also has a thread of its own. Whoever waits for a locked database keeps a thread busy, and Fluent has only as many
/// threads as connections. With this one waiting there too, none might be left for the one that holds the lock.
final class DatabaseChanges: Sendable {
    struct Unknown: Error {}
    private let thread: NIOThreadPool
    private let connection: SQLiteConnection

    init(path: String) async throws {
        thread = NIOThreadPool(numberOfThreads: 1)
        thread.start()
        do {
            connection = try await SQLiteConnection.open(storage: .file(path: path), threadPool: thread, on: MultiThreadedEventLoopGroup.singleton.any()).get()
        } catch {
            try? await thread.shutdownGracefully()
            throw error
        }
        // Waits asleep, not by asking again and again.
        _ = try await connection.query("PRAGMA busy_timeout = 60000").get()
    }

    func state() async throws -> Int {
        guard let number = try await connection.query("PRAGMA data_version").get().first?.column("data_version")?.integer else { throw Unknown() }
        return number
    }

    func close() async throws {
        try await connection.close()
        try await thread.shutdownGracefully()
    }
}
