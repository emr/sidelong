import Foundation

/// When each agent worked in the last day. No tool tells this, so it's put together from what the sessions report while
/// Sidelong runs.
struct AgentHistory: Equatable, Codable {
    /// What the left side of the Line view's line shows.
    static let span: TimeInterval = 2 * 3600
    private static let kept: TimeInterval = 24 * 3600

    struct Turn: Equatable, Codable {
        var start: Date
        /// Nil while it runs.
        var end: Date?
        /// What it worked on, and in which projects.
        var title: String?
        var projects: Set<String>?
    }

    /// Who had the turns, for when the agent isn't there anymore.
    struct Agent: Equatable, Codable {
        let name: String
        let host: String
        /// Whether it ran on this Mac. A thread of a Claude Project can too.
        let isHere: Bool
        /// Everything it was known by.
        let ids: Set<String>
    }

    private var turns: [String: [Turn]] = [:]
    private var agents: [String: Agent] = [:]
    fileprivate static let cloud = "cloud|"

    init() {}

    /// Before there was a day of history, there were no agents in it.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        turns = try values.decode([String: [Turn]].self, forKey: .turns)
        agents = try values.decodeIfPresent([String: Agent].self, forKey: .agents) ?? [:]
    }

    /// The turns that are over, oldest first.
    func past(of s: RuntimeSession, on host: RuntimeHost) -> [Turn] {
        all(of: s, on: host).filter { $0.end != nil }
    }

    /// Since when the agent works; nil when it doesn't. Better than the session's own `since`, which some tools move along.
    func start(of s: RuntimeSession, on host: RuntimeHost) -> Date? {
        guard s.state == .running else { return nil }
        var start: Date?
        // It didn't stop between runs that follow each other.
        for t in all(of: s, on: host).reversed() where t.end == nil || t.end == start { start = t.start }
        return start ?? s.since
    }

    /// Since when the session is at what it does now. A Multica agent's turn can span several runs, and each knows its own start.
    func since(of s: RuntimeSession, on host: RuntimeHost) -> Date? {
        s.source == .multica ? s.since ?? start(of: s, on: host) : start(of: s, on: host) ?? s.since
    }

    /// Who this is. Of a cloud thread that ran on this Mac that stays known when its process is gone.
    func agent(of s: RuntimeSession, on host: RuntimeHost) -> Agent {
        let ids = s.historyIds(on: host)
        guard host.isCloud else { return Agent(name: s.agent, host: host.id, isHere: host.isCurrent, ids: ids) }
        let before = ids.compactMap { agents[$0] }
        return Agent(name: s.agent, host: host.id, isHere: s.local != nil || before.contains(where: \.isHere),
                     ids: before.reduce(ids.union(s.alertIds)) { $0.union($1.ids) })
    }

    /// The agents that worked but aren't among the ones with these ids now.
    func gone(besides ids: Set<String>) -> [(agent: Agent, turns: [Turn])] {
        var taken = ids, gone: [(agent: Agent, turns: [Turn])] = []
        // Of an agent's ids, the one known longest has all its turns.
        for (id, known) in turns.sorted(by: { ($0.value.first?.start ?? .distantFuture, $0.key) < ($1.value.first?.start ?? .distantFuture, $1.key) }) {
            guard let agent = agents[id], agent.ids.isDisjoint(with: taken) else { continue }
            taken.formUnion(agent.ids)
            gone.append((agent, known))
        }
        return gone
    }

    /// All turns, oldest first, also the one that runs.
    func all(of s: RuntimeSession, on host: RuntimeHost) -> [Turn] {
        // Each id got the same turns since it became known, so the one known longest has them all.
        s.historyIds(on: host).compactMap { turns[$0] }.min { ($0.first?.start ?? .distantFuture) < ($1.first?.start ?? .distantFuture) } ?? []
    }

    /// What's kept when Sidelong quits. A turn that runs then is found again, or it's not known when it ended. What's known
    /// of Claude Projects never leaves the memory.
    var finished: AgentHistory {
        var history = AgentHistory()
        history.turns = turns.filter { !$0.key.hasPrefix(Self.cloud) }.mapValues { $0.filter { $0.end != nil } }
            .filter { !$0.value.isEmpty }
        history.agents = agents.filter { history.turns[$0.key] != nil }
        return history
    }

    /// The user turned Claude Projects off.
    mutating func forgetClaudeProjects() {
        turns = turns.filter { !$0.key.hasPrefix(Self.cloud) }
        agents = agents.filter { turns[$0.key] != nil }
    }

    /// What an agent does at the moment.
    private struct Work {
        let since: Date?
        let title: String?
        var projects: Set<String>?
        /// Its tool tells when it began, and another title is another piece of work.
        let isRun: Bool
    }

    /// Call it with all rows whenever they're made.
    mutating func update(_ hosts: [RuntimeHost], now: Date) {
        var working: [String: Work] = [:], stopped: [String: Date] = [:]
        for h in hosts {
            for s in h.sessions where s.state != .queued {
                let agent = self.agent(of: s, on: h)
                for id in s.historyIds(on: h) {
                    agents[id] = agent
                    if s.state == .running {
                        // A Claude Projects thread only tells of its last reply, which can be long before it began.
                        let work = Work(since: s.source == .claudeProjects ? nil : s.since, title: s.title, projects: s.project.map { [$0] },
                                        isRun: s.source == .multica)
                        // A Multica agent can have several runs at once: it works since the first of them.
                        let all = [working[id], work].compactMap { $0 }
                        working[id] = all.min { ($0.since ?? .distantFuture) < ($1.since ?? .distantFuture) }
                        working[id]?.projects = all.reduce(nil) { Self.both($0, $1.projects) }
                    } else {
                        stopped[id] = s.since
                    }
                }
            }
        }
        for (id, work) in working { Self.go(on: work, &turns[id, default: []], now: now) }
        for (id, var known) in turns where working[id] == nil {
            Self.stop(&known, at: stopped[id], now: now)
            turns[id] = known
        }
        for (id, known) in turns {
            let left = known.filter { t in t.end.map { now.timeIntervalSince($0) < Self.kept } ?? true }
            if left.count != known.count { turns[id] = left.isEmpty ? nil : left }
        }
        agents = agents.filter { turns[$0.key] != nil }
    }

    /// An agent that was at work the last time too is still in the same turn: `since` can be its last sign of life, when a tool
    /// doesn't say when the turn began.
    private static func go(on work: Work, _ turns: inout [Turn], now: Date) {
        let start = min(work.since ?? now, now), new = Turn(start: start, title: work.title, projects: work.projects)
        guard let i = turns.indices.last else { return turns.append(new) }
        guard turns[i].end.map({ work.since == nil ? now.timeIntervalSince($0) < 15 : start < $0 }) ?? true else { return turns.append(new) }
        turns[i].end = nil
        if work.isRun, start > turns[i].start, let title = work.title, let before = turns[i].title, title != before {
            turns[i].end = start
            return turns.append(new)
        }
        turns[i].title = work.title ?? turns[i].title
        turns[i].projects = both(turns[i].projects, work.projects)
    }

    private static func both(_ a: Set<String>?, _ b: Set<String>?) -> Set<String>? { a.map { $0.union(b ?? []) } ?? b }

    private static func stop(_ turns: inout [Turn], at end: Date?, now: Date) {
        guard let last = turns.indices.last, turns[last].end == nil else { return }
        turns[last].end = max(min(end ?? now, now), turns[last].start)
    }
}

extension RuntimeSession {
    /// What its agent is known by from one turn to the next. Each run of a Multica agent has an id of its own.
    func historyIds(on host: RuntimeHost) -> Set<String> {
        switch source {
        case .multica: ["\(host.id)|\(agent)"]
        case .claudeProjects: [AgentHistory.cloud + id]
        case .local, .orca: alertIds
        }
    }
}
