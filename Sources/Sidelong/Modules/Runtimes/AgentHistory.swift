import Foundation

/// When each agent worked in the last week, and when it waited for the user. No tool tells this, so it's put together from
/// what the sessions report while Sidelong runs.
struct AgentHistory: Equatable, Codable {
    /// What an agent's bar on its card shows.
    static let span: TimeInterval = 2 * 3600
    static let kept: TimeInterval = 7 * 24 * 3600

    struct Turn: Equatable, Codable {
        var start: Date
        /// Nil while it runs.
        var end: Date?
        /// What it worked on, and in which projects.
        var title: String?
        var projects: Set<String>?
        /// What the agent said at the end. It goes once the agent works on under the same title.
        var said: String?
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
    /// The times it needed the user.
    private var waits: [String: [Turn]] = [:]
    private var agents: [String: Agent] = [:]
    /// The sessions behind Multica's runs, and until when they're no agents of their own. A process can outlive its run a little.
    private var runs: [String: Date] = [:]
    private enum CodingKeys: CodingKey { case turns, waits, agents }
    fileprivate static let cloud = "cloud|"

    init() {}

    /// Earlier versions kept no agents, and no waits.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        turns = try values.decode([String: [Turn]].self, forKey: .turns)
        waits = try values.decodeIfPresent([String: [Turn]].self, forKey: .waits) ?? [:]
        agents = try values.decodeIfPresent([String: Agent].self, forKey: .agents) ?? [:]
    }

    /// How long the work took whose end the session is at. Nil when Sidelong didn't see that work, or when it only stopped to
    /// ask something: then the user was there when it ended.
    func worked(_ s: RuntimeSession, on host: RuntimeHost) -> TimeInterval? {
        guard let since = s.since, let turn = past(of: s, on: host).last(where: { Self.isEnd($0.end, since) }), let end = turn.end,
              waits(of: s, on: host).last.map({ $0.start < end }) ?? true else { return nil }
        return end.timeIntervalSince(turn.start)
    }

