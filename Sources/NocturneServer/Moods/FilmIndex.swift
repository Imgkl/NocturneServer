import Foundation

/// A film as the AI sees it: one line.
struct FilmLine: Sendable, Equatable {
    let id: String
    let title: String
    let year: Int?
    let note: String
    /// Enough of the note to recall the film, for when hundreds are compared at once.
    var brief = ""

    var name: String { year.map { "\(title) (\($0))" } ?? title }
}

/// Short codes for the films in one request. The AI sometimes copies the code of the line next to
/// the film it means, so a code only counts when the title agrees with it.
struct FilmIndex: Sendable {
    let lines: String
    private let length: Int
    private let byCode: [String: FilmLine]
    private let byTitle: [String: [FilmLine]]

    init(_ films: [FilmLine]) {
        let films = films.sorted { ($0.title, $0.id) < ($1.title, $1.id) }
        var length = 8
        while length < 32, Set(films.map { $0.id.prefix(length) }).count < films.count { length += 4 }
        self.length = length
        lines = films.map { "\($0.id.prefix(length)) | \($0.name) | \($0.note)" }.joined(separator: "\n")
        byCode = Dictionary(films.map { (String($0.id.prefix(length)), $0) }, uniquingKeysWith: { first, _ in first })
        byTitle = Dictionary(grouping: films.flatMap { film in Set([Self.plain(film.title), Self.plain(film.name)]).map { ($0, film) } }, by: \.0).mapValues { $0.map(\.1) }
    }

    func code(_ film: FilmLine) -> String { String(film.id.prefix(length)) }

    func resolve(code: String, title: String) -> String? {
        if let film = byCode[code], Self.same(film.title, title) || Self.same(film.name, title) { return film.id }
        let named = byTitle[Self.plain(title)] ?? []
        return named.count == 1 ? named[0].id : nil
    }

    static func same(_ a: String, _ b: String) -> Bool { plain(a) == plain(b) }
    /// Letters and digits only. A title without any (a symbol) is compared as it is.
    private static func plain(_ s: String) -> String {
        let kept = s.lowercased().filter { $0.isLetter || $0.isNumber }
        return kept.isEmpty ? s : kept
    }
}
