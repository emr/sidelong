import Foundation
import SwiftUI
import Combine

/// Token usage and plan limits of every AI coding tool used in this account.
@MainActor
final class UsageStore: ObservableObject {
    /// `week` is the last 7 days, today included: the tools' own weeks reset at different times.
    @Published private(set) var today = Totals()
    @Published private(set) var week = Totals()
    @Published private(set) var month = Totals()
    @Published private(set) var allTime = Totals()
    /// When set, totals, chart and the model and tool breakdowns only count this project.
    @Published var selectedProject: String? = nil { didSet { recompute() } }
    @Published private(set) var daily: [DayBucket] = []
    /// The tokens of all projects, whatever is selected.
    @Published private(set) var everything = (today: 0, week: 0, month: 0, days: [Date: Int]())
    @Published private(set) var byModel: [Breakdown] = []
    @Published private(set) var byProject: [Breakdown] = []
    @Published private(set) var byTool: [Breakdown] = []
    /// Models in the selected range, most-used first; drives consistent colors.
    @Published private(set) var modelOrder: [String] = []
    /// When someone worked in each project in the last week.
    @Published private(set) var worked: [String: [DayBlock]] = [:]
    /// Every tool's plan limits, in display order.
    @Published private(set) var limits: [ToolLimits] = []
    /// False until it's known which tools have limits.
    @Published private(set) var hasReadLimits = false
    /// The tools with usage or limits on this Mac, hidden ones included.
    @Published private(set) var tools: [AITool] = []
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isLoading = false

    @AppStorage("usage.breakdownRange") var breakdownRange: Int = 30 { didSet { recompute() } }
    /// Ids of tools the user turned off: neither their logs nor their logins are read.
    @AppStorage("usage.hiddenTools") private var hiddenTools = ""

    /// Running sessions and their status: usage is read again while a tool works.
    let agents: AgentStore
    private let limitsStore = LimitsStore()
    private let scanner = UsageScanner()
    private var entries: [UsageEntry] = []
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

    /// Tools without sessions to tell when they're used.
    private static let unseen: Set<AITool> = [.cursor]

    private func tick() {
        guard timer != nil else { return }
        let busy = agents.busyTools, finished = busyBefore.subtracting(busy)
        busyBefore = busy
        if Date().timeIntervalSince(lastFullScan) > 15 * 60 {
            scan(nil)
            limitsStore.refresh(minAge: 300) { Self.unseen.contains($0) && !isHidden($0) }
        } else if !busy.isEmpty || !finished.isEmpty {
            scan(busy.union(finished))
        }
        limitsStore.refresh(minAge: 300, .inUse) { busy.contains($0) && !isHidden($0) }
        limitsStore.refresh(minAge: 60) { finished.contains($0) && !isHidden($0) }
        // A limit that has reset: get the new numbers once, even though the tool isn't running.
        limitsStore.refresh(minAge: 300) { limitsStore.hasReset($0) && !isHidden($0) }
    }

    /// Reads every tool's logs, and its limits unless they were asked for less than `limitsMinAge` seconds ago: 5 min
    /// in the background, 1 min when the window opens, 0 for the refresh button.
    func refresh(limitsMinAge: TimeInterval) {
        limitsStore.refresh(minAge: limitsMinAge, limitsMinAge > 0 ? .background : .asked) { !isHidden($0) }
        scan(nil)
    }

