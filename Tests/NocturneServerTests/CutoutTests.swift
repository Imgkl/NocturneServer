import FluentKit
import Foundation
import Hummingbird
import HummingbirdFluent
import Testing

@testable import NocturneServer

@Suite struct CutoutTests {
    private func film(_ id: String, picture: String?, on fluent: Fluent) async throws {
        let movie = Movie(jellyfinId: id)
        (movie.backdropTag, movie.inSeries) = (picture, true)
        try await movie.save(on: fluent.db())
    }

    private func cutout(_ id: String, picture: String, tag: String?, on fluent: Fluent) async throws {
        let row = FilmCutout(jellyfinId: id)
        (row.picture, row.tag, row.middle, row.face, row.stencil, row.maker) = (picture, tag, 0.5, 0.1, tag == nil ? "" : "AAAA", "test")
        try await row.create(on: fluent.db())
    }

    private func withFolder<T>(_ body: (CutoutFiles) async throws -> T) async throws -> T {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cutouts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try await body(CutoutFiles(folder: folder))
    }

    @Test func onlyTheCurrentAddressHasAFile() async throws {
        try await withTestFluent { fluent in
            try await withFolder { files in
                let db = fluent.db(), data = Data("RIFFwebp".utf8)
                try await film("a", picture: "p1", on: fluent)
                try await film("nobody", picture: "p1", on: fluent)
                try await cutout("a", picture: "p1", tag: "t2", on: fluent)
                try await cutout("nobody", picture: "p1", tag: nil, on: fluent)
                try data.write(to: files.url("a", "t2"))
                try data.write(to: files.url("a", "t1"))

                let answer = try await files.response("a", tag: "t2", on: db)
                #expect(answer.status == .ok)
                #expect(answer.headers[.contentType] == "image/webp")
                #expect(answer.headers[.cacheControl] == "public, max-age=31536000, immutable")
                #expect(try await files.file("a", tag: "t2", on: db) == data)

                func isMissing(_ id: String, _ tag: String?) async throws -> Bool {
                    let answer = try await files.response(id, tag: tag, on: db)
                    return answer.status == .notFound && answer.headers[.cacheControl] == "no-store"
                }
                // An app would keep these for a year.
                for (id, tag) in [("a", "t1"), ("a", nil), ("a", ""), ("nobody", ""), ("nobody", "t2"), ("unknown", "t2"), ("../a", "t2")] as [(String, String?)] {
                    #expect(try await isMissing(id, tag), "\(id) \(tag ?? "-")")
                }

                let movie = try #require(try await Movie.query(on: db).filter(\.$jellyfinId == "a").first())
                // Jellyfin has another picture, the film left its series: the cut-out belongs to nothing any more.
                for (picture, inSeries) in [("p2", true), (nil, true), ("p1", false)] as [(String?, Bool)] {
                    (movie.backdropTag, movie.inSeries) = (picture, inSeries)
                    try await movie.save(on: db)
                    #expect(try await isMissing("a", "t2"))
                }
                (movie.backdropTag, movie.inSeries) = ("p1", true)
                try await movie.save(on: db)
                #expect(try await isMissing("a", "t2") == false)
                // The row is there, the file is not.
                try FileManager.default.removeItem(at: files.url("a", "t2"))
                #expect(try await isMissing("a", "t2"))
            }
        }
    }

    @Test func jellyfinSendsTheTagOfTheWidePicture() throws {
        let items = try JSONDecoder().decode(JellyfinItemsResponse.self, from: Data(#"{"Items":[{"Id":"a","BackdropImageTags":["p1","p2"]},{"Id":"b","BackdropImageTags":[]},{"Id":"c"}]}"#.utf8)).items
        #expect(items?.map { $0.backdropImageTags?.first } == ["p1", nil, nil])
    }
}
