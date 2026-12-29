import XCTest
@testable import Sidelong

/// Every service's answer, with made-up numbers.
final class LimitsTests: XCTestCase {
    func testClaude() {
        let limits = ClaudeLimits().parse(json(#"""
            {"limits":[{"kind":"session","percent":42,"severity":"normal","resets_at":"2026-01-02T15:00:00.123456+00:00"},
                       {"kind":"weekly_all","percent":80.5,"severity":"warning","resets_at":"2026-01-05T00:00:00Z"},
                       {"kind":"weekly_scoped","percent":10,"scope":{"model":{"display_name":"Opus"}}}]}
            """#))
        XCTAssertEqual(limits.map(\.label), ["5h", "Week", "Opus"])
        XCTAssertEqual(limits.map(\.usedPercent), [42, 80.5, 10])
        XCTAssertEqual(limits[1].severity, .warning)
        XCTAssertEqual(limits[1].windowStart, utc("2025-12-29T00:00:00Z"))
        let old = ClaudeLimits().parse(json(#"{"five_hour":{"utilization":12,"resets_at":null},"seven_day_opus":{"utilization":3}}"#))
        XCTAssertEqual(old.map(\.label), ["5h", "Opus"])
    }

    func testClaudesWindowFromTheLogs() {
        let now = utc("2026-01-02T12:00:00Z")
        // The second message of the day is in the first one's window. The third opens the next, at the hour.
        let times = ["01:00", "05:10", "06:00", "10:30", "11:50"].map { utc("2026-01-02T\($0):00Z") }
        let start = Calendar.current.dateInterval(of: .hour, for: times[3])!.start
        let limit = ClaudeLimits.estimate(from: times, now: now)
        XCTAssertEqual(limit?.key, "claude-code:session")
        XCTAssertEqual(limit?.label, "5h")
        XCTAssertEqual(limit?.windowStart, start)
        XCTAssertEqual(limit?.resetsAt, start + 5 * 3600)
        XCTAssertEqual(limit?.isEstimated, true)
        XCTAssertNil(limit?.usedPercent)
        XCTAssertEqual(limit, ClaudeLimits.estimate(from: times, now: now + 60), "the same until it's over")
        XCTAssertNil(ClaudeLimits.estimate(from: times, now: now + 4 * 3600), "it's over")
        XCTAssertNil(ClaudeLimits.estimate(from: [], now: now))
    }

    func testCodex() throws {
        let reading = try CodexLimits().parse(json(#"""
            {"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":12,"limit_window_seconds":18000,"reset_at":1767348000},
                                              "secondary_window":{"used_percent":40,"limit_window_seconds":604800,"reset_at":1767434400}},
             "additional_rate_limits":[{"limit_name":"gpt-6-spark","rate_limit":{"primary_window":{"used_percent":1,"limit_window_seconds":18000}}},
                                       {"rate_limit":{"primary_window":{"used_percent":2,"limit_window_seconds":18000}}},
                                       {"rate_limit":{"primary_window":{"used_percent":3,"limit_window_seconds":18000}}}]}
            """#))
        XCTAssertEqual(reading.plan, "Plus")
        XCTAssertEqual(reading.limits.map(\.label), ["5h", "Week", "GPT-6 Spark 5h", "5h", "5h"])
        XCTAssertEqual(Set(reading.limits.map(\.key)).count, 5, "each has an id of its own")
        XCTAssertEqual(reading.limits[0].resetsAt, utc("2026-01-02T10:00:00Z"))
        XCTAssertThrowsError(try CodexLimits().parse(json("{}")))
    }

    func testCodexFallsBackToItsLog() throws {
        let home = try FakeHome()
        try home.write("sessions/2026/01/02/rollout-a.jsonl", #"""
            {"timestamp":"2026-01-02T09:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"plan_type":"pro","primary":{"used_percent":12.5,"window_minutes":300,"resets_at":1767348000},"secondary":{"used_percent":40,"window_minutes":10080,"resets_at":1767434400}}}}
            """#)
        let client = CodexLimits(root: home.url)
        XCTAssertEqual(client.lastLogged(now: utc("2026-01-02T09:30:00Z"))?.limits.map(\.usedPercent), [12.5, 40])
        // The 5-hour window has reset since.
        XCTAssertEqual(client.lastLogged(now: utc("2026-01-02T11:00:00Z"))?.limits.map(\.label), ["Week"])
        XCTAssertNil(client.lastLogged(now: utc("2026-02-01T00:00:00Z")))
    }

    func testCopilot() throws {
        let reading = try CopilotLimits().parse(json(#"""
            {"copilot_plan":"individual_pro","quota_reset_date":"2026-02-01","quota_snapshots":{
              "premium_interactions":{"percent_remaining":75,"entitlement":300,"unlimited":false},"chat":{"percent_remaining":100,"entitlement":0,"unlimited":true}}}
            """#))
        XCTAssertEqual(reading.plan, "Individual Pro")
        XCTAssertEqual(reading.limits.count, 1)
        XCTAssertEqual(reading.limits[0].used, 75)
        XCTAssertEqual(reading.limits[0].amount, "75 of 300")
        XCTAssertEqual(reading.limits[0].windowStart, utc("2026-01-01T00:00:00Z"))
    }

    func testCopilotSendsOnlyGitHubLogins() throws {
        let home = try FakeHome()
        let client = CopilotLimits(root: home.url)
        try home.write("hosts.json", #"{"github.example.com":{"oauth_token":"company"}}"#)
        XCTAssertNil(client.token())
        try home.write("apps.json", #"{"github.com:app":{"oauth_token":"mine"}}"#)
        XCTAssertEqual(client.token(), "mine")
    }

    func testCursor() throws {
        let reading = try CursorLimits().parse(json(#"""
            {"membershipType":"pro","billingCycleStart":"2026-01-01T00:00:00.000Z","billingCycleEnd":"2026-02-01T00:00:00.000Z",
             "individualUsage":{"plan":{"used":500,"limit":2000,"autoPercentUsed":10,"apiPercentUsed":60},"onDemand":{"enabled":false,"used":1,"limit":2}}}
            """#))
        XCTAssertEqual(reading.limits.map(\.label), ["Month", "Auto", "API"])
        XCTAssertEqual(reading.limits.map(\.usedPercent), [60, 10, 60])
    }

    func testCursorCookie() throws {
        func token(_ claims: String) -> String { "h.\(Data(claims.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")).s" }
        let now = utc("2026-01-02T00:00:00Z"), good = token(#"{"sub":"auth0|user_1","exp":1767434400}"#)
        XCTAssertEqual(try CursorLimits.cookie(good, now: now), "WorkosCursorSessionToken=user_1%3A%3A\(good)")
        XCTAssertNil(try CursorLimits.cookie("cursor-safe-storage:v1:abc", now: now))
        XCTAssertNil(try CursorLimits.cookie(token(#"{"sub":"a; x=y"}"#), now: now))
        XCTAssertThrowsError(try CursorLimits.cookie(token(#"{"sub":"a","exp":1}"#), now: now))
    }

    func testGeminiShowsASharedLimitOnce() {
        let limits = GeminiLimits().parse(json(#"""
            {"buckets":[{"modelId":"gemini-3-pro","remainingFraction":0.75,"resetTime":"2026-01-03T00:00:00Z"},
                        {"modelId":"gemini-3-pro-preview","remainingFraction":0.75,"resetTime":"2026-01-03T00:00:00Z"},
                        {"modelId":"gemini-3-flash","remainingFraction":1}]}
            """#))
        XCTAssertEqual(limits.map(\.label), ["3 Flash", "3 Pro"])
        XCTAssertEqual(limits.map(\.usedPercent), [0, 25])
    }

    func testGrok() throws {
        let reading = try GrokLimits().parse(json(#"{"config":{"creditUsagePercent":33,"subscriptionTier":"supergrok_heavy","currentPeriod":{"start":"2026-01-01T00:00:00Z","end":"2026-01-08T00:00:00Z"}}}"#))
        XCTAssertEqual(reading.limits.map(\.label), ["Week"])
        XCTAssertEqual(reading.plan, "Supergrok Heavy")
    }

    func testKimi() throws {
        let reading = try KimiLimits().parse(json(#"""
            {"user":{"membership":{"level":"LEVEL_INTERMEDIATE"}},"usage":{"limit":"1000","used":"250","resetTime":"2026-01-08T00:00:00Z"},
             "limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","remaining":"40"}}]}
            """#))
        XCTAssertEqual(reading.limits.map(\.label), ["5h", "Week"])
        XCTAssertEqual(reading.limits.map(\.usedPercent), [60, 25])
        XCTAssertEqual(reading.plan, "Intermediate")
    }

    // MARK: In the menu bar

    func testMenuBarShowsOneTool() {
        func limits(_ tool: AITool, _ percents: [Double?], model: Double? = nil) -> ToolLimits {
            let all = percents.enumerated().map { i, p in UsageLimit(id: "\(i)", tool: tool, label: "\(i)", usedPercent: p) }
            return ToolLimits(tool: tool, limits: (model.map { [UsageLimit(id: "a:model", tool: tool, label: "m", usedPercent: $0)] } ?? []) + all)
        }
        let claude = limits(.claudeCode, [42, 71, 99], model: 100), codex = limits(.codex, [8, 30])
        func shown(_ all: [ToolLimits], busy: Set<AITool> = [], used: [AITool] = []) -> [Double?] {
            UsageStore.menuBarLimits(all, busy: busy, used: used).map(\.usedPercent)
        }
        XCTAssertEqual(shown([claude, codex], busy: [.claudeCode, .codex], used: [.codex, .claudeCode]), [42, 71], "the one nearest its limit")
        XCTAssertEqual(shown([claude, codex], busy: [.claudeCode, .codex], used: [.claudeCode, .codex]), [42, 71], "whichever was used last")
        XCTAssertEqual(shown([claude, codex], busy: [.codex], used: [.claudeCode, .codex]), [8, 30])
        XCTAssertEqual(shown([claude, codex], used: [.gemini, .codex, .claudeCode]), [8, 30], "the one used last that has limits")
        XCTAssertEqual(shown([claude, codex]), [42, 71])
        XCTAssertEqual(shown([limits(.claudeCode, [nil]), codex], busy: [.claudeCode], used: [.claudeCode]), [8, 30], "an estimate has no number")
        XCTAssertEqual(shown([limits(.claudeCode, [nil])], used: [.claudeCode]), [])
    }
}
