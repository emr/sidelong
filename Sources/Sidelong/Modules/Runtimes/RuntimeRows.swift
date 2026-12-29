import Foundation

/// What every source told last, from which the rows are made.
struct RuntimeReadings {
    enum OrcaServerState { case unreachable, agents([OrcaClient.Agent]) }

    var localSessions: [AgentSession] = []
    var snapshot: MulticaClient.Snapshot?
    var orcaAgents: [OrcaClient.Agent] = []
    var orcaServers: [OrcaClient.Server] = []
    var orcaServerStates: [String: OrcaServerState] = [:]
    /// When each server last told about its agents, and Orca on this Mac under "".
    var orcaReads: [String: Date] = [:]
    var projectThreads: [ClaudeProjectsClient.Thread] = []
    var projectWaits = ClaudeCloud.Waits()
    /// Claude Projects is on, and its last reading had no problem, if there was one yet. Once all sources have been read, a
    /// thread that isn't there is gone.
    var canReadProjects = false
    var copilot = CopilotCloud.Followed()
    /// Home folder by Multica daemon or Orca server id, learned from the folders their agents worked in. Kept, so
    /// a machine that's off still has its name.
    var homes: [String: String] = [:]
    /// The other computers of the workspace, in its order, with what the agent on each tells.
    var computers: [(computer: WorkspaceConfig.Computer, agent: WorkspaceStore.Agent)] = []

    /// When what's told of a session was read, by its id. After a sleep or offline that can be long ago.
    var times: [String: Date] {
        var times: [String: Date] = [:]
        for a in orcaAgents { times[a.id] = orcaReads[""] }
        for (server, state) in orcaServerStates {
            if case .agents(let agents) = state { for a in agents { times[a.id] = orcaReads[server] } }
        }
        for t in projectThreads { times[t.id] = projectWaits.read(t.project) }
        for t in copilot.tasks ?? [] { times[CopilotCloud.lineId(t)] = copilot.read }
        return times
    }
}

/// The rows of the accounts that run agents, made anew from what every source told last. An account on a machine is one row,
/// whichever of them runs agents there, and a session that several of them tell of is one line.
struct RuntimeRows {
    private(set) var hosts: [RuntimeHost] = []
    /// An agent's chats that it has no line for.
    private var otherChats: [String: [IdleAgent]] = [:]
    /// The same of Claude Projects.
    private var otherThreads: [IdleAgent] = []
    /// What Multica's agents finished, by id.
    private let runs: [String: MulticaClient.Run]
    private let readings: RuntimeReadings
    private let now: Date

