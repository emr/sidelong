import Foundation

enum AgentSources {
    /// Every tool whose sessions can be read, for `AgentStore`.
    static func all() -> [any AgentSessionSource] {
        let readers: [any TranscriptReader] = [
            CodexTranscripts(), GeminiTranscripts(), CopilotTranscripts(), OpenCodeTranscripts(), GrokTranscripts(),
            QwenTranscripts(), AmpTranscripts(), DroidTranscripts(), GooseTranscripts(), KimiTranscripts(),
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
            (.kimi, KimiTranscripts().root),
        ]
        let others = [("Claude Desktop", apps.appendingPathComponent("Claude")), ("Multica", home.appendingPathComponent(".multica")),
                      ("Orca", apps.appendingPathComponent("orca"))]
        return (known.map { ($0.0.name, $0.1) } + others).filter { AgentFiles.exists($0.1) }.map(\.0)
    }
}

/// Codex: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl.
struct CodexTranscripts: TranscriptReader {
    let tool = AITool.codex
    let commands: Set<String> = ["codex"]
    var root = AgentFiles.folder("CODEX_HOME", ".codex")

    func files() -> [URL] { AgentFiles.list(root.appendingPathComponent("sessions")) { $0.pathExtension == "jsonl" } }

    func read(_ file: URL) -> [Transcript]? {
        guard let ends = JSONFile.ends(file, head: 256 << 10, tail: 256 << 10) else { return [] }
        var meta: JSONObject?
        JSONFile.lines(ends.head, containing: ["\"session_meta\""]) { if meta == nil { meta = $0.object("payload") } }
        // Subagents and Codex's own helpers aren't sessions of the user.
        guard let meta, meta.object("source").map({ $0["subagent"] == nil && $0["internal"] == nil }) ?? true else { return [] }
        var t = Transcript(id: meta.string("id") ?? file.lastPathComponent)
        t.cwd = meta.string("cwd")
        JSONFile.lines(ends.tail) { o in
            guard let p = o.object("payload") else { return }
            let at = o.date("timestamp")
            switch (o.string("type"), p.string("type")) {
            case ("turn_context", _): t.cwd = p.string("cwd") ?? t.cwd
            case ("event_msg", "task_started"): t.prompt(nil, at: at)
            case ("event_msg", "user_message"): t.prompt(p.string("message"), at: at)
            case ("event_msg", "agent_message"): t.reply(p.string("message"), at: at)
            case ("event_msg", "item_completed"):   // what newer versions write instead of the two above
                let item = p.object("item")
                switch item?.string("type") {
                case "UserMessage": t.prompt(text(item?["content"]), at: at)
                case "AgentMessage": t.reply(text(item?["content"]), at: at)
                default: break
                }
            case ("event_msg", "task_complete"), ("event_msg", "turn_aborted"): t.endTurn(at: at)
            case ("response_item", "function_call"), ("response_item", "custom_tool_call"), ("response_item", "local_shell_call"):
                let input: JSONObject? = p.string("arguments").flatMap(JSONFile.object) ?? p.object("action")
                t.toolStarted(p.string("call_id"), p.string("name"), input ?? [:], at: at)
            case ("response_item", "function_call_output"), ("response_item", "custom_tool_call_output"):
                t.toolFinished(p.string("call_id"), at: at)
            default: break
            }
        }
        return [t]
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
        t.cwd = GeminiLog.cwd(file)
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
}

/// Qwen Code: ~/.qwen/projects/<escaped folder>/chats/*.jsonl.
struct QwenTranscripts: TranscriptReader {
    let tool = AITool.qwen
    let commands: Set<String> = ["qwen", "qwen-code"]
    var root = AgentFiles.home.appendingPathComponent(".qwen/projects")

    func files() -> [URL] { QwenLog(root: root).files() }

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

/// GitHub Copilot CLI: ~/.copilot/session-state/<session>/events.jsonl and workspace.yaml.
struct CopilotTranscripts: TranscriptReader {
    let tool = AITool.copilot
    let commands: Set<String> = ["copilot"]
    var root = AgentFiles.folder("COPILOT_HOME", ".copilot")

