import Foundation

/// Reads the token usage one tool logs on this Mac. Add one per tool, and list it in `UsageLogs.all`.
protocol UsageLog: Sendable {
    var tool: AITool { get }
    /// The files usage is in. Empty when the tool isn't installed.
    func files() -> [URL]
    /// Files that are read along with `file`: it's read again when one of them changes.
    func companions(of file: URL) -> [URL]
    func parse(_ file: URL) -> [UsageEntry]
    /// Joins the files' entries, for tools that log a request in more than one place under different keys.
    func combine(_ entries: [UsageEntry]) -> [UsageEntry]
}

extension UsageLog {
    func companions(of file: URL) -> [URL] { [] }
    func combine(_ entries: [UsageEntry]) -> [UsageEntry] { entries }

    /// An entry, or nil when it has no date or no tokens.
    func entry(_ key: String, at date: Date?, model: String?, cwd: String?, project: String? = nil,
               input: Int, cacheWrite: Int = 0, cacheRead: Int = 0, output: Int) -> UsageEntry? {
        guard let date, input + cacheWrite + cacheRead + output > 0 else { return nil }
        return UsageEntry(key: "\(tool.id):\(key)", tool: tool, timestamp: date, model: model ?? "unknown",
                          project: cwd.map(ProjectName.from(cwd:)) ?? project ?? tool.name,
                          input: input, cacheWrite: cacheWrite, cacheRead: cacheRead, output: output)
    }
}

enum UsageLogs {
    static let all: [any UsageLog] = [
        ClaudeCodeLog(), CodexLog(), GeminiLog(), CopilotLog(), OpenCodeLog(), GrokLog(), QwenLog(), AmpLog(), DroidLog(),
        GooseLog(), KimiLog(),
    ]
}

/// Reads every tool's logs, and only the files that changed since the last time.
final class UsageScanner: @unchecked Sendable {
    private struct Cached { let stamp: AgentFiles.Stamp; let readAt: Date; let cost: TimeInterval; let entries: [UsageEntry] }

    private let logs: [any UsageLog]
    private let lock = NSLock()
    private var cache: [String: Cached] = [:]
    private var results: [AITool: [UsageEntry]] = [:]

    init(logs: [any UsageLog] = UsageLogs.all) { self.logs = logs }

    /// All usage, oldest first. With `tools`, the others keep what was read before.
    func scan(_ tools: Set<AITool>? = nil) -> [UsageEntry] {
        for log in logs where tools?.contains(log.tool) ?? true { results[log.tool] = read(log) }
        return results.values.flatMap { $0 }.sorted { $0.timestamp < $1.timestamp }
    }

    private func read(_ log: any UsageLog) -> [UsageEntry] {
        let files = log.files()
        var perFile = [[UsageEntry]](repeating: [], count: files.count)
        perFile.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer   // each iteration writes its own element
            DispatchQueue.concurrentPerform(iterations: files.count) { i in
                buffer[i] = entries(files[i], log)
            }
        }
        // Keep the most complete copy of a request: streaming and resumed sessions log it again.
        var unique: [String: UsageEntry] = [:]
        for e in log.combine(perFile.flatMap { $0 }) {
            if let other = unique[e.key], other.output >= e.output { continue }
            unique[e.key] = e
        }
        return Array(unique.values)
    }

    private func entries(_ file: URL, _ log: any UsageLog) -> [UsageEntry] {
        let stamp = AgentFiles.Stamp([file] + log.companions(of: file))
        lock.lock(); let hit = cache[file.path]; lock.unlock()
        let start = Date()
        // A big database that changes all the time isn't worth reading every time: spend at most a few percent on it.
        if let hit, hit.stamp == stamp || start.timeIntervalSince(hit.readAt) < hit.cost * 30 { return hit.entries }
        let entries = log.parse(file)
        let now = Date()
        lock.lock()
        cache[file.path] = Cached(stamp: stamp, readAt: now, cost: now.timeIntervalSince(start), entries: entries)
        lock.unlock()
        return entries
    }
}
