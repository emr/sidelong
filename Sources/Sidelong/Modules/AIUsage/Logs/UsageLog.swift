import Foundation

/// Reads the token usage one tool logs on this Mac. Add one per tool, and list it in `UsageLogs.all`.
protocol UsageLog: Sendable {
    var tool: AITool { get }
    /// The files usage is in. Empty when the tool isn't installed.
    func files() -> [URL]
    /// Files that are read along with `file`: it's read again when one of them changes.
    func companions(of file: URL) -> [URL]
    /// Nil when the file can't be read right now, e.g. a locked database: what was read before then stays.
    func parse(_ file: URL) -> [UsageEntry]?
    /// Can leave out what's older than `start`, where that saves work.
    func parse(_ file: URL, since start: Date) -> [UsageEntry]?
}

/// A log whose files only grow, by lines that stand for themselves. Then only the new ones are read.
protocol GrowingUsageLog: UsageLog {
    func parse(_ lines: Data, of file: URL) -> [UsageEntry]
}

extension GrowingUsageLog {
    func parse(_ file: URL) -> [UsageEntry]? { (try? Data(contentsOf: file, options: .mappedIfSafe)).map { parse($0, of: file) } }
}

extension UsageLog {
    func companions(of file: URL) -> [URL] { [] }
    func parse(_ file: URL, since start: Date) -> [UsageEntry]? { parse(file) }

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
        GooseLog(), KimiLog(), OpenCodeLog.kilo,
    ]
}

/// Reads every tool's logs, and only what changed since the last time. One reading at a time.
final class UsageScanner: @unchecked Sendable {
    private struct Cached {
        var stamp: AgentFiles.Stamp?, readAt = Date.distantPast, cost: TimeInterval = 0
        var entries: [UsageEntry] = []
        /// Of a log that only grows.
        var place = GrowingFile()
    }

    private let logs: [any UsageLog]
    private var cache: [AITool: [String: Cached]] = [:]
    /// Each tool's requests, oldest first.
    private var results: [AITool: [UsageEntry]] = [:]
    /// Goes up when a reading found something new.
    private(set) var version = 0

    /// How long a file is left alone after a read, as a multiple of the time that read took.
    private let pause: Double

    init(logs: [any UsageLog] = UsageLogs.all, pause: Double = 30) { self.logs = logs; self.pause = pause }

    /// All usage, oldest first.
    var entries: [UsageEntry] { results.values.flatMap { $0 }.sorted { $0.timestamp < $1.timestamp } }

    /// Reads what's new since `start`. With `tools`, the others keep what was read before.
    func read(_ tools: Set<AITool>? = nil, since start: Date = .distantPast) {
        for log in logs where tools?.contains(log.tool) ?? true { read(log, since: start) }
    }

    private func read(_ log: any UsageLog, since start: Date) {
        let files = log.files(), before = cache[log.tool] ?? [:]
        var read = [Cached?](repeating: nil, count: files.count)
        read.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer   // each iteration writes its own element
            DispatchQueue.concurrentPerform(iterations: files.count) { i in
                buffer[i] = self.read(files[i], log, before[files[i].path], since: start)
            }
        }
        var now: [String: Cached] = [:]
        for (file, r) in zip(files, read) { now[file.path] = r }
        cache[log.tool] = now
        guard now.contains(where: { $0.value.entries != before[$0.key]?.entries ?? [] })
                || before.contains(where: { now[$0.key] == nil && !$0.value.entries.isEmpty }) else { return }
        // Keep the most complete copy of a request, and of equal ones the first: streaming, resumed and forked sessions
        // log it again.
        var unique: [UsageEntry] = [], places: [String: Int] = [:]
        for e in read.lazy.compactMap({ $0?.entries }).joined() {
            guard let i = places[e.key] else {
                places[e.key] = unique.count
                unique.append(e)
                continue
            }
            if (e.output, unique[i].timestamp) > (unique[i].output, e.timestamp) { unique[i] = e }
        }
        results[log.tool] = unique.sorted { $0.timestamp < $1.timestamp }
        version += 1
    }

    /// Nil when nothing in it is new enough, or it never could be read.
    private func read(_ file: URL, _ log: any UsageLog, _ before: Cached?, since start: Date) -> Cached? {
        let stamp = AgentFiles.Stamp([file] + log.companions(of: file), justListed: true)
        guard stamp.modified >= start else { return nil }
        let began = Date()
        // A big database that changes all the time isn't worth reading every time: spend at most a few percent on it.
        if let before, before.stamp == stamp || began.timeIntervalSince(before.readAt) < before.cost * pause { return before }
        var new = before ?? Cached()
        if let log = log as? any GrowingUsageLog {
            guard let (lines, isMore) = new.place.read(file) else { return before }
            let entries = log.parse(lines, of: file).filter { $0.timestamp >= start }
            if !isMore { new.entries = entries } else if !entries.isEmpty { new.entries += entries }
        } else {
            guard let entries = log.parse(file, since: start) else { return before }
            new.entries = entries.filter { $0.timestamp >= start }
        }
        let now = Date()
        (new.stamp, new.readAt, new.cost) = (stamp, now, now.timeIntervalSince(began))
        return new
    }
}
