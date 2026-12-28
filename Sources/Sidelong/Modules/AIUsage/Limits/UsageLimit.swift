import Foundation

/// One limit of a tool's plan: a 5-hour window, a week, a month's requests.
struct UsageLimit: Identifiable, Codable, Equatable, Sendable {
    enum Severity: String, Codable, Sendable { case normal, warning, critical }

    /// Unique within its tool and stable between readings.
    let id: String
    let tool: AITool
    /// Short: "5h", "Week", "Month" or a model's name.
    let label: String
    /// 0–100; nil when unknown.
    var usedPercent: Double?
    var used: Double?
    var limit: Double?
    var windowStart: Date?
    var resetsAt: Date?
    /// As the tool rates it; nil when it doesn't.
    var severity: Severity?
    var updatedAt = Date()
    /// Worked out from local logs instead of reported by the service.
    var isEstimated = false

    /// Ten years: what's further away than that is no time of a plan.
    private static let farthest: TimeInterval = 10 * 365 * 86400

    /// The numbers come from services that promise nothing, and are saved: an absurd one must not break the view.
    func plausible(now: Date) -> UsageLimit {
        func number(_ n: Double?, to most: Double) -> Double? { n.flatMap { $0.isFinite ? min(max($0, 0), most) : nil } }
        func time(_ d: Date?) -> Date? { d.flatMap { abs($0.timeIntervalSince(now)) < Self.farthest ? $0 : nil } }
        var l = self
        l.usedPercent = number(usedPercent, to: 999)
        (l.used, l.limit) = (number(used, to: 1e15), number(limit, to: 1e15))
        (l.windowStart, l.resetsAt) = (time(windowStart), time(resetsAt))
        return l
    }

    /// "5h", "Day", "Week", "Month", "3 days": what a window of this length is called.
    static func label(_ length: TimeInterval) -> String {
        let length = min(max(length, 0), farthest)
        let hours = Int((length / 3600).rounded()), days = Int((length / 86400).rounded())
        switch days {
        case 28...31: return "Month"
        case 7: return "Week"
        case 1 where hours >= 23: return "Day"
        case 2...: return "\(days) days"
        default: return hours < 1 ? "\(Int((length / 60).rounded()))m" : "\(hours)h"
        }
    }
}

extension UsageLimit {
    var key: String { "\(tool.id):\(id)" }
    /// The same limit is news again after each reset, which some tools give a little differently every time. Most are at a full
    /// or half hour, so the hours that are told apart here start at another time.
    var window: String { key + (resetsAt.map { "|\(Int((($0.timeIntervalSince1970 + 1000) / 3600).rounded(.down)))" } ?? "") }
    /// Whether it's for one model only, next to the tool's limits for all of them: then the id has a colon. Gemini's are all for
    /// one model, and have none.
    var isForOneModel: Bool { id.contains(":") }
}

/// A tool's limits, as the dashboard shows them.
struct ToolLimits: Identifiable, Equatable, Sendable {
    let tool: AITool
    var limits: [UsageLimit]
    var plan: String?
    var error: String?
    var id: String { tool.id }
}
