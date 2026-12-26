import SwiftUI
import XCTest
@testable import Sidelong

/// The order and place of the cards in the Stack view.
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

/// The agents' earlier work, as the Stack view shows it.
final class WorkHistoryTests: XCTestCase {
    private let now = utc("2026-01-05T12:00:00Z")
    private let calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// Minutes ago from and to; nil goes on.
    private func block(_ from: Double, _ to: Double?, _ title: String? = nil, said: String? = nil) -> DayBlock {
        DayBlock(start: now - from * 60, end: to.map { now - $0 * 60 }, title: title, said: said)
    }

    private func lane(_ id: String, _ blocks: [DayBlock], waits: [DayBlock] = [], state: DayLane.State? = nil) -> DayLane {
        DayLane(id: id, name: id, state: state, blocks: blocks, waits: waits)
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
        let lanes = DayPlan.lanes(of: [DayPlan(lanes: [asks, works])], now: now)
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
        let lanes = [lane("works", [block(day + 60, day), block(20, nil)], state: .working), lane("put away", [block(50, 40)], state: .done),
                     lane("before", [block(300, 200)]), lane("one request", [block(100, 100)]), lane("gone since yesterday", [block(day + 200, day + 100), block(90, 90)])]
        let limits = BoardCard(id: "limits", rank: .facts) { _, _ in AnyView(EmptyView()) }
        let pile = BoardCard.pile([limits] + BoardCard.past(lanes, shown: ["works"], now: now, in: calendar))
        XCTAssertEqual(pile.map(\.id), ["past|\(Int(utc("2026-01-04T04:00:00Z").timeIntervalSince1970))", "past|before", "past|put away", "limits"])
    }
}

/// What the Day view makes of what the modules know.
final class DayPlanTests: XCTestCase {
    private let now = utc("2026-01-02T12:00:00Z")
    private let calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// Minutes ago from and to; nil goes on.
    private func block(_ from: Double, _ to: Double?, _ title: String? = nil) -> DayBlock {
        DayBlock(start: now - from * 60, end: to.map { now - $0 * 60 }, title: title)
    }

    func testLogsFillInWhatWasntSeen() {
        let seen = DayLane(id: "a", name: "atlas-web", project: "atlas-web", state: .working, blocks: [block(60, 40), block(10, nil)])
        let bot = DayLane(id: "b", name: "Bot", project: "birdwatch", state: .done, blocks: [])
        let away = DayLane(id: "c", name: "Bot", place: "PC", isHere: false, project: "tide-tables", state: .working)
        let logged = ["atlas-web": [block(120, 30), block(9, 1)], "birdwatch": [block(200, 190)], "tide-tables": [block(300, 300)]]
        let lanes = DayPlan.lanes(of: [DayPlan(lanes: [seen, bot, away]), DayPlan(logged: logged)], now: now)
        XCTAssertEqual(lanes.map(\.id), ["a", "c", "b", "logged|tide-tables"])
        XCTAssertEqual(lanes[0].blocks, [block(120, 60), block(60, 40), block(40, 30), block(10, nil)])
        XCTAssertEqual(lanes[2].blocks, logged["birdwatch"])
        XCTAssertEqual(lanes[3].blocks, logged["tide-tables"], "a single request counts too")
    }

    func testLogsOfAnEarlierProjectAreTheSameWork() {
        var before = block(100, 60, "Import the birds")
        before.projects = ["birdwatch", "tide-tables"]
        let agent = DayLane(id: "a", name: "Bot", project: "atlas-web", state: .working, blocks: [before, block(20, nil)])
        let logged = ["birdwatch": [block(99, 61)], "atlas-web": [block(19, 5)]]
        let lanes = DayPlan.lanes(of: [DayPlan(lanes: [agent]), DayPlan(logged: logged)], now: now)
        XCTAssertEqual(lanes.map(\.id), ["a"])
        XCTAssertEqual(lanes.first?.blocks, agent.blocks)
        let more = DayPlan.lanes(of: [DayPlan(lanes: [agent]), DayPlan(logged: ["birdwatch": [block(200, 180)]])], now: now)
        XCTAssertEqual(more.map(\.blocks.count), [3], "it was there")
        let longAgo = ["birdwatch": [block(3000, 2900)], "atlas-web": [block(3000, 2900)]]
        let own = DayPlan.lanes(of: [DayPlan(lanes: [agent]), DayPlan(logged: longAgo)], now: now)
        XCTAssertEqual(own.map(\.id), ["a", "logged|atlas-web", "logged|birdwatch"], "that was someone else")
    }

    /// Its turns were a few minutes apart, but in the logs that's one block.
    func testShortRestsAreNoWork() {
        let agent = DayLane(id: "a", name: "atlas-web", project: "atlas-web", state: .done, blocks: [block(100, 60), block(52, 30)])
        let lanes = DayPlan.lanes(of: [DayPlan(lanes: [agent]), DayPlan(logged: ["atlas-web": [block(130, 31)]])], now: now)
        XCTAssertEqual(lanes.first?.blocks, [block(130, 100)] + agent.blocks)
    }

