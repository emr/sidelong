import Foundation

/// Claude Code sessions: ~/.claude/sessions/<pid>.json (terminal, IDE and desktop app alike) plus the end of each one's
/// transcript, and then what's new in it.
final class ClaudeCodeSource: AgentSessionSource, @unchecked Sendable {
    let tool = AITool.claudeCode
    private struct Known { var stamp: AgentFiles.Stamp, file: GrowingFile, tail: ClaudeCodeTail }

    private let sessionsDir: URL, projectsDir: URL
    private let lock = NSLock()
    private var transcripts: [String: URL] = [:]           // by session id
    private var known: [String: Known] = [:]               // what was read of them
    private var lastGood: [Int32: AgentSession] = [:]      // last readable state per pid (files can be mid-write)

    init(root: URL = AgentFiles.folder("CLAUDE_CONFIG_DIR", ".claude")) {
        (sessionsDir, projectsDir) = (root.appendingPathComponent("sessions"), root.appendingPathComponent("projects"))
    }

    func scan(_ procs: ProcessTable) -> [AgentSession] {
        lock.lock(); defer { lock.unlock() }
        let files = AgentFiles.inside(sessionsDir)
        var out: [AgentSession] = []
        var seen = Set<Int32>()
        for url in files where url.pathExtension == "json" {
            guard let pid = Int32(url.deletingPathExtension().lastPathComponent) else { continue }
            guard let obj = JSONFile.object(url) else {
                if let prev = lastGood[pid], procs.isAlive(pid, startedAt: nil) { out.append(prev); seen.insert(pid) }
                continue
            }
            guard procs.isAlive(pid, startedAt: obj.date("startedAt")) else { continue }   // stale file left by a crashed session
            let session = makeSession(pid: pid, obj, commands: procs.claudeCommands(of: pid))
            lastGood[pid] = session
            seen.insert(pid)
            out.append(session)
        }
        lastGood = lastGood.filter { seen.contains($0.key) }
        let ids = Set(out.compactMap(\.sessionId))
        transcripts = transcripts.filter { ids.contains($0.key) }
        known = known.filter { ids.contains($0.key) }
        return out
    }

    private func makeSession(pid: Int32, _ obj: JSONObject, commands: [AgentSession.Command]) -> AgentSession {
        let cwd = obj.string("cwd") ?? "?"
        let sessionId = obj.string("sessionId")
        let tail = sessionId.flatMap { readTail(sessionId: $0, cwd: cwd, running: commands) } ?? ClaudeCodeTail()
        var commands = commands
        for i in commands.indices { commands[i].description = tail.description(of: commands[i].command) }
        let status = Self.status(obj.string("status"), tempo: obj.string("tempo"), tail, now: Date())
        return AgentSession(
            id: "\(tool.id):\(pid)", tool: tool, pid: pid, sessionId: sessionId,
            bridgeSessionId: obj.string("bridgeSessionId"), cwd: cwd, project: ProjectName.from(cwd: cwd),
            // One that it made up from the folder's says nothing.
            name: obj.string("nameSource") == "derived" ? nil : obj.string("name"), title: tail.named ?? tail.title,
            kind: obj.string("kind"), entrypoint: obj.string("entrypoint"), hostSessionId: obj.string("hostSessionId"), started: obj.date("startedAt"),
            status: status, since: obj.date("statusUpdatedAt") ?? obj.date("updatedAt") ?? obj.date("startedAt"),
            waitingFor: obj.string("waitingFor"), needs: obj.string("needs"),
            pendingTool: status == .waiting ? tail.asks?.summary : tail.pendingTool,
            ask: status == .waiting && ["permission prompt", "input needed", nil].contains(obj.string("waitingFor")) ? tail.asks?.ask : nil,
            background: tail.background, lastEvent: tail.lastEvent,
            lastPrompt: tail.lastPrompt, lastReply: tail.lastReply, lastActivity: tail.lastActivity,
            permissionMode: tail.permissionMode, commands: commands)
    }

    /// `word` is what it says it's doing, `tempo` comes from its own turn classifier (background agents), which knows better. A word that
    /// isn't known here must not pass for the end of the work: then the transcript tells.
    static func status(_ word: String?, tempo: String?, _ tail: ClaudeCodeTail, now: Date) -> AgentSession.Status {
        let quiet = now.timeIntervalSince(tail.lastActivity ?? .distantPast)
        let isAtWork = switch tail.lastEvent {
        case .prompt, .thinking, .tool, .toolResult: quiet < 10 * 60
        case .text: quiet < 60
        case .turnEnd, .failed, .limited, .interrupted, nil: false
        }
        let status = word.flatMap(AgentSession.Status.init(rawValue:)) ?? (isAtWork ? .busy : .idle)
        return status == .idle && tempo == "blocked" ? .waiting : status
    }

