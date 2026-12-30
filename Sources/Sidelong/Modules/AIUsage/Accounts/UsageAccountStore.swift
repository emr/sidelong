import Foundation

/// What each service told last about the tokens used. That's saved, so after the first time only the last days are asked for.
@MainActor
final class UsageAccountStore: ObservableObject {
    struct State: Codable, Equatable {
        var days: [DayUsage] = []
        var counters: [String: AccountAnswer.Counter] = [:]
        /// When the last reading began, and when its answer was there.
        var updated: Date?, answered: Date?
        var lastTry = Date.distantPast
        /// The last reading had something new.
        var isMoving = false
        /// The service asked for a break.
        var pausedUntil: Date?
        var trouble: Trouble?
    }

    @Published private(set) var states: [String: State] = [:]

    private let accounts: [any UsageAccount]
    /// The readings that are going on, by account.
    private var tasks: [String: Task<Void, Never>] = [:]
    private static let key = "usage.accounts"

    init(accounts: [any UsageAccount] = UsageAccounts.all) {
        self.accounts = accounts
        if let data = UserDefaults.standard.data(forKey: Self.key), let saved = try? JSONDecoder().decode([String: State].self, from: data) {
            states = saved
        }
    }

    /// Without the accounts of tools that are `hidden`, as everything here.
    func readings(hidden: Set<String>) -> [AccountReading] {
        shown(hidden).compactMap { a in states[a.id].map { AccountReading(isWhole: a.isWhole, days: $0.days, readAt: a.isWhole ? $0.answered ?? .distantPast : .distantFuture) } }
    }

    /// Why the tokens may be too few.
    func problems(hidden: Set<String>) -> [String] {
        shown(hidden).compactMap { a in states[a.id]?.trouble?.line.map { "\(a.name): \($0)" } }
    }

    private func shown(_ hidden: Set<String>) -> [any UsageAccount] { accounts.filter { a in a.tool.map { !hidden.contains($0.id) } ?? true } }

    /// Asks every 5 minutes while there's news, else every 15, or now if the user wants to know (`isAsked`).
    func refresh(isAsked: Bool = false, hidden: Set<String>) {
        let now = Date(), wanted = shown(hidden)
        forgetWhatIsOff()
        for account in accounts where !wanted.contains(where: { $0.id == account.id }) { cancel(account.id) }
        for account in wanted where account.isOn && tasks[account.id] == nil {
            let state = states[account.id] ?? State()
            guard state.pausedUntil.map({ $0 <= now }) ?? true,
                  now.timeIntervalSince(state.lastTry) >= (isAsked ? 10 : state.isMoving ? 5 * 60 : 15 * 60) else { continue }
            tasks[account.id] = Task {
                let start = Self.start(after: state.updated, now: now), result: Result<AccountAnswer, Error>
                do { result = .success(try await account.fetch(since: start, state.counters, now: now)) } catch { result = .failure(error) }
                // The user turned it off, and maybe on again since.
                guard !Task.isCancelled else { return }
                tasks[account.id] = nil
                states[account.id] = Self.next(state, result, since: start, now: now, answered: Date())
                save()
            }
        }
    }

    /// Nothing stays of an account that's off, and nothing more is asked with its login.
    func forgetWhatIsOff() {
        for account in accounts where !account.isOn {
            cancel(account.id)
            if states.removeValue(forKey: account.id) != nil { save() }
        }
    }

    func stop() { for id in tasks.keys { cancel(id) } }

    private func cancel(_ id: String) { tasks.removeValue(forKey: id)?.cancel() }

    /// The first day that's kept: the one before the month that's counted, because some of it can belong to the next (`settled`).
    nonisolated static func first(_ now: Date) -> Day { Day(of: now, in: .current) - UsageTotals.days }

    /// The day before the last reading was that of the reading somewhere else on Earth, so it may have gone on.
    nonisolated static func start(after updated: Date?, now: Date) -> Day { max(updated.map { Day(of: $0, in: .current) - 1 } ?? first(now), first(now)) }

    nonisolated static func next(_ state: State, _ result: Result<AccountAnswer, Error>, since start: Day, now: Date, answered: Date? = nil) -> State {
        var state = state
        state.lastTry = now
        state.days.removeAll { $0.day < first(now) }
        switch result {
        case .success(let answer):
            let new = answer.days.filter { $0.day >= first(now) }
            let days = answer.counters == nil ? state.days.filter { $0.day < start } + new.filter { $0.day >= start } : DayUsage.summed(state.days + new)
            state = State(days: days, counters: answer.counters ?? [:], updated: now, answered: answered ?? now, lastTry: now, isMoving: days != state.days,
                          trouble: answer.failure == nil ? nil : state.trouble)
            if let failure = answer.failure { return next(state, .failure(failure), since: start, now: now) }
        case .failure(LimitsError.rateLimited(let retryAfter)):
            state.pausedUntil = now.addingTimeInterval(max(retryAfter ?? 0, 15 * 60))
        // The limits tell of a login that's over, and offline there's nothing to do about it here. What was used stays used, also after
        // signing out.
        case .failure(LimitsError.notSignedIn), .failure(LimitsError.expired), .failure(LimitsError.expiredBefore), .failure(is URLError):
            state.trouble = nil
        case .failure:
            // One that never gave a reading may not be for this account.
            if state.updated != nil { state.trouble = Trouble("Couldn't read what was used elsewhere.", after: state.trouble, now: now) }
        }
        return state
    }

    private func save() {
        if let data = try? JSONEncoder().encode(states) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
