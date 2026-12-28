import Foundation

/// Codex, in a terminal, an editor or the ChatGPT app: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl.
struct CodexTranscripts: TranscriptReader {
    /// `Transcript.app` for the sessions of the ChatGPT app: its Codex and Work threads.
    static let chatGPT = "chatgpt"

    let tool = AITool.codex
    let commands: Set<String> = ["codex"]
    let servers: Set<String> = ["app-server"]
    let runs: Set<String> = ["exec", "e", "review"]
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
        t.isRun = meta.string("source") == "exec"
        if ["codex desktop", "codex_work_desktop"].contains(meta.string("originator")?.lowercased()) { t.app = Self.chatGPT }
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
                case "UserMessage": t.prompt(Transcript.text(item?["content"]), at: at)
                case "AgentMessage": t.reply(Transcript.text(item?["content"]), at: at)
                default: break
                }
            case ("event_msg", "task_complete"):
                let error = p.object("error"), isLimit = error?.string("codex_error_info")?.contains("limit_exceeded") ?? false
                t.endTurn(isLimit ? .limited : .turnEnd, at: at, failure: error.map(Self.message))
            case ("event_msg", "turn_aborted"): t.endTurn(.interrupted, at: at)
            case ("response_item", "function_call"), ("response_item", "custom_tool_call"), ("response_item", "local_shell_call"):
                let input: JSONObject = p.string("arguments").flatMap(JSONFile.object) ?? p.object("action") ?? [:]
                t.toolStarted(p.string("call_id"), p.string("name"), input, at: at)
                if p.string("name") == "request_user_input" {
                    t.ask(p.string("call_id"), .answer, Transcript.question(input), Transcript.choices(input), at: at)
                }
            case ("response_item", "function_call_output"), ("response_item", "custom_tool_call_output"):
                t.toolFinished(p.string("call_id"), at: at)
            default: break
            }
        }
        return [t]
    }

    /// An error of the service comes as it was received: `{"error":{"message":…}}`.
    private static func message(_ error: JSONObject) -> String {
        guard let text = error.string("message") else { return "" }
        return JSONFile.object(text)?.object("error")?.string("message") ?? text
    }

    func complete(_ transcripts: [Transcript]) -> [Transcript] {
        var all: [Transcript] = []
        // A session that went on in a second file has both; they come newest first.
        for t in transcripts where !all.contains(where: { $0.id == t.id }) { all.append(t) }
        addTitles(to: &all)
        let runners = CodexServer.runners(of: all.map(\.id), in: root), server = CodexServer(root: root), pid = server.pid
        // While a process has a session open, there's a file for it. Older versions have none of this.
        let locks = root.appendingPathComponent("thread-writer-locks"), tells = AgentFiles.exists(locks)
        for i in all.indices {
            all[i].runner = runners[all[i].id]
            if tells { all[i].isOpen = AgentFiles.exists(locks.appendingPathComponent(all[i].id + ".lock")) }
        }
        let open = all.filter { $0.turnOver == false && $0.runner != nil && $0.runner?.pid == pid }.map(\.id)
        for (id, state) in server.states(of: open) {
            guard let i = all.firstIndex(where: { $0.id == id }) else { continue }
            switch state {
            case .waiting(let kind) where all[i].asked.isEmpty:
                all[i].ask(all[i].held?.id, kind, nil, at: all[i].pending.last?.started ?? all[i].lastActivity)
            // It was closed, or stopped without a note. But the logs come up to ten seconds late, and `codex exec` has none.
            case .idle where !all[i].isNewer(than: all[i].runner!): all[i].endTurn(.interrupted, at: nil)
            default: break
            }
        }
        return all
    }

    /// The names of sessions and the projects that the ChatGPT app files them under are in a database. Older versions have
    /// less in it.
    private func addTitles(to all: inout [Transcript]) {
        guard !all.isEmpty, let db = CodexServer.databases("state", in: root).first.flatMap(SQLiteFile.init) else { return }
        let columns = db.columns("threads"), hasProjects = columns.contains("project_id") && db.hasTable("projects")
        guard columns.contains("id"), columns.contains("title") else { return }
        let rows = db.query("""
            SELECT t.id AS id, \(columns.contains("name") ? "t.name" : "NULL") AS name, t.title AS title,
                   \(hasProjects ? "p.name" : "NULL") AS project
            FROM threads t \(hasProjects ? "LEFT JOIN projects p ON p.id = t.project_id" : "")
            WHERE t.id IN (\(all.map { _ in "?" }.joined(separator: ",")))
            """, all.map(\.id)) ?? []
        for row in rows {
            guard let i = all.firstIndex(where: { $0.id == row.string("id") }) else { continue }
            all[i].title = row.string("name") ?? row.string("title")
            all[i].group = row.string("project")
            if all[i].group != nil { all[i].app = Self.chatGPT }
            if all[i].app == Self.chatGPT { all[i].link = Self.link(all[i].id) }
        }
    }

    /// Opens a thread in the ChatGPT app.
    static func link(_ id: String) -> URL? {
        guard id.wholeMatch(of: #/[0-9A-Fa-f-]{36}/#) != nil else { return nil }
        return URL(string: "codex://threads/\(id)")
    }
}
