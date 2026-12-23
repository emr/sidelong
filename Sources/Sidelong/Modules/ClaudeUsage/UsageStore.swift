import Foundation
import SwiftUI

@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var today = Totals()
    @Published private(set) var week = Totals()
    @Published private(set) var month = Totals()
    @Published private(set) var allTime = Totals()
    /// Account-wide totals for the current week window (unaffected by the project filter); used next to plan limits.
    @Published private(set) var weekAll = Totals()
    /// When set, tiles, chart and model breakdown only count this project.
    @Published var selectedProject: String? = nil { didSet { recompute() } }
    @Published private(set) var currentBlock: Block?
    @Published private(set) var weekStart: Date?
    @Published private(set) var weekReset: Date?
    /// True when the weekly reset time came from a rate-limit message in the logs rather than the user's setting.
    @Published private(set) var weekResetDetected = false
    @Published private(set) var planLimits: [PlanLimit] = []
    @Published private(set) var plan: String?
    @Published private(set) var planError: String?
    @Published private(set) var planUpdated: Date?
    private var lastPlanFetch = Date.distantPast
    /// Set after a 429: no plan-limit calls (not even the refresh button) until this time.
    @Published private(set) var planBackoffUntil: Date?
    private var backoff: TimeInterval = 0
    @Published private(set) var daily: [DayBucket] = []
    @Published private(set) var byModel: [Breakdown] = []
    @Published private(set) var byProject: [Breakdown] = []
    /// Models in the selected range, most-used first; drives consistent colors.
    @Published private(set) var modelOrder: [String] = []
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?

    @AppStorage("claude.breakdownRange") var breakdownRange: Int = 30 { didSet { recompute() } }
    /// Weekly plan-limit reset: weekday (1 = Sunday … 7 = Saturday) and minutes after midnight, local time.
    @AppStorage("claude.weeklyResetWeekday") var weeklyResetWeekday: Int = 2 { didSet { objectWillChange.send(); recompute() } }
    @AppStorage("claude.weeklyResetMinutes") var weeklyResetMinutes: Int = 0 { didSet { objectWillChange.send(); recompute() } }

    let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    private let parser = LogParser()
    private var entries: [UsageEntry] = []
    private var detectedWeeklyResets: [Date] = []
    private var timer: Timer?
    /// Running AI coding sessions and their status.
    let agents: AgentStore
    private var wasActive = false

    init(agents: AgentStore) {
        self.agents = agents
        loadPlanState()
    }

    func start() {
        guard timer == nil else { return }
        // Re-read logs as soon as an agent starts or finishes, not only on the next 30 s tick.
        agents.onBusyChange = { [weak self] in self?.tick() }
        agents.start()
        refresh(planMinAge: 300)
        // Every 30 s, check (cheaply) whether any Claude Code agent is working. Only then re-read logs
        // and, at most every 5 min, fetch plan limits. When the last agent finishes, refresh once more.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        // The store is shared and may keep running for another module.
        agents.onBusyChange = nil
        agents.stop()
    }

    private static let planStateKey = "claude.planState"

    /// Persisted so a relaunch shows the last limits and respects throttling/back-off instead of calling the API at once.
    private struct PlanState: Codable {
        var limits: [PlanLimit]; var plan: String?; var updated: Date?
        var lastFetch: Date; var backoffUntil: Date?; var backoff: TimeInterval
    }

    private func savePlanState() {
        let s = PlanState(limits: planLimits, plan: plan, updated: planUpdated,
                          lastFetch: lastPlanFetch, backoffUntil: planBackoffUntil, backoff: backoff)
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: Self.planStateKey) }
    }

    private func loadPlanState() {
        guard let d = UserDefaults.standard.data(forKey: Self.planStateKey),
              let s = try? JSONDecoder().decode(PlanState.self, from: d) else { return }
        planLimits = s.limits; plan = s.plan; planUpdated = s.updated
        lastPlanFetch = s.lastFetch; backoff = s.backoff
        if let u = s.backoffUntil, u > Date() {
            planBackoffUntil = u
            planError = "Rate limited by Claude. Next try \(u.formatted(date: .omitted, time: .shortened))."
        }
    }

    private func tick() {
        let active = agents.busyTools.contains(.claudeCode)
        defer { wasActive = active }
        if active {
            refresh()
        } else if wasActive {
            refresh(planMinAge: 60)
        } else if planLimits.contains(where: { $0.resetsAt.map { $0 <= Date() && lastPlanFetch < $0 } ?? false }) {
            // A limit has reset since the last fetch: get the new numbers once, even though nothing is running.
            refreshPlanLimits(minAge: 300, quietly: true)
        }
    }

    /// Fetches plan limits (one GET to api.anthropic.com) unless the last fetch is newer than `minAge` seconds
    /// or we're backing off after a 429. On failure the last good values stay on screen.
    /// `quietly`: an expired login isn't a problem while Claude Code isn't used, so it isn't shown.
    func refreshPlanLimits(minAge: TimeInterval, quietly: Bool = false) {
        let now = Date()
        if let until = planBackoffUntil, now < until { return }
        guard now.timeIntervalSince(lastPlanFetch) >= minAge else { return }
        lastPlanFetch = now
        Task {
            do {
                let r = try await PlanLimitsClient.fetch()
                planLimits = r.limits; plan = r.plan; planError = nil; planUpdated = Date()
                backoff = 0; planBackoffUntil = nil
                savePlanState()
            } catch PlanLimitsError.rateLimited(let retryAfter) {
                // Honor Retry-After; otherwise back off 5 → 10 → 20 → 30 min.
                backoff = min(max(backoff * 2, 300), 1800)
                let wait = max(retryAfter ?? 0, backoff)
                planBackoffUntil = Date().addingTimeInterval(wait)
                planError = "Rate limited by Claude. Next try \(planBackoffUntil!.formatted(date: .omitted, time: .shortened))."
                savePlanState()
            } catch PlanLimitsError.noCredentials {
                // No subscription login (e.g. Claude Code is using an API key): plan limits don't apply.
                planLimits = []; plan = "API key"; planError = nil; planUpdated = nil
                savePlanState()
            } catch PlanLimitsError.tokenExpired where quietly {
            } catch {
                planError = error.localizedDescription
            }
            recompute()
        }
    }

    /// The plan limits as the dashboard shows them. Without Claude's own numbers, the 5-hour window estimated from the logs.
    var toolLimits: ToolLimits {
        // The 5-hour session first.
        let known = planLimits.filter { $0.kind == "session" } + planLimits.filter { $0.kind != "session" }
        var limits = known.map { l in
            let length: TimeInterval? = l.kind == "session" ? Self.sessionLength : l.kind.hasPrefix("weekly") ? Self.weekLength : nil
            // "Weekly · all models" is "Week", "Weekly · Opus" is "Opus".
            let label = switch l.kind {
            case "session": "5h"
            case "weekly_all": "Week"
            default: l.label.components(separatedBy: " · ").last ?? l.label
            }
            return UsageLimit(id: l.id, tool: .claudeCode, label: label, usedPercent: l.percent,
                              windowStart: length.flatMap { n in l.resetsAt.map { $0.addingTimeInterval(-n) } },
                              resetsAt: l.resetsAt, severity: UsageLimit.Severity(rawValue: l.severity),
                              updatedAt: planUpdated ?? Date())
        }
        if !planLimits.contains(where: { $0.kind == "session" }), !usingAPIKey, let b = currentBlock, b.end > Date() {
            limits.insert(UsageLimit(id: "session", tool: .claudeCode, label: "5h", windowStart: b.start, resetsAt: b.end,
                                     isEstimated: true), at: 0)
        }
        return ToolLimits(tool: .claudeCode, limits: limits, plan: plan, error: planError)
    }

    /// What this Mac used in a limit's window, from the logs.
    func usage(for l: UsageLimit) -> Totals? {
        switch l.label { case "5h": currentBlock?.totals; case "Week": weekAll; default: nil }
    }

    var weeklyLimitPercent: Double? { planLimits.first { $0.kind == "weekly_all" }?.percent }
    /// Length of a plan session window (the "5h" limit).
    static let sessionLength: TimeInterval = 5 * 3600
    /// Length of a weekly limit window.
    static let weekLength: TimeInterval = 7 * 86400
    var sessionLimitPercent: Double? { planLimits.first { $0.kind == "session" }?.percent }
    /// Claude Code is authenticated with an API key: no plan limits or weekly resets.
    var usingAPIKey: Bool { plan == "API key" }

    /// `planMinAge`: background timer 5 min; opening the popover 60 s; the refresh button 0.
    func refresh(planMinAge: TimeInterval = 300) {
        refreshPlanLimits(minAge: planMinAge)
        guard !isLoading else { return }
        isLoading = true
        let parser = parser, root = root
        Task.detached(priority: .utility) {
            let result = parser.scan(root: root)
            await MainActor.run {
                self.isLoading = false
                switch result {
                case .success(let scan):
                    self.entries = scan.entries
                    self.detectedWeeklyResets = scan.weeklyResets
                    self.error = nil
                    self.recompute()
                case .failure(let err):
                    self.error = err.localizedDescription
                }
                self.lastUpdated = Date()
            }
        }
    }

    private func recompute() {
        let cal = Calendar.current
        let now = Date()
        let startToday = cal.startOfDay(for: now)
        let (startWeek, nextReset, detected) = weeklyWindow(now: now, cal: cal)
        let startMonth = cal.dateInterval(of: .month, for: now)?.start ?? startToday
        let rangeStart = cal.date(byAdding: .day, value: -(breakdownRange - 1), to: startToday)!

        // A selected project that isn't in the range has no row to deselect it with.
        if let sel = selectedProject, !entries.contains(where: { $0.project == sel && $0.timestamp >= rangeStart }) {
            selectedProject = nil   // recomputes
            return
        }

        var t = Totals(), w = Totals(), m = Totals(), a = Totals(), wAll = Totals()
        var dayModel: [Date: [String: Int]] = [:]
        var models: [String: Totals] = [:], projects: [String: Totals] = [:]
        var projectModels: [String: [String: Totals]] = [:]
        var projectLast: [String: Date] = [:]
        var allModels: [String: Int] = [:]   // unfiltered: keeps model colors stable when a project is selected

        for e in entries {
            let name = ModelName.display(e.model)
            if e.timestamp >= startWeek { wAll.add(e) }
            if e.timestamp >= rangeStart {
                allModels[name, default: 0] += e.totalTokens
                // The project list covers every project in the range so you can switch between them. Subagent usage
                // is included in its parent's project.
                projects[e.project, default: Totals()].add(e)
                projectLast[e.project] = max(projectLast[e.project] ?? e.timestamp, e.timestamp)
                projectModels[e.project, default: [:]][name, default: Totals()].add(e)
            }
            if let sel = selectedProject, e.project != sel { continue }
            a.add(e)
            if e.timestamp >= startMonth { m.add(e) }
            if e.timestamp >= startWeek { w.add(e) }
            if e.timestamp >= startToday { t.add(e) }
            if e.timestamp >= rangeStart {
                let d = cal.startOfDay(for: e.timestamp)
                dayModel[d, default: [:]][name, default: 0] += e.totalTokens
                models[name, default: Totals()].add(e)
            }
        }

        today = t; week = w; month = m; allTime = a; weekAll = wAll
        weekStart = startWeek; weekReset = nextReset; weekResetDetected = detected
        let order = allModels.sorted { $0.value > $1.value }.map(\.key)
        modelOrder = order
        // The chart stacks a day's models in this order, so each color keeps its place.
        daily = dayModel.sorted { $0.key < $1.key }.flatMap { d, ms in
            order.compactMap { m in ms[m].map { DayBucket(day: d, model: m, tokens: $0) } }
        }
        byModel = models.map { Breakdown(name: $0.key, totals: $0.value) }.sorted { $0.totals.tokens > $1.totals.tokens }
        byProject = projects.map { name, totals in
            let kids = (projectModels[name] ?? [:]).map { Breakdown(name: $0.key, totals: $0.value) }
                .sorted { $0.totals.tokens > $1.totals.tokens }
            return Breakdown(name: name, totals: totals, children: kids, lastUsed: projectLast[name])
        }.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }   // most recent first
        if let r = planLimits.first(where: { $0.kind == "session" })?.resetsAt, r > now {
            // Use Claude's actual session window when known.
            let start = r.addingTimeInterval(-Self.sessionLength)
            var bt = Totals()
            for e in entries.reversed() {
                if e.timestamp < start { break }
                bt.add(e)
            }
            currentBlock = Block(start: start, end: r, totals: bt)
        } else {
            currentBlock = Self.activeBlock(entries, now: now)
        }
    }

    /// The current weekly-limit window. Prefers a weekly reset time seen in the logs; otherwise uses the setting.
    private func weeklyWindow(now: Date, cal: Calendar) -> (start: Date, reset: Date, detected: Bool) {
        let week: TimeInterval = 7 * 86400
        if usingAPIKey {
            // No weekly limit: use a rolling 7 days including today.
            let start = cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: now))!
            return (start, now, false)
        }
        if let r = planLimits.first(where: { $0.kind == "weekly_all" })?.resetsAt {
            return (r - week, r, true)
        }
        if var r = detectedWeeklyResets.max() {
            if r <= now { r += (floor(now.timeIntervalSince(r) / week) + 1) * week }
            return (r - week, r, true)
        }
        var comps = DateComponents()
        comps.weekday = weeklyResetWeekday
        comps.hour = weeklyResetMinutes / 60
        comps.minute = weeklyResetMinutes % 60
        let probe = now.addingTimeInterval(1)
        let start = cal.nextDate(after: probe, matching: comps, matchingPolicy: .nextTime, direction: .backward)
            ?? now.addingTimeInterval(-week)
        let reset = cal.date(byAdding: .weekOfYear, value: 1, to: start) ?? start.addingTimeInterval(week)
        return (start, reset, false)
    }

    /// Entries are sorted by time. Walk them forming 5h blocks; return the block containing `now`.
    private static func activeBlock(_ entries: [UsageEntry], now: Date) -> Block? {
        let window = sessionLength
        let cal = Calendar.current
        var start: Date?
        var totals = Totals()
        for e in entries where e.timestamp > now.addingTimeInterval(-2 * window) {
            if let s = start, e.timestamp < s.addingTimeInterval(window) {
                totals.add(e)
            } else {
                start = cal.dateInterval(of: .hour, for: e.timestamp)?.start ?? e.timestamp
                totals = Totals(); totals.add(e)
            }
        }
        guard let s = start, now < s.addingTimeInterval(window) else { return nil }
        return Block(start: s, end: s.addingTimeInterval(window), totals: totals)
    }
}
