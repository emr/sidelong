import SwiftUI
import XCTest
@testable import Sidelong

/// The agents' earlier work, as the cards show it.
final class WorkHistoryTests: XCTestCase {
    private let now = utc("2026-01-05T12:00:00Z")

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
        let pieces = agent.pieces(now: now, in: .utc)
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
        let pieces = lanes.first?.pieces(now: now, in: .utc) ?? []
        XCTAssertEqual(pieces.map(\.title), ["Tests", "Maps"])
        XCTAssertEqual(pieces.map(\.worked), [60 * 60, 10 * 60])
        XCTAssertEqual(pieces.map(\.waited), [0, 90 * 60])
    }

    func testOneMoreTakesNoMoreRoomThanTheButton() {
        XCTAssertEqual((3...7).map { Array(1...$0).shortened(to: 4).count }, [3, 4, 5, 4, 4])
        XCTAssertEqual([3, 1, 2].shortened(to: 1), [3], "the first ones")
        XCTAssertEqual([Int]().shortened(to: 4), [])
    }

    func testDaysBeginAtFour() {
        let starts = WorkDay.starts(now: utc("2026-01-05T03:00:00Z"), in: .utc)
        XCTAssertEqual(starts.first, utc("2026-01-04T04:00:00Z"), "the night is part of the day before")
        XCTAssertEqual(starts.last, utc("2025-12-29T04:00:00Z"))
        XCTAssertEqual(WorkDay.ago(utc("2026-01-04T03:59:00Z"), starts), 1)
        XCTAssertEqual(WorkDay.ago(utc("2025-12-01T00:00:00Z"), starts), 7)
    }

    func testTheDaysBefore() {
        let day = 24 * 60.0
        let days = WorkDay.all([lane("a", [block(day + 60, day + 30), block(60, 30)], waits: [block(day + 30, day + 20)]).settled(now: now), lane("b", [block(day + 90, day)]),
                                 lane("c", [block(3 * day, 3 * day - 60)]), lane("d", [block(9 * day, 9 * day - 60)])], besides: ["a"], now: now, in: .utc)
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
        let days = WorkDay.all([agent], now: now, in: .utc)
        XCTAssertEqual(days.map(\.id), [0, 1])
        XCTAssertEqual(days.map(\.worked), [2 * 3600, 4 * 3600])
        XCTAssertEqual(days[1].waited, 2 * 3600)
        let later = WorkDay.all([agent], now: now + 2 * 24 * 3600, in: .utc)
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
        let pile = BoardCard.pile([limits] + BoardCard.past(lanes, shown: ["works"], now: now, in: .utc))
        let today = utc("2026-01-05T04:00:00Z"), yesterday = utc("2026-01-04T04:00:00Z")
        XCTAssertEqual(pile.map(\.id), [yesterday, today].map { "past|\(Int($0.timeIntervalSince1970))" } + ["limits"])
        let days = WorkDay.all(lanes, besides: ["works"], now: now, in: .utc)
        XCTAssertEqual(days[0].lanes.map(\.id), ["put away", "before"], "of today the latest first")
        XCTAssertEqual(days[1].lanes.map(\.id), ["gone since yesterday", "works"], "yesterday is about everyone")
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

    func testThreadsOfAProjectAreOneAgent() {
        // One waits while the other works, so each one's waits are its own.
        var asks = WorkLane(id: "garden", name: "Garden", place: "cloud", isHere: false, isThere: true, blocks: [block(60, 40, "Water the plants")])
        asks.waits = [block(40, 10)]
        let works = WorkLane(id: "garden", name: "Garden", place: "cloud", isHere: false, isThere: true, blocks: [block(50, nil, "Plant the beds")])
        let gone = WorkLane(id: "gone", name: "Garden", place: "cloud", isHere: false, blocks: [block(90, 80, "Order seeds")])
        let lanes = WorkLog.lanes(of: [WorkLog(lanes: [asks, works, gone])], now: now)
        XCTAssertEqual(lanes.map(\.id), ["garden"])
        XCTAssertEqual(lanes[0].blocks.map(\.title), ["Order seeds", "Water the plants", "Plant the beds"])
        XCTAssertEqual(lanes[0].blocks.map(\.waited), [0, 30 * 60, 0])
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
        let worked = UsageTotals.worked([entry(60, "a"), entry(55, "a"), entry(54, "b"), entry(46, "a"), entry(20, "a")])
        XCTAssertEqual(worked, ["a": [block(60, 46), block(20, 20)], "b": [block(54, 54)]])
    }
}