    func files() -> [URL] { AgentFiles.list(root.appendingPathComponent("session-state")) { $0.lastPathComponent == "events.jsonl" } }
    func companions(of file: URL) -> [URL] { [file.deletingLastPathComponent().appendingPathComponent("workspace.yaml")] }

    func read(_ file: URL) -> [Transcript]? {
        guard let ends = JSONFile.ends(file, head: 64 << 10, tail: 256 << 10) else { return [] }
        var t = Transcript(id: file.deletingLastPathComponent().lastPathComponent)
        JSONFile.lines(ends.head, containing: ["\"session.start\""]) { t.cwd = $0.object("data")?.object("context")?.string("cwd") ?? t.cwd }
        for line in ((try? String(contentsOf: companions(of: file)[0], encoding: .utf8)) ?? "").split(separator: "\n") {
            let value = line.drop { $0 != ":" }.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            guard !value.isEmpty else { continue }
            if line.hasPrefix("cwd:") { t.cwd = value }
            if line.hasPrefix("name:") { t.title = value }
        }
        JSONFile.lines(ends.tail) { o in
            let at = o.date("timestamp"), data = o.object("data") ?? [:]
            switch o.string("type") {
            case "user.message": t.prompt(data.string("content"), at: at)
            case "assistant.turn_start": t.turnOver = false; t.touch(at)
            case "assistant.message": t.reply(data.string("content"), at: at)
            case "tool.execution_start": t.toolStarted(data.string("toolCallId"), data.string("toolName"), data.object("arguments") ?? [:], at: at)
            case "tool.execution_complete": t.toolFinished(data.string("toolCallId"), at: at)
            case "assistant.turn_end" where t.pending.isEmpty: t.endTurn(at: at)
            case "abort", "session.shutdown": t.endTurn(at: at)
            default: break
            }
        }
        return [t]
    }
}

/// OpenCode: ~/.local/share/opencode/opencode*.db.
struct OpenCodeTranscripts: TranscriptReader {
    let tool = AITool.openCode
    let commands: Set<String> = ["opencode"]
    var root = AgentFiles.data("opencode")

    func files() -> [URL] { OpenCodeLog(root: root).files() }
    func companions(of file: URL) -> [URL] { OpenCodeLog(root: root).companions(of: file) }

    func read(_ file: URL) -> [Transcript]? {
        guard let db = SQLiteFile(file) else { return nil }
        let new = db.hasTable("session_v2") && db.hasTable("session_message")
        let role = new ? "type" : "json_extract(data, '$.role')"
        let sessions = db.query("""
            SELECT id, title, directory FROM \(new ? "session_v2" : "session") WHERE parent_id IS NULL
            ORDER BY time_updated DESC LIMIT 10
            """) ?? []
        let found = sessions.compactMap { s -> Transcript? in
            guard let id = s.string("id") else { return nil }
            var t = Transcript(id: id)
            t.cwd = s.string("directory"); t.title = s.string("title")
            let messages = db.query("""
                SELECT \(role) AS role, time_created, json_extract(data, '$.time.completed') AS completed,
                       json_extract(data, '$.finish') AS finish
                FROM \(new ? "session_message" : "message") WHERE session_id = ? ORDER BY time_created DESC LIMIT 6
                """, [id]) ?? []
            for m in messages.reversed() {
                switch m.string("role") {
                case "user": t.prompt(nil, at: m.date("time_created"))
                case "assistant":
                    t.lastEvent = .text
                    t.touch(m.date("completed") ?? m.date("time_created"))
                    // Each step of a turn is a message of its own; "tool-calls" means another one follows.
                    if m.date("completed") != nil, m.string("finish") != "tool-calls" { t.endTurn(at: nil) } else { t.turnOver = false }
                default: break
                }
            }
            return t
        }
        return db.failed ? nil : found
    }
}

/// Grok Build: ~/.grok/sessions/<escaped folder>/<session>/updates.jsonl and summary.json.
struct GrokTranscripts: TranscriptReader {
    let tool = AITool.grok
    let commands: Set<String> = ["grok"]
    var root = AgentFiles.folder("GROK_HOME", ".grok")

