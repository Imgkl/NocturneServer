import Foundation

/// Reads the awards out of a Wikipedia article's source: its award tables, or a plain list when it has no table.
enum AwardTable {
    /// Marks for a result, standing in for the templates `{{won}}` and `{{nom}}`.
    private static let won = "\u{1}W", nominated = "\u{1}N", other = "\u{1}O"

    /// - Parameter section: only this section, for a page about several films.
    static func tally(_ source: String, section: String? = nil) -> AwardTally {
        var text = Wikitext.plain(source)
        if let section { text = part(of: text, under: section) ?? text }
        var tally = AwardTally(), rows = 0
        for table in tables(in: text) { rows += count(table, into: &tally) }
        if rows == 0 { countLists(in: text, into: &tally) }
        return tally
    }

    /// The page that lists a film's awards when they fill one of their own, and the section of it to read.
    static func listPage(in source: String, film title: String) -> (page: String, section: String?)? {
        let name = bare(title).lowercased()
        for link in Wikitext.mainLinks(in: source) {
            let parts = link.split(separator: "#", maxSplits: 1).map(String.init), lower = link.lowercased()
            guard let page = parts.first, lower.contains("accolades") || lower.contains("awards and nominations") || lower.contains("list of awards") else { continue }
            if isSeries(page) || lower.contains(name) { return (page, parts.count > 1 ? parts[1] : nil) }
        }
        return nil
    }

    /// Whether a list covers several films, so that only one section of it counts.
    static func isSeries(_ page: String) -> Bool {
        let words = page.lowercased().split { !$0.isLetter }
        return words.contains { ["series", "trilogy", "franchise", "films"].contains($0) }
    }

    /// The heading a film goes by on a page about several.
    static func section(for title: String, hint: String?, in source: String) -> String? {
        let name = bare(title).lowercased(), headings = source.split(separator: "\n").compactMap { heading(String($0)) }.map { Wikitext.plain($0.text) }
        return headings.first { $0.lowercased() == hint?.lowercased() || $0.lowercased() == name }
            ?? headings.first { $0.count > 5 && name.hasSuffix($0.lowercased()) }
    }

    /// "Heat (1995 film)" as "Heat".
    private static func bare(_ title: String) -> String { title.replacing(#/\s*\([^()]*\)$/#, with: "") }

    // MARK: Tables

    struct Cell {
        var text: String
        var rows = 1, columns = 1
        var isHeader = false
        /// False where a cell reaches down from an earlier row.
        var isFirst = true
    }

    static func tables(in text: String) -> [[String]] {
        var done: [[String]] = [], open: [[String]] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = line.trimmingPrefix { $0 == ":" || $0 == "*" || $0.isWhitespace }
            if line.hasPrefix("{|") {
                open.append([])
            } else if line.hasPrefix("|}"), let table = open.popLast() {
                done.append(table)
            } else if !open.isEmpty {
                open[open.count - 1].append(String(line).trimmingCharacters(in: .whitespaces))
            }
        }
        return done + open
    }

    /// Rows of cells, with those that span several rows or columns repeated in each.
    static func grid(_ lines: [String]) -> [[Cell]] {
        var rows: [[Cell]] = [[]]
        for line in lines {
            if line.hasPrefix("|-") { rows.append([]); continue }
            if line.hasPrefix("|+") { continue }
            guard let first = line.first, first == "|" || first == "!" else {
                if var last = rows[rows.count - 1].popLast() {
                    last.text += "\n" + line
                    rows[rows.count - 1].append(last)
                }
                continue
            }
            var rest = String(line.dropFirst())
            if first == "!" { rest = rest.replacingOccurrences(of: "!!", with: "||") }
            rows[rows.count - 1] += rest.components(separatedBy: "||").map { cell($0, isHeader: first == "!") }
        }

        var reaching: [Int: (cell: Cell, left: Int)] = [:]
        return rows.filter { !$0.isEmpty }.map { row in
            var out: [Cell] = [], queue = row[...]
            while !queue.isEmpty || reaching[out.count] != nil {
                if var above = reaching[out.count] {
                    above.cell.isFirst = false
                    above.left -= 1
                    reaching[out.count] = above.left > 0 ? above : nil
                    out.append(above.cell)
                    continue
                }
                let cell = queue.removeFirst()
                for column in 0..<min(cell.columns, 30) {
                    if cell.rows > 1 { reaching[out.count] = (cell, min(cell.rows, 400) - 1) }
                    var copy = cell
                    copy.isFirst = column == 0
                    out.append(copy)
                }
            }
            return out
        }
    }

    private static func cell(_ raw: String, isHeader: Bool) -> Cell {
        var text = raw, attributes = ""
        if let bar = raw.firstIndex(of: "|") {
            let before = raw[..<bar]
            if before.contains("=") || before.trimmingCharacters(in: .whitespaces).allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                attributes = String(before)
                text = String(raw[raw.index(after: bar)...])
            }
        } else if let mark = raw.firstIndex(of: "\u{1}"), raw[..<mark].contains("=") {
            // `rowspan="3" {{won}}` is right too: the template brings its own bar.
            attributes = String(raw[..<mark])
            text = String(raw[mark...])
        }
        return Cell(
            text: text.trimmingCharacters(in: .whitespacesAndNewlines), rows: span("rowspan", in: attributes), columns: span("colspan", in: attributes),
            isHeader: isHeader)
    }

