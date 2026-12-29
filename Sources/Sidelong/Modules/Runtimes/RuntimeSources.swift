import Foundation

/// Reads the sources that have to be asked: Multica, Orca here and on its servers, and the clouds of Claude and GitHub. It knows
/// when to ask each, what to make of an error, and what each told last. The module tells it when to look (`poll`), and makes the
/// rows after each reading.
@MainActor
final class RuntimeSources {
    /// What each source told last.
    private(set) var readings = RuntimeReadings(homes: UserDefaults.standard.dictionary(forKey: homesKey) as? [String: String] ?? [:])
    /// Called after each reading, also one that failed.
    var onRead: () -> Void = {}
    /// Whether the user knows about a question, so there's no hurry with it.
    var isSeen: (SeenSessions.Question) -> Bool = { _ in false }
    /// The module has started. What Claude Projects still answers after it stopped doesn't count.
    var isRunning = false { didSet { if !isRunning { projectsTask?.cancel() } } }

    private struct Poll { var due = Date.distantPast; var isRunning = false; var hasRun = false; var last = Date.distantPast }

    private static let fullReadInterval: TimeInterval = 5 * 60
    private static let homesKey = "runtimes.homes", hadCopilotKey = "runtimes.copilotCloud"

    private let multica = MulticaClient(), orca = OrcaClient(), claudeProjects = ClaudeProjectsClient(), copilotCloud = CopilotCloud()
    /// Those that the user has turned on.
    private var clouds: Set<RuntimeSession.Source> = []
    private var multicaPoll = Poll(), orcaPoll = Poll(), serverPoll = Poll(), projectsPoll = Poll(), copilotPoll = Poll()
    private var lastFullRead = Date.distantPast, lastServerList = Date.distantPast
    /// Set after Claude's service asked to wait: no calls until then, not even for the refresh button.
    private var projectsBreak = Date.distantPast
    private var projectsTask: Task<ClaudeProjectsClient.Reading, Error>?
    /// Nothing of Claude's projects can be read.
    private var projectsOutage: Trouble?
    /// What can't be read, by name.
    private var troubles: [String: Trouble] = [:]

    /// A line for each that's worth one.
    var problems: [String] { troubles.sorted { $0.key < $1.key }.compactMap { name, t in t.line.map { "\(name): \($0)" } } }

    /// Why Claude Projects or Copilot's cloud can't be read, for their switches: there it's worth a line at once.
    func trouble(with cloud: RuntimeSession.Source) -> String? { troubles[cloud.rawValue]?.text }

    /// `text` is nil when it worked.
    private func note(_ name: String, _ text: String?, atOnce: Bool = false) {
        troubles[name] = text.map { Trouble($0, atOnce: atOnce, after: troubles[name]) }
    }

    /// Every source has answered once, or failed to. Copilot's cloud counts only if it had tasks the last time.
    var hasRead: Bool {
        [multicaPoll, orcaPoll, serverPoll, projectsPoll].allSatisfy(\.hasRun)
            && (copilotPoll.hasRun || !UserDefaults.standard.bool(forKey: Self.hadCopilotKey))
    }

    /// The user turned a cloud on or off. Nothing stays of one that's off.
    func turn(_ cloud: RuntimeSession.Source, on: Bool) {
        guard on != clouds.contains(cloud) else { return }
        if on { clouds.insert(cloud) } else { clouds.remove(cloud); troubles[cloud.rawValue] = nil }
        switch cloud {
        case .claudeProjects:
            if !on {
                projectsTask?.cancel()
                projectsOutage = nil
                readings.projectThreads = []
                readings.projectWaits = ClaudeCloud.Waits()
                Task { await claudeProjects.forget() }
            }
            readings.canReadProjects = on
            projectsPoll.due = .distantPast
        case .copilotCloud:
            if !on { readings.copilot = CopilotCloud.Followed() }
            copilotPoll.due = .distantPast
        case .multica, .orca, .local: break
        }
    }

    /// Switches Orca's window to an agent on this Mac.
    func show(orcaAgent id: String) async {
        if let agent = readings.orcaAgents.first(where: { $0.id == id }) { await orca.show(agent) }
    }

    /// Someone wants to know now: what isn't quite new is read at the next `poll`.
    func refresh(byUser isByUser: Bool) {
        if isByUser { lastFullRead = .distantPast; lastServerList = .distantPast }
        let minAge: TimeInterval = isByUser ? 0 : 5
        func hurry(_ p: inout Poll) { if Date().timeIntervalSince(p.last) >= minAge { p.due = .distantPast } }
        hurry(&multicaPoll); hurry(&orcaPoll); hurry(&serverPoll)
        // Services in the cloud are asked less often: a window that comes to the front doesn't shorten the wait after an error.
        if isByUser || troubles[RuntimeSession.Source.claudeProjects.rawValue] == nil && Date().timeIntervalSince(projectsPoll.last) >= 60 {
            projectsPoll.due = .distantPast
        }
        if isByUser || readings.copilot.tasks != nil && Date().timeIntervalSince(copilotPoll.last) >= 60 { copilotPoll.due = .distantPast }
    }

    /// Each source has its own pace, so a slow or unreachable one doesn't hold up the others.
    func poll() {
        run(\.multicaPoll) { await $0.readMultica() }
        run(\.orcaPoll) { await $0.readOrca() }
        run(\.serverPoll) { await $0.readOrcaServers() }
        run(\.projectsPoll) { await $0.readProjects() }
        run(\.copilotPoll) { await $0.readCopilotTasks() }
    }

