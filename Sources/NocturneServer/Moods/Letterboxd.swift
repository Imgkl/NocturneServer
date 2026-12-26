import AsyncHTTPClient
import Foundation
import Hummingbird

/// What the owner thinks of films, in their own ratings and words, from their public Letterboxd
/// feed. The feed only holds the latest few, so what was seen before is kept.
struct Letterboxd: Sendable {
    struct Entry: Codable, Sendable, Equatable {
        let id: String
        /// A film, or the name of a list.
        let title: String
        var year: Int? = nil
        /// Out of 5.
        var rating: Double? = nil
        var words = ""
        /// The films of a list, in its order.
        var films: [String] = []
    }
    struct Taste: Codable, Sendable, Equatable {
        var user: String
        /// Newest first.
        var entries: [Entry]
        var checkedAt: Date
    }

    static let setting = "taste.letterboxd"
    static let keep = 150, wordLimit = 280
    static let maxAge: TimeInterval = 12 * 60 * 60

    let outbound: OutboundClient
    let settings: SettingsStore

    static func saved(in settings: SettingsStore) async throws -> Taste? {
        guard let raw = try await settings.get(setting), !raw.isEmpty else { return nil }
        return try? JSONDecoder().decode(Taste.self, from: Data(raw.utf8))
    }

    /// Follows a profile, given as a name or a link to it. Nothing stops following.
    func follow(_ text: String) async throws -> Taste? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            try await settings.set(Self.setting, nil)
            return nil
        }
        guard let user = Self.user(text) else { throw HTTPError(.badRequest, message: "That isn’t a Letterboxd name") }
        let old = try await Self.saved(in: settings)
        return try await fetch(user, keeping: old?.user == user ? old?.entries ?? [] : [])
    }

    /// Looks for new ratings now and then. What is already known stays when the feed can't be read.
    func refresh() async {
        guard let old = try? await Self.saved(in: settings), Date().timeIntervalSince(old.checkedAt) > Self.maxAge else { return }
        _ = try? await fetch(old.user, keeping: old.entries)
    }

    private func fetch(_ user: String, keeping old: [Entry]) async throws -> Taste {
        var request = HTTPClientRequest(url: "https://letterboxd.com/\(user)/rss/")
        request.headers.add(name: "User-Agent", value: "NocturneServer")
        let feed: OutboundResponse
        do {
            feed = try await outbound.send(provider: "letterboxd", endpoint: "/rss", request: request, timeout: .seconds(20))
        } catch OutboundError.http(_, 404, _) {
            throw HTTPError(.badRequest, message: "Letterboxd has no one called \(user)")
        } catch {
            throw HTTPError(.badGateway, message: "Letterboxd didn’t answer. Try again in a while.")
        }
        let new = Self.entries(feed.bodyText), seen = Set(new.map(\.id))
        let taste = Taste(user: user, entries: Array((new + old.filter { !seen.contains($0.id) }).prefix(Self.keep)), checkedAt: Date())
        try await settings.set(Self.setting, String(decoding: try JSONEncoder().encode(taste), as: UTF8.self))
        return taste
    }

    // MARK: Reading

    static func user(_ text: String) -> String? {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let site = name.range(of: "letterboxd.com/") { name = String(name[site.upperBound...].prefix { $0 != "/" && $0 != "?" }) }
        if name.hasPrefix("@") { name.removeFirst() }
        return name.wholeMatch(of: /[a-z0-9_]{1,40}/) == nil ? nil : name
    }

    static func entries(_ feed: String) -> [Entry] {
        feed.components(separatedBy: "<item>").dropFirst().compactMap { item in
            func tag(_ name: String) -> String? {
                guard let open = item.range(of: "<\(name)[^>]*>", options: .regularExpression),
                      let close = item.range(of: "</\(name)>", range: open.upperBound..<item.endIndex) else { return nil }
                return String(item[open.upperBound..<close.lowerBound])
            }
            guard let id = tag("guid") else { return nil }
            var body = (tag("description") ?? "").replacingOccurrences(of: "<![CDATA[", with: "").replacingOccurrences(of: "]]>", with: "")
            if let film = tag("letterboxd:filmTitle") {
                var words = plain(body)
                // Without a review the feed only says when it was watched.
                if words.hasPrefix("Watched on ") { words = "" }
                return Entry(id: id, title: plain(film), year: tag("letterboxd:filmYear").flatMap { Int($0) }, rating: tag("letterboxd:memberRating").flatMap { Double($0) }, words: String(words.prefix(wordLimit)))
            }
            guard id.contains("list"), let title = tag("title") else { return nil }
            var films: [String] = []
            while let open = body.range(of: "<li>"), let close = body.range(of: "</li>", range: open.upperBound..<body.endIndex) {
                // What follows the name is the owner's note on it.
                films.append(plain(String(body[open.upperBound..<close.lowerBound])))
                body.removeSubrange(open.lowerBound..<close.upperBound)
            }
            return films.isEmpty ? nil : Entry(id: id, title: plain(title), films: films.map { String($0.prefix(wordLimit)) })
        }
    }

    private static func plain(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        text.replace(/&#(x?)([0-9a-fA-F]+);/) { match in
            UInt32(match.2, radix: match.1.isEmpty ? 10 : 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? ""
        }
        for (name, sign) in [("&quot;", "\""), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] { text = text.replacingOccurrences(of: name, with: sign) }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

extension Letterboxd.Taste {
    /// For the AI, when films are chosen for this person.
    var lines: String {
        entries.map { entry in
            if !entry.films.isEmpty { return "- their list \"\(entry.title)\": \(entry.films.joined(separator: "; "))" }
            let film = entry.year.map { "\(entry.title) (\($0))" } ?? entry.title
            let rating = entry.rating.map { " \($0.formatted(.number.precision(.fractionLength(0...1))))/5" } ?? ""
            return "- \(film)\(rating)" + (entry.words.isEmpty ? "" : ": \"\(entry.words)\"")
        }.joined(separator: "\n")
    }
}