    /// Two sources can date the same end a little differently. Later than that, there was another turn that Sidelong didn't see.
    private static func isEnd(_ end: Date?, _ since: Date) -> Bool { end.map { abs(since.timeIntervalSince($0)) < 60 } ?? false }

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
                     ids: before.reduce(ids.union(s.knownIds)) { $0.union($1.ids) })
    }

    /// The agents that worked but aren't among the ones with these ids now.
    func gone(besides ids: Set<String>) -> [(agent: Agent, turns: [Turn], waits: [Turn])] {
        var taken = ids, gone: [(agent: Agent, turns: [Turn], waits: [Turn])] = []
        // An agent can get another id while it's there, so the one that had the last turn, and of those the one known longest,
        // has all its turns.
        func key(_ t: [Turn]) -> (Date, Date) { (t.last.map { $0.end ?? .distantFuture } ?? .distantPast, t.first?.start ?? .distantFuture) }
        for (id, known) in turns.sorted(by: { a, b in
            let (x, y) = (key(a.value), key(b.value))
            return x.0 != y.0 ? x.0 > y.0 : (x.1, a.key) < (y.1, b.key)
        }) {
            guard let agent = agents[id], agent.ids.isDisjoint(with: taken) else { continue }
            taken.formUnion(agent.ids)
            gone.append((agent, known, waits[id] ?? []))
        }
        return gone
    }

    /// All turns, oldest first, also the one that runs.
    func all(of s: RuntimeSession, on host: RuntimeHost) -> [Turn] { Self.longest(turns, s.historyIds(on: host)) }

    /// The times it needed the user, oldest first, also the one that goes on.
    func waits(of s: RuntimeSession, on host: RuntimeHost) -> [Turn] { Self.longest(waits, s.historyIds(on: host)) }

    /// Each id got the same turns since it became known, so the one known longest has them all.
    private static func longest(_ all: [String: [Turn]], _ ids: Set<String>) -> [Turn] {
        ids.compactMap { all[$0] }.min { ($0.first?.start ?? .distantFuture) < ($1.first?.start ?? .distantFuture) } ?? []
    }

    /// What's kept when Sidelong quits. A turn that runs then is found again, or it's not known when it ended. What's known
    /// of Claude Projects never leaves the memory.
    var finished: AgentHistory {
        func ended(_ all: [String: [Turn]]) -> [String: [Turn]] {
            all.filter { !$0.key.hasPrefix(Self.cloud) }.mapValues { $0.filter { $0.end != nil } }.filter { !$0.value.isEmpty }
        }
        var history = AgentHistory()
        history.turns = ended(turns)
        history.waits = ended(waits)
        history.agents = agents.filter { history.turns[$0.key] != nil }
        return history
    }

    /// The user turned this cloud off.
    mutating func forget(_ source: RuntimeSession.Source) {
        let ids = source == .copilotCloud ? CopilotCloud.hostId + ":" : Self.cloud
        turns = turns.filter { !$0.key.hasPrefix(ids) }
        waits = waits.filter { !$0.key.hasPrefix(ids) }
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
        var working: [String: Work] = [:], stopped: [String: Date] = [:], said: [String: String] = [:], asking: [String: Work] = [:]
        let merged = Set(hosts.flatMap(\.sessions).compactMap { $0.source == .multica ? $0.local?.historyId : nil })
        for (id, until) in runs where !merged.contains(id) { runs[id] = until == .distantFuture ? now + 60 : until > now ? until : nil }
        for id in merged { runs[id] = .distantFuture }
        for h in hosts {
            for s in h.sessions where s.state != .queued && (s.source != .local || s.historyIds(on: h).isDisjoint(with: runs.keys)) {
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
                        said[id] = s.lastWords
                    }
                    if s.state == .needsYou {
                        // Again, the thread only tells of its last reply.
                        asking[id] = Work(since: s.source == .claudeProjects ? nil : s.since, title: nil, projects: nil, isRun: false)
                    }
                }
            }
        }
        // One that ended long ago, such as while the Mac slept, is idle by now.
        for h in hosts {
            for s in h.idle.map(\.session) {
                for id in s.historyIds(on: h) where stopped[id] == nil {
                    // Multica may not have told of the agent's last run yet.
                    if s.source == .multica, let start = turns[id]?.last?.start, s.since ?? .distantPast < start { continue }
                    (stopped[id], said[id]) = (s.since, s.lastWords)
                }
            }
        }
        // Until Multica's line for a run is there, its session looks like an agent of its own.
        for s in hosts.flatMap(\.sessions) where s.source == .multica && s.state == .running {
            guard let since = s.since, let id = s.local?.historyId, working[id] == nil else { continue }
            let left = turns[id]?.filter { $0.start < since - 60 } ?? []
            turns[id] = left.isEmpty ? nil : left
        }
        for (id, work) in working { Self.go(on: work, &turns[id, default: []], now: now) }
        for (id, var known) in turns where working[id] == nil {
            Self.stop(&known, at: stopped[id], now: now)
            // Not if there was another turn that Sidelong didn't see.
            if let words = said[id], let end = known.last?.end, (stopped[id] ?? end).timeIntervalSince(end) < 60 { known[known.count - 1].said = words }
            turns[id] = known
        }
        for (id, work) in asking { Self.go(on: work, &waits[id, default: []], now: now) }
        for (id, var known) in waits where asking[id] == nil {
            Self.stop(&known, at: nil, now: now)
            waits[id] = known
        }
        Self.forgetOld(&turns, now: now)
        Self.forgetOld(&waits, now: now)
        agents = agents.filter { turns[$0.key] != nil }
    }

    private static func forgetOld(_ all: inout [String: [Turn]], now: Date) {
        for (id, known) in all {
            let left = known.filter { t in t.end.map { now.timeIntervalSince($0) < kept } ?? true }
            if left.count != known.count { all[id] = left.isEmpty ? nil : left }
        }
    }

    /// An agent that was at work the last time too is still in the same turn: `since` can be its last sign of life, when a tool
    /// doesn't say when the turn began.
    private static func go(on work: Work, _ turns: inout [Turn], now: Date) {
        let start = min(work.since ?? now, now), new = Turn(start: start, title: work.title, projects: work.projects)
        guard let i = turns.indices.last else { return turns.append(new) }
        if let title = work.title, title == turns[i].title { turns[i].said = nil }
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
    /// What the agent said when it was done.
    var lastWords: String? {
        guard state == .done || state == .background else { return nil }
        return (local?.failure ?? local?.lastReply ?? said).map { String($0.prefix(300)) }
    }

    /// Whatever it may have been known by before its line was complete.
    var knownIds: Set<String> { Set([source == .local ? nil : id, local?.historyId].compactMap { $0 }) }

    /// What its agent is known by from one turn to the next. Each run of a Multica agent has an id of its own.
    func historyIds(on host: RuntimeHost) -> Set<String> {
        switch source {
        case .multica: ["\(host.id)|\(agent)"]
        case .claudeProjects: [AgentHistory.cloud + id]
        case .local, .orca, .copilotCloud: local == nil ? [id] : knownIds
        }
    }
}

private extension AgentSession {
    /// A session known by its process id gets another one here, because a later process can have the same id.
    var historyId: String {
        started.map { "\(id)|\(Int($0.timeIntervalSince1970))" } ?? sessionId.map { "\(tool.id):\($0)" } ?? id
    }
}
