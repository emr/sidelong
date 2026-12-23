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

struct Totals: Equatable {
    var tokens = 0
    var input = 0, output = 0, cacheRead = 0, cacheWrite = 0
    var requests = 0

    mutating func add(_ e: UsageEntry) {
        tokens += e.totalTokens; requests += 1
        input += e.input; output += e.output; cacheRead += e.cacheRead; cacheWrite += e.cacheWrite
    }

    mutating func add(_ t: Totals) {
        tokens += t.tokens; requests += t.requests
        input += t.input; output += t.output; cacheRead += t.cacheRead; cacheWrite += t.cacheWrite
    }
}

struct DayBucket: Identifiable {
    let day: Date
    let model: String
    let tokens: Int
    var id: String { "\(day.timeIntervalSince1970)-\(model)" }
}

struct Breakdown: Identifiable {
    let name: String
    let totals: Totals
    /// Per-model split (for projects and tools).
    var children: [Breakdown] = []
    /// Most recent usage (for projects).
    var lastUsed: Date? = nil
    var id: String { name }
}
