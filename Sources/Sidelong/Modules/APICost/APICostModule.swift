import SwiftUI
import Combine

/// What pay-per-use APIs cost: this month, the last 7 days, daily cost by model, over every connected service.
/// Separate from the subscriptions in the usage module.
@MainActor
final class APICostModule: MonitorModule, ObservableObject {
    let id = "apiCost"
    let title = "API Cost"
    let symbol = "dollarsign.circle"

    /// A service and how it's doing.
    struct ServiceState: Identifiable {
        let service: any CostService
        /// nil until the Keychain has been checked in `start()`.
        var hasKey: Bool?
        /// The line about what's wrong, if it's worth one.
        var error: String?
        /// Only another key helps.
        var isRefused = false
        var updated: Date?
        /// Where complete data ends, when the service says.
        var refreshedAt: Date?
        private(set) var rows: [CostRow] = []
        /// What's wrong, also while it isn't worth a line.
        private(set) var trouble: Trouble?
        private(set) var backoffUntil = Date.distantPast
        private var hasTried = false
        /// The request that's running. What one from before the key was changed or removed brings doesn't count.
        fileprivate var loading: UUID?
        fileprivate var retry: Task<Void, Never>?
        var id: String { service.id }
        /// It has no key, or was asked once.
        var isKnown: Bool { hasKey == false || hasTried }

        init(_ service: any CostService, hasKey: Bool? = nil) {
            self.service = service
            self.hasKey = hasKey
        }

        /// What a request brought; nil if there's no key any more.
        mutating func take(_ result: Result<CostReading, Error>?, isAsked: Bool, now: Date) {
            loading = nil
            hasTried = true
            switch result {
            case nil: hasKey = false
            case .success(let new):
                (rows, refreshedAt, updated) = (new.rows, new.refreshedAt, now)
                (error, trouble, isRefused) = (nil, nil, false)
            case .failure(CostError.rateLimited):
                backoffUntil = now.addingTimeInterval(15 * 60)
                error = isAsked ? CostError.rateLimited.localizedDescription : nil
            case .failure(let failure):
                let known = failure as? CostError
                isRefused = known == .unauthorized || known == .forbidden
                let new = Trouble(failure.localizedDescription, atOnce: isAsked || isRefused || known == .notAvailable, after: trouble, now: now)
                (trouble, error) = (new, new.line(now: now))
            }
        }
    }

    /// The service whose key the user is entering, and what was wrong with the last one. It's kept here because the settings can close
    /// while they get the key from the service's page.
    struct Entry: Equatable {
        let service: String
        var problem: String?
        /// When they went to that page.
        var left: Date?
    }

    @Published private(set) var services = CostServices.all.map { ServiceState($0) }
    /// Over the last 31 days, all services together.
    @Published private(set) var totals = CostTotals()
    @Published private(set) var entry: Entry?

    var isConnected: Bool { services.contains { $0.hasKey == true } }
    /// Whether one of the connected services tells about the day that's going on.
    var knowsToday: Bool { services.contains { $0.hasKey == true && $0.service.knowsToday } }
    /// Not every key was looked for yet, or a service that had one hasn't answered once. A key that's added later doesn't
    /// bring it back.
    @Published private(set) var isLoading = true
    var lastUpdated: Date? { services.compactMap(\.updated).max() }

    private var timer: Timer?
    /// The data only refreshes every few hours, so there's no point asking often.
    private static let pollInterval: TimeInterval = 30 * 60

    func makeSettings() -> AnyView? { AnyView(APICostSettings(module: self)) }
    func makeMenuItems() -> AnyView? { isConnected && lastUpdated != nil ? AnyView(APICostMenuItems(module: self)) : nil }
    /// Not for ever, in case they thought better of it.
    var isInSetup: Bool { entry?.left.map { Date().timeIntervalSince($0) < 10 * 60 } ?? false }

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
        timer?.tolerance = 60
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        for s in services { s.retry?.cancel() }
    }

    func refresh(_ reason: RefreshReason) {
        switch reason {
        case .user: loadAll(force: true)
        case .windowActivated: if Date().timeIntervalSince(lastUpdated ?? .distantPast) > 10 * 60 { loadAll() }
        }
    }

    // MARK: Keys

    /// Nil when they no longer want to.
    func enterKey(for service: (any CostService)?) { entry = service.map { Entry(service: $0.id) } }

    func openKeyPage(of service: any CostService) {
        entry?.left = Date()
        NSWorkspace.shared.open(service.keyPage)
    }

    func saveKey(_ key: String, for service: any CostService) {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix(service.keyPrefix) else {
            entry = Entry(service: service.id, problem: "\(service.name)'s \(service.keyName) starts with \(service.keyPrefix).")
            return
        }
        Task {
            let problem = await Task.detached { () -> String? in
                do { try service.saveKey(key) } catch { return error.localizedDescription }
                return nil
            }.value
            entry = problem.map { Entry(service: service.id, problem: $0) }
            guard problem == nil else { return }
            replace(ServiceState(service, hasKey: true))
            load(service, force: true)
        }
    }

    func removeKey(of service: any CostService) {
        Task.detached { service.deleteKey() }
        replace(ServiceState(service, hasKey: false))
    }

    /// Nothing stays of what the last key brought.
    private func replace(_ new: ServiceState) {
        update(new.id) {
            $0.retry?.cancel()
            $0 = new
        }
        recompute()
    }

    private func update(_ id: String, _ change: (inout ServiceState) -> Void) {
        if let i = services.firstIndex(where: { $0.id == id }) { change(&services[i]) }
        if isLoading, services.allSatisfy(\.isKnown) { isLoading = false }
    }

    // MARK: Loading

    private func loadAll(force: Bool = false) {
        for s in services { load(s.service, force: force) }
    }

    private func load(_ service: any CostService, force: Bool = false) {
        guard let s = services.first(where: { $0.id == service.id }), s.hasKey == true, s.loading == nil,
              force || Date() >= s.backoffUntil else { return }
        let id = UUID()
        update(service.id) { $0.loading = id }
        let (start, end) = Self.range()
        Task {
            var result: Result<CostReading, Error>?
            if let key = await Task.detached(operation: { service.readKey() }).value {
                do { result = .success(try await service.daily(key: key, start: start, end: end)) } catch { result = .failure(error) }
            }
            guard services.first(where: { $0.id == service.id })?.loading == id else { return }
            update(service.id) { $0.take(result, isAsked: force, now: Date()) }
            if case .success = result { recompute() }
            retrySoon(service)
        }
    }

    /// What isn't told yet may be over in a minute, such as a network that isn't back since the Mac woke up.
    private func retrySoon(_ service: any CostService) {
        guard timer != nil, let s = services.first(where: { $0.id == service.id }), s.trouble != nil, s.error == nil else { return }
        let retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { self?.load(service) }
        }
        update(service.id) {
            $0.retry?.cancel()
            $0.retry = retry
        }
    }

    /// The last 31 UTC days including today: enough for today, the last 7 days and the current UTC month.
    private static func range() -> (Date, Date) {
        let cal = Calendar.utc, todayUTC = cal.startOfDay(for: Date())
        return (cal.date(byAdding: .day, value: -30, to: todayUTC)!, cal.date(byAdding: .day, value: 1, to: todayUTC)!)
    }

    private func recompute() {
        let new = CostTotals(services.flatMap(\.rows), now: Date())
        if new != totals { totals = new }
    }

    static func usd(_ v: Double) -> String {
        v.formatted(.currency(code: "USD").precision(.fractionLength(v >= 1000 ? 0 : 2)))
    }
}
