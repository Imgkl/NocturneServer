import Foundation

/// How often a film won or was nominated for one of the big awards.
struct AwardCount: Codable, Sendable, Equatable {
    let name: String
    var won = 0
    /// Nominations that didn't win.
    var nominated = 0
    /// True when the source lists only part of them: there are at least this many.
    var atLeast: Bool?
}

/// The awards that are counted, in the order they are named.
enum AwardBody: String, CaseIterable, Sendable {
    case oscars = "Oscars"
    case cannes = "Cannes"
    case venice = "Venice"
    case berlin = "Berlin"
    case tiff = "TIFF"
    case goldenGlobes = "Golden Globes"
    case bafta = "BAFTA"
    case nationalFilmAwards = "National Film Awards"
    case filmfare = "Filmfare Awards"
    case sundance = "Sundance"

    /// What gives an award away, in lower case, and what only looks like it.
    private var words: (any: [String], none: [String]) {
        switch self {
        case .oscars:
            return (["academy award", "oscars", "oscar award", "oscar for"],
                    ["student", "canadian", "polish academy", "science fiction", "film academy", "indian", "submission", "submitted", "museum",
                     "australian academy", "british academy", "japan academy", "japanese academy", "irish", "asian", "europe", "african", "nordic",
                     "oscar wilde", "to the academy"])
        case .cannes: return (["cannes", "palme d'or", "palme d’or"], ["palm dog", "lions"])
        case .venice: return (["venice film festival", "venice international film festival", "golden lion", "silver lion", "volpi cup"], [])
        case .berlin: return (["berlin film festival", "berlin international film festival", "berlinale", "golden bear", "silver bear"], [])
        case .tiff: return (["toronto international film festival"], [])
        case .goldenGlobes: return (["golden globe"], [])
        case .bafta:
            return (["british academy film award", "british academy of film", "bafta"], ["scotland", "children", "los angeles", "games", "cymru", "television"])
        case .nationalFilmAwards:
            return (["national film award"], [" uk", "united kingdom", "bangladesh", "sri lanka", "nepal", "pakistan", "british"])
        case .filmfare: return (["filmfare"], ["ott", "glamour", "style"])
        case .sundance: return (["sundance"], ["london"])
        }
    }

    private static let table = allCases.map { ($0, $0.words) }

    /// The award a piece of text is about.
    init?(in text: String) {
        let text = text.lowercased()
        guard let hit = Self.table.first(where: { _, words in words.any.contains { text.contains($0) } && !words.none.contains { text.contains($0) } })
        else { return nil }
        self = hit.0
    }
}

/// Counts per award.
struct AwardTally: Sendable, Equatable {
    private(set) var counts: [AwardBody: AwardCount] = [:]

    var isEmpty: Bool { counts.isEmpty }
    subscript(_ body: AwardBody) -> AwardCount? { counts[body] }

    mutating func add(_ body: AwardBody, won: Bool) {
        var count = counts[body] ?? AwardCount(name: body.rawValue)
        if won { count.won += 1 } else { count.nominated += 1 }
        counts[body] = count
    }

    /// Everything known about one film. The award table on Wikipedia is complete where there is one. Wikidata fills in
    /// what it leaves out, but often lacks some. OMDb has the last word on its headline, the Oscars or else the BAFTAs.
    static func combined(page: AwardTally, wikidata: [Award], omdb: String?) -> [AwardCount] {
        var counts = page.counts
        var known: [AwardBody: [String: Award.Kind]] = [:]
        for award in wikidata {
            guard let body = AwardBody(in: award.name), known[body]?[award.name] != .won else { continue }
            known[body, default: [:]][award.name] = award.kind
        }
        for (body, awards) in known where counts[body] == nil {
            let won = awards.values.count { $0 == .won }
            counts[body] = AwardCount(name: body.rawValue, won: won, nominated: awards.count - won, atLeast: true)
        }
        if let headline = omdb?.firstMatch(of: #/^(Won|Nominated for) (\d+) (Oscar|BAFTA)/#), let number = Int(headline.2) {
            let body: AwardBody = headline.3 == "Oscar" ? .oscars : .bafta
            if headline.1 == "Won" {
                var count = counts[body] ?? AwardCount(name: body.rawValue, atLeast: true)
                count.won = number
                counts[body] = count
            } else {
                counts[body] = AwardCount(name: body.rawValue, nominated: number)
            }
        }
        return AwardBody.allCases.compactMap { counts[$0] }
    }
}
