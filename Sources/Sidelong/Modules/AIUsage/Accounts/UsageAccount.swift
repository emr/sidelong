import Foundation

/// A service that tells how many tokens were used each day, for what's in no log here: work on other computers, in other
/// accounts of this Mac and in the cloud. Add one per service, and list it in `UsageAccounts.all`.
protocol UsageAccount: Sendable {
    /// What it told last is saved under this.
    var id: String { get }
    var name: String { get }
    /// The tool whose account it is. Nil for a service that has several tools work.
    var tool: AITool? { get }
    /// Whether it tells everything the account used, also what's in the logs here. The others only tell what isn't.
    var isWhole: Bool { get }
    /// False when there's nothing to ask, because it isn't installed or the user turned it off. Then nothing is kept of it either.
    var isOn: Bool { get }
    /// What was used from the day `start` on. `counters` are those of its last answer. Follows the rules of `LimitsClient` for a
    /// tool's login, and throws the same errors.
    func fetch(since start: Day, _ counters: [String: AccountAnswer.Counter], now: Date) async throws -> AccountAnswer
}

extension UsageAccount {
    var isOn: Bool { true }
}

enum UsageAccounts {
    static let all: [any UsageAccount] = [ClaudeProjectsAccount(), MulticaAccount(), CodexAccount(), CursorAccount()]
}

struct AccountAnswer: Sendable {
    /// How much a service had counted, and when it said so.
    struct Counter: Codable, Equatable, Sendable { let tokens: Int, at: Date }

    var days: [DayUsage]
    /// Of a service that only tells how much it has counted so far. Then `days` has what came on top since the last answer, not
    /// everything since a day.
    var counters: [String: Counter]?
    /// Why it isn't all.
    var failure: Error?
}

/// Tokens of one day, as a service tells them.
struct DayUsage: Codable, Hashable, Sendable {
    let day: Day
    let tool: AITool
    /// Nil when it isn't told.
    var model: String?
    var project: String?
    var tokens: Int

    /// One for each day, tool, model and project, always in the same order.
    static func summed(_ all: [DayUsage]) -> [DayUsage] {
        var sums: [DayUsage: Int] = [:]
        for var d in all where d.tokens > 0 {
            let tokens = d.tokens
            d.tokens = 0
            sums[d, default: 0] += tokens
        }
        func order(_ d: DayUsage) -> (Int, String, String, String) { (d.day.number, d.tool.id, d.model ?? "", d.project ?? "") }
        return sums.map { d, tokens in
            var d = d
            d.tokens = tokens
            return d
        }.sorted { order($0) < order($1) }
    }
}

/// A day of the calendar, wherever it begins.
struct Day: Codable, Hashable, Comparable, Sendable {
    /// Days since January 1, 1970.
    let number: Int

    init(_ number: Int) { self.number = number }

    init(of date: Date, in zone: TimeZone) {
        number = Int(((date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))) / 86400).rounded(.down))
    }

    /// "2026-03-10", also with a time after it.
    init?(_ text: String?) {
        guard let text, let date = Timestamp.parse("\(text.prefix(10))T00:00:00Z") else { return nil }
        self.init(of: date, in: .gmt)
    }

    func start(in calendar: Calendar) -> Date {
        let noon = Date(timeIntervalSince1970: Double(number) * 86400 + 43200)
        return calendar.startOfDay(for: noon.addingTimeInterval(-Double(calendar.timeZone.secondsFromGMT(for: noon))))
    }

    static func < (a: Day, b: Day) -> Bool { a.number < b.number }
    static func + (day: Day, days: Int) -> Day { Day(day.number + days) }
    static func - (day: Day, days: Int) -> Day { Day(day.number - days) }
}

/// What a service told, for adding it to the logs.
struct AccountReading: Equatable, Sendable {
    let isWhole: Bool
    let days: [DayUsage]
    /// When a whole account told it. What's newer in the logs can't be in it.
    var readAt = Date.distantFuture

    /// What isn't in the logs here. Of what an account used in all, that's what neither they nor the other services explain.
    static func beyond(_ entries: [UsageEntry], _ readings: [AccountReading]) -> [DayUsage] {
        let parts = readings.filter { !$0.isWhole }.flatMap(\.days), wholes = readings.filter(\.isWhole).flatMap(\.days)
        guard !wholes.isEmpty else { return parts }
        // By tool, how much more the account tells of each day than is known of it.
        var unknown: [String: [Day: Int]] = [:]
        for d in wholes { unknown[d.tool.id, default: [:]][d.day, default: 0] += d.tokens }
        let totals = unknown
        var readAt: [String: Date] = [:]
        for r in readings where r.isWhole { for d in r.days { readAt[d.tool.id] = r.readAt } }
        // Their day can be one ahead of UTC's.
        for p in parts where readAt[p.tool.id].map({ p.day <= Day(of: $0, in: .gmt) + 1 }) ?? false { unknown[p.tool.id]![p.day, default: 0] -= p.tokens }
        for e in entries where readAt[e.tool.id].map({ e.timestamp <= $0 }) ?? false { unknown[e.tool.id]![Day(of: e.timestamp, in: .gmt), default: 0] -= e.totalTokens }
        unknown = unknown.mapValues { settled($0) }
        let rest = wholes.compactMap { d -> DayUsage? in
            guard let left = unknown[d.tool.id]?[d.day], left > 0, let total = totals[d.tool.id]?[d.day] else { return nil }
            // Which models that was isn't known, so each gets its share.
            var d = d
            d.tokens = Int((Double(d.tokens) * Double(left) / Double(total)).rounded())
            return d
        }
        return DayUsage.summed(parts + rest)
    }

    /// Not every service's day begins at the same time, so what one tells of a day can be the other's on the day before or after. Where
    /// more is known than there was (below zero), that's what is missing next to it. Better a little too few tokens than some twice.
    static func settled(_ unknown: [Day: Int]) -> [Day: Int] {
        var unknown = unknown
        for day in unknown.keys.sorted() {
            for other in [day - 1, day + 1] {
                guard let more = unknown[day], more < 0, let left = unknown[other], left > 0 else { continue }
                let same = min(-more, left)
                unknown[day] = more + same
                unknown[other] = left - same
            }
        }
        return unknown
    }
}
