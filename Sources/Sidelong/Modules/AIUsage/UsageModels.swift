import Foundation

/// One request to a model, read from a tool's own logs. Token counts don't overlap: `input` leaves out what was read from
/// or written to the cache, and `output` includes reasoning.
struct UsageEntry: Sendable, Equatable {
    /// The same request can be logged several times; copies share a key.
    let key: String
    let tool: AITool
    let timestamp: Date
    let model: String
    let project: String
    var input = 0
    var cacheWrite = 0
    var cacheRead = 0
    var output = 0

    var totalTokens: Int { input + cacheWrite + cacheRead + output }
}

/// What was used while a limit counted it.
struct Totals: Equatable {
    var tokens = 0
    var requests = 0

    mutating func add(_ e: UsageEntry) { tokens += e.totalTokens; requests += 1 }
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
