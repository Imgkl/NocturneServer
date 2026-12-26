import FluentKit
import Foundation

/// A short note on what a film is like to watch. The moods are read from these instead of the
/// catalogue overview, which is often vague or describes a different kind of film.
final class FilmNote: Model, @unchecked Sendable {
    static let schema = "film_notes"

    @ID(custom: "jellyfin_id", generatedBy: .user) var id: String?
    /// What the whole film feels like.
    @Field(key: "feel") var feel: String
    /// What is only there lightly, and so is no reason to pick the film.
    @Field(key: "touches") var touches: String
    /// How audiences and critics regard it.
    @Field(key: "standing") var standing: String
    @Field(key: "known") var known: String
    @Field(key: "model") var model: String
    /// The text the note was written from; a changed text means a new note.
    @OptionalField(key: "input_hash") var inputHash: String?
    @Field(key: "note_version") var noteVersion: Int
    @OptionalField(key: "written_at") var writtenAt: Date?
    /// When the film was read for its moods; nil means it still has to be.
    @OptionalField(key: "read_at") var readAt: Date?

    init() {}

    init(jellyfinId: String, answer: NoteAnswer, model: String, inputHash: String?) {
        self.id = jellyfinId
        apply(answer, model: model, inputHash: inputHash)
    }

    func apply(_ answer: NoteAnswer, model: String, inputHash: String?) {
        feel = answer.feel
        touches = answer.touches
        standing = answer.standing
        known = answer.known.rawValue
        self.model = model
        self.inputHash = inputHash
        noteVersion = NoteWriter.version
        writtenAt = Date()
    }

    func isCurrent(for inputHash: String?) -> Bool {
        noteVersion == NoteWriter.version && self.inputHash == inputHash
    }
}

struct NoteAnswer: Codable, Sendable, Equatable {
    enum Known: String, Codable, Sendable, CaseIterable {
        /// The model knows the film itself.
        case well
        /// It relied on the text it was given.
        case text
        /// The text was too thin as well. The owner should look at these.
        case guess
    }

    let feel: String
    let touches: String
    let standing: String
    let known: Known
}

struct CreateFilmNotes: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(FilmNote.schema)
            .field("jellyfin_id", .string, .identifier(auto: false))
            .field("feel", .string, .required)
            .field("touches", .string, .required)
            .field("standing", .string, .required)
            .field("known", .string, .required)
            .field("model", .string, .required)
            .field("input_hash", .string)
            .field("note_version", .int, .required)
            .field("written_at", .datetime)
            .create()
    }

    func revert(on database: Database) async throws {
        try await database.schema(FilmNote.schema).delete()
    }
}
