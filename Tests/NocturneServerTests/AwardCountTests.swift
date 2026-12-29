import Foundation
import HummingbirdFluent
import Testing

@testable import NocturneServer

@Suite struct AwardCountTests {
    private func counts(_ tally: AwardTally) -> [String: [Int]] {
        Dictionary(uniqueKeysWithValues: AwardBody.allCases.compactMap { body in tally[body].map { (body.rawValue, [$0.won, $0.nominated]) } })
    }

    // MARK: Which award

    @Test func awardsAreToldApart() {
        let same: [String: AwardBody] = [
            "[[97th Academy Awards]]": .oscars, "Academy Award for Best Picture": .oscars, "Palme d'Or": .cannes, "2019 Cannes Film Festival": .cannes,
            "Volpi Cup for Best Actor": .venice, "Silver Bear for Best Director": .berlin, "Toronto International Film Festival People's Choice Award": .tiff,
            "Golden Globe Award for Best Director": .goldenGlobes, "British Academy Film Awards": .bafta, "69th National Film Awards": .nationalFilmAwards,
            "Filmfare Awards South": .filmfare, "Sundance Film Festival": .sundance,
        ]
        for (text, body) in same { #expect(AwardBody(in: text) == body, "\(text)") }
        for text in [
            "Toronto Film Critics Association", "Academy of Science Fiction, Fantasy and Horror Films", "International Indian Film Academy Awards", "Student Academy Awards",
            "National Film Awards UK", "National Board of Review", "Australian Academy of Cinema", "British Academy Television Awards", "Oscar Isaac", "Tokyo International Film Festival",
        ] { #expect(AwardBody(in: text) == nil, "\(text)") }
    }

    // MARK: Tables

    @Test func cellsThatSpanRowsCountInEach() {
        let tally = AwardTable.tally("""
            == Accolades ==
            {| class="wikitable sortable"
            ! Award !! Date !! Category !! Recipient(s) !! Result !! {{abbr|Ref.|Reference}}
            |-
            ! scope="row" rowspan="4" | [[Academy Awards]]
            | rowspan="4" | {{dts|2 March 2014}}<ref name="a">{{cite web|title=Nominees | Winners}}</ref>
            | [[Academy Award for Best Picture|Best Picture]]
            | Somebody || {{nom}} || rowspan="4" | <ref name="b" />
            |-
            | Best Director || Somebody || {{won}}
            |-
            | Best Sound || Two people || rowspan="2" {{won}}
            |-
            | Best Editing || Somebody
            |-
            | [[Golden Globe Awards|Globes]] || 2014 || Best Film <!-- | {{won}} --> || ''A Film'' || style="background:#fdd" | Nominated ||
            |}
            """)
        #expect(counts(tally) == ["Oscars": [3, 1], "Golden Globes": [0, 1]])
    }

    @Test func aSummaryAndASharedAwardAreNotCountedTwice() {
        let tally = AwardTable.tally("""
            {| class="infobox"
            ! Award !! Won !! Nominated
            |-
            | [[Academy Awards]] || {{won|2}} || {{nom|5}}
            |}
            {| class="wikitable"
            ! Award !! Category !! Recipient !! Result
            |-
            | rowspan="3" | Academy Awards || rowspan="2" | Best Sound || One || rowspan="2" {{won}}
            |-
            | Two
            |-
            | Best Actor || Three || {{nominated}}
            |}
            """)
        #expect(counts(tally) == ["Oscars": [1, 1]])
    }

    @Test func someoneCalledOscarIsNoOscar() {
        let tally = AwardTable.tally("""
            {|
            ! Award !! Category !! Recipient !! Result
            |-
            | Critics' Circle || Best Actor || Oscar Award Somebody || {{won}}
            |}
            """)
        #expect(tally.isEmpty)
    }

    @Test func aTableWithoutResultsListsWhatWasWon() {
        let table = """
            {| class="wikitable"
            ! Event !! Category !! Recipient
            |-
            | rowspan="2" | [[52nd National Film Awards]] || [[National Film Award for Best Lyrics|Best Lyrics]] || One
            |-
            | Best Editing || Two
            |}
            """
        #expect(counts(AwardTable.tally(table)) == ["National Film Awards": [2, 0]])
        #expect(AwardTable.tally(table.replacingOccurrences(of: "Recipient", with: "Nominee")).isEmpty)
    }

    // MARK: Lists

    @Test func listsAreReadUnderTheirAward() {
        let tally = AwardTable.tally("""
            The film won the [[Golden Lion]] in this line, which is not in a section about awards.
            == Reception ==
            * [[Golden Globe Award for Best Director]] – won
            == Awards ==
            ;[[National Film Awards]]
            * [[National Film Award for Best Editing|Best Editing]] – Somebody
            * Best Lyrics – Somebody
            ;[[Berlin International Film Festival]]
            * Golden Bear (nominated)
            * Special Jury Award (won)
            ;Some Other Prize
            * Best Film (won)
            === More ===
            * Best Film at the [[Cannes Film Festival]], no word on the outcome
            """)
        #expect(counts(tally) == ["National Film Awards": [2, 0], "Berlin": [1, 1]])
    }

    // MARK: Lists of their own

    @Test func theListPageIsFoundWhenItIsAboutTheFilm() throws {
        let own = try #require(AwardTable.listPage(in: "{{main|List of accolades received by A Film{{!}}Accolades}}", film: "A Film (2001 film)"))
        #expect(own.page == "List of accolades received by A Film")
        #expect(AwardTable.listPage(in: "{{Main|List of awards and nominations received by Some Director}}", film: "A Film") == nil)
        #expect(AwardTable.listPage(in: "{{Main|Production of A Film}}", film: "A Film") == nil)
        let shared = try #require(AwardTable.listPage(in: "{{See also|List of accolades received by the Saga film series#The Return}}", film: "Saga: The Return"))
        #expect(shared.section == "The Return")
        #expect(AwardTable.isSeries(shared.page))
    }

    @Test func onlyTheFilmsOwnSectionOfASharedListCounts() throws {
        func part(_ title: String, _ result: String) -> String {
            "==''\(title)''==\n===Table===\n{|\n! Award !! Category !! Result\n|-\n| BAFTA Awards || Best Film || {{\(result)}}\n|}\n"
        }
        let page = "Intro\n" + part("The Beginning", "won") + part("The Return", "nom") + "==See also==\n"
        let section = try #require(AwardTable.section(for: "Saga: The Return", hint: nil, in: page))
        #expect(section == "The Return")
        #expect(counts(AwardTable.tally(page, section: section)) == ["BAFTA": [0, 1]])
        #expect(AwardTable.section(for: "Another Film", hint: nil, in: page) == nil)
    }

    // MARK: Sources together

    @Test func thePageGoesFirstAndOmdbSettlesTheOscars() {
        var page = AwardTally()
        page.add(.oscars, won: true)
        page.add(.oscars, won: true)
        page.add(.oscars, won: false)
        page.add(.cannes, won: false)
        let wikidata = [
            Award(name: "Palme d'Or", kind: .won, year: 2001), Award(name: "Golden Lion", kind: .won, year: 2001), Award(name: "Golden Lion", kind: .nominated, year: 2001),
            Award(name: "Saturn Award", kind: .won, year: 2001),
        ]
        #expect(AwardTally.combined(page: page, wikidata: wikidata, omdb: "Won 1 Oscar. 9 wins total") == [
            AwardCount(name: "Oscars", won: 1, nominated: 1), AwardCount(name: "Cannes", won: 0, nominated: 1), AwardCount(name: "Venice", won: 1, nominated: 0, atLeast: true),
        ])
        #expect(AwardTally.combined(page: AwardTally(), wikidata: [], omdb: "Nominated for 2 BAFTA Awards. 4 wins & 5 nominations total") == [AwardCount(name: "BAFTA", won: 0, nominated: 2)])
        #expect(AwardTally.combined(page: AwardTally(), wikidata: [], omdb: "Won 3 Oscars. 9 wins total") == [AwardCount(name: "Oscars", won: 3, nominated: 0, atLeast: true)])
        #expect(AwardTally.combined(page: AwardTally(), wikidata: [], omdb: "3 wins & 2 nominations total").isEmpty)
    }

