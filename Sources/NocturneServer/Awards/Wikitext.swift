import Foundation

/// Just enough wikitext to read a table: links become `label‹page›`, results become marks, references and pictures go.
enum Wikitext {
    static func plain(_ source: String) -> String {
        var scanner = Scanner(Array(source.utf8))
        return String(decoding: scanner.expand(), as: UTF8.self).replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&ndash;", with: "–")
    }

    /// The pages a "Main article" line points at.
    static func mainLinks(in source: String) -> [String] {
        let names: Set = ["main", "see also", "main article", "further", "further information", "broader", "main list", "details"]
        return source.matches(of: #/\{\{\s*([A-Za-z ]+?)\s*\|([^{}]*)/#).filter { names.contains($0.1.lowercased()) }.flatMap { link in
            link.2.split(separator: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }

    /// What a template says, as far as a table is concerned.
    fileprivate static func said(by name: String, _ parts: [String]) -> String {
        let values = parts.filter { !$0.prefix { $0 != "›" }.contains("=") }
        switch name {
        case "won", "win": return "\u{1}W"
        case "nom", "nominated", "nominee": return "\u{1}N"
        case "runner-up", "runner up", "pending", "draw", "shortlisted", "sho", "longlisted", "eliminated", "not nominated", "disqualified", "n/a", "2nd place", "3rd place":
            return "\u{1}O"
        case "!": return "|"
        case "sortname": return values.joined(separator: " ")
        case "sort", "lang": return values.count > 1 ? values[1] : values.first ?? ""
        case "hs", "abbr", "tooltip", "small", "nowrap", "ill", "interlanguage link": return values.first ?? ""
        case "ubl", "unbulleted list", "plainlist", "plain list", "hlist", "flatlist", "flat list", "ublist", "ubli", "bulleted list", "cslist", "nobold", "center", "award", "awd":
            return values.joined(separator: " ; ")
        default: return ""
        }
    }

    /// All of wikitext's own signs are ASCII, so this works on bytes.
    private struct Scanner {
        let bytes: [UInt8]

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        mutating func expand() -> [UInt8] { expand(0..<bytes.count) }

        private func expand(_ range: Range<Int>) -> [UInt8] {
            var out: [UInt8] = [], at = range.lowerBound
            out.reserveCapacity(range.count / 2)
            while at < range.upperBound {
                switch bytes[at] {
                case UInt8(ascii: "<"):
                    if let end = skip(at, in: range) { at = end; continue }
                case UInt8(ascii: "{") where starts("{{", at, range):
                    if let end = closing(at, "{{", "}}", range) {
                        let parts = parts(at + 2..<end - 2).map { String(decoding: expand($0), as: UTF8.self) }
                        let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "_", with: " ")
                        out += Wikitext.said(by: name, Array(parts.dropFirst())).utf8
                        at = end
                        continue
                    }
                case UInt8(ascii: "[") where starts("[[", at, range):
                    if let end = closing(at, "[[", "]]", range) {
                        out += link(at + 2..<end - 2)
                        at = end
                        continue
                    }
                case UInt8(ascii: "'") where starts("''", at, range):
                    while at < range.upperBound, bytes[at] == UInt8(ascii: "'") { at += 1 }
                    continue
                default: break
                }
                out.append(bytes[at])
                at += 1
            }
            return out
        }

        private func link(_ range: Range<Int>) -> [UInt8] {
            if starts("file:", range.lowerBound, range) || starts("image:", range.lowerBound, range) { return [] }
            guard let bar = range.first(where: { bytes[$0] == UInt8(ascii: "|") }) else { return expand(range) }
            var out = expand(bar + 1..<range.upperBound).map { $0 == UInt8(ascii: "|") ? UInt8(ascii: " ") : $0 }
            out += "‹".utf8
            out += bytes[range.lowerBound..<bar]
            out += "›".utf8
            return out
        }

        /// Past a comment, a reference or a plain formatting tag; nil when it is none of these.
        private func skip(_ at: Int, in range: Range<Int>) -> Int? {
            if starts("<!--", at, range) { return find("-->", from: at, range) ?? range.upperBound }
            if starts("<ref", at, range), at + 4 < range.upperBound, !isLetter(bytes[at + 4]) {
                guard let close = find(">", from: at, range) else { return nil }
                return bytes[close - 2] == UInt8(ascii: "/") ? close : find("</ref", from: close, range).flatMap { find(">", from: $0, range) } ?? close
            }
            for tag in ["small", "center", "nowiki", "span", "b", "i", "div"] {
                for open in ["<", "</"] where starts(open + tag, at, range) {
                    let end = at + open.utf8.count + tag.utf8.count
                    if end < range.upperBound, !isLetter(bytes[end]) { return find(">", from: end, range) }
                }
            }
            return nil
        }

        /// The end of what opens at `at`, counting the ones inside.
        private func closing(_ at: Int, _ open: String, _ close: String, _ range: Range<Int>) -> Int? {
            var depth = 0, at = at
            while at < range.upperBound {
                if starts(open, at, range) {
                    depth += 1
                    at += 2
                } else if starts(close, at, range) {
                    depth -= 1
                    at += 2
                    if depth == 0 { return at }
                } else {
                    at += 1
                }
            }
            return nil
        }

        /// A template's name and values, cut at the bars that are its own.
        private func parts(_ range: Range<Int>) -> [Range<Int>] {
            var out: [Range<Int>] = [], start = range.lowerBound, depth = 0, at = range.lowerBound
            while at < range.upperBound {
                if starts("{{", at, range) || starts("[[", at, range) {
                    depth += 1
                    at += 2
                } else if starts("}}", at, range) || starts("]]", at, range) {
                    depth -= 1
                    at += 2
                } else {
                    if depth == 0, bytes[at] == UInt8(ascii: "|") {
                        out.append(start..<at)
                        start = at + 1
                    }
                    at += 1
                }
            }
            return out + [min(start, range.upperBound)..<range.upperBound]
        }

        private func find(_ text: String, from start: Int, _ range: Range<Int>) -> Int? {
            var at = start
            while at < range.upperBound {
                if starts(text, at, range) { return at + text.utf8.count }
                at += 1
            }
            return nil
        }

        /// Whether `text` stands at `at`, capitals or not.
        private func starts(_ text: String, _ at: Int, _ range: Range<Int>) -> Bool {
            var at = at
            for byte in text.utf8 {
                guard at < range.upperBound, byte == (isLetter(bytes[at]) ? bytes[at] | 0x20 : bytes[at]) else { return false }
                at += 1
            }
            return true
        }

        private func isLetter(_ byte: UInt8) -> Bool { (byte | 0x20) >= UInt8(ascii: "a") && (byte | 0x20) <= UInt8(ascii: "z") }
    }
}
