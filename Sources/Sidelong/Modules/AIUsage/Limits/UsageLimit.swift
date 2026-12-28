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
    /// What `used` and `limit` count, e.g. "requests".
    var unit: String?
    var windowStart: Date?
    var resetsAt: Date?
    /// As the tool rates it; nil when it doesn't.
    var severity: Severity?
    var updatedAt = Date()
    /// Worked out from local logs instead of reported by the service.
    var isEstimated = false

    /// "5h", "Day", "Week", "Month", "3 days": what a window of this length is called.
    static func label(_ length: TimeInterval) -> String {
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
