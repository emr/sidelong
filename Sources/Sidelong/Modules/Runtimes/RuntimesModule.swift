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
    @Published private(set) var history = AgentHistory()
    /// The running apps with windows, where a session can be.
    @Published private var windowed: [SessionWindow.App] = []
    /// Sessions for which no window was found, by id.
    @Published private var windowless: Set<String> = []
    /// What waits for the user.
    @Published private(set) var inbox = Inbox() { didSet { saveInbox(before: oldValue) } }
    /// What Undo goes back to, while it's offered.
    private var beforeClear: Inbox?, clearedAt = Date.distantPast
    private var lastSeen = LastSeen()
    /// The questions that were put off and are back.
    @Published private var due: Set<Inbox.Key> = []
    /// Off unless the user turns it on: it sends Claude Code's login to a service that isn't documented.
    @Published private(set) var showsClaudeProjects = ClaudeProjectsService.isAllowed
    @Published private(set) var showsCopilotCloud = UserDefaults.standard.object(forKey: copilotKey) as? Bool ?? true
    /// Why each of these clouds can't be read.
    @Published private(set) var cloudTroubles: [RuntimeSession.Source: String] = [:]
    /// Whether a card offers to turn it on: once, to who is signed in to Claude Code, until they answer.
    @Published private(set) var offersClaudeProjects = false

    /// How long the start waits for a slow source, and for the workspace's computers, which may be off.
    private static let startLimit: TimeInterval = 8, computersLimit: TimeInterval = 3
    private static let offerKey = "runtimes.claudeProjectsOffered", historyKey = "runtimes.history", inboxKey = "runtimes.inbox"
    private static let copilotKey = "runtimes.showsCopilotCloud"

    private let sources = RuntimeSources()
    private let agents: AgentStore
    private var localSessions: [AgentSession] = []
    private var agentUpdates: [AnyCancellable] = []
    private var timer: Timer?
    private var startedAt = Date.distantPast
    /// What an earlier run saved has been read.
    private var hasLoaded = false
    private var historySaving: Task<Void, Never>?, savedHistory = AgentHistory()
    private let historyQueue = DispatchQueue(label: "runtimes.history", qos: .utility)

    /// The other computers of the user's desk, whose agents tell what runs there.
    private let workspace: WorkspaceStore
    private var workspaceUpdates: AnyCancellable?

    init(agents: AgentStore, workspace: WorkspaceStore) {
        self.agents = agents
        self.workspace = workspace
        sources.turn(.claudeProjects, on: showsClaudeProjects)
        sources.turn(.copilotCloud, on: showsCopilotCloud)
        sources.isSeen = { [weak self] in self?.inbox.hasSeen($0) ?? false }
        sources.onRead = { [weak self] in
            self?.rebuild()
            self?.updateLoading()
        }
    }

    /// Kept, so a restart of Sidelong doesn't empty the agents' bars, nor what waits for the user.
    private func load() {
        guard !hasLoaded else { return }
        func saved<T: Decodable>(_ key: String) -> T? { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
        savedHistory = saved(Self.historyKey) ?? AgentHistory()
        history = savedHistory
        inbox = (saved(Self.inboxKey) ?? Inbox()).pruned(now: Date())
        hasLoaded = true
    }

    private func saveInbox(before: Inbox) {
        guard hasLoaded else { return }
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
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { self?.saveHistory() }
        }
    }

    /// `isLast`: Sidelong quits after it.
    private func saveHistory(isLast: Bool = false) {
        if historySaving != nil {
            historySaving?.cancel()
            historySaving = nil
            let finished = history.finished, key = Self.historyKey
            if finished != savedHistory {
                savedHistory = finished
                historyQueue.async { UserDefaults.standard.set(try? JSONEncoder().encode(finished), forKey: key) }
            }
        }
        if isLast { historyQueue.sync {} }
    }

    // MARK: Shell

    /// Without the clouds of Claude and GitHub.
    var machines: [RuntimeHost] { hosts.filter { !$0.isCloud } }
    /// Agents waiting for you, so they're seen from anywhere.
    var menuBarText: String? {
        let waiting = questions.reduce(0) { $0 + $1.sessions.count }
        return waiting > 0 ? "✋\(waiting)" : nil
    }
    var settings: [SettingsPage] { [SettingsPage(id: id, title: title, symbol: symbol) { AnyView(RuntimesSettings(module: self)) }] }
    func makeMenuItems() -> AnyView? { AnyView(RuntimesMenuItems(module: self)) }
    var alerts: [ModuleAlert] {
        let projects = sources.readings.projectWaits, now = Date()
        return hosts.flatMap { h -> [ModuleAlert] in
            // A result that's still on the dashboard keeps its notification too.
            let isListed = Set(h.sessions.map(\.id)), old = inbox.results.filter { $0.host == h.id && !isListed.contains($0.id) }.map(\.session)
            return (h.sessions.filter { !isSeen($0) && !isPutAway($0) && !($0.state == .background && $0.isRead) } + old).compactMap { s -> ModuleAlert? in
                let isQuestion = s.state == .needsYou, since = isQuestion ? s.needsYouSince(projects: projects) : s.since
                // It would be announced if it was swiped away before it could be.
                guard !inbox.wasBroughtBack(s.ids, since: since) else { return nil }
                let again = isQuestion ? inbox.cameBack(s, now: now) : nil
                return s.alert(since: [since, again].compactMap { $0 }.max(), delay: projects.delay[s.id] ?? 0,
                               worked: history.worked(s, on: h), isHere: h.isCurrent, windowed: windowed)
            }
        }
    }

    var alertSources: [ModuleAlert.Source] { platforms(now: Date()).map { .init($0.platform) } }

    /// Who was away may answer a notification about one that's idle by now.
    private func session(_ ids: Set<String>) -> RuntimeSession? {
        (hosts.flatMap(\.sessions) + hosts.flatMap(\.idle).map(\.session) + inbox.results.map(\.session)).first { !$0.ids.isDisjoint(with: ids) }
    }

    func openAlert(_ ids: Set<String>) async -> Bool {
        guard let s = session(ids), canOpenWindow(of: s) else { return false }
        return await openWindow(of: s)
    }

    func putOffAlert(_ ids: Set<String>) {
        if let s = session(ids) { putOff(s) }
    }

    /// Whether the user has opened or read a session that needs them. Its card is then no longer yellow, nor in front.
    func isSeen(_ s: RuntimeSession) -> Bool { inbox.isSeen(s, projects: sources.readings.projectWaits, now: Date()) }

    /// The user will see to it later: like one that was opened, it's no longer a yellow card until it needs them again, or
    /// until some time has passed.
    func putOff(_ s: RuntimeSession, wasOpened: Bool = false) {
        note { $0.putOff(s, wasOpened: wasOpened, projects: sources.readings.projectWaits, now: Date()) }
    }

    /// The user knows that it's done: it's idle until it finishes something again.
    func putAway(_ s: RuntimeSession) { note { $0.putAway(s) } }

    /// What the user opens is no part of what Undo takes back.
    private func note(_ action: (inout Inbox) -> Void) {
        action(&inbox)
        if beforeClear != nil { action(&beforeClear!) }
    }

    /// Puts off or away what's on a card, or on a row of it.
    func clear(_ sessions: [RuntimeSession]) -> Undo? {
        let projects = sources.readings.projectWaits, now = Date()
        return change { inbox in
            for s in sessions {
                if s.isOver { inbox.hide(s, now: now) } else if !inbox.isSeen(s, projects: projects, now: now) { inbox.putOff(s, projects: projects, now: now) }
            }
        }
    }

    var hiddenCount: Int { inbox.swipes(hosts.flatMap(\.sessions), projects: sources.readings.projectWaits, now: Date()).count }

    func showHidden() -> Undo? {
        change { $0.bringBack(hosts.flatMap(\.sessions), projects: sources.readings.projectWaits, now: Date()) }
    }

    /// Returns the way back, if there was something to do.
    private func change(_ action: (inout Inbox) -> Void) -> Undo? {
        let before = inbox
        var new = inbox
        action(&new)
        guard new != before else { return nil }
        inbox = new
        (beforeClear, clearedAt) = (before, Date())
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
    func canOpenWindow(of s: RuntimeSession) -> Bool { SessionWindow.isKnown(for: s, windowed: windowed) && !windowless.contains(s.id) }

    /// Brings the window a session runs in to the front. False when there's none to be found.
    func openWindow(of s: RuntimeSession) async -> Bool {
        guard await SessionWindow.open(s) else {
            windowless.insert(s.id)
            return false
        }
        if s.state == .needsYou { putOff(s, wasOpened: true) }
        if s.isOver { putAway(s) }
        // Orca is in front by now; its CLI takes a moment to switch to the agent.
        if s.source == .orca, s.url == nil { await sources.show(orcaAgent: s.id) }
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
        load()
        offerClaudeProjects()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollIfDue() }
        }
        sources.isRunning = true
        agentUpdates = [agents.$sessions.sink { [weak self] in
            self?.localSessions = $0
            self?.rebuild()
        }, agents.$hasScanned.filter { $0 }.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.updateLoading() },
            NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
                .merge(with: NotificationCenter.default.publisher(for: .willOpenNewCopy)).sink { [weak self] _ in self?.saveHistory(isLast: true) }]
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
        sources.isRunning = false
        agentUpdates = []
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.post(name: ClaudeProjectsService.hasChanged, object: nil)     // it's off too, if Agents is
    }

    func refresh(_ reason: RefreshReason) {
        sources.refresh(byUser: reason == .user)
        if timer != nil { pollIfDue(); agents.scan() }
    }

    func setShowsClaudeProjects(_ on: Bool) {
        dismissOffer()
        guard on != showsClaudeProjects else { return }
        showsClaudeProjects = on
        ClaudeProjectsService.isAllowed = on
        if !on { forget(.claudeProjects) }
        sources.turn(.claudeProjects, on: on)
        if timer != nil { pollIfDue() }
        rebuild()
    }

    func setShowsCopilotCloud(_ on: Bool) {
        guard on != showsCopilotCloud else { return }
        showsCopilotCloud = on
        UserDefaults.standard.set(on, forKey: Self.copilotKey)
        if !on {
            forget(.copilotCloud)
            saveHistorySoon()
        }
        sources.turn(.copilotCloud, on: on)
        if timer != nil { pollIfDue() }
        rebuild()
    }

    func turnOff(_ cloud: RuntimeSession.Source) { if cloud == .claudeProjects { setShowsClaudeProjects(false) } else { setShowsCopilotCloud(false) } }

    /// Nothing stays of a cloud that the user turned off, and Undo doesn't bring it back.
    private func forget(_ source: RuntimeSession.Source) {
        load()
        inbox.forget(source)
        beforeClear = nil
        history.forget(source)
    }

    private func offerClaudeProjects() {
        func isOpen() -> Bool { !showsClaudeProjects && !UserDefaults.standard.bool(forKey: Self.offerKey) }
        guard isOpen() else { return }
        Task {
            // Its file has much more in it.
            let isSignedIn = await Task.detached(priority: .utility) { ClaudeProjectsService.signedInOrganization() != nil }.value
            if isSignedIn, isOpen() { offersClaudeProjects = true }
        }
    }

    /// The switch in the settings stays.
    @discardableResult
    func dismissOffer() -> Undo? {
        let wasThere = offersClaudeProjects
        offersClaudeProjects = false
        UserDefaults.standard.set(true, forKey: Self.offerKey)
        guard wasThere else { return nil }
        return { [weak self] in
            // It can have been turned on in the settings since.
            guard let self, !showsClaudeProjects else { return }
            offersClaudeProjects = true
            UserDefaults.standard.set(false, forKey: Self.offerKey)
        }
    }

    // MARK: Polling

    private func pollIfDue() {
        sources.poll()
        updateLoading()
        let due = inbox.due(now: Date())
        if due != self.due { self.due = due }
        if inbox.hasGone(looked: agents.scanned) { rebuild() }
    }

    private func updateLoading() {
        guard isLoading, timer != nil else { return }
        let age = Date().timeIntervalSince(startedAt)
        let haveComputersTold = workspace.config.computers.allSatisfy { c in
            workspace.agents[c.id].map { !$0.tools.isEmpty || !$0.sessions.isEmpty } ?? false
        }
        let isRead = agents.hasScanned && sources.hasRead && (haveComputersTold || age >= Self.computersLimit)
        if isRead || age >= Self.startLimit {
            isLoading = false
            rebuild()       // now it's known what's gone
        }
    }

    // MARK: Rows

    private func rebuild() {
        var readings = sources.readings
        readings.localSessions = localSessions
        readings.computers = workspace.config.computers.compactMap { c in workspace.agents[c.id].map { (computer: c, agent: $0) } }
        let made = RuntimeRows(readings, now: Date()), rows = made.hosts, apps = SessionWindow.windowedApps
        if apps != windowed { windowed = apps }
        if rows != hosts { hosts = rows }
        updateHistory()
        let stillWindowless = windowless.intersection(rows.flatMap { $0.sessions.map(\.id) + $0.idle.map(\.id) })
        if stillWindowless != windowless { windowless = stillWindowless }
        updateInbox(made)
        let lines = sources.problems
        if lines != problems { problems = lines }
        var troubles: [RuntimeSession.Source: String] = [:]
        for cloud in [RuntimeSession.Source.claudeProjects, .copilotCloud] { troubles[cloud] = sources.trouble(with: cloud) }
        if troubles != cloudTroubles { cloudTroubles = troubles }
    }

    private func updateInbox(_ made: RuntimeRows) {
        let rows = made.forInbox(), now = Date()
        func worked(_ s: RuntimeSession, _ h: RuntimeHost) -> TimeInterval? { history.worked(s, on: h) ?? made.worked(s.id) }
        func updated(_ inbox: Inbox) -> Inbox {
            var new = inbox
            new.update(rows, last: lastSeen, projects: sources.readings.projectWaits, isComplete: !isLoading && agents.hasScanned, looked: agents.scanned,
                       now: now, worked: worked)
            return new
        }
        // Undo may be pressed in its last moment.
        beforeClear = now.timeIntervalSince(clearedAt) < Swipes.undoTime + 2 ? beforeClear.map(updated) : nil
        let new = updated(inbox)
        if new != inbox { inbox = new }
        lastSeen.update(rows, read: sources.readings.times, now: now, worked: worked)
    }
}
