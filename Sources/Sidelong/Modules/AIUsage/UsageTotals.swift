import Foundation

/// Tokens, added up from the requests in the logs. The week is the last 7 days, today included: the tools' own weeks reset at
/// different times.
struct UsageTotals: Equatable {
    /// How far back `daily` and the lists go.
    static let days = 30

    private(set) var today = 0
    private(set) var week = 0
    private(set) var month = 0
    /// The last 30 days, by model, project and tool, the most used first.
    private(set) var daily: [DayBucket] = []
    private(set) var byModel: [Breakdown] = []
    private(set) var byProject: [Breakdown] = []
    private(set) var byTool: [Breakdown] = []

    init() {}

    init(_ entries: [UsageEntry], now: Date, in calendar: Calendar = .current) {
        let startToday = calendar.startOfDay(for: now)
        func daysAgo(_ n: Int) -> Date { calendar.date(byAdding: .day, value: -n, to: startToday)! }
        let startWeek = daysAgo(6), startMonth = calendar.dateInterval(of: .month, for: startToday)?.start ?? startToday
        let startDays = daysAgo(Self.days - 1)

        var days: [Date: [String: Int]] = [:], names: [String: String] = [:]
        var models: [String: Int] = [:], projects: [String: Int] = [:], perTool: [String: Int] = [:]
        for e in entries {
            if e.timestamp >= startMonth { month += e.totalTokens }
            if e.timestamp >= startWeek { week += e.totalTokens }
            if e.timestamp >= startToday { today += e.totalTokens }
            guard e.timestamp >= startDays else { continue }
            let model = names[e.model] ?? ModelName.display(e.model)
            names[e.model] = model
            days[calendar.startOfDay(for: e.timestamp), default: [:]][model, default: 0] += e.totalTokens
            models[model, default: 0] += e.totalTokens
            projects[e.project, default: 0] += e.totalTokens
            perTool[e.tool.name, default: 0] += e.totalTokens
        }

        func sorted(_ all: [String: Int]) -> [Breakdown] {
            all.map { Breakdown(name: $0.key, tokens: $0.value) }.sorted { ($0.tokens, $1.name) > ($1.tokens, $0.name) }
        }
        byModel = sorted(models)
        byProject = sorted(projects)
        byTool = sorted(perTool)
        // The chart stacks a day's models in this order, so each color keeps its place.
        daily = days.sorted { $0.key < $1.key }.flatMap { day, tokens in
            byModel.compactMap { m in tokens[m.name].map { DayBucket(day: day, model: m.name, tokens: $0) } }
        }
    }

    /// Requests that follow each other within ten minutes are one block. Entries are sorted by time.
    static func worked(_ entries: [UsageEntry]) -> [String: [WorkBlock]] {
        var worked: [String: [WorkBlock]] = [:]
        for e in entries {
            if let last = worked[e.project]?.last?.end, e.timestamp.timeIntervalSince(last) < 10 * 60 {
                worked[e.project]![worked[e.project]!.count - 1].end = e.timestamp
            } else {
                worked[e.project, default: []].append(WorkBlock(start: e.timestamp, end: e.timestamp))
            }
        }
        return worked
    }
}

/// A day's tokens of one model.
struct DayBucket: Equatable {
    let day: Date
    let model: String
    let tokens: Int
}

/// The tokens of a project, a model or a tool.
struct Breakdown: Identifiable, Equatable {
    let name: String
    let tokens: Int
    var id: String { name }
}
