import XCTest
@testable import Sidelong

/// What happens to a tool's limits when a fetch succeeds, fails or is overdue.
final class LimitsStoreTests: XCTestCase {
    private let now = utc("2026-01-02T10:00:00Z")

    private func limit(_ percent: Double?, resets hours: Double?) -> UsageLimit {
        UsageLimit(id: "week", tool: .codex, label: "Week", usedPercent: percent, windowStart: hours.map { now.addingTimeInterval(($0 - 168) * 3600) },
                   resetsAt: hours.map { now.addingTimeInterval($0 * 3600) })
    }

    private func state(_ limits: [UsageLimit]) -> LimitsStore.State {
        LimitsStore.State(limits: limits, updated: now.addingTimeInterval(-3600), lastFetch: now.addingTimeInterval(-3600))
    }

    func testAnExpiredLoginOnlyShowsWhileTheToolIsUsed() {
        let before = state([limit(40, resets: 24), limit(90, resets: -1)])
        let idle = LimitsStore.next(before, .failure(LimitsError.expired), now: now, .background)
        XCTAssertNil(idle.error)
        XCTAssertEqual(idle.limits.count, 1)
        XCTAssertEqual(idle.lastFetch, now)
        let used = LimitsStore.next(before, .failure(LimitsError.expired), now: now, .inUse)
        XCTAssertNotNil(used.error)
        XCTAssertEqual(LimitsStore.next(used, .failure(LimitsError.expiredBefore), now: now, .background).error, used.error, "until there's a new login")
        XCTAssertNil(LimitsStore.next(used, .success(LimitsReading(limits: [limit(1, resets: 1)])), now: now, .background).error)
        // Known without asking: a renewed login can be used at once.
        XCTAssertEqual(LimitsStore.next(before, .failure(LimitsError.expiredBefore), now: now, .background).lastFetch, before.lastFetch)
    }

    func testAToolThatNeverGaveAReadingStaysQuiet() {
        let new = LimitsStore.State()
        XCTAssertNil(LimitsStore.next(new, .failure(LimitsError.badResponse), now: now, .inUse).error)
        XCTAssertNotNil(LimitsStore.next(new, .failure(LimitsError.badResponse), now: now, .asked).error)
    }

    func testAnErrorIsOnlyToldOnceItLasts() {
        let first = LimitsStore.next(state([limit(40, resets: 24)]), .failure(LimitsError.http(500)), now: now, .background)
        XCTAssertNil(first.error)
        XCTAssertEqual(first.limits.count, 1)
        XCTAssertNil(LimitsStore.next(first, .failure(LimitsError.http(500)), now: now + 300, .inUse).error)
        let later = LimitsStore.next(first, .failure(LimitsError.http(502)), now: now + 900, .background)
        XCTAssertEqual(later.error, LimitsError.http(502).localizedDescription)
        // The refresh button gets its answer at once, and that doesn't vanish with the next try.
        let asked = LimitsStore.next(first, .failure(LimitsError.http(500)), now: now + 60, .asked)
        XCTAssertNotNil(asked.error)
        XCTAssertNotNil(LimitsStore.next(asked, .failure(LimitsError.http(500)), now: now + 120, .background).error)
        XCTAssertNil(LimitsStore.next(asked, .success(LimitsReading(limits: [])), now: now + 120, .background).error)
    }

    func testBackOffGrowsAndHonorsTheService() {
        var s = LimitsStore.next(state([limit(40, resets: 24)]), .failure(LimitsError.rateLimited(retryAfter: nil)), now: now, .background)
        XCTAssertEqual(s.backoffUntil, now.addingTimeInterval(300))
        XCTAssertNil(s.error, "nothing is wrong, and nobody asked")
        s = LimitsStore.next(s, .failure(LimitsError.rateLimited(retryAfter: 5000)), now: now, .asked)
        XCTAssertNotNil(s.error)
        XCTAssertEqual(s.backoff, 600)
        XCTAssertEqual(s.backoffUntil, now.addingTimeInterval(5000))
        s = LimitsStore.next(s, .success(LimitsReading(limits: [limit(1, resets: 1)])), now: now, .background)
        XCTAssertNil(s.backoffUntil)
        XCTAssertNil(s.error)
    }