    init(_ readings: RuntimeReadings, now: Date) {
        self.readings = readings
        self.now = now
        runs = readings.snapshot.map { Dictionary(($0.ended + $0.earlier).map { ($0.run.id, $0.run) }) { a, _ in a } } ?? [:]
        var rows = multicaRows()
        let cloud = ClaudeCloud.row(readings.projectThreads, sessions: readings.localSessions, now: now)
        otherThreads = cloud.others
        if !readings.orcaAgents.isEmpty || !readings.localSessions.isEmpty {
            let i = rows.firstIndex(where: \.isCurrent) ?? {
                rows.append(RuntimeHost(id: "local", name: RuntimeHost.name(.mac, NSUserName()), os: .mac, user: NSUserName(),
                                        isCurrent: true, isOnline: true))
                return rows.count - 1
            }()
            // It has live agents, so it's on, even when its Multica daemon isn't.
            rows[i].isOnline = true
            rows[i].lastSeen = nil
            add(readings.orcaAgents, to: &rows[i])
            add(readings.localSessions.filter { !cloud.merged.contains($0.id) }, to: &rows[i])
        }
        /// Of several rows that fit, such as an old entry in Multica, the one that's on, or else the one that was last.
        func row(_ fits: (RuntimeHost) -> Bool) -> Int? {
            func seen(_ i: Int) -> Date { rows[i].isOnline ? .distantFuture : rows[i].lastSeen ?? .distantPast }
            return rows.indices.filter { fits(rows[$0]) }.max { seen($0) < seen($1) }
        }
        for s in readings.orcaServers {
            guard let state = readings.orcaServerStates[s.id] else { continue }
            let home = readings.homes[s.id].flatMap(HomeFolder.init(in:))
            let os = home?.os ?? HostOS(mentionedIn: s.name), user = home?.user ?? NSUserName()
            let i = row { !$0.isCurrent && $0.os != nil && $0.os == os && $0.user == user } ?? {
                rows.append(RuntimeHost(id: s.id, name: os.map { RuntimeHost.name($0, user) } ?? s.name, os: os, user: user, isOnline: false))
                return rows.count - 1
            }()
            if case .agents(let agents) = state {
                rows[i].isOnline = true
                rows[i].lastSeen = nil
                add(agents, to: &rows[i])
            }
        }
        var taken: Set<String> = []     // two computers can have the same system and account name
        // Those that are on choose first.
        for (c, agent) in readings.computers.filter(\.agent.isConnected) + readings.computers.filter({ !$0.agent.isConnected }) {
            guard !agent.tools.isEmpty || !agent.sessions.isEmpty else { continue }
            let os = HostOS(rawValue: c.os), user = HomeFolder(in: c.home)?.user ?? c.user
            let i = row { !$0.isCurrent && !taken.contains($0.id) && $0.os != nil && $0.os == os && $0.user == user } ?? {
                rows.append(RuntimeHost(id: c.id.raw, name: c.name, os: os, user: user, isOnline: false, lastSeen: agent.lastSeen))
                return rows.count - 1
            }()
            taken.insert(rows[i].id)
            // The dock calls it by its own name too. With another account of that system, whose it is says more.
            if let os, rows[i].name == RuntimeHost.name(os, user), !rows.contains(where: { $0.id != rows[i].id && $0.os == os }) { rows[i].name = c.name }
            guard agent.isConnected else { continue }
            rows[i].isOnline = true
            rows[i].lastSeen = nil
            rows[i].computer = c.id
            add(agent.sessions, to: &rows[i])
        }
        rows += [cloud.host, readings.copilot.tasks.flatMap { CopilotCloud.row($0, now: now) }].compactMap { $0 }
        for i in rows.indices {
            rows[i].sessions.sort {
                $0.state != $1.state ? $0.state.rawValue < $1.state.rawValue
                    : ($0.since ?? .distantPast) > ($1.since ?? .distantPast)
            }
            rows[i].idle.sort { ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
        }
        // A fixed order, so rows stay where you expect them: this account first, then by system.
        func rank(_ h: RuntimeHost) -> Int { h.isCurrent ? -1 : h.os.flatMap(HostOS.allCases.firstIndex(of:)) ?? 9 }
        rows.sort { rank($0) != rank($1) ? rank($0) < rank($1) : ($0.name, $0.id) < ($1.name, $1.id) }
        hosts = rows
    }

    /// The inbox has to know more than the dashboard has lines for.
    func forInbox() -> [RuntimeHost] {
        var rows = hosts
        for i in rows.indices {
            rows[i].sessions += earlierRuns(on: rows[i].id)
            rows[i].idle += otherChats[rows[i].id] ?? []
        }
        if let i = rows.firstIndex(where: { $0.id == ClaudeCloud.hostId }) {
            rows[i].idle += otherThreads
        } else if readings.canReadProjects {
            rows.append(RuntimeHost(id: ClaudeCloud.hostId, name: "", isCloud: true, isOnline: true))
        }
        if readings.copilot.tasks?.isEmpty == true { rows.append(RuntimeHost(id: CopilotCloud.hostId, name: "", isCloud: true, isOnline: true)) }
        if !rows.contains(where: \.isCurrent) { rows.append(RuntimeHost(id: "local", name: "", isCurrent: true, isOnline: true)) }
        return rows
    }

    /// How long a run of a Multica agent took, by its id.
    func worked(_ id: String) -> TimeInterval? { runs[id].flatMap(MulticaClient.worked) }

    /// A Multica daemon is one account on one machine; each agent CLI it found there is a "runtime" of its own.
    private func multicaRows() -> [RuntimeHost] {
        guard let snapshot = readings.snapshot else { return [] }
        // Two rows can have the same name, and the first that fits gets what others tell: the order must be the same each time.
        let daemons = Dictionary(grouping: snapshot.runtimes, by: \.daemon).sorted { $0.key < $1.key }, daemonOf = snapshot.daemonOf, names = snapshot.agentNames
        let current = MulticaClient.localDaemonId
        func home(_ daemon: String) -> HomeFolder? {
            HomeFolder(in: daemon == current ? NSHomeDirectory() : readings.homes[daemon] ?? "")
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
                id: daemon, name: custom ?? os.map { RuntimeHost.name($0, user ?? "?") } ?? device ?? runtimes[0].name,
                os: os, user: user, isCurrent: daemon == current, isOnline: online,
                lastSeen: online ? nil : runtimes.compactMap { MulticaClient.date($0.lastSeenAt) }.max())
            // An agent can have been moved since: its runs count where they run.
            let active = snapshot.active.filter { $0.run.runtimeId.flatMap { daemonOf[$0] } == daemon }
            row.sessions = active.map { a in
                RuntimeSession(id: a.run.id, source: .multica, agent: names[a.run.agentId] ?? "Agent",
                               key: a.subject?.key, title: a.subject?.title,
                               state: a.run.status == "running" ? .running : .queued,
                               since: MulticaClient.date(a.run.startedAt ?? a.run.createdAt),
                               activity: a.activity, folder: a.run.workDir)
            }
            let ended = snapshot.ended.filter { MulticaClient.hasEnded($0.run, now: now) }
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
        guard let snapshot = readings.snapshot, !snapshot.earlier.isEmpty else { return [] }
        let runtimes = Set(snapshot.runtimes.filter { $0.daemon == daemon }.map(\.id)), names = snapshot.agentNames
        return snapshot.earlier.filter { $0.run.runtimeId.map(runtimes.contains) ?? false }
            .map { Self.session(of: $0, names) }
    }

    private mutating func add(_ agents: [OrcaClient.Agent], to row: inout RuntimeHost) {
        var idle: [String: IdleAgent] = [:]
        for a in agents {
            let state: RuntimeSession.State? = switch a.state {
            case "working": .running
            case "blocked", "waiting": .needsYou
            default: now.timeIntervalSince(a.since ?? .distantPast) < AgentSession.recentlyDoneWindow ? .done : nil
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
        let last = idle.values.sorted { $0.name < $1.name }
        row.idle += last.filter { !busy.contains($0.name) }
        otherChats[row.id, default: []] += last.filter { busy.contains($0.name) }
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
            let state = RuntimeSession.State(s, now: now)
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
            if launcher == .multica, s.status == .idle, readings.snapshot != nil { continue }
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
