import FluentKit
import Foundation

/// When the long work on a film may be done: a whole pass over it, for who is in it and for its small pictures.
enum Learning: Equatable, Sendable {
    case off
    /// From one to seven, and at any hour for a film that has just come.
    case night
    /// Only these, at any hour.
    case only(Set<String>)

    /// - Parameter setting: "off", "night", or ids with commas between them.
    init(_ setting: String?) {
        switch setting?.trimmingCharacters(in: .whitespaces).lowercased() {
        case nil, "", "off": self = .off
        case "night": self = .night
        case let ids?: self = .only(Set(ids.split(separator: ",").map { jellyfinId($0.trimmingCharacters(in: .whitespaces)) }))
        }
    }

    static func isNight(_ now: Date, _ calendar: Calendar) -> Bool { (1..<7).contains(calendar.component(.hour, from: now)) }

    func allows(_ id: String, _ seen: Seen, at now: Date, calendar: Calendar = .current) -> Bool {
        guard seen.origin(of: .keys) != nil else { return false }
        switch self {
        case .off: return false
        case .only(let ids): return ids.contains(id)
        case .night: return Self.isNight(now, calendar) || Self.isNew(seen, at: now)
        }
    }

    /// Came in the last seven days.
    static func isNew(_ seen: Seen, at now: Date) -> Bool {
        (try? Date(seen.added.prefix(19) + "Z", strategy: .iso8601)).map { now.timeIntervalSince($0) < 7 * 24 * 3600 } ?? false
    }
}

/// `clients/people/{id}`: who is in a film, and when.
struct FilmPeople: Codable, Equatable {
    struct Person: Codable, Equatable {
        let id: String
        let name: String
        let part: String?
        let portrait: String
        /// Seconds from, to.
        let seen: [[Double]]
    }
    let people: [Person]
}

extension LooksJob {
    /// The quick part first, then what is new, what somebody has begun, the other films, the other episodes. Of each the newest first.
    func toLearn(_ items: [(key: String, value: Seen)], _ done: Done) async -> [Work] {
        guard learning != .off else { return [] }
        let allowed = items.filter { learning.allows($0.key, $0.value, at: done.now) }
        let people = allowed.filter { id, seen in done.look(id, seen, .keys)?.foundJson != nil && (done.isDue(id, seen, .people) || recast.contains(id)) }
        // Where the black bars are has to be known, or that it can't be known.
        let keys = allowed.filter { id, seen in done.look(id, seen, .film) != nil && done.isDue(id, seen, .keys) }
        // Not knowing what was begun only changes the order.
        let begun = keys.isEmpty ? [] : (try? await source().begun()) ?? []
        let places = Dictionary(grouping: keys) { id, seen in
            if Learning.isNew(seen, at: done.now) { return 0 }
            return begun.contains(id) ? 1 : seen.kind == .movie ? 2 : 3
        }
        return people.map { Work(id: $0.key, parts: [.people]) } + (0...3).flatMap { places[$0] ?? [] }.map { Work(id: $0.key, parts: [.keys]) }
    }

    /// One pass over the film.
    func keys(_ work: Work, _ seen: Seen) async throws {
        guard let file = seen.file else { return }
        let looker = looker, began = ContinuousClock.now
        let area = try await ClientPictures.look(work.id, .film, on: fluent.db())?.found(ClientPictures.Film.self)?.area
        let found = try await whileNobodyWatches { try await looker.keys(file, area: area) }
        guard found.isSensible else { throw LookerError.cannot("no sensible answer") }
        logger.info("[\(work.id)] \(found.strip?.times.count ?? 0) small pictures and the faces in \(minutes(since: began)) min")
        guard try await isStillThere(work, seen) else { return }
        let list = try found.strip.map { Data(try LibraryItem.json($0).utf8) }, strip = list.map { FilmFiles.tag($0, found.sheets) }
        // The files first, then what says that they are there.
        let faces = try files.write(faces: found.faces, work.id)
        if let strip { try files.write(sheets: found.sheets, work.id, strip) }
        try await save(work.id, .keys, seen, ClientPictures.Keys(faces: faces, strip: strip), line: list)
    }

