import FluentKit
import Foundation

/// What `LooksJob` is doing. It says so itself: from what is missing nobody can tell whether something is being done.
struct Doing: Encodable, Equatable, Sendable {
    /// `idle`: nothing is left to do for now.
    enum State: String, Encodable { case starting, working, waiting, idle }
    /// Somebody watches, a film is paused, Jellyfin doesn't say, the looker isn't there, the looker has no room, something else went wrong.
    enum Why: String, Encodable { case playing, paused, jellyfin, looker, busy, trouble }
    struct Work: Encodable, Equatable, Sendable {
        enum Part: String, Encodable {
            case pictures, film, previews, people
            /// Who plays in everything, compared with what was learned.
            case casts

            init(_ parts: [Look.Part]) {
                self = switch parts {
                case [.film]: .film
                case [.keys]: .previews
                case [.people]: .people
                default: .pictures
                }
            }
        }
        let id: String?
        let kind: Seen.Kind?
        let part: Part
    }

    let state: State, work: Work?, why: Why?
    /// When a film that was left paused no longer counts.
    let until: Date?
    let since: Date

    init(_ state: State, work: Work? = nil, why: Why? = nil, until: Date? = nil, since: Date) {
        (self.state, self.work, self.why, self.until, self.since) = (state, work, why, until, since)
    }
}

/// Thrown when something has to wait. Nothing is wrong with the picture or the film.
struct NotNow: Error { let why: Doing.Why; var until: Date? }

/// How far it is, for films or for episodes. Only those that have a file.
struct LooksCount: Encodable, Equatable, Sendable {
    struct Part: Encodable, Equatable, Sendable {
        var ready = 0
        /// The job takes them by itself as soon as it can.
        var inLine = 0
        /// Failed, and tried again at a later time.
        var later = 0
        /// Gone through, but there is nothing to show.
        var none = 0
    }
    var total = 0, people = Part(), previews = Part()

    /// By the same rules as the job.
    mutating func add(_ id: String, _ seen: Seen, _ done: LooksJob.Done, isAllowed: Bool) throws {
        total += 1
        func isLater(_ part: Look.Part) -> Bool { done.look(id, seen, part).map { $0.foundJson == nil && ($0.againAt ?? .distantPast) > done.now } ?? false }
        let keys = try done.look(id, seen, .keys)?.found(ClientPictures.Keys.self), isInLine = isAllowed && done.possible.contains(.keys)
        if let keys { if keys.strip != nil { previews.ready += 1 } else { previews.none += 1 } } else if isLater(.keys) { previews.later += 1 } else if isInLine { previews.inLine += 1 }
        // Without the faces from the film nobody can be named.
        if done.look(id, seen, .people)?.foundJson != nil { people.ready += 1 } else if isLater(.people) || (keys == nil && isLater(.keys)) { people.later += 1 } else if isInLine && done.possible.contains(.people) { people.inLine += 1 }
    }
}

/// `admin/looks/status`: what is being done to the films, and how much of it is ready.
struct LooksStatus: Encodable, Sendable {
    /// Nil without a looker.
    let doing: Doing?
    /// Whether whole films are gone through at all.
    let isLearning: Bool
    let films: LooksCount
    let episodes: LooksCount
}

extension LooksJob {
    func status() async throws -> LooksStatus {
        let count = try await count()
        return LooksStatus(doing: doing, isLearning: learning != .off, films: count.films, episodes: count.episodes)
    }

    /// Counted again after something changed, and once a minute for what is due again by then.
    private func count() async throws -> (films: LooksCount, episodes: LooksCount) {
        if let counted, counted.changes == changes, (0..<60).contains(now().timeIntervalSince(counted.at)) { return (counted.films, counted.episodes) }
        let before = changes, at = now(), done = try await done(possible ?? Set(Look.Part.allCases))
        var films = LooksCount(), episodes = LooksCount()
        for (id, seen) in try await LibraryItem.all(on: fluent.db()) where seen.origin(of: .keys) != nil {
            if seen.kind == .movie { try films.add(id, seen, done, isAllowed: learning.allows(id, seen)) } else { try episodes.add(id, seen, done, isAllowed: learning.allows(id, seen)) }
        }
        counted = (before, at, films, episodes)
        return (films, episodes)
    }
}
