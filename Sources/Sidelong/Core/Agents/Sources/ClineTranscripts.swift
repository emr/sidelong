import Foundation

/// Cline, in a terminal or an editor: ~/.cline/data/db/sessions.db has its sessions with their state and process, and
/// ~/.cline/data/sessions/<session>/<session>.messages.json what was said.
struct ClineTranscripts: TranscriptReader {
    let tool = AITool.cline
    let commands: Set<String> = ["cline", ".cline"]     // npm links its program under the second name
    let servers: Set<String> = ["--cline-hub-daemon"]
    /// It tells which process started a session, but not which one opened it again.
    let tellsProcess = true
    var root = AgentFiles.folder("CLINE_DIR", ".cline")

    private var database: URL { root.appendingPathComponent("data/db/sessions.db") }

    func files() -> [URL] {
        guard AgentFiles.exists(database) else { return [] }
        let sessions = (try? FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("data/sessions"), includingPropertiesForKeys: nil)) ?? []
        return [database] + sessions.map { $0.appendingPathComponent($0.lastPathComponent + ".messages.json") }
    }

    func companions(of file: URL) -> [URL] { file.pathExtension == "db" ? [URL(fileURLWithPath: file.path + "-wal")] : [] }

    func read(_ file: URL) -> [Transcript]? { file.pathExtension == "db" ? states(file) : messages(file) }

    /// The open sessions, with their processes.
    private func states(_ file: URL) -> [Transcript]? {
        guard let db = SQLiteFile(file) else { return nil }
        let rows = db.query("""
            SELECT * FROM sessions WHERE ended_at IS NULL AND is_subagent = 0 AND parent_session_id IS NULL ORDER BY updated_at DESC LIMIT 10
            """) ?? []
        let found = rows.compactMap { s -> Transcript? in
            guard let id = s.string("session_id"), let pid: Int32 = s.whole("pid"), let started = s.date("started_at") else { return nil }
            var t = Transcript(id: id)
            t.cwd = s.string("cwd") ?? s.string("workspace_root")
            t.title = s.string("metadata_json").flatMap { JSONFile.object($0)?.string("title") }
            t.process = .init(pid: pid, since: started)
            // It goes up with each new state. At 0 no other process can have it yet: when its own is gone, it crashed.
            t.isOpen = s.whole("status_lock") == 0 ? nil : true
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

    /// What was said last in a session.
    private func messages(_ file: URL) -> [Transcript]? {
        guard AgentFiles.Stamp([file]).size < 8 << 20 else { return [] }
        guard let messages = JSONFile.object(file)?.objects("messages") else { return nil }     // it's being written
        guard !messages.isEmpty else { return [] }
        var t = Transcript(id: file.deletingLastPathComponent().lastPathComponent)
        for m in messages.suffix(12) { Self.add(m, to: &t) }
        return [t]
    }

    /// The database doesn't change with every message.
    func complete(_ transcripts: [Transcript]) -> [Transcript] {
        transcripts.filter { $0.process != nil }.map { state in
            guard var t = transcripts.first(where: { $0.id == state.id && $0.process == nil }) else { return state }
            (t.cwd, t.title, t.process, t.isOpen) = (state.cwd, state.title, state.process, state.isOpen)
            t.lastPrompt = t.lastPrompt ?? state.lastPrompt; t.turnOver = t.turnOver ?? state.turnOver
            // When it's over in the middle of the work, the user stopped it.
            if state.turnOver == true { if t.turnOver != true { t.endTurn(.interrupted, at: state.lastActivity) } }
            else if let approval = state.asked.first { t.ask(t.held?.id, .approval, nil, at: approval.since) }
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
            if call.string("name") == "ask_question" { t.ask(call.string("id"), .answer, Transcript.question(input), Transcript.choices(input), at: at) }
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