    var limitsUpdated: Date? { limitsStore.updated }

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
        guard !isLoading else {
            scanAgain = (scanAgain ?? []).union(wanted)
            return
        }
        isLoading = true
        if only == nil { lastFullScan = Date() }
        let scanner = scanner
        Task.detached(priority: .utility) {
            let entries = scanner.scan(wanted)
            await MainActor.run {
                self.isLoading = false
                self.entries = entries
                self.lastUpdated = Date()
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
        if claude?.limits.isEmpty ?? true, claude?.signedOut != true, !isHidden(.claudeCode),
           let start = Self.windowStart(entries, now: Date()) {
            let estimate = UsageLimit(id: "session", tool: .claudeCode, label: UsageLimit.label(Self.windowLength), windowStart: start,
                                      resetsAt: start.addingTimeInterval(Self.windowLength), isEstimated: true)
            all.removeAll { $0.tool == .claudeCode }
            all.insert(ToolLimits(tool: .claudeCode, limits: [estimate], error: claude?.error), at: 0)
        }
        if all != limits { limits = all }
        if !hasReadLimits {
            // Claude's window may still come from the logs.
            let needsLogs = claude?.limits.isEmpty ?? true && claude?.signedOut != true && !isHidden(.claudeCode)
            hasReadLimits = limitsStore.hasAsked { !isHidden($0) } && (!needsLogs || lastUpdated != nil)
        }
        updateTools()
    }

    private func updateTools() {
        let used = Set(entries.map(\.tool)).union(limitsStore.tools.map(\.tool))
        let known = [AITool](UsageLogs.all.map(\.tool)) + [.cursor]
        let now = known.filter { used.contains($0) || isHidden($0) }
        if now != tools { tools = now }
    }

    /// Tokens a tool used on this Mac in the window its limit covers. Nil when that isn't known, or when the limit is for
    /// one model only.
    func usage(for limit: UsageLimit) -> Totals? {
        guard let start = limit.windowStart, start < Date(), !limit.id.contains(":"), limit.tool != .gemini,   // whose limits are all for one model
              entries.contains(where: { $0.tool == limit.tool }) else { return nil }
        var t = Totals()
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
        let known = tool.limits.filter { $0.usedPercent != nil && !$0.id.contains(":") }
        return known.count > 2 ? [known[0], known[1]] : known
    }

    private static let windowLength: TimeInterval = 5 * 3600

    /// Claude's session windows start at the hour of the first message after the last window, and last 5 hours. Entries
    /// are sorted by time.
    static func windowStart(_ entries: [UsageEntry], now: Date) -> Date? {
        var start: Date?
        for e in entries where e.tool == .claudeCode && e.timestamp > now.addingTimeInterval(-2 * windowLength) {
            if let s = start, e.timestamp < s.addingTimeInterval(windowLength) { continue }
            start = Calendar.current.dateInterval(of: .hour, for: e.timestamp)?.start ?? e.timestamp
        }
        return start.flatMap { now < $0.addingTimeInterval(windowLength) ? $0 : nil }
    }

    // MARK: Totals

    private func recompute() {
        let cal = Calendar.current
        let startToday = cal.startOfDay(for: Date())
        func daysAgo(_ n: Int) -> Date { cal.date(byAdding: .day, value: -n, to: startToday)! }
        let startWeek = daysAgo(6), startMonth = cal.dateInterval(of: .month, for: startToday)?.start ?? startToday
        let rangeStart = daysAgo(breakdownRange - 1)

        var t = Totals(), w = Totals(), m = Totals(), a = Totals()
        var dayModel: [Date: [String: Int]] = [:]
        var everything = (today: 0, week: 0, month: 0, days: [Date: Int]())
        var models: [String: Totals] = [:]
        var perTool: [AITool: Totals] = [:], projects: [String: Totals] = [:]
        var projectLast: [String: Date] = [:]
        var allModels: [String: Int] = [:]   // unfiltered: keeps model colors stable when a project is selected
        var names: [String: String] = [:]
        let hidden = Set(tools.filter(isHidden))

        // A selected project that isn't in the range has no row to deselect it with.
        if let selected = selectedProject,
           !entries.contains(where: { $0.project == selected && $0.timestamp >= rangeStart && !hidden.contains($0.tool) }) {
            selectedProject = nil   // recomputes
            return
        }

        for e in entries where !hidden.contains(e.tool) {
            let name = names[e.model] ?? ModelName.display(e.model)
            names[e.model] = name
            let day = e.timestamp >= rangeStart ? cal.startOfDay(for: e.timestamp) : .distantPast
            if e.timestamp >= startMonth { everything.month += e.totalTokens }
            if e.timestamp >= startWeek { everything.week += e.totalTokens }
            if e.timestamp >= startToday { everything.today += e.totalTokens }
            if e.timestamp >= rangeStart {
                everything.days[day, default: 0] += e.totalTokens
                allModels[name, default: 0] += e.totalTokens
                // Every project in the range, so you can switch between them.
                projects[e.project, default: Totals()].add(e)
                projectLast[e.project] = max(projectLast[e.project] ?? e.timestamp, e.timestamp)
            }
            if let selectedProject, e.project != selectedProject { continue }
            a.add(e)
            if e.timestamp >= startMonth { m.add(e) }
            if e.timestamp >= startWeek { w.add(e) }
            if e.timestamp >= startToday { t.add(e) }
            if e.timestamp >= rangeStart {
                dayModel[day, default: [:]][name, default: 0] += e.totalTokens
                models[name, default: Totals()].add(e)
                perTool[e.tool, default: Totals()].add(e)
            }
        }

        today = t; week = w; month = m; allTime = a
        self.everything = everything
        let order = allModels.sorted { $0.value > $1.value }.map(\.key)
        modelOrder = order
        // The chart stacks a day's models in this order, so each color keeps its place.
        daily = dayModel.sorted { $0.key < $1.key }.flatMap { day, tokens in
            order.compactMap { m in tokens[m].map { DayBucket(day: day, model: m, tokens: $0) } }
        }
        byModel = models.map { Breakdown(name: $0.key, totals: $0.value) }.sorted { $0.totals.tokens > $1.totals.tokens }
        byTool = perTool.map { Breakdown(name: $0.key.name, totals: $0.value) }.sorted { $0.totals.tokens > $1.totals.tokens }
        byProject = projects.map { Breakdown(name: $0.key, totals: $0.value, lastUsed: projectLast[$0.key]) }
            .sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }   // most recent first
        let lastWeek = entries.reversed().prefix { $0.timestamp > Date().addingTimeInterval(-7 * 24 * 3600) }.reversed()
        worked = Self.worked(lastWeek.filter { !hidden.contains($0.tool) })
        updateLimits()
    }

    /// Requests that follow each other within ten minutes are one block. Entries are sorted by time.
    nonisolated static func worked(_ entries: [UsageEntry]) -> [String: [DayBlock]] {
        var worked: [String: [DayBlock]] = [:]
        for e in entries {
            if let last = worked[e.project]?.last?.end, e.timestamp.timeIntervalSince(last) < 10 * 60 {
                worked[e.project]![worked[e.project]!.count - 1].end = e.timestamp
            } else {
                worked[e.project, default: []].append(DayBlock(start: e.timestamp, end: e.timestamp))
            }
        }
        return worked
    }
}
