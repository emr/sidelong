import Foundation

/// Reads runtimes, agents and their runs from Multica with the CLI inside Multica.app, which is signed in as the
/// app's user. Its server knows every machine and account that runs a Multica daemon, so this one sign-in covers
/// them all. Read-only; the CLI keeps the token, this never sees it.
actor MulticaClient {
    struct Runtime: Decodable, Sendable {
        let id: String, name: String, status: String
        let customName: String?, deviceInfo: String?, daemonId: String?, lastSeenAt: String?
        /// The part of "my-mac · 2.1.356 (Claude Code)" that names the machine.
        var device: String? { deviceInfo?.components(separatedBy: " · ").first }
        /// The daemon that runs it, or itself when that isn't told.
        var daemon: String { daemonId ?? id }
    }
    struct Agent: Decodable, Sendable {
        let id: String, name: String
        let status: String?, runtimeId: String?, archivedAt: String?
    }
    struct Run: Decodable, Sendable {
        let id: String, agentId: String, status: String
        let runtimeId: String?, issueId: String?, triggerSummary: String?, workDir: String?
        let createdAt: String?, startedAt: String?, completedAt: String?
        var isActive: Bool { completedAt == nil && !["completed", "failed", "cancelled"].contains(status) }
    }
    struct KnownRun: Sendable { let run: Run; let subject: Subject?; let activity: String? }
    /// What a run is about: an issue, or what triggered it.
    struct Subject: Sendable { var key: String?; let title: String }
    struct Snapshot: Sendable {
        /// Why a workspace shows what was read before, or nothing.
        var problem: String?
        var runtimes: [Runtime] = [], agents: [Agent] = [], active: [KnownRun] = []
        /// The last run of each agent that has nothing to do since then, when that ended lately.
        var ended: [KnownRun] = []
        /// What else they finished since Sidelong runs, and up to a night ago: the last run on each issue.
        var earlier: [KnownRun] = []
        var lastActive: [String: Date] = [:]        // by agent id
        var homes: [String: String] = [:]           // home folder by daemon id, from the runs' folders

        /// Which daemon each runtime is on, by runtime id.
        var daemonOf: [String: String] { Dictionary(runtimes.map { ($0.id, $0.daemon) }) { a, _ in a } }
        /// By agent id.
        var agentNames: [String: String] { Dictionary(agents.map { ($0.id, $0.name) }) { a, _ in a } }

        /// Another workspace's.
        mutating func add(_ other: Snapshot) {
            runtimes += other.runtimes
            agents += other.agents
            active += other.active
            ended += other.ended
            earlier += other.earlier
        }
    }

    private struct Workspace: Decodable { let id: String }
    private struct Issue: Decodable { let identifier: String?, title: String }
    /// Where reading a run's messages got to.
    private struct Progress { var seq = 0; var text = ""; var activity: String? }

    static var toolPath: String? {
        let inApp = "/Applications/Multica.app/Contents/Resources/app.asar.unpacked/resources/bin/multica"
        return CommandLineTool.find([inApp, NSHomeDirectory() + inApp, "/opt/homebrew/bin/multica", "/usr/local/bin/multica"])
    }

    /// This account's own daemon.
    static var localDaemonId: String? {
        (try? String(contentsOfFile: NSHomeDirectory() + "/.multica/daemon.id", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private let started = Date()
    private var workspaces: [Workspace] = []
    /// What each told last, by its id.
    private var parts: [String: Snapshot] = [:]
    private var runs: [String: [Run]] = [:]                             // by agent id
    private var issues: [String: (subject: Subject, read: Date)] = [:]     // by issue id
    /// When an issue couldn't be read, such as one that was deleted.
    private var unread: [String: Date] = [:]                            // by issue id
    private var progress: [String: Progress] = [:]                      // by run id

    /// Which agents' runs to read. Each agent takes a call of about a second.
    enum Depth {
        /// Only those that are, or just were, working, without what they're doing: what the first look needs.
        case quick
        /// Also those that weren't read yet.
        case usual
        /// Every agent's, for "last active" and work queued for a machine that's off.
        case full
    }

    func fetch(_ depth: Depth) async throws -> Snapshot {
        if depth == .full || workspaces.isEmpty { workspaces = try await list(["workspace", "list"]) }
        let answers = await Self.answers(of: workspaces.map(\.id)) { try await self.read($0, depth) }
        var out = try Self.whole(workspaces.map(\.id), answers, before: parts)
        parts = answers.reduce(into: parts.filter { answers[$0.key] != nil }) { all, answer in
            if case .success(let part) = answer.value { all[answer.key] = part }
        }
        let known = Set(out.agents.map(\.id)), activeIds = Set(out.active.map(\.run.id))
        runs = runs.filter { known.contains($0.key) }
        progress = progress.filter { activeIds.contains($0.key) }
        let daemons = out.daemonOf
        for (agent, list) in runs {
            out.lastActive[agent] = list.compactMap { Self.date($0.completedAt ?? $0.startedAt) }.max()
            for r in list {
                if let d = r.runtimeId.flatMap({ daemons[$0] }), let h = r.workDir.flatMap(HomeFolder.init(in:)) {
                    out.homes[d] = h.path
                }
            }
        }
        return out
    }

    /// Asks all workspaces at once. An answer is a struct because Swift 6.3 loses tuples here in a release build: when a task
    /// returns one from `do` or `catch`, the group ends as if there were no more.
    static func answers(of workspaces: [String],
                        _ read: @escaping @Sendable (String) async throws -> Snapshot) async -> [String: Result<Snapshot, Error>] {
        struct Answer { let workspace: String, result: Result<Snapshot, Error> }
        return await withTaskGroup(of: Answer.self) { group in
            for id in workspaces {
                group.addTask {
                    do { return Answer(workspace: id, result: .success(try await read(id))) } catch { return Answer(workspace: id, result: .failure(error)) }
                }
            }
            return await group.reduce(into: [:]) { $0[$1.workspace] = $1.result }
        }
    }

    /// What all workspaces have. One that can't be read now has what it had `before`.
    static func whole(_ workspaces: [String], _ answers: [String: Result<Snapshot, Error>], before: [String: Snapshot]) throws -> Snapshot {
        var out = Snapshot(), failure: Error?
        for id in workspaces {
            switch answers[id] {
            case .success(let part): out.add(part)
            case .failure(let error):
                failure = failure ?? error
                if let part = before[id] { out.add(part) }
            case nil: break
            }
        }
        let isRead = answers.values.contains { if case .success = $0 { true } else { false } }
        if let failure, !isRead { throw failure }
        out.problem = failure?.localizedDescription
        return out
    }

    /// One workspace's runtimes, agents and active runs.
    private func read(_ workspace: String, _ depth: Depth) async throws -> Snapshot {
        var out = Snapshot()
        async let runtimes: [Runtime] = list(["runtime", "list"], workspace: workspace)
        async let agents: [Agent] = list(["agent", "list"], workspace: workspace)
        out.agents = try await agents.filter { $0.archivedAt == nil }
        out.runtimes = try await runtimes
        let toRead = out.agents.filter { a in
            depth == .full || !["idle", "offline"].contains(a.status ?? "idle")
                || runs[a.id]?.contains(where: \.isActive) ?? (depth == .usual)
        }
        await withTaskGroup(of: (String, [Run]?).self) { group in
            for a in toRead {
                group.addTask { (a.id, try? await self.list(["agent", "tasks", a.id, "--limit", "30"], workspace: workspace)) }
            }
            // An agent whose runs can't be read right now keeps the ones read before.
            for await (id, list) in group { if let list { runs[id] = list } }
        }
        let all = out.agents.map { runs[$0.id] ?? [] }
        out.active = await tell(about: all.joined().filter(\.isActive), workspace, depth)
        let now = Date(), last = all.compactMap { Self.lastEnded($0, now: now) }, shown = Set(last.map(\.id))
        out.ended = await tell(about: last, workspace, depth)
        // The user has most likely seen what ended long before this started.
        let start = max(now - Inbox.waits, started - AgentSession.recentlyDoneWindow)
        out.earlier = await tell(about: all.flatMap { Self.earlier($0, since: start) }.filter { !shown.contains($0.id) }, workspace, depth)
        return out
    }

    private func tell(about runs: [Run], _ workspace: String, _ depth: Depth) async -> [KnownRun] {
        await withTaskGroup(of: KnownRun.self) { group in
            for r in runs {
                group.addTask {
                    async let subject = self.subject(of: r, workspace: workspace)
                    // A long run's messages take seconds.
                    async let activity = depth == .quick ? nil : self.activity(of: r, workspace: workspace)
                    return await KnownRun(run: r, subject: subject, activity: activity)
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
    }

    /// Of an agent that has another run since, or whose run was called off, there's nothing to tell.
    static func lastEnded(_ runs: [Run], now: Date) -> Run? { lastEnded(runs, since: now - AgentSession.recentlyDoneWindow) }

    private static func lastEnded(_ runs: [Run], since start: Date) -> Run? {
        guard !runs.contains(where: \.isActive) else { return nil }
        let last = runs.compactMap { r in date(r.completedAt).map { (run: r, end: $0) } }.max { $0.end < $1.end }
        return last.flatMap { hasEnded($0.run, since: start) ? $0.run : nil }
    }

    /// What an agent finished on each issue. Its chats count as one. Who had it go on with one has seen what it did before.
    static func earlier(_ runs: [Run], since start: Date) -> [Run] {
        Dictionary(grouping: runs) { $0.issueId ?? "" }.values.compactMap { lastEnded($0, since: start) }
    }

    /// Lately, and not because it was called off.
    static func hasEnded(_ run: Run, now: Date) -> Bool { hasEnded(run, since: now - AgentSession.recentlyDoneWindow) }

    private static func hasEnded(_ run: Run, since start: Date) -> Bool {
        !run.isActive && run.status != "cancelled" && date(run.completedAt).map { $0 > start } ?? false
    }

    /// How long it took.
    static func worked(_ run: Run) -> TimeInterval? {
        guard let start = date(run.startedAt), let end = date(run.completedAt) else { return nil }
        return end.timeIntervalSince(start)
    }

    /// The issue a run works on; what triggered it for a chat.
    private func subject(of run: Run, workspace: String) async -> Subject? {
        guard let id = run.issueId, !id.isEmpty else {
            return run.triggerSummary.map { AgentText.plain($0) }.flatMap { $0.isEmpty ? nil : Subject(title: $0) }
        }
        if let known = issues[id], !run.isActive || Date().timeIntervalSince(known.read) < 600 { return known.subject }
        if let last = unread[id], Date().timeIntervalSince(last) < 120 { return issues[id]?.subject }
        guard let issue: Issue = try? Self.decode(await call(["issue", "get", id], workspace: workspace)) else {
            unread[id] = Date()
            return issues[id]?.subject
        }
        let subject = Subject(key: issue.identifier, title: issue.title)
        (issues[id], unread[id]) = ((subject, Date()), nil)
        return subject
    }

    /// What a run is doing, from the messages added since the last look.
    private func activity(of run: Run, workspace: String) async -> String? {
        guard run.status == "running" else { return nil }
        var p = progress[run.id] ?? Progress()
        guard let data = try? await call(["issue", "run-messages", run.id, "--since", String(p.seq)], workspace: workspace),
              let messages = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return p.activity }
        for m in messages {
            p.seq = max(p.seq, m["seq"] as? Int ?? 0)
            let type = m["type"] as? String
            if type != "text" { p.text = "" }
            switch type {
            case "tool_use":
                p.activity = AgentText.toolSummary(m["tool"] as? String ?? "tool", m["input"] as? [String: Any] ?? [:])
            case "thinking":
                p.activity = "Thinking…"
            case "text":
                // Replies arrive in pieces.
                p.text += m["content"] as? String ?? ""
                if let last = p.text.components(separatedBy: "\n\n").map({ AgentText.plain($0) }).last(where: { !$0.isEmpty }) {
                    p.activity = last
                }
            default: break
            }
        }
        progress[run.id] = p
        return p.activity
    }

    // MARK: CLI

    private func list<T: Decodable>(_ arguments: [String], workspace: String? = nil) async throws -> [T] {
        try Self.list(await call(arguments, workspace: workspace))
    }

    static func list<T: Decodable>(_ data: Data) throws -> [T] { (try decode(data) as Lossy<T>).entries }

    private static func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        // What's wrong with it says nothing to the user.
        do { return try decoder.decode(T.self, from: data) } catch { throw CommandLineTool.Failure(message: "unexpected answer") }
    }

    private func call(_ arguments: [String], workspace: String?) async throws -> Data {
        guard let tool = Self.toolPath else { throw CommandLineTool.Failure(message: "not installed") }
        let profile = Self.profile.map { ["--profile", $0] } ?? []
        let scope = workspace.map { ["--workspace-id", $0] } ?? []
        return try await CommandLineTool.run(tool, profile + scope + arguments + ["--output", "json"])
    }

    /// The desktop app signs its CLI in under a profile of its own.
    private static var profile: String? {
        let dir = NSHomeDirectory() + "/.multica/profiles", fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted()
            .filter { fm.fileExists(atPath: "\(dir)/\($0)/config.json") }
        return names.first { fm.fileExists(atPath: "\(dir)/\($0)/.desktop-user-id") } ?? names.first
    }

    static func date(_ s: String?) -> Date? { Timestamp.parse(s) }
}
