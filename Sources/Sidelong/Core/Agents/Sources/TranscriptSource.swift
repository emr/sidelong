import Foundation

/// What a session's own files say about it.
struct Transcript: Equatable, Sendable {
    let id: String
    var cwd: String?
    var title: String?
    var lastPrompt: String?
    var lastReply: String?
    var lastEvent: AgentSession.LastEvent?
    var turnStarted: Date?
    var lastActivity: Date?
    /// Whether the agent is done with the last prompt; nil when the files don't tell.
    var turnOver: Bool?
    /// Tool calls that haven't returned, by call id.
    private(set) var pending: [PendingTool] = []

    struct PendingTool: Equatable, Sendable { let id: String; let summary: String }

    init(id: String) { self.id = id }

    mutating func prompt(_ text: String?, at date: Date?) {
        if let text { lastPrompt = AgentText.clean(text) }
        lastEvent = .prompt; turnOver = false; turnStarted = date; pending = []
        touch(date)
    }

    mutating func reply(_ text: String?, at date: Date?) {
        touch(date)
        // The last paragraph: where a question or the outcome usually is.
        guard let text = text?.components(separatedBy: "\n\n").last(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return }
        lastReply = AgentText.plain(text, max: 300); lastEvent = .text
    }

    mutating func toolStarted(_ id: String?, _ name: String?, _ input: JSONObject, at date: Date?) {
        pending.append(PendingTool(id: id ?? "", summary: Self.summary(name ?? "tool", input)))
        lastEvent = .tool; turnOver = false
        touch(date)
    }

    mutating func toolFinished(_ id: String?, at date: Date?) {
        pending.removeAll { $0.id == id ?? "" }
        lastEvent = .toolResult
        touch(date)
    }

    mutating func endTurn(at date: Date?) {
        lastEvent = .turnEnd; turnOver = true; pending = []
        touch(date)
    }

    mutating func touch(_ date: Date?) { lastActivity = date ?? lastActivity }

    /// "Bash: npm test", "read_file: main.swift". Tools name their commands and arguments differently.
    static func summary(_ name: String, _ input: JSONObject) -> String {
        for key in ["command", "cmd"] {
            if let line = input.string(key) { return AgentText.toolSummary("Bash", ["command": line]) }
            if let words = input[key] as? [String], !words.isEmpty {   // ["bash", "-lc", "npm test"]
                let line = words.count == 3 && words[1].hasPrefix("-") ? words[2] : words.joined(separator: " ")
                return AgentText.toolSummary("Bash", ["command": line])
            }
        }
        for key in ["file_path", "path", "absolute_path", "filePath", "target_file"] {
            if let path = input.string(key) { return "\(name): \(URL(fileURLWithPath: path).lastPathComponent)" }
        }
        return AgentText.toolSummary(name, input)
    }
}

/// Reads one tool's session files. Add one per tool, and list it in `AgentSources.all`.
protocol TranscriptReader: Sendable {
    var tool: AITool { get }
    /// What its command-line program is called.
    var commands: Set<String> { get }
    func files() -> [URL]
    func companions(of file: URL) -> [URL]
    /// The sessions in a file: one, or for a database the latest few. Nil when it can't be read right now.
    func read(_ file: URL) -> [Transcript]?
}

extension TranscriptReader {
    func companions(of file: URL) -> [URL] { [] }
}

/// Sessions of a tool that logs its work but not which sessions are open: a session is, when the tool runs in the folder
/// of one of its latest transcripts. Approvals aren't logged by these tools, so "needs you" can't be told from a tool call
/// that takes long.
final class TranscriptSource: AgentSessionSource, @unchecked Sendable {
    let tool: AITool
    private struct Cached { let stamp: AgentFiles.Stamp; let transcripts: [Transcript] }

    private let reader: any TranscriptReader
    private let lock = NSLock()
    private var recent: [URL] = []
    private var listed = Date.distantPast
    private var cache: [String: Cached] = [:]

    init(_ reader: any TranscriptReader) { self.reader = reader; tool = reader.tool }

    func scan(_ processes: ProcessTable) -> [AgentSession] {
        let running = processes.tools(named: reader.commands)
        guard !running.isEmpty else { return [] }   // costs nothing for tools that aren't in use
        return Self.sessions(tool, transcripts(), running, now: Date())
    }

