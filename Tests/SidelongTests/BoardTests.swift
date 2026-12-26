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

    func testFreeHeightGoesBetweenTheCardsAndThenAbove() {
        let tight = Pile.frames([60, 60, 200], width: 400, height: 340)
        XCTAssertEqual(tight.map(\.minY), [0, 70, 140])
        XCTAssertEqual(tight[0].maxY, tight[1].minY + Pile.overlap, "the next one covers its corners")
        XCTAssertEqual(tight[2], CGRect(x: 0, y: 140, width: 400, height: 200))
        XCTAssertEqual(Pile.frames([60, 60, 200], width: 400, height: 1000).last?.maxY, 1000, "the front is at the bottom")
        XCTAssertEqual(Pile.frames([600, 600], width: 400, height: 1000).map(\.minY), [0, 600], "more than fits scrolls")
        XCTAssertEqual(Pile.frames([80], width: 400, height: 100), [CGRect(x: 0, y: 20, width: 400, height: 80)])
        XCTAssertEqual(Pile.frames([], width: 400, height: 100), [])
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
