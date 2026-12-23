import Foundation

struct UsageEntry: Sendable {
    let key: String
    let timestamp: Date
    let model: String
    let project: String
    let input: Int
    let cacheWrite5m: Int
    let cacheWrite1h: Int
    let cacheRead: Int
    let output: Int
    let webSearches: Int
    let fast: Bool
    let usOnly: Bool

    var promptTokens: Int { input + cacheWrite5m + cacheWrite1h + cacheRead }
    var totalTokens: Int { promptTokens + output }
}

enum ModelName {
    /// "claude-opus-5-5" -> "Opus 5.5"
    static func display(_ model: String) -> String {
        let s = model.replacingOccurrences(of: "claude-", with: "")
        let parts = s.split(separator: "-")
        guard let fam = parts.first else { return model }
        let ver = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) && $0.count <= 2 }.joined(separator: ".")
        return fam.prefix(1).uppercased() + fam.dropFirst() + (ver.isEmpty ? "" : " " + ver)
    }
}

struct Totals {
    var tokens = 0
    var input = 0, output = 0, cacheRead = 0, cacheWrite = 0
    var requests = 0

    mutating func add(_ e: UsageEntry) {
        tokens += e.totalTokens; requests += 1
        input += e.input; output += e.output; cacheRead += e.cacheRead
        cacheWrite += e.cacheWrite5m + e.cacheWrite1h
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
    /// Per-model split (for projects).
    var children: [Breakdown] = []
    /// Most recent usage (for projects).
    var lastUsed: Date? = nil
    var id: String { name }
}

/// A 5-hour usage block, like Claude subscription rate-limit windows:
/// starts at the hour of the first message after a gap, lasts 5 hours.
struct Block {
    let start: Date
    let end: Date
    let totals: Totals
}
