import SwiftUI

/// Who worked when in the last days, as a module knows it.
struct WorkLog {
    var lanes: [WorkLane] = []
    /// When someone worked in a project on this Mac, as the tools' own logs tell. It fills in what Sidelong didn't see, such
    /// as the hours before it was opened.
    var logged: [String: [WorkBlock]] = [:]
}

/// A time an agent worked.
struct WorkBlock: Equatable, Sendable {
    var start: Date
    /// Nil while it goes on.
    var end: Date?
    /// What it worked on, and in which projects. None if that isn't known.
    var title: String? = nil
    var projects: Set<String> = []
    /// What the agent said at the end.
    var said: String? = nil
    /// The times it then waited for the user.
    var waits: [DateInterval] = []

    func length(now: Date) -> TimeInterval { max((end ?? now).timeIntervalSince(start), 0) }

    /// How much of it lies in the other one.
    func shared(with other: WorkBlock, now: Date) -> TimeInterval {
        max(min(end ?? now, other.end ?? now).timeIntervalSince(max(start, other.start)), 0)
    }

    /// What's left of it without other times. Of what's cut, only pieces of some length.
    func without(_ others: [WorkBlock], atLeast: TimeInterval, now: Date) -> [WorkBlock] {
        others.filter { $0.start <= end ?? now && $0.end ?? now >= start }.reduce([self]) { left, k in
            left.flatMap { b -> [WorkBlock] in
                let from = k.start, to = k.end ?? now, end = b.end ?? now
                guard from <= end, to >= b.start else { return [b] }
                var before = b, after = b
                before.end = min(end, from)
                after.start = max(b.start, to)
                return [before, after].filter { $0.length(now: now) >= atLeast }
            }
        }
    }
}

/// An agent and its work. Several that are one to the user, such as the threads of a project, have the same id.
struct WorkLane: Identifiable {
    let id: String
    var name: String
    /// Which computer it's on. The same name on the same one is the same agent.
    var place = ""
    /// Whether that's this Mac, whose logs then know its work by the project.
    var isHere = true
    /// The one it's in now.
    var project: String? = nil
    /// Whether it's still there. Otherwise it worked earlier.
    var isThere = false
    var blocks: [WorkBlock] = []
    /// The times it needed the user. `WorkLog.lanes` hands them to the blocks.
    var waits: [WorkBlock] = []
    /// The logo of its computer.
    var icon: AnyView? = nil
}

extension WorkLog {
    /// One lane per agent, from what every module knows.
    static func lanes(of logs: [WorkLog], now: Date) -> [WorkLane] {
        let all = logs.flatMap(\.lanes).map { $0.settled(now: now) }
        var lanes = all.filter(\.isThere)
        // Earlier sessions with the same name are the same agent to the user.
        for l in all where !l.isThere {
            if let i = lanes.firstIndex(where: { $0.name == l.name && $0.place == l.place }) { lanes[i].blocks += l.blocks } else { lanes.append(l) }
        }
        for (project, blocks) in logs.flatMap(\.logged).sorted(by: { $0.key < $1.key }) {
            let here = lanes.indices.filter { lanes[$0].isHere }
            let known = here.flatMap { i in lanes[i].blocks.filter { $0.projects.isEmpty ? lanes[i].project == project : $0.projects.contains(project) } }
            // The logs don't tell which agent it was: the one named after the project, or one that was there within a day.
            let there = here.map { i in
                (lane: i, times: lanes[i].blocks.filter { $0.projects.contains(project) }.map(\.start) + (lanes[i].project == project ? [now] : []))
            }.filter { !$0.times.isEmpty }
            let named = there.first { lanes[$0.lane].name == project }
            var other: [WorkBlock] = []
            // Requests less than ten minutes apart are one block in the logs, so a shorter rest may be no work at all.
            for b in blocks.flatMap({ $0.without(known, atLeast: 600, now: now) }) {
                if let near = named ?? there.first(where: { $0.times.contains { abs($0.timeIntervalSince(b.start)) < 24 * 3600 } }) {
                    lanes[near.lane].blocks.append(b)
                } else {
                    other.append(b)
                }
            }
            if !other.isEmpty { lanes.append(WorkLane(id: "logged|\(project)", name: project, project: project, blocks: other)) }
        }
        var merged: [WorkLane] = []
        for l in lanes {
            if let i = merged.firstIndex(where: { $0.id == l.id }) { merged[i].blocks += l.blocks } else { merged.append(l) }
        }
        for i in merged.indices { merged[i].blocks.sort { $0.start < $1.start } }
        return merged
    }
}
