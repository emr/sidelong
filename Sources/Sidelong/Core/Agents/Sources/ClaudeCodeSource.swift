import Foundation

/// Claude Code sessions: ~/.claude/sessions/<pid>.json (terminal, IDE and desktop app alike) plus the tail of each
/// one's transcript. Transcripts are only re-read when their size or date changes.
final class ClaudeCodeSource: AgentSessionSource, @unchecked Sendable {
    let tool = AITool.claudeCode
    struct Tail {
        var title: String?, lastPrompt: String?, permissionMode: String?
        var pendingTool: String?, background: String?
        /// What it wants to do, if it waits for the user.
        var asks: (summary: String, ask: AgentAsk?)?
        var lastEvent: AgentSession.LastEvent?, lastReply: String?, lastActivity: Date?
        /// Bash descriptions by command, to label running processes.
        var bashDescriptions: [String: String] = [:]
    }
    private struct CachedTail { let mtime: Date; let size: Int; let tail: Tail }

    private let sessionsDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")
    private let projectsDir: URL
    private let lock = NSLock()
    private var tails: [String: CachedTail] = [:]          // by transcript path
    private var transcriptPaths: [String: URL] = [:]       // by session id
    private var lastGood: [Int32: AgentSession] = [:]      // last readable state per pid (files can be mid-write)

    init(projectsDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")) {
        self.projectsDir = projectsDir
    }