    // MARK: The job

    private final class Sources: @unchecked Sendable {
        var pages: [String: String] = [:]
        var summaries: [String: String] = [:]
        var isDown = false
        private(set) var asked: [String] = []
        private(set) var askedOmdb: [String] = []

        func page(_ title: String) throws -> String? {
            asked.append(title)
            if isDown { throw Boom() }
            return pages[title]
        }
        func summary(_ id: String) -> String? {
            askedOmdb.append(id)
            return summaries[id]
        }
    }

    private func add(_ id: String, page: String?, omdb: String? = nil, year: Int = 1990, inLibrary: Bool = true, _ fluent: Fluent) async throws {
        if inLibrary { try await Movie(jellyfinId: id).create(on: fluent.db()) }
        let row = MovieEnrichment(jellyfinId: id)
        row.imdbId = "tt-\(id)"
        row.wikiSite = page.map { _ in "enwiki" }
        row.wikiTitle = page
        row.omdbAwards = omdb
        row.identityJson = #"{"title": "\#(id)", "year": \#(year), "genres": [], "cast": []}"#
        try await row.create(on: fluent.db())
    }

    @Test func filmsAreCountedOnceAndAgainLater() async throws {
        try await withTestFluent { fluent in
            let sources = Sources(), clock = LockedDate(Date(timeIntervalSince1970: 1_790_000_000))
            let job = AwardsJob(fluent: fluent, source: { try sources.page($0) }, summary: { sources.summary($0) }, now: { clock.value })
            sources.pages["Old"] = "{{main|List of accolades received by Old}}\n{|\n| Cannes Film Festival || {{won}}\n|}"
            sources.pages["List of accolades received by Old"] = "{|\n| Cannes Film Festival || {{won}}\n|-\n| BAFTA Awards || {{nom}}\n|}"
            sources.summaries["tt-none"] = "Won 2 Oscars. 9 wins total"
            try await add("old", page: "Old", omdb: "4 wins total", fluent)
            try await add("new", page: "New", omdb: "1 win total", year: 2026, fluent)
            try await add("none", page: nil, fluent)
            try await add("gone", page: "Gone", inLibrary: false, fluent)

            await job.refresh()
            #expect(Set(sources.asked) == ["Old", "List of accolades received by Old", "New"])
            // What was already here is not asked for again.
            #expect(sources.askedOmdb == ["tt-none"])
            let old = try #require(try await FilmAwards.find("old", on: fluent.db()))
            #expect(old.counts == [AwardCount(name: "Cannes", won: 1, nominated: 0), AwardCount(name: "BAFTA", won: 0, nominated: 1)])
            #expect(try await FilmAwards.find("none", on: fluent.db())?.counts == [AwardCount(name: "Oscars", won: 2, nominated: 0, atLeast: true)])
            #expect(try await FilmAwards.find("gone", on: fluent.db()) == nil)

            let asked = sources.asked.count
            await job.refresh()
            #expect(sources.asked.count == asked)

            // A recent film is looked at again after a month, an old one is not.
            clock.value += 31 * 86_400
            await job.refresh()
            #expect(sources.asked.dropFirst(asked) == ["New"])
            #expect(sources.askedOmdb == ["tt-none", "tt-new"])
            #expect(try await FilmAwards.find("new", on: fluent.db())?.summary == "1 win total")
        }
    }

