import Foundation

/// Cline, in a terminal or an editor: ~/.cline/data/db/sessions.db has its sessions with their state and process, and
/// ~/.cline/data/sessions/<session>/<session>.messages.json what was said.
struct ClineTranscripts: TranscriptReader {
    let tool = AITool.cline
    /// It tells which sessions are open. Its background process doesn't belong to one.
    let commands: Set<String> = []
    let tellsProcess = true
    var root = AgentFiles.folder("CLINE_DIR", ".cline")

    func files() -> [URL] { [root.appendingPathComponent("data/db/sessions.db")].filter(AgentFiles.exists) }
    func companions(of file: URL) -> [URL] { [URL(fileURLWithPath: file.path + "-wal")] }

    func read(_ file: URL) -> [Transcript]? {
        guard let db = SQLiteFile(file) else { return nil }
        let rows = db.query("""
            SELECT session_id, pid, started_at, updated_at, status, cwd, workspace_root, prompt, metadata_json AS metadata FROM sessions
            WHERE ended_at IS NULL AND is_subagent = 0 AND parent_session_id IS NULL ORDER BY updated_at DESC LIMIT 10
            """) ?? []
        let found = rows.compactMap { s -> Transcript? in
            guard let id = s.string("session_id"), let pid = s.double("pid"), let started = s.date("started_at") else { return nil }
            var t = Transcript(id: id)
            t.cwd = s.string("cwd") ?? s.string("workspace_root")
            t.title = s.string("metadata").flatMap { JSONFile.object($0)?.string("title") }
            t.process = .init(pid: Int32(clamping: Int(pid)), since: started)
            let at = s.date("updated_at")
            t.prompt(s.string("prompt").map(Self.words), at: started)
            switch s.string("status") {
            case "running": t.touch(at)
            case "pending": t.ask("", .approval, nil, at: at)
            default: t.endTurn(at: at)
            }
            return t
        }
        return db.failed ? nil : found
    }

    /// The database doesn't change with every message.
    func complete(_ transcripts: [Transcript]) -> [Transcript] {
        transcripts.map { state in
            let file = root.appendingPathComponent("data/sessions/\(state.id)/\(state.id).messages.json")
            guard AgentFiles.Stamp([file]).size < 8 << 20, let messages = JSONFile.object(file)?.objects("messages"), !messages.isEmpty else { return state }
            var t = state
            t.answered("", at: nil)
            for m in messages.suffix(12) { Self.add(m, to: &t) }
            if state.turnOver == true { if t.turnOver != true { t.endTurn(at: state.lastActivity) } }
            else if let approval = state.asked.first { t.ask(t.pending.last?.id, .approval, nil, at: approval.since) }
            return t
        }
    }

    private static func add(_ m: JSONObject, to t: inout Transcript) {
        let at = m.date("ts"), blocks = m.objects("content"), text = Transcript.text(m["content"])
        guard m.string("role") == "assistant" else {
            for b in blocks where b.string("type") == "tool_result" { t.toolFinished(b.string("tool_use_id"), at: at) }
            if let text { t.prompt(words(text), at: at) }
            return
        }
        if m.object("metadata")?.string("displayRole") == "error" { return t.endTurn(at: at, failure: text ?? "") }
        t.reply(text, at: at)
        let calls = blocks.filter { $0.string("type") == "tool_use" }
        for call in calls {
            let input = call.object("input") ?? [:]
            t.toolStarted(call.string("id"), call.string("name"), input, at: at)
            if call.string("name") == "ask_question" { t.ask(call.string("id"), .answer, Transcript.question(input), at: at) }
        }
        if calls.isEmpty, text != nil { t.endTurn(at: at) }
    }

    /// "<user_input mode="act">Fix the map</user_input>"
    private static func words(_ prompt: String) -> String {
        guard let open = prompt.firstRange(of: #/<user_input[^>]*>/#) else { return prompt }
        let rest = prompt[open.upperBound...]
        return String(rest[..<(rest.range(of: "</user_input>")?.lowerBound ?? rest.endIndex)])
    }
}
