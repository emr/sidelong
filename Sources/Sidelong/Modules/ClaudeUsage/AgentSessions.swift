import Foundation
import Darwin

/// One running Claude Code session (an "agent"), from ~/.claude/sessions/<pid>.json plus the tail of its transcript.
struct AgentSession: Identifiable, Equatable, Sendable {
    /// Claude Code's own session status.
    enum Status: String, Sendable {
        /// Blocked on the user: a permission prompt, a question, a dialog.
        case waiting
        /// A turn is running, or work it delegated (subagents, background tasks) is.
        case busy
        /// The turn is over but a background shell command (a dev server, a watcher) is still running.
        case shell
        /// Done; waiting for the next prompt.
        case idle

        /// Sort order: what needs attention first.
        var rank: Int {
            switch self { case .waiting: 0; case .busy: 1; case .shell: 2; case .idle: 3 }
        }
    }

    /// What the transcript says happened last.
    enum LastEvent: Sendable { case prompt, thinking, text, tool, toolResult, turnEnd }

    /// A shell command the session is running right now (a Bash tool call, foreground or background).
    struct Command: Identifiable, Equatable, Sendable {
        let pid: Int32
        let command: String
        /// The description Claude gave the Bash call, when the transcript still has it.
        var description: String?
        let started: Date
        var id: Int32 { pid }

        /// The description, else the command without leading setup (`source …`, `export …`, `cd …`).
        var display: String { description ?? Self.essential(command) }

        static func essential(_ cmd: String) -> String {
            let parts = cmd.components(separatedBy: " && ")
            let setup = try! NSRegularExpression(pattern: #"^\s*(source|\.|export|cd|set|unset|ulimit)\s|^\s*\w+=\S*\s*$"#)
            let kept = parts.drop { setup.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
            return kept.isEmpty ? cmd : kept.joined(separator: " && ")
        }
    }

    let pid: Int32
    let sessionId: String?
    let cwd: String
    let project: String
    /// Claude Code's session name (derived from the folder unless the user or Claude named it).
    let name: String?
    /// The title Claude generated for the conversation.
    let title: String?
    let kind: String?
    let status: Status
    /// When `status` last changed.
    let since: Date?
    /// For `.waiting`: what kind of answer it needs ("permission prompt", "input needed", …).
    let waitingFor: String?
    /// A short description of what it needs from you, when Claude Code gives one.
    let needs: String?
    /// The tool call that hasn't returned yet, e.g. "Bash: Build the app".
    let pendingTool: String?
    /// The most recent command started in the background.
    let background: String?
    let lastEvent: LastEvent?
    let lastPrompt: String?
    let lastReply: String?
    let lastActivity: Date?
    let permissionMode: String?
    /// Shell commands running now, newest first.
    let commands: [Command]

    /// Idle sessions that finished within this long stay in the main list ("Done"), above the folded idle ones.
    static let recentlyDoneWindow: TimeInterval = 30 * 60

    var id: Int32 { pid }
    /// Running or needing you (not idle): these highlight their project.
    var isActive: Bool { status != .idle }
}

enum ProjectName {
    /// The project a working directory belongs to: its folder name. Agents in isolated worktrees
    /// (<project>/.claude/worktrees/agent-…) count under <project>.
    static func from(cwd: String) -> String {
        let path = cwd.components(separatedBy: "/.claude/worktrees/").first ?? cwd
        return URL(fileURLWithPath: path).lastPathComponent
    }
}

/// Reads session files and transcript tails. Transcripts are only re-read when their size or date changes.
final class AgentScanner: @unchecked Sendable {
    private struct Tail {
        var title: String?, lastPrompt: String?, permissionMode: String?
        var pendingTool: String?, background: String?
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

    init(projectsDir: URL) { self.projectsDir = projectsDir }