    func scan(_ procs: ProcessTable) -> [AgentSession] {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil)) ?? []
        var out: [AgentSession] = []
        var seen = Set<Int32>()
        for url in files where url.pathExtension == "json" {
            guard let pid = Int32(url.deletingPathExtension().lastPathComponent) else { continue }
            let obj = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            guard let obj else {
                if let prev = lastGood[pid], procs.isAlive(pid, startedAt: nil) { out.append(prev); seen.insert(pid) }
                continue
            }
            let startedAt = (obj["startedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
            guard procs.isAlive(pid, startedAt: startedAt) else { continue }   // stale file left by a crashed session
            let session = makeSession(pid: pid, obj, commands: procs.claudeCommands(of: pid))
            lastGood[pid] = session
            seen.insert(pid)
            out.append(session)
        }
        lastGood = lastGood.filter { seen.contains($0.key) }
        return out
    }

    private func makeSession(pid: Int32, _ obj: [String: Any], commands: [AgentSession.Command]) -> AgentSession {
        func str(_ k: String) -> String? { (obj[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        func date(_ k: String) -> Date? { (obj[k] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } }
        let cwd = str("cwd") ?? "?"
        let sessionId = str("sessionId")
        let tail = sessionId.flatMap { readTail(sessionId: $0, cwd: cwd) } ?? Tail()
        var commands = commands
        for i in commands.indices { commands[i].description = tail.bashDescriptions[commands[i].command] }
        // The tempo/needs fields come from Claude Code's own turn classifier (background agents); prefer them.
        let rawStatus = str("status").flatMap(AgentSession.Status.init(rawValue:)) ?? .idle
        let status: AgentSession.Status = str("tempo") == "blocked" && rawStatus == .idle ? .waiting : rawStatus
        return AgentSession(
            id: "\(tool.id):\(pid)", tool: tool, pid: pid, sessionId: sessionId,
            bridgeSessionId: str("bridgeSessionId"), cwd: cwd, project: ProjectName.from(cwd: cwd),
            name: str("name"), title: tail.title, kind: str("kind"), entrypoint: str("entrypoint"),
            hostSessionId: str("hostSessionId"), started: date("startedAt"),
            status: status, since: date("statusUpdatedAt") ?? date("updatedAt") ?? date("startedAt"),
            waitingFor: str("waitingFor"), needs: str("needs"),
            pendingTool: status == .waiting ? tail.asks?.summary : tail.pendingTool,
            ask: status == .waiting && ["permission prompt", "input needed", nil].contains(str("waitingFor")) ? tail.asks?.ask : nil, background: tail.background, lastEvent: tail.lastEvent,
            lastPrompt: tail.lastPrompt, lastReply: tail.lastReply, lastActivity: tail.lastActivity,
            permissionMode: tail.permissionMode, commands: commands)
    }

    // MARK: Transcript

    private func transcriptURL(sessionId: String, cwd: String) -> URL? {
        if let u = transcriptPaths[sessionId], FileManager.default.fileExists(atPath: u.path) { return u }
        // Claude Code stores transcripts under the working directory with every other character turned into "-".
        let escaped = String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        var url = projectsDir.appendingPathComponent(escaped).appendingPathComponent(sessionId + ".jsonl")
        if !FileManager.default.fileExists(atPath: url.path) {
            let dirs = (try? FileManager.default.contentsOfDirectory(at: projectsDir, includingPropertiesForKeys: nil)) ?? []
            guard let hit = dirs.map({ $0.appendingPathComponent(sessionId + ".jsonl") })
                .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
            url = hit
        }
        transcriptPaths[sessionId] = url
        return url
    }

    private func readTail(sessionId: String, cwd: String) -> Tail? {
        guard let url = transcriptURL(sessionId: sessionId, cwd: cwd),
              let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
        let mtime = v.contentModificationDate ?? .distantPast, size = v.fileSize ?? 0
        let prev = tails[url.path]
        if let prev, prev.mtime == mtime, prev.size == size { return prev.tail }
        var tail = Self.parseTail(url, size: size)
        // The title and last prompt are written now and then; keep the last ones seen if they fell out of the tail.
        if tail.title == nil { tail.title = prev?.tail.title }
        if tail.lastPrompt == nil { tail.lastPrompt = prev?.tail.lastPrompt }
        if tail.permissionMode == nil { tail.permissionMode = prev?.tail.permissionMode }
        // Long-running commands may have been started before the tail; keep descriptions seen earlier.
        tail.bashDescriptions.merge(prev?.tail.bashDescriptions ?? [:]) { new, _ in new }
        tails[url.path] = CachedTail(mtime: mtime, size: size, tail: tail)
        return tail
    }

    /// Reads the end of a transcript (growing the window until it holds a message, up to 2 MB) and works out
    /// the last event, the tool call still running, and the latest title/prompt/reply.
    private static func parseTail(_ url: URL, size: Int) -> Tail {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return Tail() }
        defer { try? fh.close() }
        var window = 128 * 1024
        while true {
            let offset = max(0, size - window)
            guard (try? fh.seek(toOffset: UInt64(offset))) != nil, let data = try? fh.readToEnd() else { return Tail() }
            let tail = parse(data, partialFirstLine: offset > 0)
            if tail.lastEvent != nil || offset == 0 || window >= 2 * 1024 * 1024 { return tail }
            window *= 4
        }
    }

    private static let skipMarker = Data("\"data-flow-records\"".utf8)

    static func parse(_ data: Data, partialFirstLine: Bool = false) -> Tail {
        var t = Tail()
        var pending: [(id: String, name: String, summary: String, ask: AgentAsk?)] = []
        let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var lineStart = data.startIndex
        if partialFirstLine, let nl = data.firstIndex(of: 0x0A) { lineStart = nl + 1 }
        while lineStart < data.endIndex {
            let lineEnd = data[lineStart...].firstIndex(of: 0x0A) ?? data.endIndex
            let line = data[lineStart..<lineEnd]
            lineStart = lineEnd + 1
            guard !line.isEmpty, line.range(of: skipMarker) == nil,
                  let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let type = o["type"] as? String else { continue }
            switch type {
            case "ai-title": t.title = o["aiTitle"] as? String ?? t.title
            case "last-prompt": t.lastPrompt = (o["lastPrompt"] as? String).map { AgentText.clean($0) } ?? t.lastPrompt
            case "permission-mode": t.permissionMode = o["permissionMode"] as? String ?? t.permissionMode
            case "system":
                switch o["subtype"] as? String {
                case "turn_duration":
                    // It doesn't say how the turn ended.
                    switch t.lastEvent { case .failed, .limited, .interrupted: break; default: t.lastEvent = .turnEnd }
                    pending.removeAll()
                case "compact_boundary": t.lastEvent = .turnEnd; pending.removeAll()
                default: break
                }
            case "user", "assistant":
                if o["isSidechain"] as? Bool == true { continue }
                if let ts = o["timestamp"] as? String, let d = try? iso.parse(ts) { t.lastActivity = d }
                let content = (o["message"] as? [String: Any])?["content"]
                if type == "user" {
                    if let s = content as? String {
                        // Real prompts only; skip meta lines, compaction summaries, command echoes and task notifications.
                        if o["isMeta"] as? Bool != true, o["isCompactSummary"] as? Bool != true, !s.hasPrefix("<") {
                            t.lastEvent = .prompt; pending.removeAll()
                        }
                        continue
                    }
                    for b in content as? [[String: Any]] ?? [] {
                        switch b["type"] as? String {
                        case "tool_result":
                            if let id = b["tool_use_id"] as? String { pending.removeAll { $0.id == id } }
                            t.lastEvent = .toolResult
                        case "text":
                            let s = b["text"] as? String ?? ""
                            if s.hasPrefix("[Request interrupted") { t.lastEvent = .interrupted; pending.removeAll() }
                            else if o["isMeta"] as? Bool != true, !s.hasPrefix("<") { t.lastEvent = .prompt }
                        default: break
                        }
                    }
                } else {
                    for b in content as? [[String: Any]] ?? [] {
                        switch b["type"] as? String {
                        case "thinking", "redacted_thinking": t.lastEvent = .thinking
                        case "text":
                            if let s = b["text"] as? String, !s.isEmpty {
                                // The last paragraph: where a question or the outcome usually is.
                                let para = s.components(separatedBy: "\n\n").last { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                                t.lastReply = AgentText.clean(para ?? s, max: 300); t.lastEvent = .text
                            }
                        case "tool_use":
                            let input = b["input"] as? [String: Any] ?? [:]
                            let name = b["name"] as? String ?? "tool", summary = AgentText.toolSummary(name, input)
                            if let id = b["id"] as? String { pending.append((id, name, summary, AgentText.ask(name, input))) }
                            if input["run_in_background"] as? Bool == true { t.background = summary }
                            if let cmd = input["command"] as? String, let d = input["description"] as? String, !d.isEmpty {
                                t.bashDescriptions[AgentText.clean(cmd, max: 160)] = AgentText.clean(d)
                            }
                            t.lastEvent = .tool
                        default: break
                        }
                    }
                    if o["isApiErrorMessage"] as? Bool == true {
                        // The service can also ask for a break that has nothing to do with the plan.
                        let isLimit = o["error"] as? String == "rate_limit" && t.lastReply?.hasPrefix("API Error") != true
                        t.lastEvent = isLimit ? .limited : .failed
                    }
                }
            default: break
            }
        }
        t.pendingTool = pending.last?.summary
        // It asks about one after the other. Subagents run without asking, for as long as the others wait.
        t.asks = (pending.first { !["Agent", "Task"].contains($0.name) } ?? pending.first).map { ($0.summary, $0.ask) }
        return t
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
