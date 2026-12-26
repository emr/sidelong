import SwiftUI

/// What a module knows of the last days, for the Day and Stack views: who worked when, and what's coming up.
struct DayPlan {
    var lanes: [DayLane] = []
    /// When someone worked in a project on this Mac, as the tools' own logs tell. It fills in what Sidelong didn't see, such
    /// as the hours before it was opened.
    var logged: [String: [DayBlock]] = [:]
    var events: [DayEvent] = []
}

/// A time an agent worked.
struct DayBlock: Equatable, Sendable {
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

    func length(since start: Date = .distantPast, now: Date) -> TimeInterval {
        max((end ?? now).timeIntervalSince(max(self.start, start)), 0)
    }

    /// How much of it lies in the other one.
    func shared(with other: DayBlock, now: Date) -> TimeInterval {
        max(min(end ?? now, other.end ?? now).timeIntervalSince(max(start, other.start)), 0)
    }

    /// What's left of it without other times. Of what's cut, only pieces of some length.
    func without(_ others: [DayBlock], atLeast: TimeInterval, now: Date) -> [DayBlock] {
        others.filter { $0.start <= end ?? now && $0.end ?? now >= start }.reduce([self]) { left, k in
            left.flatMap { b -> [DayBlock] in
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

/// An agent's column in the Day view.
struct DayLane: Identifiable {
    /// In the order of their columns.
    enum State: Int { case needsYou, later, working, background, done }

    let id: String
    var name: String
    /// Which computer it's on. The same name on the same one is the same agent.
    var place = ""
    /// Whether that's this Mac, whose logs then know its work by the project.
    var isHere = true
    /// The one it's in now.
    var project: String? = nil
    /// Nil for one that worked earlier and isn't there anymore.
    var state: State? = nil
    /// Since when it needs the user.
    var since: Date? = nil
    var blocks: [DayBlock] = []
    /// The times it needed the user. `DayPlan.lanes` hands them to the blocks.
    var waits: [DayBlock] = []
    /// The logo of its computer.
    var icon: AnyView? = nil
    /// What it's doing, for when its column is opened.
    var details: AnyView? = nil
}

/// Something that will happen, e.g. a limit that starts over.
struct DayEvent: Identifiable, Equatable {
    let id: String
    let title: String
    var detail: String? = nil
    let date: Date
    /// Something runs out.
    var isWarning = false
}

extension DayPlan {
    /// One lane per agent, from what every module knows. Those that need the user come first, those that are gone last.
    static func lanes(of plans: [DayPlan], now: Date) -> [DayLane] {
        let all = plans.flatMap(\.lanes).map { $0.settled(now: now) }
        var lanes = all.filter { $0.state != nil }
        // Earlier sessions with the same name are the same agent to the user.
        for l in all where l.state == nil {
            if let i = lanes.firstIndex(where: { $0.name == l.name && $0.place == l.place }) { lanes[i].blocks += l.blocks } else { lanes.append(l) }
        }
        for (project, blocks) in plans.flatMap(\.logged).sorted(by: { $0.key < $1.key }) {
            let here = lanes.indices.filter { lanes[$0].isHere }
            let known = here.flatMap { i in lanes[i].blocks.filter { $0.projects.isEmpty ? lanes[i].project == project : $0.projects.contains(project) } }
            // The logs don't tell which agent it was: the one named after the project, or one that was there within a day.
            let there = here.map { i in
                (lane: i, times: lanes[i].blocks.filter { $0.projects.contains(project) }.map(\.start) + (lanes[i].project == project ? [now] : []))
            }.filter { !$0.times.isEmpty }
            let named = there.first { lanes[$0.lane].name == project }
            var other: [DayBlock] = []
            // Requests less than ten minutes apart are one block in the logs, so a shorter rest may be no work at all.
            for b in blocks.flatMap({ $0.without(known, atLeast: 600, now: now) }) {
                if let near = named ?? there.first(where: { $0.times.contains { abs($0.timeIntervalSince(b.start)) < 24 * 3600 } }) {
                    lanes[near.lane].blocks.append(b)
                } else {
                    other.append(b)
                }
            }
            if !other.isEmpty { lanes.append(DayLane(id: "logged|\(project)", name: project, project: project, blocks: other)) }
        }
        for i in lanes.indices { lanes[i].blocks.sort { $0.start < $1.start } }
        func rank(_ l: DayLane) -> Int { l.state?.rawValue ?? .max }
        // The one that waited longest first, like the cards. Of the others, the one that worked last.
        func order(_ l: DayLane) -> TimeInterval {
            if l.state == .needsYou { return l.since?.timeIntervalSinceReferenceDate ?? -.infinity }
            return -(l.blocks.last.map { $0.end ?? now } ?? .distantPast).timeIntervalSinceReferenceDate
        }
        return lanes.sorted { (rank($0), order($0), $0.name, $0.id) < (rank($1), order($1), $1.name, $1.id) }
    }
}

/// The hours above the Day view's line. The line is now, and lies at 1.
struct DayScale: Equatable {
    enum Range: String, CaseIterable {
        case short, medium, day

        var title: String { switch self { case .short: "3h"; case .medium: "8h"; case .day: "Day" } }
    }

    let start: Date
    let now: Date

    /// `day` begins with the first work since four in the morning, so a night that goes on past twelve stays whole.
    init(_ range: Range, _ blocks: [DayBlock], now: Date, in calendar: Calendar = .current) {
        self.now = now
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        switch range {
        case .short: start = ago(3)
        case .medium: start = ago(8)
        case .day:
            let morning = calendar.startOfDay(for: ago(4)).addingTimeInterval(4 * 3600)
            let first = blocks.filter { ($0.end ?? now) > morning }.map { max($0.start, morning) }.min() ?? now
            start = min(calendar.dateInterval(of: .hour, for: first)?.start ?? first, ago(3))
        }
    }

    func place(_ date: Date) -> Double {
        min(max(date.timeIntervalSince(start) / now.timeIntervalSince(start), 0), 1)
    }

    /// The hours to mark, or every other or third one, so that they're at least `gap` apart (1 is the whole height).
    /// None are close to the line.
    func hours(gap: Double, in calendar: Calendar = .current) -> [Date] {
        let span = now.timeIntervalSince(start)
        guard gap > 0, gap < 1, var t = calendar.dateInterval(of: .hour, for: start)?.start else { return [] }
        let step = [0.5, 1, 2, 3, 6].first { $0 * 3600 / span >= gap } ?? 12
        var marks: [Date] = []
        while t < now {
            if step < 1 || calendar.component(.hour, from: t) % Int(step) == 0 { marks.append(t) }
            t += step < 1 ? 1800 : 3600
        }
        return marks.filter { (gap * 0.3...1 - gap * 0.4).contains(place($0)) }
    }

    /// A block as it's drawn, from 0 to `height`.
    struct Bar: Equatable {
        var from: Double, to: Double
        var title: String?
        /// It goes on, so it touches the line.
        var isOpen = false
    }

    /// Turns that follow each other closely are one bar, named after the longest of them.
    func bars(_ blocks: [DayBlock], height: Double) -> [Bar] {
        var bars: [Bar] = [], longest = 0.0
        for b in blocks where (b.end ?? now) > start {
            var bar = Bar(from: place(b.start) * height, to: place(b.end ?? now) * height, title: b.title, isOpen: b.end == nil)
            bar.from = max(min(bar.from, bar.to - 4), 0)     // a short one must be seen too
            let length = bar.to - bar.from
            if let last = bars.last, bar.from - last.to < 3 {
                if length > longest, let title = bar.title { bars[bars.count - 1].title = title; longest = length }
                bars[bars.count - 1].to = max(last.to, bar.to)
                bars[bars.count - 1].isOpen = last.isOpen || bar.isOpen
            } else {
                bars.append(bar)
                longest = length
            }
        }
        return bars
    }
}
