import XCTest
@testable import Sidelong

/// What the API services' answers add up to, and what's said about those that don't come.
final class APICostTests: XCTestCase {
    private let now = utc("2026-03-03T15:00:00Z")

    private func row(_ day: String, _ model: String, _ usd: Double, _ tokens: Int = 0) -> CostRow {
        CostRow(day: utc("\(day)T00:00:00Z"), model: model, usd: usd, tokens: tokens)
    }

    func testTotals() {
        let totals = CostTotals([row("2026-02-20", "GPT-6", 100), row("2026-02-27", "GPT-6", 10), row("2026-03-02", "GPT-6", 1, 5), row("2026-03-02", "GPT-6", 1),
                                 row("2026-03-03", "Opus 5.5", 5, 7)], now: now)
        XCTAssertEqual(totals.today, .init(usd: 5, tokens: 7))
        XCTAssertEqual(totals.week.usd, 17, "today and the 6 days before")
        XCTAssertEqual(totals.month, .init(usd: 7, tokens: 12), "from the first")
        XCTAssertEqual(totals.byModel.map(\.model), ["Opus 5.5", "GPT-6"], "this month's")
        XCTAssertEqual(totals.modelOrder, ["GPT-6", "Opus 5.5"], "all days'")
        XCTAssertEqual(totals.daily.count, 4, "the same model on the same day is one")
        XCTAssertEqual(CostTotals([], now: now), CostTotals())
    }

    func testTheRunningDay() {
        XCTAssertTrue(AnthropicCost().knowsToday)
        XCTAssertFalse(OpenRouterCost().knowsToday, "it only has whole days")
    }

    func testWhatIsSaidAboutAFailure() {
        func failing(_ error: Error, isAsked: Bool = false, _ start: APICostModule.ServiceState? = nil, after: TimeInterval = 0) -> APICostModule.ServiceState {
            var s = start ?? .init(OpenAICost(), hasKey: true)
            s.take(.failure(error), isAsked: isAsked, now: now + after)
            return s
        }
        let offline = URLError(.notConnectedToInternet), first = failing(offline)
        XCTAssertNil(first.error)
        XCTAssertTrue(first.isKnown, "the pile doesn't wait for it")
        XCTAssertNotNil(failing(offline, first, after: 660).error)
        XCTAssertNotNil(failing(offline, isAsked: true).error)
        for refused in [CostError.unauthorized, .forbidden] {
            XCTAssertNotNil(failing(refused).error)
            XCTAssertTrue(failing(refused).isRefused)
        }
        XCTAssertNil(failing(CostError.rateLimited).error)
        XCTAssertEqual(failing(CostError.rateLimited).backoffUntil, now + 15 * 60)
        XCTAssertNotNil(failing(CostError.rateLimited, isAsked: true).error)
        // It works again.
        var s = failing(CostError.unauthorized)
        s.take(.success((rows: [row("2026-03-02", "GPT-6", 1)], refreshedAt: nil)), isAsked: false, now: now + 60)
        XCTAssertNil(s.error)
        XCTAssertFalse(s.isRefused)
        XCTAssertEqual(s.updated, now + 60)
        XCTAssertEqual(s.rows.count, 1)
        s.take(nil, isAsked: false, now: now)
        XCTAssertEqual(s.hasKey, false, "someone deleted the key")
    }

    @MainActor func testAKeyThatCantBeOne() {
        let module = APICostModule()
        XCTAssertNil(module.entry)
        module.enterKey(for: AnthropicCost())
        module.saveKey("sk-ant-api03-abc", for: AnthropicCost())
        XCTAssertEqual(module.entry?.service, "anthropic", "the field stays")
        XCTAssertEqual(module.entry?.problem, "Anthropic's Admin API key starts with sk-ant-admin.")
        XCTAssertFalse(module.isInSetup, "the side panel can close")
        module.enterKey(for: nil)
        XCTAssertNil(module.entry)
    }
}