    /// The latest transcripts, newest first. The folders are listed every 20 s, the files in use looked at every time.
    func transcripts(now: Date = Date()) -> [Transcript] {
        lock.lock(); defer { lock.unlock() }
        if now.timeIntervalSince(listed) > 20 {
            recent = reader.files().map { ($0, stamp($0).modified) }.filter { now.timeIntervalSince($0.1) < 7 * 86400 }
                .sorted { $0.1 > $1.1 }.prefix(20).map(\.0)
            listed = now
        }
        var fresh: [String: Cached] = [:]
        for file in recent {
            let stamp = stamp(file)
            if let hit = cache[file.path], hit.stamp == stamp { fresh[file.path] = hit; continue }
            guard let read = reader.read(file) else { fresh[file.path] = cache[file.path]; continue }
            let transcripts = read.map { t in
                var t = t
                t.lastActivity = t.lastActivity ?? stamp.modified
                return t
            }
            fresh[file.path] = Cached(stamp: stamp, transcripts: transcripts)
        }
        cache = fresh
        return fresh.values.flatMap(\.transcripts).sorted { $0.lastActivity ?? .distantPast > $1.lastActivity ?? .distantPast }
    }

    private func stamp(_ file: URL) -> AgentFiles.Stamp { AgentFiles.Stamp([file] + reader.companions(of: file)) }

    /// Matches transcripts (newest first) with the running processes: each process has one session in its folder, the
    /// latest one it has worked on. Editors and desktop apps run the tool outside any project, for many sessions at once;
    /// then the ones used in the last half hour count.
    static func sessions(_ tool: AITool, _ transcripts: [Transcript], _ running: [ToolProcess], now: Date,
                         home: String = AgentFiles.home.path) -> [AgentSession] {
        var out: [AgentSession] = []
        var left = transcripts.filter { $0.cwd != nil }
        for (cwd, processes) in Dictionary(grouping: running, by: \.cwd).sorted(by: { $0.key < $1.key }) {
            let since = processes.map(\.started).min()!.addingTimeInterval(-5)
            let mine = left.filter { same($0.cwd!, cwd) && $0.lastActivity ?? .distantPast >= since }.prefix(processes.count)
            // With several in one folder there's no telling which process is whose.
            out += mine.map { session(tool, $0, pid: processes.count == 1 ? processes[0].pid : nil, now: now) }
            left.removeAll { t in mine.contains { $0.id == t.id } }
        }
        let outside = running.filter { $0.cwd == "/" || $0.cwd == home }
        if !outside.isEmpty {
            out += left.filter { now.timeIntervalSince($0.lastActivity ?? .distantPast) < 30 * 60 }
                .map { session(tool, $0, pid: outside.count == 1 ? outside[0].pid : nil, now: now) }
        }
        return out
    }

    /// /tmp and /var are links to /private/tmp and /private/var; tools log either.
    private static func same(_ a: String, _ b: String) -> Bool {
        func plain(_ p: String) -> Substring { p.hasPrefix("/private/") ? p.dropFirst("/private".count) : p[...] }
        return plain(a) == plain(b)
    }

    private static func session(_ tool: AITool, _ t: Transcript, pid: Int32?, now: Date) -> AgentSession {
        let quiet = now.timeIntervalSince(t.lastActivity ?? .distantPast)
        let busy = switch t.turnOver {
        case true?: false
        // Still going, unless it was stopped without a note: an agent rarely says nothing for ten minutes.
        case false?: !t.pending.isEmpty || quiet < 10 * 60
        case nil: !t.pending.isEmpty || quiet < 60
        }
        return AgentSession(id: "\(tool.id):\(t.id)", tool: tool, pid: pid, sessionId: t.id, cwd: t.cwd ?? "?",
                            project: ProjectName.from(cwd: t.cwd ?? "?"), title: t.title, status: busy ? .busy : .idle,
                            since: busy ? t.turnStarted ?? t.lastActivity : t.lastActivity,
                            pendingTool: busy ? t.pending.last?.summary : nil, lastEvent: t.lastEvent,
                            lastPrompt: t.lastPrompt, lastReply: t.lastReply, lastActivity: t.lastActivity)
    }
}
