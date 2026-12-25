import AppKit
import SwiftUI
import XCTest
@testable import Sidelong

/// Temporary: draws the dashboard with made-up data into pictures, without starting any module.
@MainActor
final class PreviewTests: XCTestCase {
    private struct NoSessions: AgentSessionSource {
        let tool = AITool.claudeCode
        func scan(_ processes: ProcessTable) -> [AgentSession] { [] }
    }
    private let now = Date()
    private func ago(_ minutes: Double) -> Date { now - minutes * 60 }

    private func session(_ agent: String, _ title: String, _ state: RuntimeSession.State, _ minutes: Double, activity: String? = nil,
                         source: RuntimeSession.Source = .local) -> RuntimeSession {
        RuntimeSession(id: agent, source: source, agent: agent, title: title, state: state, since: ago(minutes), activity: activity, folder: nil)
    }

    private func turns(_ h: inout AgentHistory, _ s: RuntimeSession, on host: RuntimeHost, _ spans: [(Double, Double)]) {
        for (a, b) in spans {
            var r = s; r.state = .running; r.since = ago(a)
            var d = s; d.state = .done; d.since = ago(b)
            var x = host
            x.sessions = [r]; h.update([x], now: ago(a))
            x.sessions = [d]; h.update([x], now: ago(b))
        }
    }

