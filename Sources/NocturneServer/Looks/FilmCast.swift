import Crypto
import FluentKit
import Foundation

/// Somebody who plays in a film, as Jellyfin has them now.
struct CastMember: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let part: String?
    /// Jellyfin's tag of their picture. Nil when there is none.
    let portrait: String?

    /// The same one for the same people in the same order with the same pictures.
    static func digest(_ cast: [CastMember]) throws -> String { ClientPictures.tag(Data(try LibraryItem.json(cast).utf8)) }
}

/// The people of an item as Jellyfin writes them.
struct CastDto: Decodable {
    struct Person: Decodable { let Id: String?; let Name: String?; let Role: String?; let `Type`: String?; let PrimaryImageTag: String? }
    let Id: String
    let People: [Person]?

    /// Everybody once, in Jellyfin's order. Who wrote or directed it isn't on the screen.
    var cast: [CastMember] {
        var seen: Set<String> = []
        return (People ?? []).compactMap { person in
            guard let id = person.Id.map(jellyfinId), let name = person.Name, ["Actor", "GuestStar"].contains(person.`Type`), seen.insert(id).inserted else { return nil }
            return CastMember(id: id, name: name, part: person.Role.flatMap { $0.isEmpty ? nil : $0 }, portrait: person.PrimaryImageTag)
        }
    }
}

/// Small letters, no dashes.
func jellyfinId(_ id: String) -> String { id.lowercased().replacingOccurrences(of: "-", with: "") }

/// What the looker found in somebody's picture, so that each one is looked at once and not for every film.
final class Portrait: Model, @unchecked Sendable {
    static let schema = "portraits"

    @ID(custom: "person_id", generatedBy: .user) var id: String?
    /// Jellyfin's tag of the picture.
    @Field(key: "tag") var tag: String
    /// 128 numbers. Nil when there is no face in it.
    @OptionalField(key: "numbers") var numbers: Data?

    init() {}

    init(_ id: String, tag: String, numbers: Data?) {
        self.id = id
        self.tag = tag
        self.numbers = numbers
    }
}

struct CreatePortraits: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(Portrait.schema)
            .field("person_id", .string, .identifier(auto: false))
            .field("tag", .string, .required)
            .field("numbers", .data)
            .create()
        try await database.schema(Look.schema).field("known", .data).update()
    }

    func revert(on database: Database) async throws {
        try await database.schema(Look.schema).deleteField("known").update()
        try await database.schema(Portrait.schema).delete()
    }
}
