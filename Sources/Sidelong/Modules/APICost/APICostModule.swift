import SwiftUI
import Combine

/// What pay-per-use APIs cost: today, last 7 days, this month, daily cost by model, over every connected service.
/// Separate from the subscriptions in the usage module.
@MainActor
final class APICostModule: MonitorModule, ObservableObject {
    let id = "apiCost"
    let title = "API Cost"
    let symbol = "dollarsign.circle"

    struct Period {
        var usd = 0.0
        var tokens = 0
        var requests = 0
        mutating func add(_ r: CostRow) { usd += r.usd; tokens += r.tokens; requests += r.requests }
    }

    struct ModelTotal: Identifiable {
        let model: String
        var period = Period()
        var output = 0
        var cacheRead = 0
        var id: String { model }
    }

    /// A service and how it's doing.
    struct ServiceState: Identifiable {
        let service: any CostService
        /// nil until the Keychain has been checked in `start()`.
        var hasKey: Bool?
        var error: String?
        var updated: Date?
        /// Where complete data ends, when the service says.
        var refreshedAt: Date?
        fileprivate(set) var rows: [CostRow] = []
        fileprivate var backoffUntil = Date.distantPast
        fileprivate var isLoading = false
        var id: String { service.id }
        /// It has no key, or has answered once.
        var isKnown: Bool { hasKey == false || hasKey == true && (updated != nil || error != nil) }
    }

    @Published private(set) var services = CostServices.all.map { ServiceState(service: $0) }
    /// Cost by day and model over the last 31 days, all services together.
    @Published private(set) var daily: [CostRow] = []
    @Published private(set) var today = Period()
    @Published private(set) var week = Period()
    @Published private(set) var month = Period()
    @Published private(set) var byModel: [ModelTotal] = []
    /// Models by cost over the range, for stable chart colors.
    @Published private(set) var modelOrder: [String] = []

    var isConnected: Bool { services.contains { $0.hasKey == true } }
    var isLoading: Bool { services.contains(where: \.isLoading) }
    /// Not every key was looked for yet, or a service that had one hasn't answered once. A key that's added later doesn't
    /// bring it back.
    @Published private(set) var isStarting = true
    var lastUpdated: Date? { services.compactMap(\.updated).max() }

    private var timer: Timer?
    /// The data only refreshes every few hours, so there's no point asking often.
    private static let pollInterval: TimeInterval = 30 * 60

    var subtitle: String? { isConnected && lastUpdated != nil ? "\(Self.usd(month.usd)) this month" : nil }

    func makeDashboard() -> AnyView { AnyView(APICostView(module: self)) }
    /// Shares the Usage section with the token count.
    var sections: [DashboardSection] {
        [DashboardSection(id: "usage", title: "Usage", tab: "API cost", content: makeDashboard(),
                          accessory: AnyView(APICostHeader(module: self)), isLoading: isStarting,
                          skeleton: AnyView(SkeletonChart()))]
    }
    func makeMenuItems() -> AnyView? { AnyView(APICostMenuItems(module: self)) }

    func start() {
        for s in services {
            let service = s.service
            Task {
                let hasKey = await Task.detached { service.readKey() != nil }.value
                update(service.id) { $0.hasKey = hasKey }
                load(service)
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.loadAll() }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func refresh(_ reason: RefreshReason) {
        switch reason {
        case .user: loadAll(force: true)
        case .windowActivated: if Date().timeIntervalSince(lastUpdated ?? .distantPast) > 10 * 60 { loadAll() }
        }
    }

    func saveKey(_ key: String, for service: any CostService) {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix(service.keyPrefix) else {
            update(service.id) { $0.error = "That isn't the \(service.keyName): it starts with \(service.keyPrefix)." }
            return
        }
        do {
            try service.saveKey(key)
            update(service.id) { $0.hasKey = true; $0.error = nil }
            load(service, force: true)
        } catch {
            update(service.id) { $0.error = error.localizedDescription }
        }
    }

    func removeKey(of service: any CostService) {
        service.deleteKey()
        update(service.id) { $0 = ServiceState(service: service, hasKey: false) }
        recompute()
    }

    private func update(_ id: String, _ change: (inout ServiceState) -> Void) {
        if let i = services.firstIndex(where: { $0.id == id }) { change(&services[i]) }
        if isStarting, services.allSatisfy(\.isKnown) { isStarting = false }
    }

    private func loadAll(force: Bool = false) {
        for s in services { load(s.service, force: force) }
    }

    private func load(_ service: any CostService, force: Bool = false) {
        guard let s = services.first(where: { $0.id == service.id }), s.hasKey == true, !s.isLoading,
              force || Date() >= s.backoffUntil else { return }
        update(service.id) { $0.isLoading = true }
        let (start, end) = Self.range()
        Task {
            defer { update(service.id) { $0.isLoading = false } }
            guard let key = await Task.detached(operation: { service.readKey() }).value else {
                update(service.id) { $0.hasKey = false }
                return
            }
            do {
                let result = try await service.daily(key: key, start: start, end: end)
                // The key may have been removed meanwhile.
                guard services.first(where: { $0.id == service.id })?.hasKey == true else { return }
                update(service.id) {
                    $0.rows = result.rows; $0.refreshedAt = result.refreshedAt
                    $0.updated = Date(); $0.error = nil
                }
                recompute()
            } catch {
                update(service.id) {
                    $0.error = error.localizedDescription
                    if error as? CostError == .rateLimited { $0.backoffUntil = Date().addingTimeInterval(15 * 60) }
                }
            }
        }
    }

    /// The last 31 UTC days including today: enough for today, the last 7 days and the current UTC month.
    private static func range() -> (Date, Date) {
        let todayUTC = utc.startOfDay(for: Date())
        return (utc.date(byAdding: .day, value: -30, to: todayUTC)!, utc.date(byAdding: .day, value: 1, to: todayUTC)!)
    }

    private func recompute() {
        let cal = Self.utc
        let todayUTC = cal.startOfDay(for: Date())
        let weekStart = cal.date(byAdding: .day, value: -6, to: todayUTC)!
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: todayUTC))!
        var t = Period(), w = Period(), m = Period()
        var models: [String: ModelTotal] = [:]
        var rangeCost: [String: Double] = [:]
        var days = CostRows()
        for r in services.flatMap(\.rows) {
            rangeCost[r.model, default: 0] += r.usd
            days.add(r)
            if r.day >= todayUTC { t.add(r) }
            if r.day >= weekStart { w.add(r) }
            if r.day >= monthStart {
                m.add(r)
                models[r.model, default: ModelTotal(model: r.model)].period.add(r)
                models[r.model]!.output += r.output
                models[r.model]!.cacheRead += r.cacheRead
            }
        }
        daily = days.sorted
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
