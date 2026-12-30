import Foundation
import SwiftUI
import Combine

/// Token usage and plan limits of every AI coding tool used in this account, and what its services count elsewhere.
@MainActor
final class UsageStore: ObservableObject {
    /// Without the tools the user turned off.
    @Published private(set) var totals = UsageTotals()
    /// When someone worked in each project in the last week.
    @Published private(set) var worked: [String: [WorkBlock]] = [:]
    /// Every tool's plan limits, in display order.
    @Published private(set) var limits: [ToolLimits] = []
    /// The ones that run out before their reset.
    @Published private(set) var limitAlerts = LimitAlerts()
    /// False until it's known which tools have limits.
    @Published private(set) var hasReadLimits = false
    /// The tools with usage or limits, hidden ones included.
    @Published private(set) var tools: [AITool] = []
    @Published private(set) var hasReadLogs = false
    /// Why the tokens may be too few.
    @Published private(set) var problems: [String] = []

    /// Ids of tools the user turned off: neither their logs nor their logins are read.
    @AppStorage("usage.hiddenTools") private var hiddenTools = ""

    /// Running sessions and their status: usage is read again while a tool works.
    let agents: AgentStore
    /// Has the sessions on the other computers, which use the same plans.
    private let workspace: WorkspaceStore
    private let limitsStore = LimitsStore()
    private let accounts = UsageAccountStore()
    private let scanner = UsageScanner()
    private var summary = UsageSummary()
    private var isReading = false
    private var timer: Timer?
    private var busyBefore: Set<AITool> = []
    private var lastFullScan = Date.distantPast
    /// Tools to read once the scan that's running is done.
    private var scanAgain: Set<AITool>?
    private var subscriptions: [AnyCancellable] = []

    /// How far back the logs are read: the longest window of a limit is a month.
    nonisolated private static let horizon: TimeInterval = 35 * 86400
    private static let fullScanInterval: TimeInterval = 15 * 60