    /// What an older version saved.
    func testSavedReadingsStay() throws {
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state([limit(40, resets: 24)]))) as? JSONObject)
        saved["trouble"] = nil
        saved["error"] = "Asked too often. Trying again later."
        let read = try JSONDecoder().decode(LimitsStore.State.self, from: JSONSerialization.data(withJSONObject: saved))
        XCTAssertEqual(read.limits.map(\.usedPercent), [40])
        XCTAssertNil(read.trouble)
    }

    func testSigningOutClearsTheLimits() {
        let s = LimitsStore.next(state([limit(40, resets: 24)]), .failure(LimitsError.notSignedIn), now: now, .background)
        XCTAssertTrue(s.signedOut)
        XCTAssertTrue(s.limits.isEmpty)
    }

    func testAbsurdNumbers() {
        let reading = LimitsReading(limits: [limit(1e300, resets: 1), limit(-5, resets: 1), limit(.nan, resets: 1)])
        XCTAssertEqual(LimitsStore.next(state([]), .success(reading), now: now, .background).limits.map(\.usedPercent), [999, 0, nil])

        var odd = limit(50, resets: 1e25)
        (odd.used, odd.limit) = (-3, 1e300)
        let shown = odd.plausible(now: now)
        XCTAssertEqual([shown.used, shown.limit], [0, 1e15])
        XCTAssertNil(shown.resetsAt)
        XCTAssertNil(shown.windowStart)
        XCTAssertEqual(UsageLimit.label(1e300), "3650 days")
        let usual = limit(40, resets: 24)
        XCTAssertEqual(usual.plausible(now: now), usual)
    }

    func testAResetIsFetchedUntilThereAreNewNumbers() {
        var s = state([limit(100, resets: -0.5)])
        XCTAssertTrue(LimitsStore.hasReset(s, now: now))
        // The Mac just woke up, and the network isn't back.
        s = LimitsStore.next(s, .failure(URLError(.notConnectedToInternet)), now: now, .background)
        XCTAssertTrue(LimitsStore.hasReset(s, now: now))
        s = LimitsStore.next(s, .success(LimitsReading(limits: [limit(0, resets: 4.5)])), now: now, .background)
        XCTAssertFalse(LimitsStore.hasReset(s, now: now))
        XCTAssertFalse(LimitsStore.hasReset(state([limit(100, resets: 1)]), now: now))
    }

    func testNothingIsUsedAfterAReset() {
        var used = limit(85, resets: 1)
        (used.used, used.limit, used.severity) = (85, 100, .warning)
        XCTAssertEqual(used.current(now: now), used)
        let fresh = used.current(now: now + 3600)
        XCTAssertEqual([fresh.usedPercent, fresh.used, fresh.limit], [0, 0, 100])
        XCTAssertNil(fresh.resetsAt)
        XCTAssertNil(fresh.severity)
        XCTAssertNil(LimitPace(fresh, now: now + 3600).warning)
        XCTAssertNil(limit(nil, resets: -1).current(now: now).usedPercent, "unknown stays unknown")
    }

    func testAnOldReadingSaysSo() {
        var l = limit(40, resets: 24)
        l.updatedAt = now
        XCTAssertNil(l.readAgo(now: now + 16 * 60), "it's read every quarter of an hour")
        XCTAssertEqual(l.readAgo(now: now + 40 * 60), "40m")
        XCTAssertFalse(l.isOld(now: now + 40 * 60))
        XCTAssertEqual(l.readAgo(now: now + 3 * 3600), "3h")
        XCTAssertTrue(l.isOld(now: now + 3 * 3600))
    }

    func testPace() {
        XCTAssertEqual(LimitPace(limit(100, resets: 1), now: now).warning, "Used up")
        XCTAssertNil(LimitPace(limit(100, resets: -1), now: now).warning)
        XCTAssertEqual(LimitPace(limit(95, resets: nil), now: now).warning, "Almost used up")
        XCTAssertNotNil(LimitPace(limit(80, resets: 84), now: now).runsOut)
        XCTAssertEqual(LimitPace(limit(80, resets: 84), now: now).warning?.hasPrefix("Out in "), true)
        XCTAssertEqual(LimitPace(limit(40, resets: 84), now: now).projected ?? 0, 80, accuracy: 0.001)
    }

    func testTimesOfALimit() {
        let style = Date.FormatStyle(locale: Locale(identifier: "en_US"), timeZone: .gmt)
        // It's a Friday. The space before AM isn't an ordinary one.
        func time(_ l: UsageLimit, _ hours: Double) -> String {
            LimitPace(l, now: now).time(now + hours * 3600, style).replacingOccurrences(of: "\u{202F}", with: " ")
        }
        XCTAssertEqual(time(limit(1, resets: 24), 72), "Mon 10:00 AM")
        // Between the two, macOS 15 has a comma, and later ones "at".
        let date = time(limit(1, resets: 24), 20 * 24)
        XCTAssertTrue(date.hasPrefix("Jan 22") && date.hasSuffix("10:00 AM"), "there are other Thursdays before: \(date)")
        var short = limit(1, resets: 3)
        short.windowStart = now
        XCTAssertEqual(time(short, 3), "1:00 PM")
    }

    // MARK: Asking

    private final class CountingClient: LimitsClient, @unchecked Sendable {
        let tool: AITool
        var result: Result<LimitsReading, Error>
        private(set) var asked = 0
        init(_ tool: AITool, _ result: Result<LimitsReading, Error>) { self.tool = tool; self.result = result }
        func fetch() async throws -> LimitsReading { asked += 1; return try result.get() }
    }

    @MainActor func testWhoIsAsked() async throws {
        defer { UserDefaults.standard.removeObject(forKey: "usage.limits") }
        UserDefaults.standard.removeObject(forKey: "usage.limits")
        let codex = CountingClient(.codex, .success(LimitsReading(limits: [limit(40, resets: 24)]))), grok = CountingClient(.grok, .failure(LimitsError.notSignedIn))
        let gemini = CountingClient(.gemini, .failure(LimitsError.expiredBefore)), store = LimitsStore(clients: [codex, grok, gemini])
        func ask(minAge: TimeInterval, _ reason: LimitsStore.Reason = .background) async throws {
            store.refresh(minAge: minAge, reason) { _ in true }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await ask(minAge: 60)
        XCTAssertEqual([AITool.codex, .grok, .gemini].map { store.hasReading($0) }, [true, false, false])
        try await ask(minAge: 60)
        XCTAssertEqual([codex, grok, gemini].map(\.asked), [1, 1, 1], "not again so soon, also when nothing was sent")
        try await ask(minAge: 60, .inUse)
        XCTAssertEqual([codex, grok, gemini].map(\.asked), [1, 1, 2], "a renewed login is used at once")
        codex.result = .failure(LimitsError.rateLimited(retryAfter: nil))
        try await ask(minAge: 0)
        XCTAssertNil(store.states[AITool.codex.id]?.error)
        try await ask(minAge: 0, .asked)
        XCTAssertEqual(codex.asked, 2, "it wants a break")
        XCTAssertNotNil(store.states[AITool.codex.id]?.error, "but the button has an answer")
    }
}