    private func picture(_ name: String, size: CGSize, scale: Double, isPanel: Bool = false, manyWaiting: Bool = false) async throws {
        let d = UserDefaults.standard
        d.set(scale, forKey: "app.uiScale")
        let agents = AgentStore(sources: [NoSessions()])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let workspace = WorkspaceStore(folder: folder, port: 34811, browses: false)
        let pc = ComputerID("pc")
        workspace.config.computers.append(.init(id: pc, name: "PC", os: "linux", user: "me", home: "/home/me", key: Data()))
        workspace.agents[pc] = .init(isConnected: true)

        let runtimes = RuntimesModule(agents: agents, workspace: workspace)
        var mac = RuntimeHost(id: "mac", name: "Mac (Personal)", os: .mac, isCurrent: true, isOnline: true)
        var linux = RuntimeHost(id: "linux", name: "Linux (Workstation)", os: .linux, isOnline: true)
        var windows = RuntimeHost(id: "windows", name: "Windows (Workstation)", os: .windows, isOnline: false, lastSeen: ago(1200))
        windows.idle = [IdleAgent(id: "p", name: "Planner", origin: "Multica", lastActive: ago(1300))]
        let atlas = session("atlas-web", "Add offline maps", .needsYou, 2, activity: "Approve: Run the end-to-end tests")
        let tide = session("tide-tables", "Fix the time zone bug", .running, 6)
        let recipe = session("recipe-box", "Import recipes from a photo", .running, 14)
        let bug = session("Bug hunter", "Find the slow startup", .running, 4, source: .multica)
        let lantern = session("paper-lantern", "Preview the lights", .background, 25)
        let garden = session("garden-planner", "Write the release notes", .done, 9)
        let reviewer = session("Reviewer", "Review the map cache", manyWaiting ? .needsYou : .running, 11,
                               activity: "Which branch should I compare with?", source: .multica)
        let docs = session("Docs writer", "Document the sighting API", manyWaiting ? .needsYou : .running, 34,
                           activity: "The API has two versions. Should the guide cover both of them, or only the new one?", source: .multica)
        mac.sessions = [atlas, tide, recipe, bug] + (manyWaiting ? [lantern] : []) + [garden]
        linux.sessions = [reviewer, docs]
        linux.sessions.append(session("Tester", "Try the map on a phone", .queued, 3, source: .multica))
        var h = AgentHistory()
        turns(&h, atlas, on: mac, [(71, 63), (58, 2)]); turns(&h, tide, on: mac, [(95, 70), (52, 31)])
        turns(&h, recipe, on: mac, [(118, 80), (74, 50)]); turns(&h, bug, on: mac, [(100, 84)])
        turns(&h, garden, on: mac, [(88, 9)]); turns(&h, reviewer, on: linux, [(110, 96), (60, 41)])
        h = h.finished.merged([mac, linux], now: now)
        runtimes.hosts = [mac, windows, linux]
        runtimes.history = h
        runtimes.isStarting = false

        let usage = AIUsageModule(agents: agents), store = usage.store
        func limit(_ tool: AITool, _ label: String, _ percent: Double, _ left: Double, _ length: Double) -> UsageLimit {
            UsageLimit(id: label, tool: tool, label: label, usedPercent: percent, windowStart: now + (left - length) * 3600,
                       resetsAt: now + left * 3600)
        }
        store.limits = [ToolLimits(tool: .claudeCode, limits: [limit(.claudeCode, "5h", 42, 2.2, 5), limit(.claudeCode, "Week", 71, 72, 168),
                                                              limit(.claudeCode, "Opus", manyWaiting ? 100 : 38, 72, 168)], plan: "Max"),
                        ToolLimits(tool: .codex, limits: [limit(.codex, "5h", 18, 3.5, 5), limit(.codex, "Week", 55, 60, 168)], plan: "Plus")]
        store.hasReadLimits = true
        store.lastUpdated = now
        func totals(_ m: Double) -> Totals { Totals(tokens: Int(m * 1e6), output: Int(m * 1e4), requests: Int(m * 9)) }
        store.today = totals(24.3); store.week = totals(165.8); store.month = totals(600.1)
        let today = Calendar.current.startOfDay(for: now)
        let days: [Double] = [19, 18, 21, 19, 8, 9, 26, 25, 24.5, 20, 22.6, 9, 8.6, 18.8, 19.8, 26, 25.4, 25.2, 11.3, 8.9, 20.7, 23.6, 24.5, 31.4, 31.7, 10.2, 12.8, 29.6, 27.7, 24.3]
        let models = ["Opus 5.6", "Sonnet 5.6", "GPT-5.2 Codex", "Haiku 5.5"]
        store.modelOrder = models
        store.daily = days.enumerated().flatMap { i, v in
            zip(models, [0.55, 0.25, 0.15, 0.05]).map { DayBucket(day: Calendar.current.date(byAdding: .day, value: i - 29, to: today)!, model: $0, tokens: Int(v * $1 * 1e6)) }
        }
        store.byModel = zip(models, [330.0, 150, 90, 30]).map { Breakdown(name: $0, totals: totals($1)) }
        store.byProject = [("atlas-web", 274.8), ("tide-tables", 100.5), ("garden-planner", 80.1), ("paper-lantern", 53), ("birdwatch", 50.5), ("recipe-box", 41)]
            .map { Breakdown(name: $0.0, totals: totals($0.1), lastUsed: now) }
        store.byTool = [Breakdown(name: "Claude Code", totals: totals(510)), Breakdown(name: "Codex", totals: totals(90))]
        agents.sessions = ["atlas-web": AgentSession.Status.waiting, "tide-tables": .busy, "recipe-box": .busy].map {
            AgentSession(id: $0.key, tool: .claudeCode, cwd: "/Users/me/\($0.key)", project: $0.key, status: $0.value)
        }

        let cost = APICostModule()
        cost.isStarting = false
        cost.services[0].hasKey = true
        for i in cost.services.indices.dropFirst() { cost.services[i].hasKey = false }
        cost.today.usd = 3.12; cost.week.usd = 24.6; cost.month.usd = 88.4
        cost.modelOrder = models
        cost.daily = days.enumerated().flatMap { i, v in
            zip(models, [0.6, 0.4]).map { CostRow(day: now - Double(29 - i) * 86400, model: $0, usd: v * $1 / 8) }
        }
        cost.byModel = zip(models, [53.1, 35.3]).map { m, usd in
            var t = APICostModule.ModelTotal(model: m); t.period.usd = usd; return t
        }

        let displays = DisplaysModule(workspace: workspace, agents: agents)
        displays.asksForComputers = false
        displays.workspace.current = .mac
        displays.screens = [("Studio Display", 2560.0, 1440.0, true), ("XENEON EDGE", 540, 1920, false)].enumerated().map { i, s in
            ScreenInfo(id: CGDirectDisplayID(9000 + i), name: s.0, size: CGSize(width: s.1, height: s.2), refreshRate: 60, isMain: s.3, isBuiltIn: false, rotation: 0)
        }
        let modules = ModuleRegistry([runtimes, usage, cost, displays])
        modules.isLaunching = false
        let panel = SidePanel(modules)
        let view = NSHostingView(rootView: DashboardView(isPanel: isPanel).environmentObject(modules).environmentObject(panel)
            .environmentObject(AlertCenter(modules, panel)).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        view.frame = CGRect(origin: .zero, size: size)
        for _ in 0..<15 { view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(100)) }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PREVIEW_OUT"]!)
        try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("\(name).png"))
    }

    private func reset() {
        for k in ["app.tab.usage", "displays.showLevels", "app.collapsedModules", "app.disabledModules", "app.sectionHeights"] { UserDefaults.standard.removeObject(forKey: k) }
        previewIsOpen = false; previewOpen = []
    }

    func testEdge() async throws { reset(); try await picture("edge", size: CGSize(width: 540, height: 1920), scale: 1.3) }
    func testPanel() async throws { reset(); try await picture("panel", size: CGSize(width: 400, height: 900), scale: 1, isPanel: true) }
    func testOpen() async throws {
        reset()
        previewIsOpen = true
        previewOpen = ["Reviewer", "tide-tables", "claude-code:Week"]
        try await picture("open", size: CGSize(width: 540, height: 2600), scale: 1.3, manyWaiting: true)
    }
    func testCost() async throws {
        reset()
        UserDefaults.standard.set("API cost", forKey: "app.tab.usage")
        UserDefaults.standard.set(true, forKey: "displays.showLevels")
        UserDefaults.standard.set(["limits"], forKey: "app.collapsedModules")
        try await picture("cost", size: CGSize(width: 540, height: 1600), scale: 1.0)
    }
}

private extension AgentHistory {
    /// Adds what runs now to the turns that are over.
    func merged(_ hosts: [RuntimeHost], now: Date) -> AgentHistory { var h = self; h.update(hosts, now: now); return h }
}
