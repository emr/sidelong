import XCTest
@testable import Sidelong

/// What the requests in the logs add up to, with made-up ones.
final class UsageTotalsTests: XCTestCase {
    private func entry(_ time: String, _ tokens: Int, _ tool: AITool = .claudeCode, model: String = "claude-opus-5-5", project: String = "atlas-web") -> UsageEntry {
        UsageEntry(key: time, tool: tool, timestamp: utc(time), model: model, project: project, input: tokens)
    }

    func testDayWeekAndMonth() {
        let entries = [entry("2026-02-08T23:59:59Z", 1), entry("2026-02-09T00:00:00Z", 10), entry("2026-02-28T23:59:59Z", 100), entry("2026-03-01T00:00:00Z", 1000),
                       entry("2026-03-03T23:59:59Z", 10_000), entry("2026-03-04T00:00:00Z", 100_000), entry("2026-03-10T00:00:00Z", 1_000_000)]
        let totals = UsageTotals(entries, now: utc("2026-03-10T15:00:00Z"), in: .utc)
        XCTAssertEqual(totals.today, 1_000_000)
        XCTAssertEqual(totals.week, 1_100_000, "today and the 6 days before")
        XCTAssertEqual(totals.month, 1_111_110, "today and the 29 days before")
        XCTAssertEqual(totals.byModel, [Breakdown(name: "Opus 5.5", tokens: totals.month)], "the lists are about the same days")
    }

    func testDaysWithoutUseHaveNoBucket() {
        let totals = UsageTotals([entry("2026-03-01T10:00:00Z", 1), entry("2026-03-08T10:00:00Z", 2), entry("2026-03-08T11:00:00Z", 3)], now: utc("2026-03-10T15:00:00Z"), in: .utc)
        XCTAssertEqual(totals.today, 0)
        XCTAssertEqual(totals.daily, [DayBucket(day: utc("2026-03-01T00:00:00Z"), model: "Opus 5.5", tokens: 1), DayBucket(day: utc("2026-03-08T00:00:00Z"), model: "Opus 5.5", tokens: 5)])
        XCTAssertEqual(UsageTotals([], now: utc("2026-03-10T15:00:00Z"), in: .utc), UsageTotals())
    }

    func testTheMostUsedFirst() {
        let entries = [entry("2026-03-09T10:00:00Z", 5, .codex, model: "gpt-6", project: "birdwatch"), entry("2026-03-09T11:00:00Z", 2, model: "claude-opus-5-5-20260101"),
                       entry("2026-03-10T10:00:00Z", 4, project: "tide-tables"), entry("2026-03-10T11:00:00Z", 1, .codex, model: "gpt-6", project: "birdwatch")]
        let totals = UsageTotals(entries, now: utc("2026-03-10T15:00:00Z"), in: .utc)
        XCTAssertEqual(totals.byModel, [Breakdown(name: "GPT-6", tokens: 6), Breakdown(name: "Opus 5.5", tokens: 6)], "by name where it's the same")
        XCTAssertEqual(totals.byProject, [Breakdown(name: "birdwatch", tokens: 6), Breakdown(name: "tide-tables", tokens: 4), Breakdown(name: "atlas-web", tokens: 2)])
        XCTAssertEqual(totals.byTool.map(\.name), ["Claude Code", "Codex"])
        XCTAssertEqual(totals.daily.map(\.model), ["GPT-6", "Opus 5.5", "GPT-6", "Opus 5.5"], "every day in the order of the list")
        XCTAssertEqual(totals.daily.map(\.tokens), [5, 2, 1, 4])
    }

    // MARK: What the store reads

    func testSummary() {
        let now = utc("2026-03-10T15:00:00Z")
        let entries = [entry("2026-03-01T10:00:00Z", 1, .codex, model: "gpt-6"), entry("2026-03-09T23:59:00Z", 10), entry("2026-03-10T00:01:00Z", 100),
                       entry("2026-03-10T09:00:00Z", 1000, .codex, model: "gpt-6"), entry("2026-03-10T10:00:00Z", 10_000, .gemini, model: "gemini-3-pro")]
        let all = UsageSummary(entries, .init(), now: now, in: .utc)
        XCTAssertEqual(all.totals, UsageTotals(entries, now: now, in: .utc))
        XCTAssertEqual(all.tools.map(\.tool), [.gemini, .codex, .claudeCode], "the one used last first")
        XCTAssertEqual(all.worked["atlas-web"]?.map(\.start), entries.dropFirst().map(\.timestamp).filter { $0 != entries[2].timestamp }, "of the last week")
        // Without a tool that the user turned off.
        let some = UsageSummary(entries, .init(version: 1, hidden: [AITool.gemini.id]), now: now, in: .utc)
        XCTAssertEqual(some.totals, UsageTotals(entries.dropLast(), now: now, in: .utc))
        XCTAssertEqual(some.tools.map(\.tool), [.codex, .claudeCode])
        XCTAssertEqual(UsageSummary([], .init(), now: now).tools, [])
    }

    func testUsedSinceAnyTime() {
        var usage = ToolUsage(.claudeCode)
        for (time, tokens) in [("08:00", 1), ("09:00", 10), ("09:00", 100), ("10:00", 1000)] { usage.add(entry("2026-03-10T\(time):00Z", tokens)) }
        func since(_ time: String) -> LimitUsage { usage.since(utc("2026-03-10T\(time):00Z")) }
        XCTAssertEqual(since("07:00"), LimitUsage(tokens: 1111, requests: 4))
        XCTAssertEqual(since("08:01"), LimitUsage(tokens: 1110, requests: 3))
        XCTAssertEqual(since("09:00"), LimitUsage(tokens: 1110, requests: 3), "from then on")
        XCTAssertEqual(since("10:00"), LimitUsage(tokens: 1000, requests: 1))
        XCTAssertEqual(since("10:01"), LimitUsage())
    }
}