    // MARK: Transcript

    private func transcriptURL(sessionId: String, cwd: String) -> URL? {
        if let u = transcripts[sessionId], AgentFiles.exists(u) { return u }
        // Claude Code stores transcripts under the working directory with every other character turned into "-".
        let escaped = String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        var url = projectsDir.appendingPathComponent(escaped).appendingPathComponent(sessionId + ".jsonl")
        if !AgentFiles.exists(url) {
            guard let hit = AgentFiles.inside(projectsDir).map({ $0.appendingPathComponent(sessionId + ".jsonl") }).first(where: AgentFiles.exists)
            else { return nil }
            url = hit
        }
        transcripts[sessionId] = url
        return url
    }

    /// What the transcript says, as before while it can't be read.
    private func readTail(sessionId: String, cwd: String, running: [AgentSession.Command]) -> ClaudeCodeTail? {
        guard let url = transcriptURL(sessionId: sessionId, cwd: cwd) else { return nil }
        let stamp = AgentFiles.Stamp([url]), before = known[sessionId]
        if let before, before.stamp == stamp { return before.tail }
        var now: Known
        if var more = before, let new = more.file.more(of: url) {
            more.tail.read(new)
            now = more
        } else if let (tail, file) = Self.end(of: url) {
            now = Known(stamp: stamp, file: file, tail: tail)
            if let before { now.tail.keep(before.tail) }
        } else { return before?.tail }
        now.stamp = stamp
        now.tail.forgetCommands(but: Set(running.map(\.command)))
        known[sessionId] = now
        return now.tail
    }

    /// The end of a transcript, as far back as it takes to find a message, up to about 8 MB: one with a picture is long. Nil when it can't be read.
    static func end(of url: URL) -> (tail: ClaudeCodeTail, file: GrowingFile)? {
        var window = 128 << 10
        while true {
            guard let end = JSONFile.ends(url, head: 0, tail: window) else { return nil }
            let tail = ClaudeCodeTail(end.tail)
            if tail.lastEvent != nil || end.from == 0 || window >= 8 << 20 { return (tail, GrowingFile(after: end.tail, from: end.from)) }
            window *= 4
        }
    }
}

/// What the end of a Claude Code transcript says: the last event, the tool calls still running, and the latest title, prompt and reply.
struct ClaudeCodeTail {
    /// `named` is what the user called it.
    private(set) var title: String?, named: String?, lastPrompt: String?, permissionMode: String?, background: String?
    private(set) var lastEvent: AgentSession.LastEvent?, lastReply: String?, lastActivity: Date?
    /// Tool calls that haven't returned.
    private var pending: [(id: String, name: String, summary: String, ask: AgentAsk?)] = []
    /// What the agent said its shell commands do, the latest last.
    private var commands: [(command: String, description: String)] = []

    init() {}
    init(_ lines: Data) { read(lines) }

    var pendingTool: String? { pending.last?.summary }
    /// What it wants to do, if it waits for the user. It asks about one after the other. Subagents run without asking, for as long as the
    /// others wait.
    var asks: (summary: String, ask: AgentAsk?)? {
        (pending.first { !["Agent", "Task"].contains($0.name) } ?? pending.first).map { ($0.summary, $0.ask) }
    }

    func description(of command: String) -> String? { commands.last { $0.command == command }?.description }

    /// Those that no longer run are only of use while they may go on.
    mutating func forgetCommands(but running: Set<String>) {
        guard commands.count > 50 else { return }
        commands = commands.dropLast(50).filter { running.contains($0.command) } + commands.suffix(50)
    }

    /// The title and last prompt are written now and then, and long commands may have been started before the end of another file begins.
    mutating func keep(_ before: ClaudeCodeTail) {
        (title, named) = (title ?? before.title, named ?? before.named)
        (lastPrompt, permissionMode) = (lastPrompt ?? before.lastPrompt, permissionMode ?? before.permissionMode)
        commands = before.commands.filter { description(of: $0.command) == nil } + commands
    }

    /// Goes on with these lines.
    mutating func read(_ lines: Data) {
        JSONFile.lines(lines, containing: ["\"user\"", "\"assistant\"", "\"system\"", "-title\"", "\"last-prompt\"", "\"permission-mode\""]) { add($0) }
    }

