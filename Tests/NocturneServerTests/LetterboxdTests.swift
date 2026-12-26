import Foundation
import Logging
import Testing

@testable import NocturneServer

@Suite struct LetterboxdTests {
    private func film(_ id: String, _ title: String, _ rating: String, _ text: String) -> String {
        """
        <item> <title>\(title), 1999 - x</title> <guid isPermaLink="false">letterboxd-review-\(id)</guid> <letterboxd:filmTitle>\(title)</letterboxd:filmTitle> <letterboxd:filmYear>1999</letterboxd:filmYear> <letterboxd:memberRating>\(rating)</letterboxd:memberRating> <description><![CDATA[ <p><img src="x"/></p> \(text) ]]></description> </item>
        """
    }
    private let list = """
        <item> <title>Best, Ranked.</title> <guid isPermaLink="false">letterboxd-list-9</guid> <description><![CDATA[ <p>Top</p> <ol> <li> <a href="x">Rosemary&#039;s Baby</a> </li> <li> <a href="y">Rope</a> <p>still great</p> </li> </ol> <p>...plus 5 more.</p> ]]></description> </item>
        """

    @Test func readsRatingsWordsAndLists() {
        let entries = Letterboxd.entries("<rss>" + film("1", "Tom &amp; Jerry", "4.5", "<p>So <i>good</i>.</p>") + film("2", "Heat", "3.0", "<p>Watched on Monday May 1, 2026.</p>") + list + "</rss>")
        #expect(entries == [
            .init(id: "letterboxd-review-1", title: "Tom & Jerry", year: 1999, rating: 4.5, words: "So good ."),
            .init(id: "letterboxd-review-2", title: "Heat", year: 1999, rating: 3),
            .init(id: "letterboxd-list-9", title: "Best, Ranked.", films: ["Rosemary's Baby", "Rope still great"]),
        ])
    }

    @Test func takesANameOrALinkAndNothingElse() {
        #expect(Letterboxd.user(" https://letterboxd.com/Some_One/films/ ") == "some_one")
        #expect(Letterboxd.user("@someone") == "someone")
        #expect(Letterboxd.user("me@example.com") == nil)
        #expect(Letterboxd.user("a/../b") == nil)
    }

    @Test func keepsWhatLeftTheFeedUntilAnotherProfileIsFollowed() async throws {
        try await withTestFluent { fluent in
            let settings = SettingsStore(db: fluent.db(), logger: Logger(label: "test"))
            try await settings.ensureTable()
            let transport = FakeTransport([film("1", "A", "4", ""), film("2", "B", "2", ""), film("3", "C", "5", "")].map { .response(status: 200, body: $0) } + [.response(status: 404)])
            let letterboxd = Letterboxd(outbound: OutboundClient(transport: transport, fluent: fluent, logger: Logger(label: "test"), sleeper: { _ in }, jitter: { 0 }), settings: settings)
            _ = try await letterboxd.follow("me")
            #expect(try await letterboxd.follow("me")?.entries.map(\.title) == ["B", "A"])
            // Just checked, so nothing is asked.
            await letterboxd.refresh()
            #expect(transport.requests.count == 2)
            #expect(try await letterboxd.follow("other")?.entries.map(\.title) == ["C"])
            await #expect(throws: (any Error).self) { _ = try await letterboxd.follow("nobody") }
            #expect(try await Letterboxd.saved(in: settings)?.user == "other")
            _ = try await letterboxd.follow(" ")
            #expect(try await Letterboxd.saved(in: settings) == nil)
        }
    }
}
