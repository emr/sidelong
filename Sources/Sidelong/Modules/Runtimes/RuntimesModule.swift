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

    private enum OrcaServerState { case unreachable, agents([OrcaClient.Agent]) }
    private struct Poll { var due = Date.distantPast; var isRunning = false; var hasRun = false; var last = Date.distantPast }

    /// Finished chats and sessions stay in the list this long (your turn), then count as idle.
    private static let recentlyDone = AgentSession.recentlyDoneWindow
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
    private var localSessions: [AgentSession] = []
    private var agentUpdates: [AnyCancellable] = []
    private var timer: Timer?
    private var startedAt = Date.distantPast
    private var multicaPoll = Poll(), orcaPoll = Poll(), serverPoll = Poll(), projectsPoll = Poll(), copilotPoll = Poll()
    private var lastFullRead = Date.distantPast, lastServerList = Date.distantPast
    private var snapshot: MulticaClient.Snapshot?
    private var orcaAgents: [OrcaClient.Agent] = []
    private var orcaServers: [OrcaClient.Server] = []
    private var orcaServerStates: [String: OrcaServerState] = [:]
    /// When each server last told about its agents, and Orca on this Mac under "".
    private var orcaReads: [String: Date] = [:]
    /// An agent's chats that it has no line for.
    private var otherChats: [String: [IdleAgent]] = [:]
    private var projectThreads: [ClaudeProjectsClient.Thread] = []
    private var projectAlerts = ClaudeCloud.Alerts()
    /// Nil until they were read once: without a plan or a login they can't be, which is no problem.
    private var copilotTasks: [CopilotCloud.Task]?, copilotRead: Date?, copilotFailsSince: Date?
    /// Set after Claude's service asked to wait: no calls until then, not even for the refresh button.
    private var projectsBreak = Date.distantPast
    private var historySaving: Task<Void, Never>?
    private var projectsTask: Task<ClaudeProjectsClient.Reading, Error>?
    private var failures: [String: String] = [:] {
        didSet { failingSince = failures.reduce(into: [:]) { $0[$1.key] = failingSince[$1.key] ?? Date() } }
    }
    private var failingSince: [String: Date] = [:]
    /// Home folder by Multica daemon or Orca server id, learned from the folders their agents worked in. Kept, so
    /// a machine that's off still has its name.
    private var homes = UserDefaults.standard.dictionary(forKey: homesKey) as? [String: String] ?? [:]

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
                s.alert(since: s.state == .needsYou ? s.needsYouSince(projects: projectAlerts) : s.since, delay: projectAlerts.delay[s.id] ?? 0,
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
    func isSeen(_ s: RuntimeSession) -> Bool { inbox.isSeen(s, projects: projectAlerts, now: Date()) }

    /// Sessions that need the user and that they haven't opened yet, longest wait first.
    var needYou: [RuntimeSession] {
        hosts.flatMap(\.sessions).filter { $0.state == .needsYou && !isSeen($0) }
            .sorted { ($0.since ?? .distantPast) < ($1.since ?? .distantPast) }
    }

    /// The user will see to it later: like one that was opened, it's no longer a yellow card until it needs them again, or
    /// until some time has passed.
    func putOff(_ s: RuntimeSession) { note { $0.putOff(s, projects: projectAlerts, now: Date()) } }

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
        if s.source == .orca, s.url == nil, let agent = orcaAgents.first(where: { $0.id == s.id }) { await orca.show(agent) }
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
            self?.localSessions = $0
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
        if reason == .user || copilotTasks != nil && Date().timeIntervalSince(copilotPoll.last) >= 60 { copilotPoll.due = .distantPast }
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
            projectThreads = []
            projectAlerts = ClaudeCloud.Alerts()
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
            copilotTasks = nil; copilotFailsSince = nil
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
        let depth: MulticaClient.Depth = snapshot == nil && !homes.isEmpty ? .quick
            : Date().timeIntervalSince(lastFullRead) >= Self.fullReadInterval ? .full : .usual
        do {
            let new = try await multica.fetch(depth)
            snapshot = new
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
            orcaAgents = []
            failures["Orca"] = nil
            return 30
        }
        do {
            orcaAgents = try await orca.agents()
            orcaReads[""] = Date()
            failures["Orca"] = nil
        } catch {
            failures["Orca"] = error.localizedDescription
        }
        return orcaAgents.contains { $0.state != "done" } ? 5 : 15
    }

    private func readOrcaServers() async -> TimeInterval {
        guard OrcaClient.toolPath != nil else { return 300 }
        if Date().timeIntervalSince(lastServerList) >= Self.fullReadInterval, let list = try? await orca.servers() {
            orcaServers = list
            lastServerList = Date()
        }
        for s in orcaServers {
            let name = "Orca on \(s.name)"
            guard await orca.isReachable(s) else {
                orcaServerStates[s.id] = .unreachable
                failures[name] = nil
                continue
            }
            do {
                let agents = try await orca.agents(on: s)
                orcaServerStates[s.id] = .agents(agents)
                orcaReads[s.id] = Date()
                failures[name] = nil
                if let home = agents.lazy.compactMap({ $0.folder.flatMap(HomeFolder.init(in:)) }).first {
                    learn([s.id: home.path])
                }
            } catch {
                failures[name] = error.localizedDescription
            }
        }
        return orcaServers.isEmpty ? 60 : 15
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
        let step = ClaudeCloud.next(projectThreads, result)
        projectThreads = step.threads
        if case .success = result { projectAlerts.update(step.threads, isWhole: step.problem == nil, now: Date()) }
        failures[Self.projectsName] = step.problem
        if step.isBreak { projectsBreak = Date().addingTimeInterval(step.wait) }
        return step.problem == nil && hasNewCloudQuestion ? min(step.wait, ClaudeCloud.activeWait) : step.wait
    }

    private func readCopilotTasks() async -> TimeInterval {
        guard showsCopilotCloud, CopilotCloud.toolPath != nil else { return 300 }
        do {
            let tasks = try await copilotCloud.tasks()
            guard showsCopilotCloud else { return 300 }     // turned off meanwhile
            copilotTasks = tasks; copilotRead = Date(); copilotFailsSince = nil
            UserDefaults.standard.set(!tasks.isEmpty, forKey: Self.hadCopilotKey)
            failures[RuntimeSession.Source.copilotCloud.rawValue] = nil
            return CopilotCloud.wait(after: tasks)
        } catch {
            guard showsCopilotCloud else { return 300 }
            let since = copilotFailsSince ?? Date(), problem = error.localizedDescription
            copilotFailsSince = since
            // What it read is too old by now.
            if Date().timeIntervalSince(since) > 3600 { copilotTasks = nil }
            let isShown = copilotTasks?.isEmpty == false && !problem.contains("error connecting")
            failures[RuntimeSession.Source.copilotCloud.rawValue] = isShown ? problem : nil
            return copilotTasks == nil && CopilotCloud.isRefused(error) ? 30 * 60 : 5 * 60
        }
    }

    /// A thread asked something in the last minutes that the user hasn't seen. Not for an hour after the service asked for a
    /// break.
    private var hasNewCloudQuestion: Bool {
        guard Date().timeIntervalSince(projectsBreak) > 3600 else { return false }
        return projectThreads.contains { t in
            guard t.state == .needsYou, !t.isRead, let since = projectAlerts.since[t.id] else { return false }
            return Date().timeIntervalSince(since) < ClaudeCloud.urgentFor
                && !inbox.hasSeen([.init(kind: .claudeProjects, id: t.id): since])
        }
    }

    private func learn(_ new: [String: String]) {
        let merged = homes.merging(new) { _, new in new }
        guard merged != homes else { return }
        homes = merged
        UserDefaults.standard.set(homes, forKey: Self.homesKey)
    }

    // MARK: Rows

    private func rebuild() {
        otherChats = [:]
        var rows = multicaRows()
        let cloud = ClaudeCloud.row(projectThreads, sessions: localSessions, now: Date())
        if !orcaAgents.isEmpty || !localSessions.isEmpty {
            let i = rows.firstIndex(where: \.isCurrent) ?? {
                rows.append(RuntimeHost(id: "local", name: "Mac (\(NSUserName()))", os: .mac, user: NSUserName(),
                                        isCurrent: true, isOnline: true))
                return rows.count - 1
            }()
            // It has live agents, so it's on, even when its Multica daemon isn't.
            rows[i].isOnline = true
            rows[i].lastSeen = nil
            add(orcaAgents, to: &rows[i])
            add(localSessions.filter { !cloud.merged.contains($0.id) }, to: &rows[i])
        }
        for s in orcaServers {
            guard let state = orcaServerStates[s.id] else { continue }
            let home = homes[s.id].flatMap(HomeFolder.init(in:))
            let os = home?.os ?? HostOS(mentionedIn: s.name), user = home?.user ?? NSUserName()
            let i = rows.firstIndex { !$0.isCurrent && $0.os != nil && $0.os == os && $0.user == user } ?? {
                rows.append(RuntimeHost(id: s.id, name: os.map { "\($0.name) (\(user))" } ?? s.name, os: os, user: user,
                                        device: s.name, isOnline: false))
                return rows.count - 1
            }()
            if case .agents(let agents) = state {
                rows[i].isOnline = true
                rows[i].lastSeen = nil
                add(agents, to: &rows[i])
            }
        }
        var taken: Set<String> = []     // two computers can have the same system and account name
        for c in workspace.config.computers {
            guard let agent = workspace.agents[c.id], !agent.tools.isEmpty || !agent.sessions.isEmpty else { continue }
            let os = HostOS(rawValue: c.os), user = HomeFolder(in: c.home)?.user ?? c.user
            let i = rows.firstIndex { !$0.isCurrent && !taken.contains($0.id) && $0.os != nil && $0.os == os && $0.user == user } ?? {
                rows.append(RuntimeHost(id: c.id.raw, name: "\(c.name) (\(user))", os: os, user: user, device: c.name, isOnline: false,
                                        lastSeen: agent.lastSeen))
                return rows.count - 1
            }()
            taken.insert(rows[i].id)
            rows[i].tools = Set(rows[i].tools + agent.tools).sorted()
            guard agent.isConnected else { continue }
            rows[i].isOnline = true
            rows[i].lastSeen = nil
            rows[i].computer = c.id
            add(agent.sessions, to: &rows[i])
        }
        rows += [cloud.host, copilotTasks.flatMap { CopilotCloud.row($0, now: Date()) }].compactMap { $0 }
        for i in rows.indices {
            rows[i].sessions.sort {
                $0.state != $1.state ? $0.state.rawValue < $1.state.rawValue
                    : ($0.since ?? .distantPast) > ($1.since ?? .distantPast)
            }
            rows[i].idle.sort { ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
        }
        // A fixed order, so rows stay where you expect them: this account first, then by system.
        func rank(_ h: RuntimeHost) -> Int { h.isCurrent ? -1 : h.os.flatMap(HostOS.allCases.firstIndex(of:)) ?? 9 }
        rows.sort { rank($0) != rank($1) ? rank($0) < rank($1) : $0.name < $1.name }
        if rows != hosts { hosts = rows }
        updateHistory()
        let stillWindowless = windowless.intersection(rows.flatMap { $0.sessions.map(\.id) + $0.idle.map(\.id) })
        if stillWindowless != windowless { windowless = stillWindowless }
        updateInbox(rows, otherThreads: cloud.others)
        let lines = failures.filter { Date().timeIntervalSince(failingSince[$0.key] ?? Date()) >= Self.patience }.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        if lines != problems { problems = lines }
    }

    /// It has to know more than the dashboard has lines for.
    private func updateInbox(_ hosts: [RuntimeHost], otherThreads: [IdleAgent]) {
        var rows = hosts
        for i in rows.indices {
            rows[i].sessions += earlierRuns(on: rows[i].id)
            rows[i].idle += otherChats[rows[i].id] ?? []
        }
        if let i = rows.firstIndex(where: { $0.id == ClaudeCloud.hostId }) {
            rows[i].idle += otherThreads
        } else if showsClaudeProjects, failures[Self.projectsName] == nil {
            rows.append(RuntimeHost(id: ClaudeCloud.hostId, name: "", isCloud: true, isOnline: true))
        }
        if copilotTasks?.isEmpty == true { rows.append(RuntimeHost(id: CopilotCloud.hostId, name: "", isCloud: true, isOnline: true)) }
        if !rows.contains(where: \.isCurrent) { rows.append(RuntimeHost(id: "local", name: "", isCurrent: true, isOnline: true)) }
        let now = Date()
        let runs = snapshot.map { Dictionary(($0.ended + $0.earlier).map { ($0.run.id, $0.run) }) { a, _ in a } } ?? [:]
        func worked(_ s: RuntimeSession, _ h: RuntimeHost) -> TimeInterval? { history.worked(s, on: h) ?? runs[s.id].flatMap(MulticaClient.worked) }
        func updated(_ inbox: Inbox) -> Inbox {
            var new = inbox
            new.update(rows, last: lastSeen, projects: projectAlerts, isComplete: !isLoading && agents.hasScanned, now: now, worked: worked)
            return new
        }
        beforeClear = beforeClear.map(updated)
        let new = updated(inbox)
        if new != inbox { inbox = new }
        lastSeen.update(rows, read: readTimes, now: now, worked: worked)
    }

    /// When what's told of a session was read, by its id. After a sleep or offline that can be long ago.
    private var readTimes: [String: Date] {
        var times: [String: Date] = [:]
        for a in orcaAgents { times[a.id] = orcaReads[""] }
        for (server, state) in orcaServerStates {
            if case .agents(let agents) = state { for a in agents { times[a.id] = orcaReads[server] } }
        }
        for t in projectThreads { times[t.id] = projectAlerts.read }
        for t in copilotTasks ?? [] { times[CopilotCloud.lineId(t)] = copilotRead }
        return times
    }

    /// A Multica daemon is one account on one machine; each agent CLI it found there is a "runtime" of its own.
    private func multicaRows() -> [RuntimeHost] {
        guard let snapshot else { return [] }
        let daemons = Dictionary(grouping: snapshot.runtimes) { $0.daemonId ?? $0.id }
        let daemonOf = Dictionary(snapshot.runtimes.map { ($0.id, $0.daemonId ?? $0.id) }) { a, _ in a }
        let current = MulticaClient.localDaemonId
        func home(_ daemon: String) -> HomeFolder? {
            HomeFolder(in: daemon == current ? NSHomeDirectory() : homes[daemon] ?? "")
        }
        // Accounts on the same machine and system share its device name, so one known system names the others.
        var systems: [String: HostOS] = [:]
        for (daemon, runtimes) in daemons {
            guard let device = runtimes.lazy.compactMap(\.device).first else { continue }
            systems[device] = home(daemon)?.os
                ?? runtimes.lazy.compactMap { $0.customName.flatMap(HostOS.init(mentionedIn:)) }.first ?? systems[device]
        }
        return daemons.map { daemon, runtimes in
            let device = runtimes.lazy.compactMap(\.device).first
            let custom = runtimes.lazy.compactMap(\.customName).first { !$0.isEmpty }
            // A machine that starts either of two systems has one device name for both, so the account's own name goes first.
            let os = home(daemon)?.os ?? custom.flatMap(HostOS.init(mentionedIn:)) ?? device.flatMap { systems[$0] }
            // An account that has neither a name in Multica nor any runs yet: most likely the one with your usual name.
            let user = home(daemon)?.user ?? (custom == nil ? NSUserName() : nil)
            let online = runtimes.contains { $0.status == "online" }
            var row = RuntimeHost(
                id: daemon, name: custom ?? os.map { "\($0.name) (\(user ?? "?"))" } ?? device ?? runtimes[0].name,
                os: os, user: user, device: device, isCurrent: daemon == current, isOnline: online,
                lastSeen: online ? nil : runtimes.compactMap { MulticaClient.date($0.lastSeenAt) }.max(),
                tools: runtimes.compactMap { $0.provider?.capitalized }.sorted())
            let names = Dictionary(snapshot.agents.map { ($0.id, $0.name) }) { a, _ in a }
            // An agent can have been moved since: its runs count where they run.
            let active = snapshot.active.filter { $0.run.runtimeId.flatMap { daemonOf[$0] } == daemon }
            row.sessions = active.map { a in
                RuntimeSession(id: a.run.id, source: .multica, agent: names[a.run.agentId] ?? "Agent",
                               key: a.subject?.key, title: a.subject?.title,
                               state: a.run.status == "running" ? .running : .queued,
                               since: MulticaClient.date(a.run.startedAt ?? a.run.createdAt),
                               activity: a.activity, folder: a.run.workDir)
            }
            let ended = snapshot.ended.filter { MulticaClient.hasEnded($0.run, now: Date()) }
            row.sessions += ended.filter { $0.run.runtimeId.flatMap { daemonOf[$0] } == daemon }.map { Self.session(of: $0, names) }
            let busy = Set((snapshot.active.map(\.run) + ended.map(\.run)).map(\.agentId))
            row.idle = snapshot.agents
                .filter { $0.runtimeId.flatMap { daemonOf[$0] } == daemon && !busy.contains($0.id) }
                .map { IdleAgent(id: $0.id, name: $0.name, source: .multica,
                                 lastActive: snapshot.lastActive[$0.id]) }
            return row
        }
    }

    private static func session(of ended: MulticaClient.KnownRun, _ names: [String: String]) -> RuntimeSession {
        RuntimeSession(id: ended.run.id, source: .multica, agent: names[ended.run.agentId] ?? "Agent", key: ended.subject?.key, title: ended.subject?.title,
                       state: .done, since: MulticaClient.date(ended.run.completedAt), folder: ended.run.workDir, isFailed: ended.run.status == "failed")
    }

    /// What Multica's agents finished before what they do now.
    private func earlierRuns(on daemon: String) -> [RuntimeSession] {
        guard let snapshot, !snapshot.earlier.isEmpty else { return [] }
        let runtimes = Set(snapshot.runtimes.filter { $0.daemonId ?? $0.id == daemon }.map(\.id)), names = Dictionary(snapshot.agents.map { ($0.id, $0.name) }) { a, _ in a }
        return snapshot.earlier.filter { $0.run.runtimeId.map(runtimes.contains) ?? false }
            .map { Self.session(of: $0, names) }
    }

    private func add(_ agents: [OrcaClient.Agent], to row: inout RuntimeHost) {
        var idle: [String: IdleAgent] = [:]
        for a in agents {
            let state: RuntimeSession.State? = switch a.state {
            case "working": .running
            case "blocked", "waiting": .needsYou
            default: Date().timeIntervalSince(a.since ?? .distantPast) < Self.recentlyDone ? .done : nil
            }
            if let state {
                row.sessions.append(RuntimeSession(id: a.id, source: .orca, agent: a.name, title: a.title, state: state,
                                                   since: a.since, activity: a.activity, said: a.said, folder: a.folder, isBot: a.isBot))
            } else {
                let chat = IdleAgent(id: a.id, name: a.name, title: a.title, source: .orca, folder: a.folder, lastActive: a.since, isBot: a.isBot, said: a.said)
                let last = idle[a.name], isLater = (last?.lastActive ?? .distantPast) <= chat.lastActive ?? .distantPast
                if isLater { idle[a.name] = chat }
                if let other = isLater ? last : chat { otherChats[row.id, default: []].append(other) }
            }
        }
        // One bot can have several chats open: it's idle only when none of them is active.
        let busy = Set(row.sessions.filter { $0.source == .orca }.map(\.agent))
        row.idle += idle.values.filter { !busy.contains($0.name) }
        otherChats[row.id, default: []] += idle.values.filter { busy.contains($0.name) }
    }

    /// Who started a session: Multica or Orca, or something else (a terminal, an IDE, another session).
    /// Nil when that can't be told, because the processes that started it are gone.
    private static func launcher(of s: AgentSession) -> RuntimeSession.Source? {
        if s.isNested { return .local }
        if s.entrypoint == "orca" { return .orca }
        if [CodexTranscripts.chatGPT, CursorTranscripts.app].contains(s.entrypoint) { return .local }
        for path in s.ancestors {
            // Also on the other computers: "…\\Orca.exe", or "orca" in an AppImage.
            let name = path.split { $0 == "/" || $0 == "\\" }.last?.lowercased() ?? ""
            if ["multica", "multica.exe"].contains(name) { return .multica }
            if ["orca", "orca.exe"].contains(name) { return .orca }
            if path.contains("/Orca.app/") || path.contains("/Orca Agents.app/") { return .orca }
        }
        return s.ancestors.isEmpty ? nil : .local
    }

    /// The AI coding sessions of an account: this one's, or one on another computer of the workspace. Multica and Orca run the same tools: a session they started adds its details
    /// to their line instead of a line of its own. Neither gives the tool's session id or pid while it runs, so the
    /// folder tells which of their lines it is; with an unknown launcher, the folder alone decides.
    private func add(_ sessions: [AgentSession], to row: inout RuntimeHost) {
        func isIn(_ folder: String?, _ s: AgentSession) -> Bool {
            folder.map { s.cwd == $0 || s.cwd.hasPrefix($0 + "/") || s.cwd.hasPrefix($0 + "\\") } ?? false
        }
        let idleFolders = row.idle.compactMap(\.folder), chatFolders = row.sessions.filter { $0.source == .orca }.compactMap(\.folder)
        // Sessions whose launcher is known choose their line first, and of those the ones at work.
        let launched = sessions.sorted { $0.status.rank < $1.status.rank }.map { (session: $0, launcher: Self.launcher(of: $0)) }
        for (s, launcher) in launched.filter({ $0.launcher != nil }) + launched.filter({ $0.launcher == nil }) {
            let state = RuntimeSession.State(s, now: Date())
            let lines = launcher == .local ? [] : row.sessions.indices.filter {
                let line = row.sessions[$0]
                return line.source != .local && launcher.map { $0 == line.source } ?? true
                    && line.local == nil && line.state != .queued && isIn(line.folder, s)
                    // A run that ended has no more work: what goes on in its folder is the next one.
                    && (line.source != .multica || line.state != .done || s.status == .idle)
            }
            // Several chats can share a folder: take the one in the same state, then the one that changed closest to it.
            func distance(_ i: Int) -> (Int, TimeInterval) {
                let line = row.sessions[i]
                return (line.state == state ? 0 : 1,
                        abs((line.since ?? .distantPast).timeIntervalSince(s.since ?? .distantPast)))
            }
            if let i = lines.min(by: { distance($0) < distance($1) }) {
                row.sessions[i].local = s
                // The tool's own status is newer, and the more urgent one counts: it must never hide that it needs you.
                if let state, state.rawValue < row.sessions[i].state.rawValue {
                    row.sessions[i].state = state
                    row.sessions[i].since = s.since
                    row.sessions[i].activity = s.headline
                } else if state == .needsYou {
                    // Both say it needs you, but only the tool says what for.
                    row.sessions[i].activity = s.headline
                } else if state == .done, row.sessions[i].state == .done, let failure = s.failure {
                    // Neither tells that it stopped with an error.
                    row.sessions[i].activity = failure
                } else if state == .done || state == nil, row.sessions[i].state == .done, row.sessions[i].activity == nil {
                    row.sessions[i].activity = s.lastReply
                }
                continue
            }
            // An Orca agent whose last turn ended long ago counts as idle, but what it started can still be running.
            if let state, launcher == .orca || launcher == nil,
               let i = row.idle.firstIndex(where: { $0.source == .orca && isIn($0.folder, s) }) {
                let agent = row.idle.remove(at: i)
                row.sessions.append(RuntimeSession(id: agent.id, source: .orca, agent: agent.name, title: s.title ?? s.name,
                                                   state: state, since: s.since, activity: s.headline,
                                                   folder: agent.folder, local: s, isBot: agent.isBot))
                continue
            }
            // Multica keeps a finished run's process for a while, and lists its agent as idle itself. So does Orca with a bot's chats.
            if launcher == .multica, s.status == .idle, snapshot != nil { continue }
            if launcher == .orca, state == nil, chatFolders.contains(where: { isIn($0, s) }) { continue }
            let name = s.group ?? s.project, title = s.title ?? s.name, starter = launcher == .local ? nil : launcher
            if let state {
                row.sessions.append(RuntimeSession(id: s.id, source: .local, agent: name, launcher: starter, title: title, state: state,
                                                   since: s.since, activity: s.headline, folder: s.cwd, local: s))
            } else if launcher == .local || !idleFolders.contains(where: { isIn($0, s) }) {
                row.idle.append(IdleAgent(id: s.id, name: name, title: title, source: .local, launcher: starter, folder: s.cwd, lastActive: s.since,
                                          local: s))
            }
        }
        for (i, s) in row.sessions.enumerated() where (s.state == .done || s.state == .background) && s.local?.hasFailed == true {
            row.sessions[i].isFailed = true
        }
    }
}
