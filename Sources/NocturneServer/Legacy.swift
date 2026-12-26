import FluentKit
import Foundation

// The tables moods used to live in. Only migrations read them, to carry over what the owner did by
// hand; nothing writes them any more.

final class Tag: Model, @unchecked Sendable {
    static let schema = "tags"

    @ID(key: .id) var id: UUID?
    @Field(key: "slug") var slug: String
    @Field(key: "title") var title: String
    @Field(key: "description") var description: String
    @Field(key: "usage_count") var usageCount: Int

    init() {}

    init(slug: String, title: String, description: String) {
        self.slug = slug
        self.title = title
        self.description = description
        self.usageCount = 0
    }
}

final class MovieTag: Model, @unchecked Sendable {
    static let schema = "movie_tags"

    @ID(key: .id) var id: UUID?
    @Parent(key: "movie_id") var movie: Movie
    @Parent(key: "tag_id") var tag: Tag
    @Field(key: "added_by_auto_tag") var addedByAutoTag: Bool
    /// `user` for a tag the owner placed by hand.
    @Field(key: "label_source") var labelSource: String

    init() {}

    init(movieId: UUID, tagId: UUID, labelSource: String) {
        self.$movie.id = movieId
        self.$tag.id = tagId
        self.labelSource = labelSource
        self.addedByAutoTag = labelSource == "auto"
    }
}

final class TagSuggestion: Model, @unchecked Sendable {
    static let schema = "tag_suggestions"

    struct Item: Codable {
        let slug: String
        let kind: String
    }

    @ID(key: .id) var id: UUID?
    @Field(key: "jellyfin_id") var jellyfinId: String
    @Field(key: "suggested_tags") var suggestedTags: [String]
    @Field(key: "confidence") var confidence: Double
    @Field(key: "status") var status: String
    @Field(key: "kind") var kind: String
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @OptionalField(key: "resolved_at") var resolvedAt: Date?
    @OptionalField(key: "resolved_by") var resolvedBy: String?
    @OptionalField(key: "items_json") var itemsJson: String?

    init() {}

    init(jellyfinId: String, status: String, kind: String, itemsJson: String? = nil) {
        self.jellyfinId = jellyfinId
        self.suggestedTags = []
        self.confidence = 0
        self.status = status
        self.kind = kind
        self.itemsJson = itemsJson
    }

    func items() throws -> [Item] {
        guard let itemsJson else { return [] }
        return try JSONDecoder().decode([Item].self, from: Data(itemsJson.utf8))
    }
}

/// Who resolved a suggestion row: `auto` when the old tagger approved it as it was created.
enum ResolvedBy {
    static func infer(status: String, createdAt: Date?, resolvedAt: Date?) -> String? {
        switch status {
        case "approved":
            if let createdAt, let resolvedAt, resolvedAt.timeIntervalSince(createdAt) < 2 { return "auto" }
            return "user"
        case "rejected": return "user"
        default: return nil
        }
    }
}