    private static func span(_ name: String, in attributes: String) -> Int {
        guard let at = attributes.range(of: name, options: .caseInsensitive) else { return 1 }
        let digits = attributes[at.upperBound...].drop { $0 == "=" || $0 == "\"" || $0 == "'" || $0.isWhitespace }.prefix { $0.isNumber }
        return max(1, Int(digits) ?? 1)
    }

    /// Adds a table's rows to the tally and says how many there were.
    private static func count(_ lines: [String], into tally: inout AwardTally) -> Int {
        let grid = grid(lines)
        let top = grid.firstIndex { row in row.count { $0.isHeader } >= max(2, row.count - 1) }
        let header = top.map { grid[$0].map { withoutTargets($0.text).lowercased() } } ?? []
        // Many Indian films list only what was won, with no column for the result.
        let onlyWins = !grid.contains { row in row.contains { mark($0.text) != nil } }
            && header.contains { name in ["recipient", "awardee", "winner", "honoree", "honouree"].contains { name.contains($0) } }
            && !header.contains { name in ["nomin", "result", "outcome", "status", "rank", "place"].contains { name.contains($0) } }
        var rows = 0
        for (index, row) in grid.enumerated() where index != top {
            let marks = row.indices.filter { mark(row[$0].text) != nil }
            // Two marks in a row are a summary: so many won, so many nominated.
            guard onlyWins || marks.count == 1 else { continue }
            let result = onlyWins ? nil : marks[0]
            // One award shared by two people takes two rows, but was given once.
            let isNew = row.indices.contains { row[$0].isFirst && $0 != result && !($0 < header.count && isDetail(header[$0])) }
            if onlyWins || !row[marks[0]].isFirst, !header.isEmpty, !isNew { continue }
            rows += 1
            let body = row.indices.lazy.filter { $0 != result && !($0 < header.count && isPerson(header[$0])) }.compactMap { AwardBody(in: row[$0].text) }.first
            if let body { tally.add(body, won: result.map { mark(row[$0].text) == true } ?? true) }
        }
        return rows
    }

    private static func isDetail(_ header: String) -> Bool {
        ["recipient", "nominee", "awardee", "winner", "name", "person", "work", "note", "ref", "subject", "honoree", "honouree"].contains { header.contains($0) }
    }

    /// A column of people, where an award's name can only be somebody called Oscar.
    private static func isPerson(_ header: String) -> Bool {
        ["recipient", "nominee", "awardee", "honoree", "honouree"].contains { header.contains($0) }
            && !header.replacingOccurrences(of: "awardee", with: "").contains("award")
    }

    /// True for won, false for nominated, nil for a cell that is no result.
    private static func mark(_ text: String) -> Bool? {
        if text.contains(won) { return true }
        if text.contains(nominated) { return false }
        guard text.count < 40 else { return nil }
        switch text.lowercased().trimmingCharacters(in: .alphanumerics.inverted) {
        case "won", "winner", "winners": return true
        case "nominated", "nominee", "nomination", "nominations": return false
        default: return nil
        }
    }

    /// Text without the pages its links lead to.
    private static func withoutTargets(_ text: String) -> String { text.replacing(#/‹[^›]*›/#, with: "") }

    // MARK: Lists

    /// A line names the award, the lines under it what was won. Only inside a section about awards.
    private static func countLists(in text: String, into tally: inout AwardTally) {
        var level = 0
        var current: AwardBody?
        for line in text.split(separator: "\n") {
            if let heading = heading(String(line)) {
                if level > 0, heading.level <= level { level = 0 }
                if level == 0, ["accolad", "award", "honor", "honour", "nominat"].contains(where: { heading.text.lowercased().contains($0) }) { level = heading.level }
                current = level > 0 ? AwardBody(in: heading.text) : nil
                continue
            }
            let line = line.trimmingCharacters(in: .whitespaces), lower = line.lowercased()
            guard level > 0, let first = line.first else { continue }
            let words = lower.split { !$0.isLetter && !$0.isNumber && $0 != "_" }
            let won = words.contains { ["won", "winner", "wins"].contains($0) }, nominated = words.contains { $0.hasPrefix("nominat") || $0.hasPrefix("nominee") }
            let body = AwardBody(in: line)
            if !"*#:".contains(first) || (body != nil && !won && !nominated && !lower.contains("award for") && !lower.contains("best ")) {
                current = line.count < 160 ? body : nil
                continue
            }
            guard let body = body ?? current, line.count <= 260, won != nominated || (!won && body == .nationalFilmAwards) else { continue }
            // The National Film Awards have no nominations: whatever is listed was won.
            tally.add(body, won: !nominated)
        }
    }

    // MARK: Sections

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        let line = line.trimmingCharacters(in: .whitespaces), level = line.prefix { $0 == "=" }.count
        guard level > 0, line.count > 2 * level, line.hasSuffix(String(repeating: "=", count: level)) else { return nil }
        return (level, line.trimmingCharacters(in: CharacterSet(charactersIn: "= ")))
    }

    private static func part(of text: String, under title: String) -> String? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let start = lines.firstIndex(where: { heading($0)?.text.lowercased() == title.lowercased() }), let level = heading(lines[start])?.level else { return nil }
        let rest = lines[(start + 1)...]
        return rest.prefix { line in heading(line).map { $0.level > level } ?? true }.joined(separator: "\n")
    }
}