    func testTheOneThatWaitedLongestIsFirst() {
        func lane(_ id: String, _ state: DayLane.State, since minutes: Double, _ blocks: [DayBlock]) -> DayLane {
            DayLane(id: id, name: id, state: state, since: now - minutes * 60, blocks: blocks)
        }
        let lanes = DayPlan.lanes(of: [DayPlan(lanes: [
            lane("b", .working, since: 3, [block(3, nil)]), lane("a", .working, since: 9, [block(9, nil)]), lane("done", .done, since: 5, [block(30, 5)]),
            DayLane(id: "asked once", name: "asked once", state: .needsYou), lane("asked now", .needsYou, since: 1, [block(40, 1)]), lane("asked before", .needsYou, since: 20, [block(30, 20)]),
        ])], now: now)
        XCTAssertEqual(lanes.map(\.id), ["asked once", "asked before", "asked now", "a", "b", "done"])
    }

    func testEarlierSessionsOfAnAgentShareItsColumn() {
        let live = DayLane(id: "a", name: "atlas-web", place: "mac", state: .needsYou, blocks: [block(10, 2)])
        let earlier = DayLane(id: "b", name: "atlas-web", place: "mac", blocks: [block(90, 70)])
        let elsewhere = DayLane(id: "c", name: "atlas-web", place: "pc", blocks: [block(50, 40)])
        let lanes = DayPlan.lanes(of: [DayPlan(lanes: [elsewhere, earlier, live])], now: now)
        XCTAssertEqual(lanes.map(\.id), ["a", "c"])
        XCTAssertEqual(lanes[0].blocks, [block(90, 70), block(10, 2)])
    }

    func testTheDayBeginsWithTheFirstWork() {
        func hours(_ range: DayScale.Range, _ blocks: [DayBlock], at now: Date) -> Double {
            now.timeIntervalSince(DayScale(range, blocks, now: now, in: calendar).start) / 3600
        }
        XCTAssertEqual(hours(.short, [], at: now), 3)
        XCTAssertEqual(hours(.medium, [block(600, 590)], at: now), 8)
        XCTAssertEqual(hours(.day, [], at: now), 3)
        XCTAssertEqual(hours(.day, [block(290, 280)], at: now), 5, "from the full hour")
        XCTAssertEqual(hours(.day, [block(700, 100)], at: now), 8, "the night before isn't part of it")
        XCTAssertEqual(hours(.day, [block(120, 100)], at: utc("2026-01-03T02:00:00Z")), 16, "the evening goes on past midnight")
    }

    func testHoursAreFarEnoughApart() {
        func hours(_ range: DayScale.Range, _ gap: Double) -> [Double] {
            DayScale(range, [], now: now + 600, in: calendar).hours(gap: gap, in: calendar).map { now.timeIntervalSince($0) / 3600 }
        }
        XCTAssertEqual(hours(.short, 0.1), [2.5, 2, 1.5, 1, 0.5, 0])
        XCTAssertEqual(hours(.medium, 0.1), [7, 6, 5, 4, 3, 2, 1])
        XCTAssertEqual(hours(.medium, 0.2), [6, 4, 2])
        XCTAssertEqual(hours(.medium, 50), [], "no room at all")
    }

    func testTurnsCloseTogetherAreOneBar() {
        let scale = DayScale(.short, [], now: now)      // 180 minutes
        let bars = scale.bars([block(400, 200), block(200, 170, "Old"), block(100, 80, "Long"), block(79, 78, "Short"), block(30, 30), block(1, nil, "Now")], height: 180)
            .map { DayScale.Bar(from: $0.from.rounded(), to: $0.to.rounded(), title: $0.title, isOpen: $0.isOpen) }
        XCTAssertEqual(bars, [.init(from: 0, to: 10, title: "Old"), .init(from: 80, to: 102, title: "Long"), .init(from: 146, to: 150),
                              .init(from: 176, to: 180, title: "Now", isOpen: true)])
    }

    func testLimitsThatStartOverTogetherAreOneEvent() {
        func limit(_ label: String, _ used: Double, from start: Double, to end: Double) -> UsageLimit {
            UsageLimit(id: label, tool: .claudeCode, label: label, usedPercent: used, windowStart: now + start * 3600, resetsAt: now + end * 3600)
        }
        let events = UsageEvents.events(ToolLimits(tool: .claudeCode, limits: [limit("5h", 10, from: -3, to: 2), limit("Week", 80, from: -96, to: 72),
                                                                             limit("Opus", 20, from: -96, to: 72.01)]), now: now)
        XCTAssertEqual(events.map(\.title), ["Claude starts over", "Claude starts over", "Claude runs out"])
        XCTAssertEqual(events.map(\.detail), ["5h: 10% used", "Week: 80% used · Opus: 20% used", "Week: 80% used"])
        XCTAssertEqual(events.map(\.isWarning), [false, false, true])
        XCTAssertEqual(events[2].date.timeIntervalSince(now), 24 * 3600, accuracy: 1)
    }

    func testRequestsCloseTogetherAreOneBlock() {
        func entry(_ minutesAgo: Double, _ project: String) -> UsageEntry {
            UsageEntry(key: "\(minutesAgo)", tool: .codex, timestamp: now - minutesAgo * 60, model: "m", project: project)
        }
        let worked = UsageStore.worked([entry(60, "a"), entry(55, "a"), entry(54, "b"), entry(46, "a"), entry(20, "a")])
        XCTAssertEqual(worked, ["a": [block(60, 46), block(20, 20)], "b": [block(54, 54)]])
    }
}
