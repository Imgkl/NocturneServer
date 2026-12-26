import Foundation
import Testing

@testable import NocturneServer

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}

@Suite struct StandingTests {
    @Test func everyFilmIsComparedOncePerRound() {
        var dice = Dice(state: 4)
        for count in [2, 9, 10, 57, 272] {
            let groups = Standing.groups(of: count, rounds: 3, using: &dice)
            #expect(groups.flatMap { $0 }.sorted() == (0..<count).flatMap { [$0, $0, $0] })
            #expect(groups.allSatisfy { Set($0).count == $0.count && $0.count <= 15 && $0.count >= min(count, 5) })
        }
        #expect(Standing.groups(of: 1, rounds: 3, using: &dice).isEmpty)
    }

    @Test func manySmallGroupsGiveBackTheWholeOrder() {
        var dice = Dice(state: 9)
        let groups = Standing.groups(of: 100, rounds: 4, using: &dice).map { $0.sorted() }
        let order = Standing.order(core: Array(repeating: false, count: 100), strengths: Standing.strengths(of: 100, from: groups))
        let off = order.enumerated().map { abs($0.offset - $0.element) }
        #expect(off.reduce(0, +) / 100 < 6)
        #expect(Set(order.prefix(5)).isSubset(of: Set(0..<15)))
    }

    @Test func beingTheMoodIsAHeadStartNotAFreePass() {
        // Level but for one being the mood through and through; then one that is far better without it.
        #expect(Standing.order(core: [false, true, false, false], strengths: [0.1, 0, 3, -3]) == [2, 1, 0, 3])
        #expect(Standing.order(core: [false, true, true], strengths: [5, 0, -1]) == [0, 1, 2])
        #expect(Standing.order(core: [], strengths: []).isEmpty)
    }

    @Test func aMoodIsAsBigAsItsOwnFilmsMakeIt() {
        #expect(Standing.size(core: 46, partly: 111, library: 692) == 69)
        #expect(Standing.size(core: 138, partly: 134, library: 692) == 104)
        #expect(Standing.size(core: 16, partly: 24, library: 692) == 24)
        // Small ones are left alone.
        #expect(Standing.size(core: 7, partly: 10, library: 692) == 17)
        #expect(Standing.size(core: 0, partly: 60, library: 692) == 30)
        #expect(Standing.size(core: 2, partly: 0, library: 2) == 2)
        #expect(Standing.size(core: 0, partly: 0, library: 692) == 0)
    }

    @Test func aNewFilmGoesBetweenTheOnesItWasHeldAgainst() {
        for count in [2, 9, 10, 104] {
            let measures = Standing.yardsticks(of: count)
            #expect(measures.count == 2 && measures.allSatisfy { $0 == $0.sorted() && Set($0).count == $0.count && $0.allSatisfy((0..<count).contains) })
        }
        #expect(Standing.place(among: 100, between: [(above: 40, below: 50), (above: 44, below: 54)]) == 48)
        #expect(Standing.place(among: 100, between: [(above: nil, below: 0)]) == 0)
        #expect(Standing.place(among: 100, between: [(above: 99, below: nil)]) == 100)
        #expect(Standing.place(among: 100, between: []) == 100)
    }
}
