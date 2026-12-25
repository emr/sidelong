import Foundation

/// When each agent worked in the last two hours, for the left side of the dashboard's line. No tool tells this, so it's
/// put together from what the sessions report while Sidelong runs.
struct AgentHistory: Equatable, Codable {
    static let span: TimeInterval = 2 * 3600

    struct Turn: Equatable, Codable {
        var start: Date
        /// Nil while it runs.
        var end: Date?
    }

    private var turns: [String: [Turn]] = [:]
    fileprivate static let cloud = "cloud|"

    /// The turns that are over, oldest first.
    func past(of s: RuntimeSession, on host: RuntimeHost) -> [Turn] {
        all(of: s, on: host).filter { $0.end != nil }
    }

    /// Since when the agent works; nil when it doesn't. Better than the session's own `since`, which some tools move along.
    func start(of s: RuntimeSession, on host: RuntimeHost) -> Date? {
        s.state == .running ? all(of: s, on: host).last { $0.end == nil }?.start ?? s.since : nil
    }

    /// Since when the session is at what it does now. A Multica agent's turn can span several runs, and each knows its own start.
    func since(of s: RuntimeSession, on host: RuntimeHost) -> Date? {
        s.source == .multica ? s.since ?? start(of: s, on: host) : start(of: s, on: host) ?? s.since
    }

    private func all(of s: RuntimeSession, on host: RuntimeHost) -> [Turn] {
        // Each id got the same turns since it became known, so the one known longest has them all.
        s.historyIds(on: host).compactMap { turns[$0] }.min { ($0.first?.start ?? .distantFuture) < ($1.first?.start ?? .distantFuture) } ?? []
    }

    /// What's kept when Sidelong quits. A turn that runs then is found again, or it's not known when it ended. What's known
    /// of Claude Projects never leaves the memory.
    var finished: AgentHistory {
        var history = AgentHistory()
        history.turns = turns.filter { !$0.key.hasPrefix(Self.cloud) }.mapValues { $0.filter { $0.end != nil } }
            .filter { !$0.value.isEmpty }
        return history
    }

    /// Call it with all rows whenever they're made.
    mutating func update(_ hosts: [RuntimeHost], now: Date) {
        var working: [String: [Date]] = [:], stopped: [String: Date] = [:]
        for h in hosts {
            for s in h.sessions where s.state != .queued {
                for id in s.historyIds(on: h) {
                    if s.state == .running {
                        // A Claude Projects thread only tells of its last reply, which can be long before it began.
                        working[id, default: []] += s.source == .claudeProjects ? [] : s.since.map { [$0] } ?? []
                    } else {
                        stopped[id] = s.since
                    }
                }
            }
        }
        // A Multica agent can have several runs at once: it works since the first of them.
        for (id, since) in working { Self.work(&turns[id, default: []], since: since.min(), now: now) }
        for (id, var known) in turns where working[id] == nil {
            Self.stop(&known, at: stopped[id], now: now)
            turns[id] = known
        }
        for (id, known) in turns {
            let left = known.filter { t in t.end.map { now.timeIntervalSince($0) < Self.span } ?? true }
            if left.count != known.count { turns[id] = left.isEmpty ? nil : left }
        }
    }

    /// An agent that was at work the last time too is still in the same turn: `since` can be its last sign of life, when a tool
    /// doesn't say when the turn began.
    private static func work(_ turns: inout [Turn], since: Date?, now: Date) {
        let start = min(since ?? now, now)
        guard let last = turns.last else { return turns.append(Turn(start: start)) }
        let isSame = last.end.map { since == nil ? now.timeIntervalSince($0) < 15 : start < $0 } ?? true
        if isSame { turns[turns.count - 1].end = nil } else { turns.append(Turn(start: start)) }
    }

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
