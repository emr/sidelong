import Foundation

/// Tokens, added up from the requests in the logs and what the services tell beyond them. The week is the last 7 days and the month
/// the last 30, today included: the tools' own reset at different times.
struct UsageTotals: Equatable {
    /// How far back the month, `daily` and the lists go.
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

    init(_ entries: [UsageEntry], beyond: [DayUsage] = [], now: Date, in calendar: Calendar = .current) {
        let startToday = calendar.startOfDay(for: now)
        func daysAgo(_ n: Int) -> Date { calendar.startOfDay(for: calendar.date(byAdding: .day, value: -n, to: startToday)!) }
        let startWeek = daysAgo(6), startMonth = daysAgo(Self.days - 1)

        var days: [Date: [String: Int]] = [:], names: [String: String] = [:]
        var models: [String: Int] = [:], projects: [String: Int] = [:], perTool: [String: Int] = [:]
        /// `day` is when it began.
        func count(_ tokens: Int, on day: Date, _ id: String, _ project: String, _ tool: AITool) {
            month += tokens
            if day >= startWeek { week += tokens }
            if day >= startToday { today += tokens }
            let model: String
            if let known = names[id] { model = known } else {
                model = ModelName.display(id)
                names[id] = model
            }
            days[day, default: [:]][model, default: 0] += tokens
            models[model, default: 0] += tokens
            projects[project, default: 0] += tokens
            perTool[tool.name, default: 0] += tokens
        }
        // Most requests are on the day of the one before, and the calendar is slow.
        var day = DateInterval(start: .distantPast, duration: 0)
        for e in entries where e.timestamp >= startMonth {
            if e.timestamp < day.start || e.timestamp >= day.end {
                let start = calendar.startOfDay(for: e.timestamp)
                day = DateInterval(start: start, end: calendar.date(byAdding: .day, value: 1, to: start) ?? start)
            }
            count(e.totalTokens, on: day.start, e.model, e.project, e.tool)
        }
        // For a service it can be tomorrow already.
        let last = Day(of: now, in: calendar.timeZone)
        for d in beyond where d.day > last - Self.days {
            count(d.tokens, on: min(d.day, last).start(in: calendar), d.model ?? d.tool.shortName, d.project ?? d.tool.name, d.tool)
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

    /// When someone worked in each project. Requests that follow each other within ten minutes are one block. Entries are sorted by
    /// time.
    static func worked(_ entries: ArraySlice<UsageEntry>) -> [String: [WorkBlock]] {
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

/// One tool's requests by time, so that what was used since any time is found without adding up all of them again.
struct ToolUsage: Equatable {
    let tool: AITool
    private(set) var times: [Date] = []
    /// The tokens of all requests up to each.
    private var sums: [Int] = []

    init(_ tool: AITool) { self.tool = tool }

    /// Requests come in the order of their time.
    mutating func add(_ e: UsageEntry) {
        times.append(e.timestamp)
        sums.append((sums.last ?? 0) + e.totalTokens)
    }

    func since(_ start: Date) -> LimitUsage {
        var (first, end) = (0, times.count)
        while first < end {
            let middle = (first + end) / 2
            if times[middle] < start { first = middle + 1 } else { end = middle }
        }
        return LimitUsage(tokens: (sums.last ?? 0) - (first > 0 ? sums[first - 1] : 0), requests: times.count - first)
    }
}

/// What the store has to know of the requests in the logs, and of what the services told. It's made off the main actor, because
/// there can be hundreds of thousands.
struct UsageSummary {
    /// What it was made from. As long as that's the same, so is the summary.
    struct Basis: Equatable {
        /// The scanner's.
        var version = 0
        /// Ids of the tools the user turned off, which are left out.
        var hidden: Set<String> = []
        var day = Date.distantPast
        /// What the services told.
        var accounts: [AccountReading] = []
    }

    var basis = Basis()
    var totals = UsageTotals()
    /// When someone worked in each project in the last week.
    var worked: [String: [WorkBlock]] = [:]
    /// What the logs here tell of each tool, the one used last first.
    var tools: [ToolUsage] = []
    /// The tools that were used where there's no log of it here, also those the user turned off.
    var toolsBeyond: Set<AITool> = []

    init() {}

    /// Entries are sorted by time.
    init(_ entries: [UsageEntry], _ basis: Basis, now: Date, in calendar: Calendar = .current) {
        self.basis = basis
        let counted = basis.hidden.isEmpty ? entries : entries.filter { !basis.hidden.contains($0.tool.id) }
        let beyond = AccountReading.beyond(counted, basis.accounts)
        toolsBeyond = Set(beyond.map(\.tool))
        totals = UsageTotals(counted, beyond: beyond.filter { !basis.hidden.contains($0.tool.id) }, now: now, in: calendar)
        let lastWeek = now.addingTimeInterval(-7 * 24 * 3600)
        worked = UsageTotals.worked(counted.suffix(from: counted.firstIndex { $0.timestamp > lastWeek } ?? counted.endIndex))
        var perTool: [String: ToolUsage] = [:]
        for e in counted { perTool[e.tool.id, default: ToolUsage(e.tool)].add(e) }
        tools = perTool.values.sorted { ($0.times.last ?? .distantPast, $1.tool.id) > ($1.times.last ?? .distantPast, $0.tool.id) }
    }
}
