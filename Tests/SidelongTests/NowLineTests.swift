import SwiftUI
import XCTest
@testable import Sidelong

/// Where things lie around the line that is now.
@MainActor
final class NowLineTests: XCTestCase {
    private let now = utc("2026-01-02T12:00:00Z")

    private func bar(_ used: Double?, from start: Double?, to end: Double?) -> LimitBar {
        let l = UsageLimit(id: "l", tool: .codex, label: "5h", usedPercent: used, windowStart: start.map { now + $0 * 3600 },
                           resetsAt: end.map { now + $0 * 3600 })
        return LimitBar(l, LimitPace(l, now: now))
    }

    func testALimitsBarSlidesWithTime() {
        XCTAssertEqual(bar(25, from: -5, to: 5), LimitBar(start: -0.5, usedTo: -0.25, warns: false))
        XCTAssertEqual(bar(75, from: -5, to: 5), LimitBar(start: -0.5, usedTo: 0.25, warns: true))
        XCTAssertEqual(bar(100, from: -5, to: 5), LimitBar(start: -0.5, usedTo: 0.5, warns: true))
        XCTAssertEqual(bar(75, from: -10, to: 0), LimitBar(start: -1, usedTo: -0.25, warns: false), "its window has ended")
    }

    func testALimitWithoutAKnownWindow() {
        XCTAssertEqual(bar(0, from: nil, to: nil), LimitBar(start: 0, usedTo: 0, warns: false), "it's all ahead")
        XCTAssertEqual(bar(50, from: nil, to: nil), LimitBar(start: -0.5, usedTo: 0, warns: false))
        XCTAssertEqual(bar(95, from: nil, to: nil), LimitBar(start: -0.95, usedTo: 0, warns: true))
    }

    func testDaysWithoutUseKeepTheirPlace() {
        func part(_ value: Double) -> BarPart { BarPart(id: "\(value)", value: value, color: .blue) }
        let days = DayBar.last(4, until: now, in: APICostModule.utc, [
            (utc("2026-01-02T01:00:00Z"), part(1)), (utc("2026-01-02T02:00:00Z"), part(2)), (utc("2025-12-31T23:00:00Z"), part(3)),
            (utc("2025-12-29T23:00:00Z"), part(4)), (utc("2026-01-03T00:00:00Z"), part(5)),
        ])
        XCTAssertEqual(days.map(\.total), [0, 3, 0, 3])
        XCTAssertEqual(days[3].parts.map(\.value), [1, 2])
        XCTAssertTrue(DayBar.most(Array(days.dropLast()), until: utc("2026-01-01T12:00:00Z"), in: APICostModule.utc) { "\(Int($0))" }!.hasSuffix(": 3"))
        XCTAssertNil(DayBar.most([DayBar()], until: now, in: APICostModule.utc) { "\($0)" })
    }

    func testHalfHoursHaveRoom() {
        func minutesAgo(_ now: Date) -> [Double] { TurnTicks.halfHours(before: now, in: APICostModule.utc).map { now.timeIntervalSince($0) / 60 } }
        XCTAssertEqual(minutesAgo(now), [90, 60, 30])
        XCTAssertEqual(minutesAgo(now + 9 * 60), [99, 69, 39])
        XCTAssertEqual(minutesAgo(now + 45 * 60), [105, 75, 45, 15])
    }

    func testTicksReadLikeTheClock() {
        func text(_ locale: String) -> String {
            var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: Locale(identifier: locale))
            style.timeZone = APICostModule.utc.timeZone
            return TurnTicks.text(utc("2026-01-02T18:30:00Z"), style)
        }
        XCTAssertEqual(text("en_US"), "6:30")
        XCTAssertEqual(text("de_DE"), "18:30")
    }

    func testShortToolNames() {
        XCTAssertEqual([AITool.claudeCode, .codex, .gemini, .grok, .openCode].map(\.shortName), ["Claude", "Codex", "Gemini", "Grok", "OpenCode"])
    }
}
