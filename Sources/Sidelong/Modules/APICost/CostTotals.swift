import Foundation

/// What the rows of all services add up to. Days and months are UTC, as the services count them.
struct CostTotals: Equatable {
    struct Period: Equatable {
        var usd = 0.0
        var tokens = 0
        mutating func add(_ r: CostRow) { usd += r.usd; tokens += r.tokens }
    }

    struct ModelTotal: Identifiable, Equatable {
        let model: String
        var period = Period()
        var id: String { model }
    }

    private(set) var today = Period()
    /// The last 7 days, today included.
    private(set) var week = Period()
    private(set) var month = Period()
    /// Cost by day and model over all of the rows.
    private(set) var daily: [CostRow] = []
    /// This month's models, the most expensive first.
    private(set) var byModel: [ModelTotal] = []
    /// All of the rows' models by cost, for stable chart colors.
    private(set) var modelOrder: [String] = []

    init() {}

    init(_ rows: [CostRow], now: Date) {
        let cal = Calendar.utc, todayUTC = cal.startOfDay(for: now)
        let weekStart = cal.date(byAdding: .day, value: -6, to: todayUTC)!
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: todayUTC))!
        var models: [String: ModelTotal] = [:], cost: [String: Double] = [:], days = CostRows()
        for r in rows {
            cost[r.model, default: 0] += r.usd
            days.add(r)
            if r.day >= todayUTC { today.add(r) }
            if r.day >= weekStart { week.add(r) }
            if r.day >= monthStart {
                month.add(r)
                models[r.model, default: ModelTotal(model: r.model)].period.add(r)
            }
        }
        daily = days.sorted
        byModel = models.values.sorted { ($0.period.usd, $0.period.tokens, $1.model) > ($1.period.usd, $1.period.tokens, $0.model) }
        modelOrder = cost.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
    }
}
