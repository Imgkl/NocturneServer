import Foundation

/// Turns many small comparisons into one order of films for a mood, and says where the mood ends.
///
/// Asked "does this film fit?", the AI is generous, and where it stops differs from one time to the
/// next by a third. Asked which of two films fits better, it gives the same answer nine times in ten.
/// So a mood is built on the order alone, and its size comes from how many films are that mood
/// through and through.
enum Standing {
    /// Films put in order at once.
    static let groupSize = 10
    /// How much further a mood reaches than the films that are nothing but it.
    static let reach = 1.5
    /// The most of a library one mood may hold. Something true of a third of all films helps no one choose.
    static let share = 0.15
    /// A mood is never cut below this: one this small was never too full to choose from.
    static let smallest = 20
    /// What being that mood through and through is worth against a film that is only partly it, in
    /// standard deviations.
    static let headStart = 0.5

    /// Every film once per round, each round shuffled into new groups.
    static func groups(of count: Int, rounds: Int, using random: inout some RandomNumberGenerator) -> [[Int]] {
        guard count > 1 else { return [] }
        let groups = max(1, Int((Double(count) / Double(groupSize)).rounded()))
        return (0..<rounds).flatMap { _ in
            let order = (0..<count).shuffled(using: &random)
            return (0..<groups).map { start in stride(from: start, to: count, by: groups).map { order[$0] } }
        }
    }

    /// How strongly each film answers the mood, from who was put above whom (Bradley-Terry). Half a
    /// win against an average film keeps one that always won or lost within bounds.
    static func strengths(of count: Int, from ordered: [[Int]]) -> [Double] {
        var wins = [Double](repeating: 0.5, count: count), met = [[Int: Double]](repeating: [:], count: count)
        for group in ordered {
            for (place, film) in group.enumerated() {
                for other in group[(place + 1)...] {
                    wins[film] += 1
                    met[film][other, default: 0] += 1
                    met[other][film, default: 0] += 1
                }
            }
        }
        var strength = [Double](repeating: 1, count: count)
        for _ in 0..<300 {
            var next = strength, logs = 0.0
            for film in 0..<count {
                var chances = 1 / (strength[film] + 1)
                for (other, times) in met[film] { chances += times / (strength[film] + strength[other]) }
                next[film] = wins[film] / chances
                logs += log(next[film])
            }
            let middle = exp(logs / Double(max(1, count)))
            var moved = 0.0
            for film in 0..<count {
                let settled = next[film] / middle
                moved = max(moved, abs(log(settled / strength[film])))
                strength[film] = settled
            }
            if moved < 0.0001 { break }
        }
        return strength.map { log($0) }
    }

    /// The films from best answer to worst.
    static func order(core: [Bool], strengths: [Double]) -> [Int] {
        guard !strengths.isEmpty else { return [] }
        let count = Double(strengths.count)
        let mean = strengths.reduce(0, +) / count
        var squares = 0.0
        for strength in strengths { squares += (strength - mean) * (strength - mean) }
        let start = headStart * (squares / count).squareRoot()
        let standing = zip(strengths, core).map { strength, core in core ? strength + start : strength }
        return standing.indices.sorted { (standing[$0], $1) > (standing[$1], $0) }
    }

    /// How many films the mood holds.
    static func size(core: Int, partly: Int, library: Int) -> Int {
        let wanted = max((Double(core) * reach).rounded(), (Double(partly) / 2).rounded(.up))
        let most = max(smallest, Int((Double(library) * share).rounded()))
        return min(core + partly, max(smallest, min(Int(wanted), most)))
    }

    // MARK: One new film

    /// Which films of an ordered list to hold a new one against: spread over all of it, twice, at different places.
    static func yardsticks(of count: Int) -> [[Int]] {
        guard count > 0 else { return [] }
        let size = min(groupSize - 1, count)
        return [0.25, 0.75].map { shift in
            var seen = Set<Int>()
            let gap = Double(count) / Double(size)
            return (0..<size).map { step in min(count - 1, Int((Double(step) + shift) * gap)) }.filter { seen.insert($0).inserted }
        }
    }

    /// Where the new film goes, given the places above and below it in each comparison.
    static func place(among count: Int, between neighbours: [(above: Int?, below: Int?)]) -> Int {
        guard !neighbours.isEmpty else { return count }
        let middles = neighbours.map { Double(($0.above ?? -1) + ($0.below ?? count) + 1) / 2 }
        return min(count, max(0, Int((middles.reduce(0, +) / Double(middles.count)).rounded())))
    }
}
