import Foundation

/// The last reading of every tool's limits. Each tool has its own pace: one that fails or asks for a break doesn't hold up
/// the others, and its last good reading stays on screen.
@MainActor
final class LimitsStore: ObservableObject {
    /// Persisted, so a relaunch shows the last limits and respects throttling and back-off instead of asking at once.
    struct State: Codable, Equatable {
        var limits: [UsageLimit] = []
        var plan: String?
        /// The line about what's wrong, if it's worth one.
        var error: String?
        /// The service doesn't answer, or not as it should.
        var trouble: Trouble?
        /// Not installed, not signed in, or using an API key: plan limits don't apply.
        var signedOut = false
        /// The last reading.
        var updated: Date?
        var lastFetch = Date.distantPast
        /// Set after a 429: no calls (not even for the refresh button) until this time.
        var backoffUntil: Date?
        var backoff: TimeInterval = 0
    }

    /// Why limits are fetched, which decides whether a problem is worth a line.
    enum Reason { case background, inUse, asked }

    @Published private(set) var states: [String: State] = [:]

    private let clients: [any LimitsClient]
    private var fetching = Set<AITool>()
    /// Also of those that sent nothing.
    private var lastTry: [AITool: Date] = [:]
    private static let key = "usage.limits"

    init(clients: [any LimitsClient] = LimitsClients.all) {
        self.clients = clients
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([String: State].self, from: data) {
            states = saved.mapValues { s in
                var s = s
                s.limits = s.limits.map { $0.plausible(now: Date()) }
                return s
            }
        }
    }

    /// Tools with something to show, in the order of `LimitsClients.all`.
    var tools: [ToolLimits] {
        clients.compactMap { client in
            guard let s = states[client.tool.id], !s.limits.isEmpty || s.error != nil else { return nil }
            return ToolLimits(tool: client.tool, limits: s.limits, plan: s.plan, error: s.error)
        }
    }

    /// Whether each of these tools was asked at least once, now or before a relaunch.
    func hasAsked(_ include: (AITool) -> Bool) -> Bool {
        clients.allSatisfy { !include($0.tool) || states[$0.tool.id] != nil }
    }

    /// Asks for each tool's limits (one or two requests to its own service), unless the last try is newer than `minAge`
    /// seconds or it asked us to wait.
    func refresh(minAge: TimeInterval, _ reason: Reason = .background, _ include: (AITool) -> Bool) {
        let now = Date()
        for client in clients where include(client.tool) && !fetching.contains(client.tool) {
            let state = states[client.tool.id] ?? State()
            if let until = state.backoffUntil, now < until {
                if reason == .asked { states[client.tool.id]?.error = Self.tooOften }
                continue
            }
            guard now.timeIntervalSince(state.lastFetch) >= minAge,
                  reason != .background || now.timeIntervalSince(lastTry[client.tool] ?? .distantPast) >= minAge else { continue }
            fetching.insert(client.tool)
            lastTry[client.tool] = now
            Task {
                let result: Result<LimitsReading, Error>
                do { result = .success(try await client.fetch()) } catch { result = .failure(error) }
                guard fetching.remove(client.tool) != nil else { return }     // forgotten meanwhile
                states[client.tool.id] = Self.next(state, result, now: Date(), reason)
                save()
            }
        }
    }

    func hasReading(_ tool: AITool) -> Bool { states[tool.id]?.updated != nil }

    /// Whether one of the tool's limits has reset since the last reading, so its numbers are from the window before.
    func hasReset(_ tool: AITool) -> Bool { states[tool.id].map { Self.hasReset($0, now: Date()) } ?? false }

    nonisolated static func hasReset(_ s: State, now: Date) -> Bool {
        s.limits.contains { $0.resetsAt.map { $0 <= now && s.updated ?? .distantPast < $0 } ?? false }
    }

    func forget(_ tool: AITool) {
        fetching.remove(tool)
        states[tool.id] = nil
        save()
    }

    nonisolated private static let tooOften = "Asked too often. Trying again later."

    nonisolated static func next(_ state: State, _ result: Result<LimitsReading, Error>, now: Date, _ reason: Reason) -> State {
        var state = state
        // Nothing was asked with a login that's over, so a renewed one can be used at once.
        if case .failure(LimitsError.expiredBefore) = result {} else { state.lastFetch = now }
        switch result {
        case .success(let reading):
            state = State(limits: reading.limits.map { $0.plausible(now: now) }, plan: reading.plan, updated: now, lastFetch: state.lastFetch)
        case .failure(LimitsError.notSignedIn):
            state = State(signedOut: true, lastFetch: state.lastFetch)
        case .failure(LimitsError.expired), .failure(LimitsError.expiredBefore):
            // Normal for a tool that hasn't been used for a while: it's only told while the tool is in use, and then until there's a
            // new login. Its limits stay until they reset.
            let line = LimitsError.expired.localizedDescription
            state.limits.removeAll { $0.resetsAt.map { $0 <= now } ?? true }
            state.error = state.limits.isEmpty || reason == .background && state.error != line ? nil : line
        case .failure(LimitsError.rateLimited(let retryAfter)):
            // Honor Retry-After; otherwise back off 5 → 10 → 20 → 30 min.
            state.backoff = min(max(state.backoff * 2, 300), 1800)
            state.backoffUntil = now.addingTimeInterval(max(retryAfter ?? 0, state.backoff))
            state.error = reason == .asked ? tooOften : nil     // nothing is wrong, and the last reading is still there
        case .failure(is URLError):
            state.error = nil   // offline: nothing about this tool, and nothing to do about it here
        case .failure(let error):
            // A tool that never gave a reading may just be a leftover, or have no plan.
            let trouble = reason == .asked || state.updated != nil
                ? Trouble(error.localizedDescription, atOnce: reason == .asked, after: state.trouble, now: now) : nil
            state.trouble = trouble
            state.error = trouble?.line(now: now)
        }
        return state
    }

    private func save() {
        if let data = try? JSONEncoder().encode(states) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