    private mutating func add(_ o: JSONObject) {
        switch o.string("type") {
        case "ai-title": title = o.string("aiTitle") ?? title
        case "custom-title": named = o.string("customTitle")
        case "last-prompt": lastPrompt = o.string("lastPrompt").map { AgentText.clean($0) } ?? lastPrompt
        case "permission-mode": permissionMode = o.string("permissionMode") ?? permissionMode
        case "system" where o.string("subtype") == "turn_duration":
            // It doesn't say how the turn ended.
            switch lastEvent { case .failed, .limited, .interrupted: break; default: lastEvent = .turnEnd }
            pending = []
        case "system" where o.string("subtype") == "compact_boundary": lastEvent = .turnEnd; pending = []
        case "user" where o.bool("isSidechain") != true: addUser(o)
        case "assistant" where o.bool("isSidechain") != true: addAssistant(o)
        default: break
        }
    }

    private mutating func addUser(_ o: JSONObject) {
        lastActivity = o.date("timestamp") ?? lastActivity
        permissionMode = o.string("permissionMode") ?? permissionMode
        let message = o.object("message") ?? [:], blocks = message.objects("content")
        for b in blocks where b.string("type") == "tool_result" {
            pending.removeAll { $0.id == b.string("tool_use_id") }
            lastEvent = .toolResult
        }
        // Real prompts only: no meta lines, compaction summaries, command echoes or task notifications.
        let words = (message.string("content").map { [$0] } ?? blocks.compactMap { $0.string("text") }).filter { !$0.hasPrefix("<") }
        guard let first = words.first else { return }
        if first.hasPrefix("[Request interrupted") {
            lastEvent = .interrupted; pending = []
        } else if o.bool("isMeta") != true, o.bool("isCompactSummary") != true {
            lastPrompt = AgentText.clean(words.joined(separator: "\n"))
            lastEvent = .prompt; pending = []
        }
    }

    private mutating func addAssistant(_ o: JSONObject) {
        lastActivity = o.date("timestamp") ?? lastActivity
        for b in o.object("message")?.objects("content") ?? [] {
            switch b.string("type") {
            case "thinking", "redacted_thinking": lastEvent = .thinking
            case "text":
                if let words = AgentText.lastWords(b.string("text")) { lastReply = words; lastEvent = .text }
            case "tool_use":
                let input = b.object("input") ?? [:], name = b.string("name") ?? "tool", summary = AgentText.toolSummary(name, input)
                if let id = b.string("id") { pending.append((id, name, summary, AgentText.ask(name, input))) }
                if input.bool("run_in_background") == true { background = summary }
                if let command = input.string("command").map({ AgentText.clean($0, max: 160) }), let words = input.string("description") {
                    commands.removeAll { $0.command == command }
                    commands.append((command, AgentText.clean(words)))
                }
                lastEvent = .tool
            default: break
            }
        }
        if o.bool("isApiErrorMessage") == true {
            // The service can also ask for a break that has nothing to do with the plan.
            let isLimit = o.string("error") == "rate_limit" && lastReply?.hasPrefix("API Error") != true
            lastEvent = isLimit ? .limited : .failed
        }
    }
}

private extension ProcessTable {
    /// Claude Code runs each Bash tool call as a direct child `zsh -c "source <shell snapshot> … eval '<command>' …"`.
    /// Other children (caffeinate, language servers, MCP servers) aren't commands it was asked to run.
    func claudeCommands(of pid: Int32) -> [AgentSession.Command] {
        children(of: pid).compactMap { p -> AgentSession.Command? in
            guard ["zsh", "bash", "sh"].contains(p.comm), let args = Self.arguments(p.pid),
                  let script = args.last, script.contains("shell-snapshots") else { return nil }
            let cmd = Self.evalCommand(script).map { AgentText.clean($0, max: 160) } ?? "shell command"
            return AgentSession.Command(pid: p.pid, command: cmd, description: nil, started: p.start)
        }
        .sorted { $0.started > $1.started }
    }

    /// The text inside `eval '…'`, with single quotes unescaped.
    static func evalCommand(_ script: String) -> String? {
        guard let r = script.range(of: "eval '") else { return nil }
        var out = "", i = r.upperBound
        while i < script.endIndex {
            if script[i] == "'" {
                // A single quote inside the command is written '"'"' (or '\'').
                if let esc = [#"'"'"'"#, #"'\''"#].first(where: { script[i...].hasPrefix($0) }) {
                    out.append("'"); i = script.index(i, offsetBy: esc.count); continue
                }
                return out
            }
            out.append(script[i]); i = script.index(after: i)
        }
        return out
    }
}
