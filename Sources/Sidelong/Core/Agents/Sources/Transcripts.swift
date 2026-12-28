import Foundation

enum AgentSources {
    /// Every tool whose sessions can be read, for `AgentStore`.
    static func all() -> [any AgentSessionSource] {
        let readers: [any TranscriptReader] = [
            CodexTranscripts(), GeminiTranscripts(), CopilotTranscripts(), OpenCodeTranscripts(), OpenCodeTranscripts.kilo, GrokTranscripts(),
            QwenTranscripts(), AmpTranscripts(), DroidTranscripts(), GooseTranscripts(), KimiTranscripts(), ClineTranscripts(),
            PiTranscripts.pi, PiTranscripts.ohMyPi, PiTranscripts.auggie, DevinTranscripts(), VibeTranscripts(),
            CursorTranscripts(), AntigravityTranscripts(),
        ]
        return [ClaudeCodeSource()] + readers.map(TranscriptSource.init)
    }

    /// The names of the AI tools this account has, for the workspace's main Mac. The agent has the same list for the other
    /// systems (agent/internal/sessions/processes.go).
    static func installed() -> [String] {
        let home = AgentFiles.home, apps = home.appendingPathComponent("Library/Application Support")
        let known: [(AITool, URL)] = [
            (.claudeCode, AgentFiles.folder("CLAUDE_CONFIG_DIR", ".claude").appendingPathComponent("projects")),
            (.codex, CodexTranscripts().root), (.gemini, GeminiTranscripts().root), (.copilot, CopilotTranscripts().root),
            (.cursor, apps.appendingPathComponent("Cursor")), (.openCode, OpenCodeTranscripts().root), (.grok, GrokTranscripts().root),
            (.qwen, QwenTranscripts().root), (.amp, AmpTranscripts().root), (.droid, DroidTranscripts().root), (.goose, GooseTranscripts().root),
            (.kimi, KimiTranscripts().root), (.kilo, OpenCodeTranscripts.kilo.root), (.cline, ClineTranscripts().root),
            (.pi, PiTranscripts.pi.root), (.ohMyPi, PiTranscripts.ohMyPi.root), (.auggie, PiTranscripts.auggie.root),
            (.devin, DevinTranscripts().root), (.vibe, VibeTranscripts().root), (.antigravity, AntigravityTranscripts().root),
        ]
        let others = [("Claude Desktop", apps.appendingPathComponent("Claude")), ("Multica", home.appendingPathComponent(".multica")),
                      ("Orca", apps.appendingPathComponent("orca"))]
        return (known.map { ($0.0.name, $0.1) } + others).filter { AgentFiles.exists($0.1) }.map(\.0)
    }
}

/// Gemini CLI: ~/.gemini/tmp/<project>/chats/session-*.jsonl. A message is written again when it changes.
struct GeminiTranscripts: TranscriptReader {
    let tool = AITool.gemini
    let commands: Set<String> = ["gemini"]
    var root = AgentFiles.home.appendingPathComponent(".gemini/tmp")

    func files() -> [URL] {
        AgentFiles.list(root) { $0.pathExtension == "jsonl" && $0.deletingLastPathComponent().lastPathComponent == "chats" }
    }

    func read(_ file: URL) -> [Transcript]? {
        guard let ends = JSONFile.ends(file, head: 64 << 10, tail: 512 << 10) else { return [] }
        var id: String?
        JSONFile.lines(ends.head, containing: ["\"sessionId\""]) { id = id ?? $0.string("sessionId") }
        var t = Transcript(id: id ?? file.lastPathComponent)
        t.cwd = Self.cwd(file)
        JSONFile.lines(ends.tail) { o in
            let at = o.date("timestamp")
            switch o.string("type") {
            case "user": t.prompt(text(o["content"]), at: at)
            case "gemini":
                t.reply(text(o["content"]), at: at)
                let calls = o.objects("toolCalls")
                for call in calls {
                    t.toolFinished(call.string("id"), at: at)
                    if !["success", "error", "cancelled"].contains(call.string("status") ?? "") {
                        t.toolStarted(call.string("id"), call.string("name"), call.object("args") ?? [:], at: at)
                    }
                }
                // An answer without tool calls is the last one.
                if calls.isEmpty, text(o["content"]) != nil { t.endTurn(at: at) }
            default: break
            }
        }
        return [t]
    }

