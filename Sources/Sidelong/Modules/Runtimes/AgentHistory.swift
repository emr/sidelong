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
        // Each id got the same turns since it became known, so the one known longest has them all.
        let all = s.historyIds(on: host).compactMap { turns[$0] }
        return (all.min { ($0.first?.start ?? .distantFuture) < ($1.first?.start ?? .distantFuture) } ?? []).filter { $0.end != nil }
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
                        working[id, default: []] += s.since.map { [$0] } ?? []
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

    private static func work(_ turns: inout [Turn], since: Date?, now: Date) {
        guard let last = turns.indices.last else { return turns.append(Turn(start: min(since ?? now, now))) }
        guard let since = since.map({ min($0, now) }) else {
            if let end = turns[last].end {
                if now.timeIntervalSince(end) < 15 { turns[last].end = nil } else { turns.append(Turn(start: now)) }
            }
            return
        }
        // The same turn, also when it was out of sight for a while. Sources differ by a few seconds.
        if since < turns[last].start + 5 {
            turns[last].start = min(turns[last].start, since)
            turns[last].end = nil
            return
        }
        turns[last].end = min(turns[last].end ?? since, since)
        turns.append(Turn(start: since))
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