    init(agents: AgentStore, workspace: WorkspaceStore) {
        self.agents = agents
        self.workspace = workspace
        limitsStore.$states.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateLimits() }.store(in: &subscriptions)
        accounts.$states.dropFirst().receive(on: DispatchQueue.main)
            // Along with the logs of the tools whose whole account is counted: what's new in them isn't from elsewhere.
            .sink { [weak self] _ in self?.scan(Set(UsageAccounts.all.filter(\.isWhole).compactMap(\.tool))) }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: ClaudeProjectsService.hasChanged).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.accounts.forgetWhatIsOff() }.store(in: &subscriptions)
        updateLimits()
    }

    func start() {
        guard timer == nil else { return }
        // Read logs again as soon as an agent starts or finishes, not only on the next tick.
        agents.onBusyChange = { [weak self] in self?.tick() }
        agents.start()
        refresh(limitsMinAge: 300)
        // Every 30 s, look at the tools that are working: read their logs and, at most every 5 min, their limits. When
        // one finishes, once more. Every 15 min everything is read again, also the limits of tools that aren't used on this Mac,
        // because the same plan may be somewhere else.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = 5
    }

    func stop() {
        guard timer != nil else { return }
        timer?.invalidate()
        timer = nil
        accounts.stop()
        agents.onBusyChange = nil   // the agent store may keep running for another module
        agents.stop()
    }

    /// Tools that are also used where Sidelong sees no sessions: someone may sign in at any time.
    private static let unseen: Set<AITool> = [.cursor]

    private func tick() {
        guard timer != nil else { return }
        let busy = agents.busyTools, finished = busyBefore.subtracting(busy)
        busyBefore = busy
        if Date().timeIntervalSince(lastFullScan) > Self.fullScanInterval {
            scan(nil)
            refreshLimits(minAge: 300) { limitsStore.hasReading($0) || Self.unseen.contains($0) }
        } else if !busy.isEmpty || !finished.isEmpty {
            scan(busy.union(finished))
        }
        let elsewhere = Set(workspace.agents.values.flatMap(\.sessions).filter { $0.status == .busy }.map(\.tool))
        refreshLimits(minAge: 300, .inUse) { busy.contains($0) }
        refreshLimits(minAge: 300) { elsewhere.contains($0) && limitsStore.hasReading($0) }
        refreshLimits(minAge: 60) { finished.contains($0) }
        // A limit that has reset: get the new numbers, even though the tool isn't running.
        refreshLimits(minAge: 300) { limitsStore.hasReset($0) }
        accounts.refresh(hidden: hiddenIds)
        updateLimits()
    }

    /// Reads every tool's logs, and its limits unless they were asked for less than `limitsMinAge` seconds ago: 5 min
    /// in the background, 1 min when the window opens, 0 for the refresh button.
    func refresh(limitsMinAge: TimeInterval) {
        let isAsked = limitsMinAge == 0
        refreshLimits(minAge: limitsMinAge, isAsked ? .asked : .background)
        accounts.refresh(isAsked: isAsked, hidden: hiddenIds)
        if isAsked || Date().timeIntervalSince(lastFullScan) > 30 { scan(nil) }
    }

    /// Never those of a tool the user turned off.
    private func refreshLimits(minAge: TimeInterval, _ reason: LimitsStore.Reason = .background, _ include: (AITool) -> Bool = { _ in true }) {
        limitsStore.refresh(minAge: minAge, reason) { include($0) && !isHidden($0) }
    }

    // MARK: Tools

    private var hiddenIds: Set<String> { Set(hiddenTools.split(separator: ",").map(String.init)) }

    func isHidden(_ tool: AITool) -> Bool { hiddenIds.contains(tool.id) }

    func setHidden(_ hidden: Bool, _ tool: AITool) {
        var ids = hiddenIds
        if hidden { ids.insert(tool.id) } else { ids.remove(tool.id) }
        hiddenTools = ids.sorted().joined(separator: ",")
        if hidden { limitsStore.forget(tool) } else { refreshLimits(minAge: 60) { $0 == tool } }
        if timer != nil { accounts.refresh(hidden: ids) }
        updateLimits()
        scan(hidden ? [] : [tool])
    }

    // MARK: Reading

    /// Reads what's new in the logs of these tools, or of all.
    private func scan(_ only: Set<AITool>?) {
        let all = Set(UsageLogs.all.map(\.tool)), hidden = hiddenIds
        let wanted = (only ?? all).intersection(all).filter { !hidden.contains($0.id) }
        guard !isReading else {
            scanAgain = (scanAgain ?? []).union(wanted)
            return
        }
        isReading = true
        if only == nil { lastFullScan = Date() }
        let scanner = scanner, before = summary.basis, accounts = accounts.readings(hidden: hidden)
        Task.detached(priority: .utility) {
            let now = Date()
            scanner.read(wanted, since: now.addingTimeInterval(-Self.horizon))
            let basis = UsageSummary.Basis(version: scanner.version, hidden: hidden, day: Calendar.current.startOfDay(for: now), accounts: accounts)
            let new = basis == before ? nil : UsageSummary(scanner.entries, basis, now: now)
            await self.take(new)
        }
    }

    /// `new` is nil when nothing has changed.
    private func take(_ new: UsageSummary?) {
        isReading = false
        if let new {
            summary = new
            if new.totals != totals { totals = new.totals }
            if new.worked != worked { worked = new.worked }
        }
        if !hasReadLogs { hasReadLogs = true }
        let problems = accounts.problems(hidden: hiddenIds)
        if problems != self.problems { self.problems = problems }
        updateLimits()
        if let next = scanAgain {
            scanAgain = nil
            scan(next)
        }
    }

    // MARK: Limits

    private func updateLimits() {
        let now = Date()
        var all = limitsStore.tools.filter { !isHidden($0.tool) }
        for i in all.indices { all[i].limits = all[i].limits.map { $0.current(now: now) } }
        // Claude's 5-hour window can be worked out from the logs while its own numbers are missing.
        let claude = limitsStore.states[AITool.claudeCode.id]
        let claudeIsMissing = (claude?.limits.isEmpty ?? true) && claude?.signedOut != true && !isHidden(.claudeCode)
        if claudeIsMissing, let used = usage(of: .claudeCode), let estimate = ClaudeLimits.estimate(from: used.times, now: now) {
            all.removeAll { $0.tool == .claudeCode }
            all.insert(ToolLimits(tool: .claudeCode, limits: [estimate], error: claude?.error), at: 0)
        }
        if all != limits { limits = all }
        var alerts = limitAlerts
        alerts.update(all.flatMap(\.limits), now: now)
        if alerts != limitAlerts { limitAlerts = alerts }
        if !hasReadLimits, limitsStore.hasAsked({ !isHidden($0) }), !claudeIsMissing || hasReadLogs {
            hasReadLimits = true      // Claude's window may still come from the logs
        }
        updateTools()
    }

    private func updateTools() {
        let used = Set(summary.tools.map(\.tool)).union(limitsStore.tools.map(\.tool)).union(summary.toolsBeyond)
        var known: [AITool] = UsageLogs.all.map(\.tool)
        let limited: [AITool] = LimitsClients.all.map(\.tool), others = AITool.all + summary.toolsBeyond.sorted { $0.id < $1.id }
        for tool in limited + others where !known.contains(where: { $0.id == tool.id }) { known.append(tool) }
        let now = known.filter { used.contains($0) || isHidden($0) }
        if now != tools { tools = now }
    }

    private func usage(of tool: AITool) -> ToolUsage? { summary.tools.first { $0.tool == tool } }

    /// Tokens a tool used on this Mac in the window its limit covers. Nil when that isn't known, or when the limit is for
    /// one model only.
    func usage(for limit: UsageLimit) -> LimitUsage? {
        let now = Date()
        guard let start = limit.windowStart, start < now, now.timeIntervalSince(start) < Self.horizon,
              !limit.isForOneModel, limit.tool != .gemini else { return nil }      // whose limits are all for one model
        return usage(of: limit.tool)?.since(start)
    }

    /// Whether the tool's limits also count what no log here has.
    func isUsedElsewhere(_ tool: AITool) -> Bool { summary.toolsBeyond.contains(tool) }

    /// The limits for the menu bar.
    var menuBarLimits: [UsageLimit] { Self.menuBarLimits(limits, busy: agents.busyTools, used: summary.tools.map(\.tool)) }

    /// The first two limits of one tool, which are its shortest and its longest window. While several work, that's the one nearest its
    /// limit, so that it doesn't change all the time, else the one used last (`used` begins with it).
    nonisolated static func menuBarLimits(_ limits: [ToolLimits], busy: Set<AITool>, used: [AITool]) -> [UsageLimit] {
        let known = limits.map { t in (tool: t.tool, limits: Array(t.limits.filter { $0.usedPercent != nil && !$0.isForOneModel }.prefix(2))) }
            .filter { !$0.limits.isEmpty }
        func most(_ t: (tool: AITool, limits: [UsageLimit])) -> Double { t.limits.compactMap(\.usedPercent).max() ?? 0 }
        let one = known.filter { busy.contains($0.tool) }.max { most($0) < most($1) }
            ?? used.lazy.compactMap { tool in known.first { $0.tool == tool } }.first ?? known.first
        return one?.limits ?? []
    }
}
