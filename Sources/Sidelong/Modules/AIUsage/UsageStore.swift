import Foundation
import SwiftUI
import Combine

/// Token usage and plan limits of every AI coding tool used in this account.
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
    /// The tools with usage or limits on this Mac, hidden ones included.
    @Published private(set) var tools: [AITool] = []
    @Published private(set) var hasReadLogs = false

    /// Ids of tools the user turned off: neither their logs nor their logins are read.
    @AppStorage("usage.hiddenTools") private var hiddenTools = ""

    /// Running sessions and their status: usage is read again while a tool works.
    let agents: AgentStore
    private let limitsStore = LimitsStore()
    private let scanner = UsageScanner()
    private var entries: [UsageEntry] = []
    private var isReading = false
    private var timer: Timer?
    private var busyBefore: Set<AITool> = []
    private var lastFullScan = Date.distantPast
    /// Tools to read once the scan that's running is done.
    private var scanAgain: Set<AITool>?
    private var subscriptions: [AnyCancellable] = []

    init(agents: AgentStore) {
        self.agents = agents
        limitsStore.$states.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateLimits() }.store(in: &subscriptions)
        updateLimits()
    }

    func start() {
        guard timer == nil else { return }
        // Read logs again as soon as an agent starts or finishes, not only on the next tick.
        agents.onBusyChange = { [weak self] in self?.tick() }
        agents.start()
        refresh(limitsMinAge: 300)
        // Every 30 s, look at the tools that are working: read their logs and, at most every 5 min, their limits. When
        // one finishes, once more. Every 15 min all logs are read again, and the limits of tools whose sessions can't be seen.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        guard timer != nil else { return }
        timer?.invalidate()
        timer = nil
        agents.onBusyChange = nil   // the agent store may keep running for another module
        agents.stop()
    }

    /// Tools that are also used where Sidelong sees no sessions.
    private static let unseen: Set<AITool> = [.cursor]

    private func tick() {
        guard timer != nil else { return }
        let busy = agents.busyTools, finished = busyBefore.subtracting(busy)
        busyBefore = busy
        if Date().timeIntervalSince(lastFullScan) > 15 * 60 {
            scan(nil)
            refreshLimits(minAge: 300) { Self.unseen.contains($0) }
        } else if !busy.isEmpty || !finished.isEmpty {
            scan(busy.union(finished))
        }
        refreshLimits(minAge: 300, .inUse) { busy.contains($0) }
        refreshLimits(minAge: 60) { finished.contains($0) }
        // A limit that has reset: get the new numbers once, even though the tool isn't running.
        refreshLimits(minAge: 300) { limitsStore.hasReset($0) }
    }

    /// Reads every tool's logs, and its limits unless they were asked for less than `limitsMinAge` seconds ago: 5 min
    /// in the background, 1 min when the window opens, 0 for the refresh button.
    func refresh(limitsMinAge: TimeInterval) {
        refreshLimits(minAge: limitsMinAge, limitsMinAge > 0 ? .background : .asked)
        scan(nil)
    }

    /// Never those of a tool the user turned off.
    private func refreshLimits(minAge: TimeInterval, _ reason: LimitsStore.Reason = .background, _ include: (AITool) -> Bool = { _ in true }) {
        limitsStore.refresh(minAge: minAge, reason) { include($0) && !isHidden($0) }
    }

    // MARK: Tools

    func isHidden(_ tool: AITool) -> Bool { hiddenTools.split(separator: ",").contains(Substring(tool.id)) }

    func setHidden(_ hidden: Bool, _ tool: AITool) {
        var ids = Set(hiddenTools.split(separator: ",").map(String.init))
        if hidden { ids.insert(tool.id) } else { ids.remove(tool.id) }
        hiddenTools = ids.sorted().joined(separator: ",")
        if hidden { limitsStore.forget(tool) }
        recompute()
        if !hidden { refresh(limitsMinAge: 60) }
    }

    // MARK: Reading

    private func scan(_ only: Set<AITool>?) {
        let all = Set(UsageLogs.all.map(\.tool))
        let wanted = (only ?? all).intersection(all).filter { !isHidden($0) }
        guard !isReading else {
            scanAgain = (scanAgain ?? []).union(wanted)
            return
        }
        isReading = true
        if only == nil { lastFullScan = Date() }
        let scanner = scanner
        Task.detached(priority: .utility) {
            let entries = scanner.scan(wanted)
            await MainActor.run {
                self.isReading = false
                self.entries = entries
                self.hasReadLogs = true
                self.recompute()
                if let next = self.scanAgain {
                    self.scanAgain = nil
                    self.scan(next)
                }
            }
        }
    }

    // MARK: Limits

    private func updateLimits() {
        var all = limitsStore.tools.filter { !isHidden($0.tool) }
        // Claude's 5-hour window can be worked out from the logs while its own numbers are missing.
        let claude = limitsStore.states[AITool.claudeCode.id]
        let claudeIsMissing = (claude?.limits.isEmpty ?? true) && claude?.signedOut != true && !isHidden(.claudeCode)
        if claudeIsMissing, let estimate = ClaudeLimits.estimate(from: entries, now: Date()) {
            all.removeAll { $0.tool == .claudeCode }
            all.insert(ToolLimits(tool: .claudeCode, limits: [estimate], error: claude?.error), at: 0)
        }
        if all != limits { limits = all }
        var alerts = limitAlerts
        alerts.update(all.flatMap(\.limits), now: Date())
        if alerts != limitAlerts { limitAlerts = alerts }
        if !hasReadLimits {
            // Claude's window may still come from the logs.
            hasReadLimits = limitsStore.hasAsked { !isHidden($0) } && (!claudeIsMissing || hasReadLogs)
        }
        updateTools()
    }

    private func updateTools() {
        let used = Set(entries.map(\.tool)).union(limitsStore.tools.map(\.tool))
        let logged: [AITool] = UsageLogs.all.map(\.tool), limited: [AITool] = LimitsClients.all.map(\.tool)
        let known = logged + limited.filter { !logged.contains($0) }
        let now = known.filter { used.contains($0) || isHidden($0) }
        if now != tools { tools = now }
    }

    /// Tokens a tool used on this Mac in the window its limit covers. Nil when that isn't known, or when the limit is for
    /// one model only.
    func usage(for limit: UsageLimit) -> LimitUsage? {
        guard let start = limit.windowStart, start < Date(), !limit.isForOneModel, limit.tool != .gemini,   // whose limits are all for one model
              entries.contains(where: { $0.tool == limit.tool }) else { return nil }
        var t = LimitUsage()
        for e in entries.reversed() {
            if e.timestamp < start { break }
            if e.tool == limit.tool { t.add(e) }
        }
        return t
    }

    /// The limits of the tool used last, for the menu bar: its shortest and its longest window.
    var menuBarLimits: [UsageLimit] {
        let current = entries.last { e in limits.contains { $0.tool == e.tool } }?.tool
        guard let tool = limits.first(where: { $0.tool == current }) ?? limits.first else { return [] }
        let known = tool.limits.filter { $0.usedPercent != nil && !$0.isForOneModel }
        return known.count > 2 ? [known[0], known[1]] : known
    }

    // MARK: Totals

    private func recompute() {
        let hidden = Set(tools.filter(isHidden)), counted = entries.filter { !hidden.contains($0.tool) }
        totals = UsageTotals(counted, now: Date())
        let lastWeek = counted.reversed().prefix { $0.timestamp > Date().addingTimeInterval(-7 * 24 * 3600) }.reversed()
        worked = UsageTotals.worked(Array(lastWeek))
        updateLimits()
    }
}
