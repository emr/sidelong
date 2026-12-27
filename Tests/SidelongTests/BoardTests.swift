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
    private func cards(_ plan: PilePlan, below: CGFloat, hovered: PilePlan.Hovered? = nil) -> [ClosedRange<CGFloat>] {
        let up = plan.length - min(max(below, 0), plan.length)
        return plan.places(below: below, hovered: hovered).map { $0.lowerBound - up...$0.upperBound - up }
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

    func testTheCardUnderThePointerOpens() {
        let plan = PilePlan(closed: [100, 100, 100, 100], open: [250, 250, 250, 200], space: 530)
        check(cards(plan, below: 0, hovered: .init(card: 2, pointer: 270, height: 250)), [-150 ... -50, -40...60, 70...320, 330...530], "upward")
        check(cards(plan, below: 0, hovered: .init(card: 1, pointer: 150, height: 250)), [-60...40, 50...300, 310...410, 330...530], "and down, behind the front one")
        check(cards(plan, below: 0, hovered: .init(card: 1, pointer: 5, height: 250)), [-110 ... -10, 0...250, 260...360, 330...530], "the pointer stays on it")
        check(cards(plan, below: 0, hovered: .init(card: 2, pointer: 270, height: 200)), [-100...0, 10...110, 120...320, 330...530], "what's added after that has no room")
        check(cards(plan, below: 0, hovered: .init(card: 3, pointer: 400, height: 200)), cards(plan, below: 0), "the front one is open")
        let long = PilePlan(closed: [100, 100, 100, 100], open: [900, 900, 900, 200], space: 530)
        check(cards(long, below: 0, hovered: .init(card: 2, pointer: 270, height: 900)), [-170 ... -70, -60...40, 50...320, 330...530], "as far as there's room")
        let low = PilePlan(closed: [100, 100, 137, 53], open: [900, 520, 450, 53], space: 690)
        let above = cards(low, below: 0, hovered: .init(card: 1, pointer: 450, height: 520))
        check([above[3]], [cards(low, below: 0)[3]])
        XCTAssertLessThan(above[1].upperBound, above[2].lowerBound, "a card that's higher than the front one doesn't fit behind it")
        // Even at its very end, where the pointer comes from the front one.
        let roomy = PilePlan(closed: [100, 100, 100], open: [250, 250, 200], space: 800), rest = cards(roomy, below: 0)
        check([cards(roomy, below: 0, hovered: .init(card: 1, pointer: rest[1].upperBound - 1, height: 250))[2]], [rest[2]])
        let short = PilePlan(closed: [100, 100], open: [900, 200], space: 320)
        check(cards(short, below: 0, hovered: .init(card: 0, pointer: 50, height: 900)), [0...240, 260...460], "but more than a little")
    }

    /// The pointer goes up from card to card, and the last one is much longer than the others.
    func testTheCardsBeforeCloseOnlyAsFarAsTheyMust() {
        let plan = PilePlan(closed: [100, 100, 100, 100], open: [100, 150, 400, 100], space: 1000)
        check(cards(plan, below: 0, hovered: .init(card: 2, pointer: 820, height: 400)), [222...322, 348...448, 474...874, 900...1000])
        check(cards(plan, below: 0, hovered: .init(card: 1, pointer: 440, height: 150)), [306...406, 432...582, 608...874, 900...1000])
        check(cards(plan, below: 0, hovered: .init(card: 0, pointer: 400, height: 100)), [392...492, 518...668, 694...874, 900...1000])
        check(cards(plan, below: 0, hovered: .init(card: 0, pointer: 50, height: 100)), [42...142, 298...448, 474...874, 900...1000], "no card opens further than that")
    }

    /// Whatever the heights and wherever the pointer is, it's on the card that opened, and nothing covers that one.
    func testThePointerIsOnItsCard() {
        let closed: [CGFloat] = [90, 95, 60, 150, 88, 88, 70, 120], open: [CGFloat] = [120, 95, 700, 420, 260, 90, 500, 230]
        // The front card may be lower than those behind it.
        for (space, last) in [(CGFloat(450), CGFloat(230)), (800, 230), (1300, 230), (4000, 230), (450, 53), (800, 53)] {
            let plan = PilePlan(closed: closed.dropLast() + [last], open: open.dropLast() + [last], space: space)
            for below in stride(from: 0, through: plan.length, by: plan.length / 9) {
                let before = cards(plan, below: below), front = before[7]
                for i in open.indices.dropLast() {
                    let height = before[i].upperBound - before[i].lowerBound
                    for pointer in stride(from: 0, to: min(space, front.lowerBound), by: space / 40) {
                        let after = cards(plan, below: below, hovered: .init(card: i, pointer: pointer, height: open[i])), place = after[i]
                        let message = "card \(i) in \(space), \(below) below, pointer at \(pointer)"
                        XCTAssertGreaterThan(place.upperBound - place.lowerBound, min(open[i], height + 140) - 1, message)
                        XCTAssertLessThan(place.upperBound - place.lowerBound, open[i] + 0.01, message)
                        XCTAssertTrue(place.lowerBound - 0.01 <= pointer && pointer <= place.upperBound + 0.01, message)
                        XCTAssertGreaterThan(after[7].lowerBound, front.lowerBound - 0.01, message)
                        for next in after[(i + 1)...] { XCTAssertGreaterThan(next.lowerBound, place.upperBound + 9.99, message) }
                        let end = max(after[7].upperBound - Pile.tail, after[7].lowerBound - 10)
                        for next in after[(i + 1)..<7] { XCTAssertLessThan(next.upperBound, end + 0.01, message) }
                        // On a card that's open anyway, nothing moves.
                        if height > open[i] - 0.5, before[i].lowerBound + 0.1 < pointer, pointer < before[i].upperBound - 0.1 { check(after, before, message) }
                    }
                }
            }
        }
    }

    func testOnlyAPointerThatRestsOpensACard() async {
        let hover = PileHover()
        hover.cards = ["back", "tokens", "limits", "front"]
        hover.places = ["back": 0...90, "tokens": 100...190, "limits": 200...290, "front": 300...500]
        hover.heights = ["back": 200, "tokens": 300, "limits": 90, "front": 200]
        hover.move(to: 150)
        XCTAssertNotNil(hover.waiting)
        XCTAssertNil(hover.card, "not at once")
        hover.move(to: nil)
        XCTAssertNil(hover.waiting, "it only passed by")
        hover.move(to: 150)
        hover.move(to: 160)
        await hover.waiting?.value
        XCTAssertEqual(hover.card, .init(id: "tokens", pointer: 160, height: 300, wasOpen: false))
        XCTAssertTrue(hover.isOpen("tokens"))
        hover.move(to: 195)
        XCTAssertNil(hover.waiting, "between two cards")
        hover.move(to: 250)
        await hover.waiting?.value
        XCTAssertEqual(hover.card?.id, "limits")
        XCTAssertFalse(hover.isOpen("limits"), "it was open")
        // This one only stays open because the pointer was on one behind it.
        hover.places["tokens"] = -110...190
        hover.move(to: 150)
        await hover.waiting?.value
        XCTAssertTrue(hover.isOpen("tokens"))
        hover.places["tokens"] = 100...190
        hover.move(to: 350)
        await hover.waiting?.value
        XCTAssertNil(hover.card, "the front one is always open")
        hover.move(to: 150)
        await hover.waiting?.value
        hover.rest()
        XCTAssertNil(hover.card, "it scrolls")
        hover.move(to: 153)
        XCTAssertNil(hover.waiting, "that was the wheel")
        hover.move(to: 170)
        await hover.waiting?.value
        XCTAssertEqual(hover.card?.id, "tokens")
        hover.move(to: nil)
        await hover.waiting?.value
        XCTAssertNil(hover.card)
    }

    func testNothingMovesInTheMiddleOfAClick() async {
        let hover = PileHover()
        hover.cards = ["tokens", "front"]
        hover.places = ["tokens": 100...190, "front": 200...400]
        hover.heights = ["tokens": 300, "front": 200]
        var isPressed = true
        hover.isPressed = { isPressed }
        hover.move(to: 150)
        await hover.waiting?.value
        XCTAssertNil(hover.card)
        isPressed = false
        hover.move(to: 160)
        await hover.waiting?.value
        XCTAssertNotNil(hover.card)
        // The pointer leaves, and the user clicks in another window at once.
        hover.move(to: nil)
        isPressed = true
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertNotNil(hover.card)
        isPressed = false
        await hover.waiting?.value
        XCTAssertNil(hover.card, "nothing says again that the pointer is gone")
    }

    func testScrollingClosesItButNotAPileThatChanges() async {
        let hover = PileHover()
        hover.cards = ["tokens", "front"]
        hover.places = ["tokens": 100...190, "front": 200...400]
        hover.heights = ["tokens": 300, "front": 200]
        let start = utc("2026-01-02T12:00:00Z")
        hover.scroll(to: 0, length: 900, now: start)
        hover.move(to: 150)
        await hover.waiting?.value
        hover.scroll(to: 0, length: 920, now: start + 60)
        hover.scroll(to: 7, length: 920, now: start + 60.1)
        hover.scroll(to: 0, length: 920, now: start + 60.9)
        XCTAssertNotNil(hover.card, "it only went back to its end")
        hover.scroll(to: 0.6, length: 920, now: start + 70)
        XCTAssertNotNil(hover.card)
        hover.scroll(to: 1.2, length: 920, now: start + 70.1)
        XCTAssertNil(hover.card, "however slowly")
        hover.move(to: 170)
        await hover.waiting?.value
        hover.scroll(to: 1.2, length: 950, now: start + 80)
        hover.scroll(to: 60, length: 950, now: start + 80.5)
        XCTAssertNil(hover.card, "that far it doesn't go by itself")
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

/// The agents' earlier work, as the cards show it.
final class WorkHistoryTests: XCTestCase {
    private let now = utc("2026-01-05T12:00:00Z")
    private let calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// Minutes ago from and to; nil goes on.
    private func block(_ from: Double, _ to: Double?, _ title: String? = nil, said: String? = nil) -> WorkBlock {
        WorkBlock(start: now - from * 60, end: to.map { now - $0 * 60 }, title: title, said: said)
    }

    private func lane(_ id: String, _ blocks: [WorkBlock], waits: [WorkBlock] = [], isThere: Bool = false) -> WorkLane {
        WorkLane(id: id, name: id, isThere: isThere, blocks: blocks, waits: waits)
    }

    func testTurnsWithTheSameTitleAreOnePiece() {
        let day = 24 * 60.0
        let agent = lane("a", [block(day + 60, day + 50, "Maps", said: "Half done."), block(120, 110), block(100, 80, "Maps"), block(70, 50, "Maps", said: "Done."),
                               block(40, 30, "Tests"), block(20, nil, "Tests"), block(10, 10)],
                         waits: [block(200, 190), block(80, 75), block(30, 24), block(5, 2)]).settled(now: now)
        let pieces = agent.pieces(now: now, in: calendar)
        XCTAssertEqual(pieces.map(\.title), ["Tests", nil, "Maps", "Maps"], "the latest first")
        XCTAssertEqual(pieces.map(\.worked), [27, 10, 40, 10].map { $0 * 60 }, "it doesn't work while it waits")
        XCTAssertEqual(pieces.map(\.waited), [9, 0, 5, 0].map { $0 * 60 }, "nobody knows what the first one was about")
        XCTAssertEqual(pieces.map(\.said), [nil, nil, "Done.", "Half done."])
        XCTAssertEqual(pieces.map(\.end), [nil, now - 10 * 60, now - 50 * 60, now - (day + 50) * 60])
    }

    func testOneSessionWorksWhileAnotherOneWaits() {
        var asks = lane("a", [block(130, 120, "Maps")], waits: [block(120, 30)]), works = lane("b", [block(110, 50, "Tests")])
        (asks.name, works.name) = ("atlas-web", "atlas-web")
        let lanes = WorkLog.lanes(of: [WorkLog(lanes: [asks, works])], now: now)
        XCTAssertEqual(lanes.count, 1)
        let pieces = lanes.first?.pieces(now: now, in: calendar) ?? []
        XCTAssertEqual(pieces.map(\.title), ["Tests", "Maps"])
        XCTAssertEqual(pieces.map(\.worked), [60 * 60, 10 * 60])
        XCTAssertEqual(pieces.map(\.waited), [0, 90 * 60])
    }

    func testDaysBeginAtFour() {
        let starts = WorkDay.starts(now: utc("2026-01-05T03:00:00Z"), in: calendar)
        XCTAssertEqual(starts.first, utc("2026-01-04T04:00:00Z"), "the night is part of the day before")
        XCTAssertEqual(starts.last, utc("2025-12-29T04:00:00Z"))
        XCTAssertEqual(WorkDay.ago(utc("2026-01-04T03:59:00Z"), starts), 1)
        XCTAssertEqual(WorkDay.ago(utc("2025-12-01T00:00:00Z"), starts), 7)
    }

    func testTheDaysBefore() {
        let day = 24 * 60.0
        let days = WorkDay.past([lane("a", [block(day + 60, day + 30), block(60, 30)], waits: [block(day + 30, day + 20)]).settled(now: now), lane("b", [block(day + 90, day)]),
                                 lane("c", [block(3 * day, 3 * day - 60)]), lane("d", [block(9 * day, 9 * day - 60)])], now: now, in: calendar)
        XCTAssertEqual(days.map(\.name), ["Yesterday", "3 days ago"])
        XCTAssertEqual(days[0].lanes.map(\.id), ["b", "a"], "the one that worked most first")
        XCTAssertEqual(days[0].lanes[1].blocks.count, 1, "only what it did then")
        XCTAssertEqual([days[0].worked, days[0].waited], [120 * 60, 600])
        // Yesterday from 10:30 to 12:00, and from 11:00 to 11:30.
        XCTAssertEqual(days[0].halfHours.enumerated().filter { $0.element > 0 }.map { [Double($0.offset), $0.element] }, [[13, 1], [14, 2], [15, 1]])
    }

    func testANightIsPartOfTwoDays() {
        // It worked from 22:00 to 1:00 and from 3:00 to 6:00, and has waited since.
        let agent = lane("a", [block(14 * 60, 11 * 60, "Maps"), block(9 * 60, 6 * 60, "Maps")], waits: [block(11 * 60, 9 * 60), block(6 * 60, nil)]).settled(now: now)
        let yesterday = WorkDay.past([agent], now: now, in: calendar)
        XCTAssertEqual(yesterday.map(\.id), [1])
        XCTAssertEqual([yesterday[0].worked, yesterday[0].waited], [4 * 3600, 2 * 3600])
        let later = WorkDay.past([agent], now: now + 2 * 24 * 3600, in: calendar)
        XCTAssertEqual(later.map(\.id), [2, 3])
        XCTAssertEqual(later.map(\.worked), [2 * 3600, 4 * 3600])
        XCTAssertEqual(later[0].waited, 6 * 3600)
        let asked = block(9 * 60, 9 * 60 - 30, "Maps")      // 3:00 to 3:30, and answered at 5:00
        let part = lane("b", [asked], waits: [block(9 * 60 - 30, 7 * 60)]).settled(now: now).blocks[0].part(from: utc("2026-01-05T04:00:00Z"), to: now, now: now)
        XCTAssertEqual(part?.length(now: now), 0)
        XCTAssertEqual(part?.waited, 3600)
    }

    @MainActor
    func testWhatIsOverLiesAtTheBack() {
        let day = 24 * 60.0
        let lanes = [lane("works", [block(day + 60, day), block(20, nil)], isThere: true), lane("put away", [block(50, 40)], isThere: true),
                     lane("before", [block(300, 200)]), lane("one request", [block(100, 100)]), lane("gone since yesterday", [block(day + 200, day + 100), block(90, 90)])]
        let limits = BoardCard(id: "limits", rank: .facts) { _, _ in AnyView(EmptyView()) }
        let pile = BoardCard.pile([limits] + BoardCard.past(lanes, shown: ["works"], now: now, in: calendar))
        XCTAssertEqual(pile.map(\.id), ["past|\(Int(utc("2026-01-04T04:00:00Z").timeIntervalSince1970))", "past|before", "past|put away", "limits"])
    }
}

/// Who worked when, from everything the modules know.
final class WorkLogTests: XCTestCase {
    private let now = utc("2026-01-02T12:00:00Z")

    /// Minutes ago from and to; nil goes on.
    private func block(_ from: Double, _ to: Double?, _ title: String? = nil) -> WorkBlock {
        WorkBlock(start: now - from * 60, end: to.map { now - $0 * 60 }, title: title)
    }

    func testLogsFillInWhatWasntSeen() {
        let seen = WorkLane(id: "a", name: "atlas-web", project: "atlas-web", isThere: true, blocks: [block(60, 40), block(10, nil)])
        let bot = WorkLane(id: "b", name: "Bot", project: "birdwatch", isThere: true, blocks: [])
        let away = WorkLane(id: "c", name: "Bot", place: "PC", isHere: false, project: "tide-tables", isThere: true)
        let logged = ["atlas-web": [block(120, 30), block(9, 1)], "birdwatch": [block(200, 190)], "tide-tables": [block(300, 300)]]
        let lanes = WorkLog.lanes(of: [WorkLog(lanes: [seen, bot, away]), WorkLog(logged: logged)], now: now)
        XCTAssertEqual(lanes.map(\.id), ["a", "b", "c", "logged|tide-tables"])
        XCTAssertEqual(lanes[0].blocks, [block(120, 60), block(60, 40), block(40, 30), block(10, nil)])
        XCTAssertEqual(lanes[1].blocks, logged["birdwatch"])
        XCTAssertEqual(lanes[3].blocks, logged["tide-tables"], "a single request counts too")
    }

    func testLogsOfAnEarlierProjectAreTheSameWork() {
        var before = block(100, 60, "Import the birds")
        before.projects = ["birdwatch", "tide-tables"]
        let agent = WorkLane(id: "a", name: "Bot", project: "atlas-web", isThere: true, blocks: [before, block(20, nil)])
        let logged = ["birdwatch": [block(99, 61)], "atlas-web": [block(19, 5)]]
        let lanes = WorkLog.lanes(of: [WorkLog(lanes: [agent]), WorkLog(logged: logged)], now: now)
        XCTAssertEqual(lanes.map(\.id), ["a"])
        XCTAssertEqual(lanes.first?.blocks, agent.blocks)
        let more = WorkLog.lanes(of: [WorkLog(lanes: [agent]), WorkLog(logged: ["birdwatch": [block(200, 180)]])], now: now)
        XCTAssertEqual(more.map(\.blocks.count), [3], "it was there")
        let longAgo = ["birdwatch": [block(3000, 2900)], "atlas-web": [block(3000, 2900)]]
        let own = WorkLog.lanes(of: [WorkLog(lanes: [agent]), WorkLog(logged: longAgo)], now: now)
        XCTAssertEqual(own.map(\.id), ["a", "logged|atlas-web", "logged|birdwatch"], "that was someone else")
    }

    /// Its turns were a few minutes apart, but in the logs that's one block.
    func testShortRestsAreNoWork() {
        let agent = WorkLane(id: "a", name: "atlas-web", project: "atlas-web", isThere: true, blocks: [block(100, 60), block(52, 30)])
        let lanes = WorkLog.lanes(of: [WorkLog(lanes: [agent]), WorkLog(logged: ["atlas-web": [block(130, 31)]])], now: now)
        XCTAssertEqual(lanes.first?.blocks, [block(130, 100)] + agent.blocks)
    }

    func testEarlierSessionsOfAnAgentShareItsLane() {
        let live = WorkLane(id: "a", name: "atlas-web", place: "mac", isThere: true, blocks: [block(10, 2)])
        let earlier = WorkLane(id: "b", name: "atlas-web", place: "mac", blocks: [block(90, 70)])
        let elsewhere = WorkLane(id: "c", name: "atlas-web", place: "pc", blocks: [block(50, 40)])
        let lanes = WorkLog.lanes(of: [WorkLog(lanes: [elsewhere, earlier, live])], now: now)
        XCTAssertEqual(lanes.map(\.id), ["a", "c"])
        XCTAssertEqual(lanes[0].blocks, [block(90, 70), block(10, 2)])
    }

    func testRequestsCloseTogetherAreOneBlock() {
        func entry(_ minutesAgo: Double, _ project: String) -> UsageEntry {
            UsageEntry(key: "\(minutesAgo)", tool: .codex, timestamp: now - minutesAgo * 60, model: "m", project: project)
        }
        let worked = UsageStore.worked([entry(60, "a"), entry(55, "a"), entry(54, "b"), entry(46, "a"), entry(20, "a")])
        XCTAssertEqual(worked, ["a": [block(60, 46), block(20, 20)], "b": [block(54, 54)]])
    }
}
