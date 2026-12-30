import FluentKit
import Foundation
import HummingbirdFluent
import Logging

/// The Apple symbol that stands for a film.
final class FilmSymbol: Model, @unchecked Sendable {
    static let schema = "film_symbols"

    @ID(custom: "jellyfin_id", generatedBy: .user) var id: String?
    /// Nil when none fits.
    @OptionalField(key: "symbol") var symbol: String?
    /// What it is in the film.
    @Field(key: "thing") var thing: String
    /// The film as it was asked for. Another title or year means that it was taken for a different film.
    @Field(key: "film") var film: String
    @Field(key: "model") var model: String
    @Field(key: "symbol_version") var symbolVersion: Int

    init() {}

    init(jellyfinId: String) { id = jellyfinId }
}

struct CreateFilmSymbols: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(FilmSymbol.schema)
            .field("jellyfin_id", .string, .identifier(auto: false))
            .field("symbol", .string)
            .field("thing", .string, .required)
            .field("film", .string, .required)
            .field("model", .string, .required)
            .field("symbol_version", .int, .required)
            .create()
    }

    func revert(on database: Database) async throws { try await database.schema(FilmSymbol.schema).delete() }
}

/// Finds a symbol for every film that has none yet. Stops at the monthly budget.
actor SymbolsJob {
    static let batch = 20

    let fluent: Fluent
    let picker: SymbolPicking
    let budget: BudgetGuard
    let apiKey: @Sendable () async throws -> String?
    let logger = Logger(label: "Symbols")
    private var running = false

    init(fluent: Fluent, picker: SymbolPicking, budget: BudgetGuard, apiKey: @escaping @Sendable () async throws -> String?) {
        self.fluent = fluent
        self.picker = picker
        self.budget = budget
        self.apiKey = apiKey
    }

    /// Cheap when nothing is new; what fails is tried on the next call.
    func refresh() async {
        guard !running else { return }
        running = true
        defer { running = false }
        do {
            guard let key = try await apiKey(), !key.isEmpty else { return }
            let films = try await due()
            guard !films.isEmpty else { return }
            let model = try await picker.model()
            var chosen = 0
            for start in stride(from: 0, to: films.count, by: Self.batch) {
                guard try await budget.allow(.scheduled).allowed else { break }
                let batch = Array(films[start..<min(start + Self.batch, films.count)])
                let choices = try await picker.pick(for: batch, apiKey: key, context: .none)
                for film in batch { if let choice = choices[film.id] { try await store(choice, for: film, model: model) } }
                chosen += choices.count
            }
            logger.info("chose the symbols of \(chosen) film(s)")
        } catch {
            logger.warning("symbols could not be chosen: \(error)")
        }
    }

    private func store(_ choice: SymbolChoice, for film: SymbolQuestion, model: String) async throws {
        let row = try await FilmSymbol.find(film.id, on: fluent.db()) ?? FilmSymbol(jellyfinId: film.id)
        row.symbol = choice.symbol
        row.thing = choice.thing
        row.film = film.name
        row.model = model
        row.symbolVersion = SymbolPicker.version
        try await row.save(on: fluent.db())
    }

    /// Films in the library without a symbol of this version.
    private func due() async throws -> [SymbolQuestion] {
        struct Name: Decodable { let title: String; let year: Int? }
        let db = fluent.db()
        let library = Set(try await Movie.query(on: db).all().map(\.jellyfinId))
        let done = Dictionary(uniqueKeysWithValues: try await FilmSymbol.query(on: db).all().map { ($0.id ?? "", $0) })
        return try await MovieEnrichment.query(on: db).all().compactMap { film in
            guard library.contains(film.jellyfinId), let json = film.identityJson, let name = try? JSONDecoder().decode(Name.self, from: Data(json.utf8)) else { return nil }
            let asked = name.title + (name.year.map { " (\($0))" } ?? "")
            if let row = done[film.jellyfinId], row.film == asked, row.symbolVersion == SymbolPicker.version { return nil }
            // How it starts is enough; how it ends is better not known.
            let about = Self.start(of: film.overviewText, 300) + " | " + Self.start(of: film.plotText ?? film.leadText, 700)
            return SymbolQuestion(id: film.jellyfinId, name: asked, about: about)
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    private static func start(of text: String?, _ length: Int) -> String {
        String((text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(length))
    }
}