    @Test func anOutageStopsTheJobAndLeavesFilmsForLater() async throws {
        try await withTestFluent { fluent in
            let sources = Sources()
            sources.isDown = true
            for index in 0..<9 { try await add("f\(index)", page: "F\(index)", omdb: "1 win total", fluent) }
            let job = AwardsJob(fluent: fluent, source: { try sources.page($0) }, summary: { sources.summary($0) })
            await job.refresh()
            #expect(sources.asked.count == 5)
            #expect(try await FilmAwards.query(on: fluent.db()).count() == 0)
            sources.isDown = false
            await job.refresh()
            #expect(try await FilmAwards.query(on: fluent.db()).count() == 9)
        }
    }

    @Test func aPagesSourceIsRead() async throws {
        try await withTestFluent { fluent in
            let transport = FakeTransport([
                .response(status: 200, body: #"{"query": {"pages": [{"title": "Heat", "revisions": [{"slots": {"main": {"content": "== Awards =="}}}]}]}}"#),
                .response(status: 200, body: #"{"query": {"pages": [{"title": "Nothing", "missing": true}]}}"#),
            ])
            let client = WikipediaClient(outbound: OutboundClient(transport: transport, fluent: fluent), limiter: RateLimiter(perSecond: 1000), userAgent: "test")
            let heat = try await client.source(title: "Heat"), nothing = try await client.source(title: "Nothing")
            #expect(heat == "== Awards ==")
            #expect(nothing == nil)
        }
    }
}

private final class LockedDate: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date) { self.date = date }
    var value: Date {
        get { lock.withLock { date } }
        set { lock.withLock { date = newValue } }
    }
}