    func scan() -> [AgentSession] {
        lock.lock(); defer { lock.unlock() }
        let procs = ProcessTable()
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
            let session = makeSession(pid: pid, obj, commands: procs.commands(of: pid))
            lastGood[pid] = session
            seen.insert(pid)
            out.append(session)
        }
        lastGood = lastGood.filter { seen.contains($0.key) }
        return out.sorted {
            if $0.status.rank != $1.status.rank { return $0.status.rank < $1.status.rank }
            return ($0.since ?? .distantPast) > ($1.since ?? .distantPast)
        }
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
            pid: pid, sessionId: sessionId, cwd: cwd, project: ProjectName.from(cwd: cwd),
            name: str("name"), title: tail.title, kind: str("kind"),
            status: status, since: date("statusUpdatedAt") ?? date("updatedAt") ?? date("startedAt"),
            waitingFor: str("waitingFor"), needs: str("needs"),
            pendingTool: tail.pendingTool, background: tail.background, lastEvent: tail.lastEvent,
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

    private static func parse(_ data: Data, partialFirstLine: Bool) -> Tail {
        var t = Tail()
        var pending: [(id: String, summary: String)] = []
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
                case "turn_duration", "compact_boundary":
                    t.lastEvent = .turnEnd; pending.removeAll()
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
                            if s.hasPrefix("[Request interrupted") { t.lastEvent = .turnEnd; pending.removeAll() }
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
                            let summary = AgentText.toolSummary(b["name"] as? String ?? "tool", input)
                            if let id = b["id"] as? String { pending.append((id, summary)) }
                            if input["run_in_background"] as? Bool == true { t.background = summary }
                            if let cmd = input["command"] as? String, let d = input["description"] as? String, !d.isEmpty {
                                t.bashDescriptions[AgentText.clean(cmd, max: 160)] = AgentText.clean(d)
                            }
                            t.lastEvent = .tool
                        default: break
                        }
                    }
                }
            default: break
            }
        }
        t.pendingTool = pending.last?.summary
        return t
    }
}

/// A snapshot of this user's processes (one sysctl call), to check session pids and find the shell commands they run.
struct ProcessTable {
    private struct Proc { let pid: Int32; let ppid: Int32; let start: Date; let comm: String }
    private var byPid: [Int32: Proc] = [:]
    private var children: [Int32: [Proc]] = [:]

    init() {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return }
        size += size / 8   // room for processes started since
        var buf = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard sysctl(&mib, 4, &buf, &size, nil, 0) == 0 else { return }
        for k in buf.prefix(size / MemoryLayout<kinfo_proc>.stride) {
            let tv = k.kp_proc.p_starttime
            let comm = withUnsafeBytes(of: k.kp_proc.p_comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            let p = Proc(pid: k.kp_proc.p_pid, ppid: k.kp_eproc.e_ppid,
                         start: Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1e6),
                         comm: comm)
            byPid[p.pid] = p
            children[p.ppid, default: []].append(p)
        }
    }

    /// The process exists and (when known) started no later than the session did, so a reused pid doesn't count.
    func isAlive(_ pid: Int32, startedAt: Date?) -> Bool {
        guard let p = byPid[pid] else { return false }
        guard let startedAt else { return true }
        return p.start <= startedAt.addingTimeInterval(5)
    }

    /// Claude Code runs each Bash tool call as a direct child `zsh -c "source <shell snapshot> … eval '<command>' …"`.
    /// Other children (caffeinate, language servers, MCP servers) aren't commands it was asked to run.
    func commands(of pid: Int32) -> [AgentSession.Command] {
        (children[pid] ?? []).compactMap { p -> AgentSession.Command? in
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

    /// A process's arguments (KERN_PROCARGS2: argc, exec path, padding, then argv).
    static func arguments(_ pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = MemoryLayout<Int32>.size
        while i < size, buf[i] != 0 { i += 1 }   // exec path
        while i < size, buf[i] == 0 { i += 1 }   // padding
        var args: [String] = []
        while args.count < argc, i < size {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }
}
