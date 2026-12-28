import SwiftUI
import Combine

/// Which agents are working where: every user account on every computer that runs agents, with the sessions active in
/// each. Multica's server lists the computers and their runs; Orca adds the agents open in it on this Mac and on its
/// paired servers; this account's other AI coding sessions (terminal, IDE, desktop app) come from the tools
/// themselves (`AgentStore`), and those on the other computers of the workspace from Sidelong's agent there
/// (`WorkspaceStore`). An account on a machine is one row, whichever of them runs agents there. The threads of the
/// user's Claude Projects, which run in the cloud, are a row of their own, once turned on, and so are the tasks of GitHub's
/// Copilot agent (`CopilotCloud`).
@MainActor
final class RuntimesModule: ObservableObject, MonitorModule {
    let id = "runtimes"
    let title = "Agents"
    let symbol = "person.2"

    @Published private(set) var hosts: [RuntimeHost] = []
    /// What couldn't be read, one line each. The cards then show what was read before.
    @Published private(set) var problems: [String] = []
    /// The sources haven't all answered once yet. There are no cards until then, because each source adds some and moves the
    /// others.
    @Published private(set) var isLoading = true
    /// When the agents worked before what they do now.
    @Published private(set) var history = savedHistory
    /// Sessions for which no window was found, by id.
    @Published private var windowless: Set<String> = []
    /// What waits for the user.
    @Published private(set) var inbox = savedInbox { didSet { saveInbox(before: oldValue) } }
    /// What Undo goes back to.
    private var beforeClear: Inbox?
    private var lastSeen = LastSeen()
    /// The questions that were put off and are back.
    @Published private var due: Set<Inbox.Key> = []
    /// Off unless the user turns it on: it sends Claude Code's login to a service that isn't documented.
    @Published private(set) var showsClaudeProjects = UserDefaults.standard.bool(forKey: projectsKey)
    @Published private(set) var showsCopilotCloud = UserDefaults.standard.object(forKey: copilotKey) as? Bool ?? true
    /// Whether a card offers to turn it on: once, to who is signed in to Claude Code, until they answer.
    @Published private(set) var offersClaudeProjects = false

    private struct Poll { var due = Date.distantPast; var isRunning = false; var hasRun = false; var last = Date.distantPast }

    private static let fullReadInterval: TimeInterval = 5 * 60
    /// How long the start waits for a slow source, and for the workspace's computers, which may be off.
    private static let startLimit: TimeInterval = 8, computersLimit: TimeInterval = 3
    private static let homesKey = "runtimes.homes", projectsKey = "runtimes.claudeProjects", offerKey = "runtimes.claudeProjectsOffered", historyKey = "runtimes.history", inboxKey = "runtimes.inbox"
    private static let copilotKey = "runtimes.showsCopilotCloud", hadCopilotKey = "runtimes.copilotCloud"
    /// A server that can't be reached for a while usually can be again, without the user.
    private static let patience: TimeInterval = 10 * 60
    private static let projectsName = RuntimeSession.Source.claudeProjects.rawValue

    private let multica = MulticaClient(), orca = OrcaClient(), claudeProjects = ClaudeProjectsClient(), copilotCloud = CopilotCloud()
    private let agents: AgentStore
    /// What each of them told last.
    private var readings = RuntimeReadings(homes: UserDefaults.standard.dictionary(forKey: homesKey) as? [String: String] ?? [:])
    private var agentUpdates: [AnyCancellable] = []
    private var timer: Timer?
    private var startedAt = Date.distantPast
    private var multicaPoll = Poll(), orcaPoll = Poll(), serverPoll = Poll(), projectsPoll = Poll(), copilotPoll = Poll()
    private var lastFullRead = Date.distantPast, lastServerList = Date.distantPast
    private var copilotFailsSince: Date?
    /// Set after Claude's service asked to wait: no calls until then, not even for the refresh button.
    private var projectsBreak = Date.distantPast
    private var historySaving: Task<Void, Never>?
    private var projectsTask: Task<ClaudeProjectsClient.Reading, Error>?
    private var failures: [String: String] = [:] {
        didSet { failingSince = failures.reduce(into: [:]) { $0[$1.key] = failingSince[$1.key] ?? Date() } }
    }
    private var failingSince: [String: Date] = [:]

