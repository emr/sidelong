import Foundation

/// The last reading of every tool's limits. Each tool has its own pace: one that fails or asks for a break doesn't hold up
/// the others, and its last good reading stays on screen.
@MainActor
final class LimitsStore: ObservableObject {
    /// Persisted, so a relaunch shows the last limits and respects throttling and back-off instead of asking at once.
    struct State: Codable, Equatable {
        var limits: [UsageLimit] = []
        var plan: String?
        var error: String?
        /// Not installed, not signed in, or using an API key: plan limits don't apply.
        var signedOut = false
        var updated: Date?
        var lastFetch = Date.distantPast
        /// Set after a 429: no calls (not even for the refresh button) until this time.
        var backoffUntil: Date?
        var backoff: TimeInterval = 0
    }

    @Published private(set) var states: [String: State] = [:]

    private let clients: [any LimitsClient]
    private var fetching = Set<AITool>()
    private static let key = "usage.limits"

    init(clients: [any LimitsClient] = LimitsClients.all) {
        self.clients = clients
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([String: State].self, from: data) { states = saved }
    }

    /// Tools with something to show, in the order of `LimitsClients.all`.
    var tools: [ToolLimits] {
        clients.compactMap { client in
            guard let s = states[client.tool.id], !s.limits.isEmpty || s.error != nil else { return nil }
            return ToolLimits(tool: client.tool, limits: s.limits, plan: s.plan, error: s.error)
        }
    }

    var updated: Date? { states.values.compactMap(\.updated).max() }

    /// Asks for each tool's limits (one or two requests to its own service), unless the last try is newer than `minAge`
    /// seconds or it asked us to wait.
    func refresh(minAge: TimeInterval, _ include: (AITool) -> Bool) {
        let now = Date()
        for client in clients where include(client.tool) && !fetching.contains(client.tool) {
            var state = states[client.tool.id] ?? State()
            if let until = state.backoffUntil, now < until { continue }
            guard now.timeIntervalSince(state.lastFetch) >= minAge else { continue }
            state.lastFetch = now
            fetching.insert(client.tool)
            Task {
                let result: Result<LimitsReading, Error>
                do { result = .success(try await client.fetch()) } catch { result = .failure(error) }
                fetching.remove(client.tool)
                states[client.tool.id] = Self.next(state, result, now: Date())
                save()
            }
        }
    }

    /// Whether one of the tool's limits has reset since the last try, so its numbers are from the window before.
    func hasReset(_ tool: AITool) -> Bool {
        let now = Date()
        guard let s = states[tool.id] else { return false }
        return s.limits.contains { $0.resetsAt.map { $0 <= now && s.lastFetch < $0 } ?? false }
    }

    func forget(_ tool: AITool) {
        states[tool.id] = nil
        save()
    }

    static func next(_ state: State, _ result: Result<LimitsReading, Error>, now: Date) -> State {
        var state = state
        switch result {
        case .success(let reading):
            state = State(limits: reading.limits, plan: reading.plan, updated: now, lastFetch: state.lastFetch)
        case .failure(LimitsError.notSignedIn):
            state = State(signedOut: true, lastFetch: state.lastFetch)
        case .failure(LimitsError.expired):
            // Normal for a tool that hasn't been used for a while: only worth a line when its limits would still count.
            state.limits.removeAll { $0.resetsAt.map { $0 <= now } ?? true }
            state.error = state.limits.isEmpty ? nil : LimitsError.expired.localizedDescription
        case .failure(LimitsError.rateLimited(let retryAfter)):
            // Honor Retry-After; otherwise back off 5 → 10 → 20 → 30 min.
            state.backoff = min(max(state.backoff * 2, 300), 1800)
            let until = now.addingTimeInterval(max(retryAfter ?? 0, state.backoff))
            state.backoffUntil = until
            state.error = "Asked too often. Next try \(until.formatted(date: .omitted, time: .shortened))."
        case .failure(is URLError):
            state.error = nil   // offline: nothing about this tool, and nothing to do about it here
        case .failure(let error):
            state.error = error.localizedDescription
        }
        return state
    }

    private func save() {
        if let data = try? JSONEncoder().encode(states) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