    /// `read` returns how long to wait before the next one.
    private func run(_ poll: ReferenceWritableKeyPath<RuntimeSources, Poll>,
                     _ read: @escaping @MainActor (RuntimeSources) async -> TimeInterval) {
        guard !self[keyPath: poll].isRunning, self[keyPath: poll].due <= Date() else { return }
        self[keyPath: poll].isRunning = true
        self[keyPath: poll].due = .distantFuture      // a refresh asked for meanwhile moves this back
        self[keyPath: poll].last = Date()
        Task {
            let wait = await read(self)
            self[keyPath: poll].isRunning = false
            self[keyPath: poll].hasRun = true
            self[keyPath: poll].due = min(self[keyPath: poll].due, Date().addingTimeInterval(wait))
            onRead()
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
            note("Multica", new.problem)
            if depth == .full { lastFullRead = Date() }
            learn(new.homes)
            if depth == .quick { return 0 }
            return new.active.isEmpty ? 30 : 10
        } catch {
            note("Multica", error.localizedDescription)
            return 60
        }
    }

    private func readOrca() async -> TimeInterval {
        guard OrcaClient.toolPath != nil, OrcaClient.isAppRunning else {
            readings.orcaAgents = []
            note("Orca", nil)
            return 30
        }
        do {
            readings.orcaAgents = try await orca.agents()
            readings.orcaReads[""] = Date()
            note("Orca", nil)
        } catch {
            note("Orca", error.localizedDescription)
            return 30
        }
        return readings.orcaAgents.contains { $0.state != "done" } ? 5 : 15
    }

    private func readOrcaServers() async -> TimeInterval {
        guard OrcaClient.toolPath != nil else { return 300 }
        if Date().timeIntervalSince(lastServerList) >= Self.fullReadInterval, let list = try? await orca.servers() {
            // Of one that was removed or renamed there's nothing more to say.
            for s in readings.orcaServers where !list.contains(s) { (readings.orcaServerStates[s.id], troubles[s.title]) = (nil, nil) }
            readings.orcaServers = list
            lastServerList = Date()
        }
        for s in readings.orcaServers {
            let name = s.title
            guard await orca.isReachable(s) else {
                readings.orcaServerStates[s.id] = .unreachable
                note(name, nil)
                continue
            }
            do {
                let agents = try await orca.agents(on: s)
                readings.orcaServerStates[s.id] = .agents(agents)
                readings.orcaReads[s.id] = Date()
                note(name, nil)
                if let home = agents.lazy.compactMap({ $0.folder.flatMap(HomeFolder.init(in:)) }).first {
                    learn([s.id: home.path])
                }
            } catch {
                note(name, error.localizedDescription)
            }
        }
        return readings.orcaServers.isEmpty ? 60 : 15
    }

    private func readProjects() async -> TimeInterval {
        guard clouds.contains(.claudeProjects), isRunning else { return 300 }
        let pause = projectsBreak.timeIntervalSinceNow
        guard pause <= 0 else { return pause }
        let isUrgent = hasNewCloudQuestion
        let task = Task { [claudeProjects] in try await claudeProjects.read(isUrgent: isUrgent) }
        projectsTask = task
        let result = await task.result
        // Turned off, or the module stopped: what it read doesn't count.
        guard !task.isCancelled else { return 0 }
        projectsTask = nil
        let reading = try? result.get()
        projectsOutage = reading == nil ? Trouble("", after: projectsOutage) : nil
        let step = ClaudeCloud.next(readings.projectThreads, result, failing: projectsOutage?.lasted ?? 0)
        readings.projectThreads = step.threads
        if let reading { readings.projectWaits.update(reading.threads, missing: reading.missing, now: Date()) }
        note(RuntimeSession.Source.claudeProjects.rawValue, step.problem, atOnce: step.needsUser)
        readings.canReadProjects = step.problem == nil
        if step.isBreak { projectsBreak = Date().addingTimeInterval(step.wait) }
        return step.problem == nil && hasNewCloudQuestion ? min(step.wait, ClaudeCloud.activeWait) : step.wait
    }

    private func readCopilotTasks() async -> TimeInterval {
        guard clouds.contains(.copilotCloud), CopilotCloud.toolPath != nil else { return 300 }
        let result: Result<[CopilotCloud.Task], Error>
        do { result = .success(try await copilotCloud.tasks()) } catch { result = .failure(error) }
        guard clouds.contains(.copilotCloud) else { return 300 }     // turned off meanwhile
        let step = readings.copilot.take(result, now: Date())
        if case .success(let tasks) = result { UserDefaults.standard.set(!tasks.isEmpty, forKey: Self.hadCopilotKey) }
        note(RuntimeSession.Source.copilotCloud.rawValue, step.problem)
        return step.wait
    }

    /// A thread asked something in the last minutes that the user hasn't seen. Not for an hour after the service asked for a
    /// break.
    private var hasNewCloudQuestion: Bool {
        guard Date().timeIntervalSince(projectsBreak) > 3600 else { return false }
        return readings.projectThreads.contains { t in
            guard t.state == .needsYou, !t.isRead, let since = readings.projectWaits.since[t.id] else { return false }
            return Date().timeIntervalSince(since) < ClaudeCloud.urgentFor
                && !isSeen([.init(kind: .claudeProjects, id: t.id): since])
        }
    }

    private func learn(_ new: [String: String]) {
        let merged = readings.homes.merging(new) { _, new in new }
        guard merged != readings.homes else { return }
        readings.homes = merged
        UserDefaults.standard.set(readings.homes, forKey: Self.homesKey)
    }
}