    func files() -> [URL] { AgentFiles.list(root.appendingPathComponent("sessions")) { $0.lastPathComponent == "updates.jsonl" } }

    func read(_ file: URL) -> [Transcript]? {
        let folder = file.deletingLastPathComponent()
        let summary = JSONFile.object(folder.appendingPathComponent("summary.json")) ?? [:]
        guard let ends = JSONFile.ends(file, head: 0, tail: 256 << 10) else { return [] }
        var t = Transcript(id: summary.object("info")?.string("id") ?? folder.lastPathComponent)
        t.cwd = summary.object("info")?.string("cwd") ?? folder.deletingLastPathComponent().lastPathComponent.removingPercentEncoding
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
            case "tool_call": t.toolStarted(u.string("toolCallId"), u.string("title"), u.object("rawInput") ?? [:], at: at)
            case "tool_call_update" where ["completed", "failed"].contains(u.string("status") ?? ""):
                t.toolFinished(u.string("toolCallId"), at: at)
            case "turn_completed": t.endTurn(at: at)
            default: break
            }
        }
        return [t]
    }
}

/// Factory's Droid: ~/.factory/sessions/<escaped folder>/<session>.jsonl.
struct DroidTranscripts: TranscriptReader {
    let tool = AITool.droid
    let commands: Set<String> = ["droid"]
    var root = AgentFiles.home.appendingPathComponent(".factory/sessions")

    func files() -> [URL] { DroidLog(root: root).files() }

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

    func files() -> [URL] { GooseLog(root: root).files() }
    func companions(of file: URL) -> [URL] { GooseLog(root: root).companions(of: file) }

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

    func files() -> [URL] { AmpLog(root: root).files() }

    func read(_ file: URL) -> [Transcript]? {
        guard let thread = JSONFile.object(file) else { return [] }
        var t = Transcript(id: thread.string("id") ?? file.lastPathComponent)
        t.cwd = AmpLog.cwd(thread); t.title = thread.string("title")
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
}

/// Kimi Code: ~/.kimi-code/sessions/<folder>/<session>/agents/main/wire.jsonl and state.json. Older versions don't log
/// the end of a turn; then a session counts as running while its log grows.
struct KimiTranscripts: TranscriptReader {
    let tool = AITool.kimi
    let commands: Set<String> = ["kimi", "kimi-code"]
    var root = AgentFiles.folder("KIMI_CODE_HOME", ".kimi-code")

    func files() -> [URL] { KimiLog(root: root).files().filter { $0.deletingLastPathComponent().lastPathComponent == "main" } }

    func read(_ file: URL) -> [Transcript]? {
        guard let ends = JSONFile.ends(file, head: 0, tail: 256 << 10) else { return [] }
        let session = file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let state = JSONFile.object(session.appendingPathComponent("state.json")) ?? [:]
        var t = Transcript(id: session.lastPathComponent)
        t.cwd = state.string("workDir") ?? state.string("cwd"); t.title = state.string("title")
        var logsEnds = false
        JSONFile.lines(ends.tail) { o in
            let at = o.date("time")
            switch o.string("type") {
            case "turn.prompt", "turn.steer":
                t.prompt(text(o["input"]), at: at)
                if o["turnId"] != nil { logsEnds = true }
            case "turn.ended": t.endTurn(at: at); logsEnds = true
            case "turn.cancel" where o.string("target") != "queued": t.endTurn(at: at)
            default: t.touch(at)
            }
        }
        if !logsEnds { t.turnOver = nil }
        return [t]
    }
}

/// The words of a message: plain text, or the text blocks in a list of blocks.
private func text(_ content: Any?) -> String? {
    let words = content as? String ?? (content as? [Any])?.compactMap { block -> String? in
        guard let block = block as? JSONObject, block["type"] == nil || ["text", "Text", "input_text", "output_text"].contains(block.string("type") ?? "")
        else { return nil }
        return block.string("text")
    }.joined(separator: "\n\n")
    return words.flatMap { $0.isEmpty ? nil : $0 }
}