    /// The other computers of the user's desk, whose agents tell what runs there.
    private let workspace: WorkspaceStore
    private var workspaceUpdates: AnyCancellable?

    init(agents: AgentStore, workspace: WorkspaceStore) {
        self.agents = agents
        self.workspace = workspace
    }

    /// Kept, so a restart of Sidelong doesn't empty the agents' bars.
    private static var savedHistory: AgentHistory {
        UserDefaults.standard.data(forKey: historyKey).flatMap { try? JSONDecoder().decode(AgentHistory.self, from: $0) } ?? AgentHistory()
    }

    private static var savedInbox: Inbox {
        (UserDefaults.standard.data(forKey: inboxKey).flatMap { try? JSONDecoder().decode(Inbox.self, from: $0) } ?? Inbox()).pruned(now: Date())
    }

    private func saveInbox(before: Inbox) {
        let kept = inbox.kept
        if kept != before.kept { UserDefaults.standard.set(try? JSONEncoder().encode(kept), forKey: Self.inboxKey) }
    }

    private func updateHistory() {
        var new = history
        new.update(hosts, now: Date())
        guard new != history else { return }
        history = new
        saveHistorySoon()
    }

    private func saveHistorySoon() {
        guard historySaving == nil else { return }
        // It's a whole week, so not at every change.
        historySaving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { self?.saveHistory() }
        }
    }

    private func saveHistory() {
        guard historySaving != nil else { return }
        historySaving?.cancel()
        historySaving = nil
        UserDefaults.standard.set(try? JSONEncoder().encode(history.finished), forKey: Self.historyKey)
    }

    // MARK: Shell

    /// Without the clouds of Claude and GitHub.
    var machines: [RuntimeHost] { hosts.filter { !$0.isCloud } }
    /// Agents waiting for you, so they're seen from anywhere.
    var menuBarText: String? {
        let waiting = needYou.count
        return waiting > 0 ? "✋\(waiting)" : nil
    }
    func makeSettings() -> AnyView? { AnyView(RuntimesSettings(module: self)) }
    func makeMenuItems() -> AnyView? { AnyView(RuntimesMenuItems(module: self)) }
    var alerts: [ModuleAlert] {
        let windowed = SessionWindow.windowedApps
        return hosts.flatMap { h in
            // A result that's still on the dashboard keeps its notification too.
            let isListed = Set(h.sessions.map(\.id)), old = inbox.results.filter { $0.host == h.id && !isListed.contains($0.id) }.map(\.session)
            return (h.sessions.filter { !isSeen($0) && !isPutAway($0) && !($0.state == .background && $0.isRead) } + old).compactMap { s in
                s.alert(since: s.state == .needsYou ? s.needsYouSince(projects: readings.projectAlerts) : s.since, delay: readings.projectAlerts.delay[s.id] ?? 0,
                        worked: history.worked(s, on: h), isHere: h.isCurrent, windowed: windowed)
            }
        }
    }

    var alertSources: [ModuleAlert.Source] { platforms(now: Date()).map { .init($0.platform) } }

    /// Who was away may answer a notification about one that's idle by now.
    private func session(_ ids: Set<String>) -> RuntimeSession? {
        (hosts.flatMap(\.sessions) + hosts.flatMap(\.idle).map(\.session) + inbox.results.map(\.session)).first { !$0.alertIds.isDisjoint(with: ids) }
    }

    func openAlert(_ ids: Set<String>) async -> Bool {
        guard let s = session(ids), SessionWindow.isKnown(for: s) else { return false }
        return await openWindow(of: s)
    }

    func putOffAlert(_ ids: Set<String>) {
        if let s = session(ids) { putOff(s) }
    }

    /// Whether the user has opened or read a session that needs them. Its card is then no longer yellow, nor in front.
    func isSeen(_ s: RuntimeSession) -> Bool { inbox.isSeen(s, projects: readings.projectAlerts, now: Date()) }

    /// Sessions that need the user and that they haven't opened yet, longest wait first.
    var needYou: [RuntimeSession] {
        hosts.flatMap(\.sessions).filter { $0.state == .needsYou && !isSeen($0) }
            .sorted { ($0.since ?? .distantPast) < ($1.since ?? .distantPast) }
    }

    /// The user will see to it later: like one that was opened, it's no longer a yellow card until it needs them again, or
    /// until some time has passed.
    func putOff(_ s: RuntimeSession) { note { $0.putOff(s, projects: readings.projectAlerts, now: Date()) } }

    /// The user knows that it's done: it's idle until it finishes something again.
    func putAway(_ s: RuntimeSession) { note { $0.putAway(s) } }

    /// What the user opens is no part of what Undo takes back.
    private func note(_ action: (inout Inbox) -> Void) {
        action(&inbox)
        if beforeClear != nil { action(&beforeClear!) }
    }

    /// Puts off or away what's on a card, or on a row of it.
    func clear(_ sessions: [RuntimeSession]) -> Undo? {
        let before = inbox
        for s in sessions {
            if s.isOver { if inbox.isNews(s) { putAway(s) } } else if !isSeen(s) { putOff(s) }
        }
        guard inbox != before else { return nil }
        beforeClear = before
        return { [weak self] in
            guard let self, let before = beforeClear else { return }
            beforeClear = nil
            inbox = before
        }
    }

    private func isPutAway(_ s: RuntimeSession) -> Bool { s.isOver && !inbox.isNews(s) }

    func platforms(now: Date) -> [PlatformStatus] { PlatformStatus.all(on: hosts, now: now) { isSeen($0) || isPutAway($0) } }

    var questions: [AgentQuestion] { AgentQuestion.all(on: hosts, isSeen: isSeen) }

    /// Whether a session has a window to open, as far as is known before trying.
    func canOpenWindow(of s: RuntimeSession) -> Bool { SessionWindow.isKnown(for: s) && !windowless.contains(s.id) }

    /// Brings the window a session runs in to the front. False when there's none to be found.
    func openWindow(of s: RuntimeSession) async -> Bool {
        guard await SessionWindow.open(s) else {
            windowless.insert(s.id)
            return false
        }
        if s.state == .needsYou { putOff(s) }
        if s.isOver { putAway(s) }
        // Orca is in front by now; its CLI takes a moment to switch to the agent.
        if s.source == .orca, s.url == nil, let agent = readings.orcaAgents.first(where: { $0.id == s.id }) { await orca.show(agent) }
        return true
    }

    /// What to call the computer of the workspace that a session runs on, when its window can only be on that one's screen.
    func place(of s: RuntimeSession, on h: RuntimeHost) -> String? {
        guard !canOpenWindow(of: s), let id = h.computer, workspace.canAsk(for: id) else { return nil }
        return workspace.name(of: id)
    }

    /// Moves the monitor, keyboard and mouse there, where the user sees what it asks.
    func go(to h: RuntimeHost) { h.computer.map(workspace.ask) }

    func start() {
        guard timer == nil else { return }
        startedAt = Date()
        offersClaudeProjects = !showsClaudeProjects && !UserDefaults.standard.bool(forKey: Self.offerKey)
            && ClaudeProjectsClient.signedInOrganization() != nil
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollIfDue() }
        }
        agentUpdates = [agents.$sessions.sink { [weak self] in
            self?.readings.localSessions = $0
            self?.rebuild()
        }, agents.$hasScanned.filter { $0 }.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.updateLoading() },
            NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
                .merge(with: NotificationCenter.default.publisher(for: .willOpenNewCopy)).sink { [weak self] _ in self?.saveHistory() }]
        agents.start()
        workspace.start()
        struct Work: Equatable { let isConnected: Bool, sessions: [AgentSession], tools: [String] }
        workspaceUpdates = workspace.$agents.map { $0.mapValues { Work(isConnected: $0.isConnected, sessions: $0.sessions, tools: $0.tools) } }
            .removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.rebuild()
                self?.updateLoading()
            }
        pollIfDue()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.computersLimit + 0.1) { [weak self] in self?.updateLoading() }
    }

    func stop() {
        saveHistory()
        if timer != nil { agents.stop(); workspace.stop() }
        workspaceUpdates = nil
        projectsTask?.cancel()
        agentUpdates = []
        timer?.invalidate()
        timer = nil
    }

    func refresh(_ reason: RefreshReason) {
        if reason == .user { lastFullRead = .distantPast; lastServerList = .distantPast }
        let minAge: TimeInterval = reason == .user ? 0 : 5
        func hurry(_ p: inout Poll) { if Date().timeIntervalSince(p.last) >= minAge { p.due = .distantPast } }
        hurry(&multicaPoll); hurry(&orcaPoll); hurry(&serverPoll)
        // Services in the cloud are asked less often: a window that comes to the front doesn't shorten the wait after an error.
        if reason == .user || failures[Self.projectsName] == nil && Date().timeIntervalSince(projectsPoll.last) >= 60 {
            projectsPoll.due = .distantPast
        }
        if reason == .user || readings.copilotTasks != nil && Date().timeIntervalSince(copilotPoll.last) >= 60 { copilotPoll.due = .distantPast }
        if timer != nil { pollIfDue(); agents.scan() }
    }

    func setShowsClaudeProjects(_ on: Bool) {
        dismissOffer()
        guard on != showsClaudeProjects else { return }
        showsClaudeProjects = on
        UserDefaults.standard.set(on, forKey: Self.projectsKey)
        if !on {
            projectsTask?.cancel()
            inbox.forget(.claudeProjects)
            beforeClear = nil
            readings.projectThreads = []
            readings.projectAlerts = ClaudeCloud.Alerts()
            failures[Self.projectsName] = nil
            history.forget(.claudeProjects)
            Task { await claudeProjects.forget() }
        }
        projectsPoll.due = .distantPast
        if timer != nil { pollIfDue() }
        rebuild()
    }

    func setShowsCopilotCloud(_ on: Bool) {
        guard on != showsCopilotCloud else { return }
        showsCopilotCloud = on
        UserDefaults.standard.set(on, forKey: Self.copilotKey)
        if !on {
            inbox.forget(.copilotCloud)
            beforeClear = nil
            readings.copilotTasks = nil; copilotFailsSince = nil
            failures[RuntimeSession.Source.copilotCloud.rawValue] = nil
            history.forget(.copilotCloud)
            saveHistorySoon()
        }
        copilotPoll.due = .distantPast
        if timer != nil { pollIfDue() }
        rebuild()
    }

    /// The switch in the settings stays.
    @discardableResult
    func dismissOffer() -> Undo? {
        let wasThere = offersClaudeProjects
        offersClaudeProjects = false
        UserDefaults.standard.set(true, forKey: Self.offerKey)
        guard wasThere else { return nil }
        return { [weak self] in
            self?.offersClaudeProjects = true
            UserDefaults.standard.set(false, forKey: Self.offerKey)
        }
    }

    // MARK: Polling

    /// Each source has its own pace, so a slow or unreachable one doesn't hold up the others.
    private func pollIfDue() {
        run(\.multicaPoll) { await $0.readMultica() }
        run(\.orcaPoll) { await $0.readOrca() }
        run(\.serverPoll) { await $0.readOrcaServers() }
        run(\.projectsPoll) { await $0.readProjects() }
        run(\.copilotPoll) { await $0.readCopilotTasks() }
        updateLoading()
        let due = inbox.due(now: Date())
        if due != self.due { self.due = due }
    }

    /// `read` returns how long to wait before the next one.
    private func run(_ poll: ReferenceWritableKeyPath<RuntimesModule, Poll>,
                     _ read: @escaping @MainActor (RuntimesModule) async -> TimeInterval) {
        guard !self[keyPath: poll].isRunning, self[keyPath: poll].due <= Date() else { return }
        self[keyPath: poll].isRunning = true
        self[keyPath: poll].due = .distantFuture      // a refresh asked for meanwhile moves this back
        self[keyPath: poll].last = Date()
        Task {
            let wait = await read(self)
            self[keyPath: poll].isRunning = false
            self[keyPath: poll].hasRun = true
            self[keyPath: poll].due = min(self[keyPath: poll].due, Date().addingTimeInterval(wait))
            rebuild()
            updateLoading()
        }
    }

    private func updateLoading() {
        guard isLoading, timer != nil else { return }
        let age = Date().timeIntervalSince(startedAt)
        let haveComputersTold = workspace.config.computers.allSatisfy { c in
            workspace.agents[c.id].map { !$0.tools.isEmpty || !$0.sessions.isEmpty } ?? false
        }
        let isRead = agents.hasScanned && [multicaPoll, orcaPoll, serverPoll, projectsPoll].allSatisfy(\.hasRun)
            && (copilotPoll.hasRun || !UserDefaults.standard.bool(forKey: Self.hadCopilotKey))
            && (haveComputersTold || age >= Self.computersLimit)
        if isRead || age >= Self.startLimit {
            isLoading = false
            rebuild()       // now it's known what's gone
        }
    }

    private func readMultica() async -> TimeInterval {
        guard MulticaClient.toolPath != nil else { return 300 }
        // The dashboard waits for the first look, so that's a quick one, with the full one right after it. Only the very first
        // time is it full, because the machines' names come from it.
        let depth: MulticaClient.Depth = readings.snapshot == nil && !readings.homes.isEmpty ? .quick
            : Date().timeIntervalSince(lastFullRead) >= Self.fullReadInterval ? .full : .usual
        do {
            let new = try await multica.fetch(depth)
            readings.snapshot = new
            failures["Multica"] = nil
            if depth == .full { lastFullRead = Date() }
            learn(new.homes)
            if depth == .quick { return 0 }
            return new.active.isEmpty ? 30 : 10
        } catch {
            failures["Multica"] = error.localizedDescription
            return 60
        }
    }

    private func readOrca() async -> TimeInterval {
        guard OrcaClient.toolPath != nil, OrcaClient.isAppRunning else {
            readings.orcaAgents = []
            failures["Orca"] = nil
            return 30
        }
        do {
            readings.orcaAgents = try await orca.agents()
            readings.orcaReads[""] = Date()
            failures["Orca"] = nil
        } catch {
            failures["Orca"] = error.localizedDescription
        }
        return readings.orcaAgents.contains { $0.state != "done" } ? 5 : 15
    }

    private func readOrcaServers() async -> TimeInterval {
        guard OrcaClient.toolPath != nil else { return 300 }
        if Date().timeIntervalSince(lastServerList) >= Self.fullReadInterval, let list = try? await orca.servers() {
            readings.orcaServers = list
            lastServerList = Date()
        }
        for s in readings.orcaServers {
            let name = "Orca on \(s.name)"
            guard await orca.isReachable(s) else {
                readings.orcaServerStates[s.id] = .unreachable
                failures[name] = nil
                continue
            }
            do {
                let agents = try await orca.agents(on: s)
                readings.orcaServerStates[s.id] = .agents(agents)
                readings.orcaReads[s.id] = Date()
                failures[name] = nil
                if let home = agents.lazy.compactMap({ $0.folder.flatMap(HomeFolder.init(in:)) }).first {
                    learn([s.id: home.path])
                }
            } catch {
                failures[name] = error.localizedDescription
            }
        }
        return readings.orcaServers.isEmpty ? 60 : 15
    }

    private func readProjects() async -> TimeInterval {
        guard showsClaudeProjects, timer != nil else { return 300 }
        let pause = projectsBreak.timeIntervalSinceNow
        guard pause <= 0 else { return pause }
        let isUrgent = hasNewCloudQuestion
        let task = Task { [claudeProjects] in try await claudeProjects.read(isUrgent: isUrgent) }
        projectsTask = task
        let result = await task.result
        // Turned off, or the module stopped: what it read doesn't count.
        guard !task.isCancelled else { return 0 }
        projectsTask = nil
        let step = ClaudeCloud.next(readings.projectThreads, result)
        readings.projectThreads = step.threads
        if case .success = result { readings.projectAlerts.update(step.threads, isWhole: step.problem == nil, now: Date()) }
        failures[Self.projectsName] = step.problem
        if step.isBreak { projectsBreak = Date().addingTimeInterval(step.wait) }
        return step.problem == nil && hasNewCloudQuestion ? min(step.wait, ClaudeCloud.activeWait) : step.wait
    }

    private func readCopilotTasks() async -> TimeInterval {
        guard showsCopilotCloud, CopilotCloud.toolPath != nil else { return 300 }
        do {
            let tasks = try await copilotCloud.tasks()
            guard showsCopilotCloud else { return 300 }     // turned off meanwhile
            readings.copilotTasks = tasks; readings.copilotRead = Date(); copilotFailsSince = nil
            UserDefaults.standard.set(!tasks.isEmpty, forKey: Self.hadCopilotKey)
            failures[RuntimeSession.Source.copilotCloud.rawValue] = nil
            return CopilotCloud.wait(after: tasks)
        } catch {
            guard showsCopilotCloud else { return 300 }
            let since = copilotFailsSince ?? Date(), problem = error.localizedDescription
            copilotFailsSince = since
            // What it read is too old by now.
            if Date().timeIntervalSince(since) > 3600 { readings.copilotTasks = nil }
            let isShown = readings.copilotTasks?.isEmpty == false && !problem.contains("error connecting")
            failures[RuntimeSession.Source.copilotCloud.rawValue] = isShown ? problem : nil
            return readings.copilotTasks == nil && CopilotCloud.isRefused(error) ? 30 * 60 : 5 * 60
        }
    }

    /// A thread asked something in the last minutes that the user hasn't seen. Not for an hour after the service asked for a
    /// break.
    private var hasNewCloudQuestion: Bool {
        guard Date().timeIntervalSince(projectsBreak) > 3600 else { return false }
        return readings.projectThreads.contains { t in
            guard t.state == .needsYou, !t.isRead, let since = readings.projectAlerts.since[t.id] else { return false }
            return Date().timeIntervalSince(since) < ClaudeCloud.urgentFor
                && !inbox.hasSeen([.init(kind: .claudeProjects, id: t.id): since])
        }
    }

    private func learn(_ new: [String: String]) {
        let merged = readings.homes.merging(new) { _, new in new }
        guard merged != readings.homes else { return }
        readings.homes = merged
        UserDefaults.standard.set(readings.homes, forKey: Self.homesKey)
    }

    // MARK: Rows

    private func rebuild() {
        readings.computers = workspace.config.computers.compactMap { c in workspace.agents[c.id].map { (computer: c, agent: $0) } }
        let made = RuntimeRows(readings, now: Date()), rows = made.hosts
        if rows != hosts { hosts = rows }
        updateHistory()
        let stillWindowless = windowless.intersection(rows.flatMap { $0.sessions.map(\.id) + $0.idle.map(\.id) })
        if stillWindowless != windowless { windowless = stillWindowless }
        updateInbox(made)
        let lines = failures.filter { Date().timeIntervalSince(failingSince[$0.key] ?? Date()) >= Self.patience }.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        if lines != problems { problems = lines }
    }

    private func updateInbox(_ made: RuntimeRows) {
        let rows = made.forInbox(isProjectsRead: showsClaudeProjects && failures[Self.projectsName] == nil), now = Date()
        func worked(_ s: RuntimeSession, _ h: RuntimeHost) -> TimeInterval? { history.worked(s, on: h) ?? made.worked(s.id) }
        func updated(_ inbox: Inbox) -> Inbox {
            var new = inbox
            new.update(rows, last: lastSeen, projects: readings.projectAlerts, isComplete: !isLoading && agents.hasScanned, now: now, worked: worked)
            return new
        }
        beforeClear = beforeClear.map(updated)
        let new = updated(inbox)
        if new != inbox { inbox = new }
        lastSeen.update(rows, read: readings.times, now: now, worked: worked)
    }
}
