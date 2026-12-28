import SwiftUI
import XCTest
@testable import Sidelong

/// The order and place of the cards.
@MainActor
final class BoardCardTests: XCTestCase {
    private let now = utc("2026-01-02T12:00:00Z")

    private func card(_ id: String, _ rank: BoardCard.Rank, minutesAgo: Double? = nil) -> BoardCard {
        BoardCard(id: id, rank: rank, since: minutesAgo.map { now - $0 * 60 }) { _, _ in AnyView(EmptyView()) }
    }

    func testWhatMattersMostLiesInFront() {
        let pile = BoardCard.pile([card("asked now", .needsYou, minutesAgo: 1), card("works", .working, minutesAgo: 5), card("limits", .facts),
                                   card("tokens", .facts), card("asked before", .needsYou, minutesAgo: 9), card("works longer", .working, minutesAgo: 30),
                                   card("done", .finished, minutesAgo: 2), card("done before", .finished, minutesAgo: 20)])
        XCTAssertEqual(pile.map(\.id), ["tokens", "limits", "works longer", "works", "done before", "done", "asked now", "asked before"])
    }

    // MARK: Where the cards lie

    /// The cards on the screen, from the upper end of its free space.
    private func cards(_ plan: PilePlan, below: CGFloat) -> [ClosedRange<CGFloat>] {
        let up = plan.length - min(max(below, 0), plan.length)
        return plan.places(below: below).map { $0.lowerBound - up...$0.upperBound - up }
    }

    private func check(_ cards: [ClosedRange<CGFloat>], _ expected: [ClosedRange<CGFloat>], _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(cards.count, expected.count, message, line: line)
        for (a, b) in zip(cards, expected) {
            XCTAssertEqual(a.lowerBound, b.lowerBound, accuracy: 0.01, message, line: line)
            XCTAssertEqual(a.upperBound, b.upperBound, accuracy: 0.01, message, line: line)
        }
    }

    func testFreeHeightGoesBetweenTheCardsAndThenAbove() {
        func pile(_ closed: [CGFloat], space: CGFloat) -> [ClosedRange<CGFloat>] { cards(PilePlan(closed: closed, open: closed, space: space), below: 0) }
        check(pile([60, 60, 200], space: 340), [0...60, 70...130, 140...340])
        check(pile([60, 60, 200], space: 1000), [628...688, 714...774, 800...1000], "the front is at the bottom")
        check(pile([600, 600], space: 1000), [-210...390, 400...1000], "what doesn't fit is above")
        check(pile([80], space: 100), [20...100])
        check(pile([], space: 100), [])
    }

    func testScrollingOpensOneCardAfterTheOther() {
        let plan = PilePlan(closed: [100, 100, 100, 100], open: [300, 300, 300, 200], space: 530)
        XCTAssertEqual(plan.length, 600, "as far as all of the opened cards are longer than the space")
        check(cards(plan, below: 0), [0...100, 110...210, 220...320, 330...530], "the front one is always open")
        let half = cards(plan, below: 300).map { $0.upperBound - $0.lowerBound }
        XCTAssertEqual(half[0], 100, "not yet")
        XCTAssertEqual(half[1], 200, accuracy: 0.01, "half open")
        XCTAssertEqual(half[2], 300, "open")
        check(cards(plan, below: 600), [0...300, 310...610, 620...920, 930...1130], "all are open, and the last one ends at the top")
        check(cards(plan, below: 700), cards(plan, below: 600))
        check(cards(plan, below: -50), cards(plan, below: 0))
    }

    func testAFewCardsOpenToo() {
        let plan = PilePlan(closed: [100, 100], open: [250, 100], space: 1000)
        XCTAssertEqual(plan.length, 150)
        check(cards(plan, below: 0), [774...874, 900...1000])
        check(cards(plan, below: 150), [624...874, 900...1000], "they fit, so nothing leaves the screen")
    }

    /// A tap in an opened card can make it longer. What's above it stays where it is, so the end is further down then.
    func testACardThatGrowsStaysOpen() {
        let closed: [CGFloat] = [88, 88, 88, 90, 95, 100], open: [CGFloat] = [300, 320, 250, 420, 260, 230]
        for space in [CGFloat(450), 800, 1300, 4000] {
            for i in open.indices.dropLast() {
                let before = PilePlan(closed: closed, open: open, space: space)
                var longer = open
                longer[i] += 150
                let after = PilePlan(closed: closed, open: longer, space: space)
                let place = cards(after, below: before.stop(i) + after.length - before.length)[i]
                XCTAssertEqual(place.upperBound - place.lowerBound, longer[i], accuracy: 0.01, "card \(i) in \(space)")
            }
        }
    }

    /// Whatever the heights, no card is hidden before it's open, and a tap shows all of it.
    func testEveryCardCanBeSeenOpen() {
        let closed: [CGFloat] = [90, 95, 60, 150, 88, 88, 70, 120], open: [CGFloat] = [120, 95, 700, 420, 260, 90, 500, 230]
        for space in [CGFloat(450), 800, 1300, 4000] {
            let plan = PilePlan(closed: closed, open: open, space: space)
            for i in open.indices.dropLast() {
                let place = cards(plan, below: plan.stop(i))[i]
                XCTAssertEqual(place.upperBound - place.lowerBound, open[i], accuracy: 0.01)
                XCTAssertGreaterThan(place.lowerBound, -0.01, "card \(i) in \(space)")
                if open[i] <= space { XCTAssertLessThan(place.upperBound, space + 0.01, "card \(i) in \(space)") }
            }
            for below in stride(from: 0, through: plan.length, by: 7) {
                let places = cards(plan, below: below)
                for (i, place) in places.enumerated().dropLast() {
                    if place.upperBound - place.lowerBound < open[i] - 0.01 { XCTAssertLessThan(place.upperBound, space + 0.01) }
                    XCTAssertEqual(places[i + 1].lowerBound - place.upperBound, places[1].lowerBound - places[0].upperBound, accuracy: 0.01)
                }
            }
        }
    }
}
