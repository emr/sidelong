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
        XCTAssertNotNil(LimitsStore.next(before, .failure(LimitsError.expired), now: now, .inUse).error)
        // Known without asking: a renewed login can be used at once.
        XCTAssertEqual(LimitsStore.next(before, .failure(LimitsError.expiredBefore), now: now, .background).lastFetch, before.lastFetch)
    }

    func testAToolThatNeverGaveAReadingStaysQuiet() {
        let new = LimitsStore.State()
        XCTAssertNil(LimitsStore.next(new, .failure(LimitsError.badResponse), now: now, .inUse).error)
        XCTAssertNotNil(LimitsStore.next(new, .failure(LimitsError.badResponse), now: now, .asked).error)
        XCTAssertNotNil(LimitsStore.next(state([limit(40, resets: 24)]), .failure(LimitsError.http(500)), now: now, .background).error)
    }

    func testBackOffGrowsAndHonorsTheService() {
        var s = LimitsStore.next(state([]), .failure(LimitsError.rateLimited(retryAfter: nil)), now: now, .background)
        XCTAssertEqual(s.backoffUntil, now.addingTimeInterval(300))
        s = LimitsStore.next(s, .failure(LimitsError.rateLimited(retryAfter: 5000)), now: now, .background)
        XCTAssertEqual(s.backoff, 600)
        XCTAssertEqual(s.backoffUntil, now.addingTimeInterval(5000))
        s = LimitsStore.next(s, .success(LimitsReading(limits: [limit(1, resets: 1)])), now: now, .background)
        XCTAssertNil(s.backoffUntil)
        XCTAssertNil(s.error)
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

    func testAResetIsFetchedOnce() {
        var s = state([limit(100, resets: -0.5)])
        XCTAssertTrue(LimitsStore.hasReset(s, now: now))
        s.lastFetch = now
        XCTAssertFalse(LimitsStore.hasReset(s, now: now))
        XCTAssertFalse(LimitsStore.hasReset(state([limit(100, resets: 1)]), now: now))
    }

    func testPace() {
        XCTAssertEqual(LimitPace(limit(100, resets: 1), now: now).warning, "Used up")
        XCTAssertNil(LimitPace(limit(100, resets: -1), now: now).warning)
        XCTAssertEqual(LimitPace(limit(95, resets: nil), now: now).warning, "Almost used up")
        XCTAssertNotNil(LimitPace(limit(80, resets: 84), now: now).runsOut)
        XCTAssertEqual(LimitPace(limit(80, resets: 84), now: now).warning?.hasPrefix("Out in "), true)
        XCTAssertEqual(LimitPace(limit(40, resets: 84), now: now).projected ?? 0, 80, accuracy: 0.001)
    }
}
