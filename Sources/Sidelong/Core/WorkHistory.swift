import Foundation

/// A piece of an agent's work: its turns of a day with the same title.
struct WorkPiece: Identifiable, Equatable {
    /// When the first of them began.
    let start: Date
    /// Nil while it goes on.
    var end: Date?
    /// Nil if it isn't known, because only the tools' logs tell of it.
    let title: String?
    /// What the agent said at the end.
    var said: String?
    /// How long the agent worked, and how long it waited for the user in between.
    var worked: TimeInterval
    var waited: TimeInterval = 0

    var id: String { "\(start.timeIntervalSinceReferenceDate)|\(title ?? "")" }
}

extension WorkBlock {
    /// What of it, and of the waits after it, was in that time. Without any work it has no length.
    func part(from: Date, to: Date, now: Date) -> WorkBlock? {
        var part = self
        let end = min(end ?? now, to)
        part.waits = waits.compactMap { $0.end > from && $0.start < to ? DateInterval(start: max($0.start, from), end: min($0.end, to)) : nil }
        if end > max(start, from) || start == end && start >= from && start < to {
            (part.start, part.end) = (max(start, from), end)
        } else if let wait = part.waits.first {
            (part.start, part.end) = (wait.start, wait.start)
        } else {
            return nil
        }
        return part
    }

    var waited: TimeInterval { waits.reduce(0) { $0 + $1.duration } }
}

extension WorkLane {
    /// Hands the waits to the work they came after. It has to be done before several sessions share a lane, because one can
    /// work while another one waits.
    func settled(now: Date) -> WorkLane {
        guard !waits.isEmpty else { return self }
        var lane = self
        lane.waits = []
        // A tool can tell that a turn went on while it waited.
        lane.blocks = blocks.flatMap { b in b.without(waits.filter { $0.shared(with: b, now: now) > 0 }, atLeast: 1, now: now) }
        for w in waits {
            let near = lane.blocks.indices.filter { lane.blocks[$0].start <= w.start && w.start.timeIntervalSince(lane.blocks[$0].end ?? now) < 600 }
            guard let i = near.last(where: { lane.blocks[$0].title != nil }) ?? near.last else { continue }
            lane.blocks[i].waits.append(DateInterval(start: w.start, end: max(w.end ?? now, w.start)))
        }
        return lane
    }

    func worked(now: Date) -> TimeInterval { blocks.reduce(0) { $0 + $1.length(now: now) } }

    /// The latest first. The blocks have to be in order.
    func pieces(now: Date, in calendar: Calendar = .current) -> [WorkPiece] {
        let days = WorkDay.starts(now: now, in: calendar)
        var pieces: [WorkPiece] = [], places: [String: Int] = [:]
        for b in blocks {
            let key = "\(WorkDay.ago(b.start, days))|\(b.title ?? "")"
            if let i = places[key] {
                pieces[i].end = pieces[i].end.flatMap { last in b.end.map { max($0, last) } }
                pieces[i].said = b.said ?? pieces[i].said
                pieces[i].worked += b.length(now: now)
                pieces[i].waited += b.waited
            } else {
                places[key] = pieces.count
                pieces.append(WorkPiece(start: b.start, end: b.end, title: b.title, said: b.said, worked: b.length(now: now), waited: b.waited))
            }
        }
        return pieces.filter { $0.worked >= 60 || $0.title != nil }.sorted { ($0.end ?? .distantFuture, $0.start) > ($1.end ?? .distantFuture, $1.start) }
    }
}

/// One of the last days, with who worked then. It begins at four in the morning, so a night that goes on past twelve stays whole.
struct WorkDay: Identifiable {
    /// How many days ago it was. Today is 0.
    let id: Int
    let start: Date
    /// With only their work of that day, the one that worked most first. Today it's the one that worked last.
    let lanes: [WorkLane]
    let worked: TimeInterval
    let waited: TimeInterval

    var name: String { Self.name(id) }
    static func name(_ ago: Int) -> String { ago == 0 ? "Earlier today" : ago == 1 ? "Yesterday" : "\(ago) days ago" }

    /// When today and the six days before it began, today first.
    static func starts(now: Date, in calendar: Calendar = .current) -> [Date] {
        let today = calendar.startOfDay(for: now.addingTimeInterval(-4 * 3600))
        return (0..<7).map { (calendar.date(byAdding: .day, value: -$0, to: today) ?? today).addingTimeInterval(4 * 3600) }
    }

    /// How many days ago it was, from what `starts` says. Seven for anything before.
    static func ago(_ date: Date, _ starts: [Date]) -> Int { starts.firstIndex { date >= $0 } ?? starts.count }

    /// The days on which someone worked, the latest first. Today's is only about the lanes that aren't among the ones with these ids.
    static func all(_ lanes: [WorkLane], besides shown: Set<String> = [], now: Date, in calendar: Calendar = .current) -> [WorkDay] {
        let starts = starts(now: now, in: calendar)
        return starts.indices.compactMap { day in
            let there = lanes.compactMap { l -> WorkLane? in
                guard day > 0 || !shown.contains(l.id) else { return nil }
                var lane = l
                lane.blocks = l.blocks.compactMap { $0.part(from: starts[day], to: day > 0 ? starts[day - 1] : .distantFuture, now: now) }
                return lane.blocks.isEmpty ? nil : lane
            }
            let worked = there.map { l in
                (lane: l, time: l.worked(now: now), last: day > 0 ? Date.distantPast : l.blocks.map { $0.end ?? now }.max() ?? Date.distantPast)
            }.filter { $0.time >= 60 }.sorted { ($0.last, $0.time, $1.lane.id) > ($1.last, $1.time, $0.lane.id) }
            guard !worked.isEmpty else { return nil }
            return WorkDay(id: day, start: starts[day], lanes: worked.map(\.lane), worked: worked.reduce(0) { $0 + $1.time },
                           waited: there.flatMap(\.blocks).reduce(0) { $0 + $1.waited })
        }
    }

    /// How many agents worked at once in each half hour of the day, on average.
    var halfHours: [Double] {
        let end = start.addingTimeInterval(24 * 3600), blocks = lanes.flatMap(\.blocks)
        return (0..<48).map { i in
            let part = WorkBlock(start: start.addingTimeInterval(Double(i) * 1800), end: start.addingTimeInterval(Double(i + 1) * 1800))
            return blocks.reduce(0) { $0 + $1.shared(with: part, now: end) } / 1800
        }
    }
}