    /// The project's folder, which Gemini CLI writes next to its chats.
    static func cwd(_ file: URL) -> String? {
        var folder = file.deletingLastPathComponent()
        while folder.lastPathComponent != "chats", folder.pathComponents.count > 2 { folder.deleteLastPathComponent() }
        let root = folder.deletingLastPathComponent().appendingPathComponent(".project_root")
        let path = (try? String(contentsOf: root, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Qwen Code: ~/.qwen/projects/<escaped folder>/chats/*.jsonl.
struct QwenTranscripts: TranscriptReader {
    let tool = AITool.qwen
    let commands: Set<String> = ["qwen", "qwen-code"]
    var root = AgentFiles.home.appendingPathComponent(".qwen/projects")

    func files() -> [URL] { AgentFiles.list(root) { $0.pathExtension == "jsonl" && $0.pathComponents.contains("chats") } }

    func read(_ file: URL) -> [Transcript]? {
        guard let ends = JSONFile.ends(file, head: 0, tail: 512 << 10) else { return [] }
        var t = Transcript(id: file.deletingPathExtension().lastPathComponent)
        JSONFile.lines(ends.tail) { o in
            t.cwd = o.string("cwd") ?? t.cwd
            let at = o.date("timestamp"), parts = o.object("message")?.objects("parts") ?? []
            let words = parts.filter { $0.bool("thought") != true }.compactMap { $0.string("text") }.joined()
            switch o.string("type") {
            case "user" where !words.isEmpty: t.prompt(words, at: at)
            case "tool_result": for p in parts { t.toolFinished(p.object("functionResponse")?.string("id"), at: at) }
            case "assistant":
                t.reply(words, at: at)
                let calls = parts.compactMap { $0.object("functionCall") }
                for call in calls { t.toolStarted(call.string("id"), call.string("name"), call.object("args") ?? [:], at: at) }
                if calls.isEmpty, !words.isEmpty { t.endTurn(at: at) }
            default: break
            }
        }
        return [t]
    }
}

/// Grok Build: ~/.grok/sessions/<escaped folder>/<session>/updates.jsonl, events.jsonl for the approvals, and summary.json.
/// ~/.grok/active_sessions.json has those open in terminals with their processes. Version 2 has its sessions in ~/.grok/agent-host.
struct GrokTranscripts: TranscriptReader {
    let tool = AITool.grok
    let commands: Set<String> = ["grok"]
    /// An editor's `grok agent stdio` has all of its threads. `grok agent leader` runs those of the terminals.
    let servers: Set<String> = ["agent"]
    let tellsProcess = true
    var root = AgentFiles.folder("GROK_HOME", ".grok")
    private let log = Log()

    /// The logs of all sessions but version 2's.
    static func logs(in root: URL) -> [URL] {
        AgentFiles.list(root.appendingPathComponent("sessions")) { $0.lastPathComponent == "updates.jsonl" }
    }

    func files() -> [URL] { Self.logs(in: root) + AgentHostChats.files([root.appendingPathComponent("agent-host")]) }

    func companions(of file: URL) -> [URL] {
        file.pathExtension == "sqlite" ? AgentHostChats.companions(of: file) : [file.deletingLastPathComponent().appendingPathComponent("events.jsonl")]
    }

    func read(_ file: URL) -> [Transcript]? {
        if file.pathExtension == "sqlite" { return AgentHostChats.read(file) }
        let folder = file.deletingLastPathComponent()
        let summary = JSONFile.object(folder.appendingPathComponent("summary.json")) ?? [:]
        guard let ends = JSONFile.ends(file, head: 0, tail: 256 << 10) else { return [] }
        var t = Transcript(id: summary.object("info")?.string("id") ?? folder.lastPathComponent)
        t.cwd = Self.cwd(of: folder, summary)
        t.title = summary.string("generated_title") ?? summary.string("session_summary")
        var words = "", speaker = ""   // messages come in chunks
        JSONFile.lines(ends.tail) { o in
            guard let u = o.object("params")?.object("update"), let kind = u.string("sessionUpdate") else { return }
            let at = o.date("timestamp"), text = u.object("content")?.string("text") ?? ""
            words = kind == speaker ? words + text : text
            speaker = kind
            switch kind {
            case "user_message_chunk": t.prompt(words, at: at)
            case "agent_message_chunk": t.reply(words, at: at); t.turnOver = false
            case "agent_thought_chunk": t.lastEvent = .thinking; t.turnOver = false; t.touch(at)
            case "tool_call":
                let id = u.string("toolCallId"), input = u.object("rawInput") ?? [:]
                t.toolStarted(id, u.string("title"), input, at: at)
                switch u.object("_meta")?.object("x.ai/tool")?.string("name") ?? u.string("title") {
                case "ask_user_question": t.ask(id, .answer, Transcript.question(input), Transcript.choices(input), at: at)
                case "exit_plan_mode": t.ask(id, .approval, "Plan", at: at)
                default: break
                }
            case "tool_call_update" where ["completed", "failed"].contains(u.string("status") ?? ""):
                t.toolFinished(u.string("toolCallId"), at: at)
            case "turn_completed":
                let reason = u.string("stop_reason")
                t.endTurn(reason == "cancelled" ? .interrupted : .turnEnd, at: at, failure: reason == "error" ? u.string("agent_result") ?? "" : nil)
            default: break
            }
        }
        // It writes down a call right before it asks for it, and the next one after the answer.
        if t.turnOver == false, t.asked.isEmpty, let since = approval(in: companions(of: file)[0]) { t.ask(t.pending.last?.id, .approval, nil, at: since) }
        return [t]
    }

    /// The folder a session works in, as its summary says; else the one that the folder around it is named after.
    static func cwd(of folder: URL, _ summary: JSONObject) -> String? {
        summary.object("info")?.string("cwd") ?? folder.deletingLastPathComponent().lastPathComponent.removingPercentEncoding
    }

    /// Since when a tool call waits for an approval. The requests have no id, but come one after the other.
    private func approval(in file: URL) -> Date? {
        var since: Date?
        guard let ends = JSONFile.ends(file, head: 0, tail: 32 << 10) else { return nil }
        JSONFile.lines(ends.tail, containing: ["\"permission_re", "\"turn_"]) { since = $0.string("type") == "permission_requested" ? $0.date("ts") : nil }
        return since
    }

    private var open: [JSONObject] {
        let data = try? Data(contentsOf: root.appendingPathComponent("active_sessions.json"))
        return data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [Any] }?.compactMap { $0 as? JSONObject } ?? []
    }

    /// Every terminal is in the list. A `grok -p` or an editor's `grok agent` isn't.
    func terminals() -> Set<Int32> { Set(open.compactMap { $0.whole("pid") }) }

    func complete(_ transcripts: [Transcript]) -> [Transcript] {
        let open = open, log = transcripts.isEmpty ? [:] : log.read(root.appendingPathComponent("logs/unified.jsonl"))
        return transcripts.map { t in
            var t = t
            if let o = open.last(where: { $0.string("session_id") == t.id }), let pid: Int32 = o.whole("pid"), let since = o.date("opened_at") {
                t.process = .init(pid: pid, since: since)
            } else if let last = log[t.id], !AgentFiles.exists(root.appendingPathComponent("agent-host/sessions/\(t.id)")) {
                t.runner = last.process
                if last.isEnd { t.isOpen = false }
            }
            return t
        }
    }

    /// Grok's own log. Each line has the process that wrote it and, if it's about one, the session.
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var stamp = AgentFiles.Stamp([]), latest: [String: (process: Transcript.Process, isEnd: Bool)] = [:]

        /// The last line of each session.
        func read(_ file: URL) -> [String: (process: Transcript.Process, isEnd: Bool)] {
            lock.lock(); defer { lock.unlock() }
            let now = AgentFiles.Stamp([file])
            guard now != stamp else { return latest }
            // Only what's new, with a line that may have been half written.
            let new = stamp.size > 0 && now.size >= stamp.size ? now.size - stamp.size + (8 << 10) : 1 << 20
            stamp = now
            JSONFile.lines(JSONFile.ends(file, head: 0, tail: min(new, 1 << 20))?.tail ?? Data(), containing: ["\"sid\""]) { o in
                guard let id = o.string("sid"), let pid: Int32 = o.whole("pid"), let at = o.date("ts") else { return }
                latest[id] = (.init(pid: pid, since: at), o.string("msg")?.hasPrefix("session_end") == true)
            }
            return latest
        }
    }
}

/// Factory's Droid: ~/.factory/sessions/<escaped folder>/<session>.jsonl.
struct DroidTranscripts: TranscriptReader {
    let tool = AITool.droid
    let commands: Set<String> = ["droid"]
    var root = AgentFiles.home.appendingPathComponent(".factory/sessions")

    func files() -> [URL] { AgentFiles.list(root) { $0.pathExtension == "jsonl" } }

    func read(_ file: URL) -> [Transcript]? {
        guard let ends = JSONFile.ends(file, head: 64 << 10, tail: 256 << 10) else { return [] }
        var t = Transcript(id: file.deletingPathExtension().lastPathComponent)
        JSONFile.lines(ends.head, containing: ["\"session_start\""]) { t.cwd = $0.string("cwd") ?? t.cwd; t.title = $0.string("title") }
        JSONFile.lines(ends.tail, containing: ["\"message\""]) { o in
            guard let message = o.object("message") else { return }
            let at = o.date("timestamp"), blocks = message.objects("content")
            let words = text(message["content"])
            let calls = blocks.filter { $0.string("type") == "tool_use" }
            if message.string("role") == "assistant" {
                t.reply(words, at: at)
                for call in calls { t.toolStarted(call.string("id"), call.string("name"), call.object("input") ?? [:], at: at) }
                if calls.isEmpty, words != nil { t.endTurn(at: at) }
            } else {
                for b in blocks where b.string("type") == "tool_result" { t.toolFinished(b.string("tool_use_id"), at: at) }
                if let words, !words.hasPrefix("<") { t.prompt(words, at: at) }
            }
        }
        return [t]
    }
}

/// Goose: ~/.local/share/goose/sessions/sessions.db.
struct GooseTranscripts: TranscriptReader {
    let tool = AITool.goose
    let commands: Set<String> = ["goose", "goosed"]
    var root = AgentFiles.data("goose/sessions")

    func files() -> [URL] { [root.appendingPathComponent("sessions.db")].filter(AgentFiles.exists) }
    func companions(of file: URL) -> [URL] { [URL(fileURLWithPath: file.path + "-wal")] }

    func read(_ file: URL) -> [Transcript]? {
        guard let db = SQLiteFile(file) else { return nil }
        let found = (db.query("SELECT * FROM sessions ORDER BY updated_at DESC LIMIT 10") ?? []).compactMap { s -> Transcript? in
            guard let id = s.string("id") else { return nil }
            var t = Transcript(id: id)
            t.cwd = s.string("working_dir"); t.title = s.string("description") ?? s.string("name")
            let messages = db.query("""
                SELECT role, content_json, created_timestamp FROM messages WHERE session_id = ? ORDER BY created_timestamp DESC, id DESC LIMIT 10
                """, [id]) ?? []
            for m in messages.reversed() {
                let content = (try? JSONSerialization.jsonObject(with: Data((m.string("content_json") ?? "").utf8))) as? [Any] ?? []
                let blocks = content.compactMap { $0 as? JSONObject }, at = m.date("created_timestamp")
                let words = text(content)
                let calls = blocks.filter { $0.string("type") == "toolRequest" }
                let results = blocks.filter { $0.string("type") == "toolResponse" }
                if m.string("role") == "assistant" {
                    t.reply(words, at: at)
                    for call in calls {
                        let value = call.object("toolCall")?.object("value")
                        t.toolStarted(call.string("id"), value?.string("name")?.components(separatedBy: "__").last, value?.object("arguments") ?? [:], at: at)
                    }
                    if calls.isEmpty, words != nil { t.endTurn(at: at) }
                } else if results.isEmpty { t.prompt(words, at: at) } else { for r in results { t.toolFinished(r.string("id"), at: at) } }
            }
            return t
        }
        return db.failed ? nil : found
    }
}

/// Amp: ~/.local/share/amp/threads/*.json.
struct AmpTranscripts: TranscriptReader {
    let tool = AITool.amp
    let commands: Set<String> = ["amp"]
    var root = AgentFiles.data("amp/threads")

    func files() -> [URL] { AgentFiles.list(root) { $0.pathExtension == "json" } }

    func read(_ file: URL) -> [Transcript]? {
        guard let thread = JSONFile.object(file) else { return [] }
        var t = Transcript(id: thread.string("id") ?? file.lastPathComponent)
        t.cwd = Self.cwd(thread); t.title = thread.string("title")
        for m in thread.objects("messages").suffix(10) {
            let words = text(m["content"]), at = m.date("timestamp") ?? m.object("usage")?.date("timestamp")
            if m.string("role") == "assistant" {
                t.reply(words, at: at)
                switch m.object("state")?.string("stopReason") {
                case "tool_use": t.turnOver = false
                case nil: break
                default: t.endTurn(at: at)
                }
            } else if let words { t.prompt(words, at: at) }
        }
        return [t]
    }

    /// The folder the thread was started in.
    static func cwd(_ thread: JSONObject) -> String? {
        thread.object("env")?.object("initial")?.objects("trees").first?.string("uri").flatMap { URL(string: $0)?.path }
    }
}

/// Kimi Code: ~/.kimi-code/sessions/<folder>/<session>/agents/main/wire.jsonl and state.json. Older versions don't log
/// the end of a turn; then a session counts as running while its log grows.
struct KimiTranscripts: TranscriptReader {
    let tool = AITool.kimi
    let commands: Set<String> = ["kimi", "kimi-code"]
    var root = AgentFiles.folder("KIMI_CODE_HOME", ".kimi-code")
    private let wire = TurnLog(["\"turn.prompt\"", "\"turn.ended\""], begins: { $0.string("type") == "turn.prompt" }, ends: { $0.string("type") == "turn.ended" })

    /// The logs of all agents. A session is told by its main one's.
    static func logs(in root: URL) -> [URL] { AgentFiles.list(root.appendingPathComponent("sessions")) { $0.lastPathComponent == "wire.jsonl" } }

    func files() -> [URL] { Self.logs(in: root).filter { $0.deletingLastPathComponent().lastPathComponent == "main" } }

    func read(_ file: URL) -> [Transcript]? {
        guard let end = wire.end(of: file) else { return [] }
        let session = file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let state = JSONFile.object(session.appendingPathComponent("state.json")) ?? [:]
        var t = Transcript(id: session.lastPathComponent)
        t.cwd = state.string("workDir") ?? state.string("cwd"); t.title = state.string("title")
        var logsEnds = false
        func read(_ o: JSONObject) {
            let at = o.date("time")
            switch o.string("type") {
            case "turn.prompt", "turn.steer":
                t.prompt(text(o["input"]), at: at)
                if o["turnId"] != nil { logsEnds = true }
            case "turn.ended":
                logsEnds = true
                switch o.string("reason") {
                case "failed": t.endTurn(at: at, failure: o.object("error")?.string("message") ?? "")
                case "cancelled": t.endTurn(.interrupted, at: at)
                default: t.endTurn(at: at)
                }
            case "interaction.request":
                let request = o.object("request") ?? [:]
                switch o.string("kind") {
                case "approval":
                    // What it shows the user: a command, a path, an address, or for other tools' own calls all of their input.
                    let shown = request.object("display"), input = shown?.object("detail") ?? shown ?? request.object("input") ?? [:]
                    t.ask(o.string("id"), .approval, Transcript.summary(request.string("toolName") ?? "tool", input), Transcript.whole(input), at: at)
                case "question":
                    t.ask(o.string("id"), .answer, Transcript.question(request), Transcript.choices(request), at: at)
                default: t.touch(at)
                }
            case "interaction.resolved": t.answered(o.string("id"), at: at)
            case "turn.cancel" where o.string("target") != "queued": t.endTurn(.interrupted, at: at)
            default: t.touch(at)
            }
        }
        end.before.forEach(read)
        JSONFile.lines(end.tail, read)
        if !logsEnds { t.turnOver = nil }
        return [t]
    }
}

private func text(_ content: Any?) -> String? { Transcript.text(content) }