    /// Gives the faces their names. For that the film isn't needed again.
    func people(_ work: Work, _ seen: Seen) async throws {
        let id = work.id, source = source(), looker = looker, began = ContinuousClock.now
        guard let keys = try await ClientPictures.look(id, .keys, on: fluent.db()), let faces = try keys.found(ClientPictures.Keys.self).flatMap({ files.readFaces(id, $0.faces) }) else {
            logger.warning("[\(id)] the faces are gone, so the film is gone through again")
            try await Look.find(Look.key(id, .keys), on: fluent.db())?.delete(on: fluent.db())
            return
        }
        let cast = try await source.cast(of: [id])[id] ?? []
        let known = Dictionary(uniqueKeysWithValues: try await Portrait.query(on: fluent.db()).filter(\.$id ~~ cast.map(\.id)).all().map { ($0.id ?? "", $0) })
        var asked: [Findings.Face] = []
        for person in cast {
            guard let tag = person.portrait else { continue }
            if let portrait = known[person.id], portrait.tag == tag {
                if let numbers = portrait.numbers { asked.append(.init(id: person.id, numbers: numbers, picture: nil)) }
            } else if let picture = try await source.portrait(of: person.id) {
                asked.append(.init(id: person.id, numbers: nil, picture: picture))
            }
        }
        let question = asked
        let found = try await whileNobodyWatches { try await looker.people(faces: faces, cast: question) }
        guard found.isSensible else { throw LookerError.cannot("no sensible answer") }
        // Jellyfin gives the pictures it has now. Are they still those the tags belong to, and is the cast the same?
        guard try await isStillThere(work, seen) else { return }
        guard try await source.cast(of: [id])[id] ?? [] == cast else {
            logger.info("[\(id)] another cast meanwhile, thrown away")
            return
        }
        for person in cast {
            guard let tag = person.portrait, let numbers = found.numbers[person.id] else { continue }
            let portrait = known[person.id] ?? Portrait(person.id, tag: tag, numbers: nil)
            (portrait.tag, portrait.numbers) = (tag, numbers)
            try await portrait.save(on: fluent.db())
        }
        let people = FilmPeople(people: cast.compactMap { person in
            guard let portrait = person.portrait, let spans = found.seen[person.id] else { return nil }
            return .init(id: person.id, name: person.name, part: person.part, portrait: portrait, seen: spans)
        })
        let answer = Data(try LibraryItem.json(people).utf8)
        try await save(id, .people, seen, ClientPictures.People(people: ClientPictures.tag(answer), cast: try CastMember.digest(cast)), line: answer, known: found.known)
        recast.remove(id)
        logger.info("[\(id)] \(people.people.filter { !$0.seen.isEmpty }.count) of \(people.people.count) people found in \(minutes(since: began)) min")
    }

    /// Jellyfin says nothing when somebody gets a picture or another part. So once a night everybody is compared.
    func compareCasts() async throws {
        let only: [String]? = if case .only(let ids) = learning { ids.sorted() } else { nil }
        // Should it fail, once more in an hour.
        castsCompared = now().addingTimeInterval(-19 * 3600)
        let casts = try await source().cast(of: only), db = fluent.db()
        castsCompared = now()
        for look in try await Look.query(on: db).field(\.$id).field(\.$foundJson).filter(\.$id ~= " \(Look.Part.people.rawValue)").all() {
            guard let id = look.id?.split(separator: " ").first.map(String.init), let cast = casts[id], let made = try look.found(ClientPictures.People.self) else { continue }
            if made.cast != (try CastMember.digest(cast)) { recast.insert(id) }
        }
        if only == nil {
            let known = try await Portrait.query(on: db).field(\.$id).all().compactMap(\.id), needed = Set(casts.values.joined().map(\.id)), gone = known.filter { !needed.contains($0) }
            if MovieService.plausibleRemoval(gone: gone.count, of: known.count) { for id in gone { try await Portrait.find(id, on: db)?.delete(on: db) } }
        }
    }

    /// What was learned about a film goes with the film, and what an older copy of it left goes with the newer one.
    func sweep() async throws {
        let db = fluent.db(), items = try await LibraryItem.query(on: db).field(\.$id).all().compactMap(\.id)
        guard !items.isEmpty else { return }
        let there = Set(items)
        var keep: Set<String> = []
        for part in [Look.Part.keys, .people] {
            for look in try await Look.query(on: db).field(\.$id).field(\.$foundJson).filter(\.$id ~= " \(part.rawValue)").all() {
                guard let id = look.id?.split(separator: " ").first.map(String.init) else { continue }
                guard there.contains(id) else {
                    try await Look.find(look.id, on: db)?.delete(on: db)
                    continue
                }
                if part == .keys, let keys = try look.found(ClientPictures.Keys.self) { keep.formUnion(["\(id)-\(keys.faces)", "\(id)-\(keys.strip ?? "")"]) }
            }
        }
        try files.sweep(keep: keep)
    }

    func minutes(since began: ContinuousClock.Instant) -> String { String(format: "%.1f", began.duration(to: .now) / .seconds(60)) }
}
