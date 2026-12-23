import SwiftUI
import Combine

/// Claude API (Console organization) usage and cost: today, last 7 days, this month, daily cost by model.
/// Separate from the Claude Code subscription usage in the Claude module. Needs an Admin API key.
@MainActor
final class AnthropicAPIModule: MonitorModule, ObservableObject {
    let id = "anthropicAPI"
    let title = "Anthropic API"
    let symbol = "dollarsign.circle"

    struct Period {
        var usd = 0.0
        var tokens = 0
        var requests = 0
        mutating func add(_ r: AnalyticsClient.DayRow) { usd += r.usd; tokens += r.tokens; requests += r.requests }
    }

    struct ModelTotal: Identifiable {
        let model: String
        var period = Period()
        var output = 0
        var cacheRead = 0
        var id: String { model }
    }

    /// nil until the Keychain has been checked in `start()`.
    @Published private(set) var hasKey: Bool?
    @Published private(set) var rows: [AnalyticsClient.DayRow] = []
    @Published private(set) var today = Period()
    @Published private(set) var week = Period()
    @Published private(set) var month = Period()
    @Published private(set) var byModel: [ModelTotal] = []
    /// Models by cost over the range, for stable chart colors.
    @Published private(set) var modelOrder: [String] = []
    @Published private(set) var refreshedAt: Date?
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?

    private var timer: Timer?
    private var backoffUntil = Date.distantPast
    /// The data only refreshes every few hours, so there's no point asking often.
    private static let pollInterval: TimeInterval = 30 * 60

    var subtitle: String? {
        guard hasKey == true, lastUpdated != nil else { return nil }
        return "\(Self.usd(month.usd)) this month"
    }

    func makeDashboard() -> AnyView { AnyView(AnthropicAPIView(module: self)) }
    /// Shares the Usage section with the token count.
    var sections: [DashboardSection] {
        [DashboardSection(id: "usage", title: "Usage", tab: "API cost", content: makeDashboard(),
                          accessory: AnyView(AnthropicAPIHeader(module: self)))]
    }
    func makeMenuItems() -> AnyView? { AnyView(AnthropicAPIMenuItems(module: self)) }

    func start() {
        Task {
            // The Keychain read runs a short process: keep it off the main actor.
            hasKey = await Task.detached { AdminKey.read() != nil }.value
            load()
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.load() }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func refresh(_ reason: RefreshReason) {
        switch reason {
        case .user: load(force: true)
        case .windowActivated: if Date().timeIntervalSince(lastUpdated ?? .distantPast) > 10 * 60 { load() }
        }
    }

    func saveKey(_ key: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard k.hasPrefix("sk-ant-admin") else {
            error = "That isn't an Admin API key: those start with sk-ant-admin."
            return
        }
        do {
            try AdminKey.save(k)
            hasKey = true
            error = nil
            load(force: true)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func removeKey() {
        AdminKey.delete()
        hasKey = false
        rows = []; byModel = []; modelOrder = []
        today = Period(); week = Period(); month = Period()
        lastUpdated = nil; refreshedAt = nil; error = nil
    }

    private func load(force: Bool = false) {
        guard hasKey == true, !isLoading, force || Date() >= backoffUntil else { return }
        isLoading = true
        let (start, end) = Self.range()
        Task {
            defer { isLoading = false }
            guard let key = await Task.detached(operation: { AdminKey.read() }).value else {
                hasKey = false
                return
            }
            do {
                let result = try await AnalyticsClient.daily(key: key, start: start, end: end)
                apply(result.rows)
                refreshedAt = result.refreshedAt
                lastUpdated = Date()
                error = nil
            } catch AnalyticsClient.Failure.rateLimited {
                backoffUntil = Date().addingTimeInterval(15 * 60)
                error = AnalyticsClient.Failure.rateLimited.localizedDescription
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// The last 31 UTC days including today: enough for today, the last 7 days and the current UTC month.
    private static func range() -> (Date, Date) {
        let todayUTC = utc.startOfDay(for: Date())
        return (utc.date(byAdding: .day, value: -30, to: todayUTC)!, utc.date(byAdding: .day, value: 1, to: todayUTC)!)
    }

    private func apply(_ rows: [AnalyticsClient.DayRow]) {
        let cal = Self.utc
        let todayUTC = cal.startOfDay(for: Date())
        let weekStart = cal.date(byAdding: .day, value: -6, to: todayUTC)!
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: todayUTC))!
        var t = Period(), w = Period(), m = Period()
        var models: [String: ModelTotal] = [:]
        var rangeCost: [String: Double] = [:]
        for r in rows {
            rangeCost[r.model, default: 0] += r.usd
            if r.day >= todayUTC { t.add(r) }
            if r.day >= weekStart { w.add(r) }
            if r.day >= monthStart {
                m.add(r)
                models[r.model, default: ModelTotal(model: r.model)].period.add(r)
                models[r.model]!.output += r.output
                models[r.model]!.cacheRead += r.cacheRead
            }
        }
        self.rows = rows
        today = t; week = w; month = m
        byModel = models.values.sorted { ($0.period.usd, $0.period.tokens) > ($1.period.usd, $1.period.tokens) }
        modelOrder = rangeCost.sorted { $0.value > $1.value }.map(\.key)
    }

    static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    static func usd(_ v: Double) -> String {
        v.formatted(.currency(code: "USD").precision(.fractionLength(v >= 1000 ? 0 : 2)))
    }
}
