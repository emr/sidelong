import Foundation

/// Devin's local sessions: ~/.local/share/devin/cli/sessions.db. It doesn't tell that it waits for an approval.
struct DevinTranscripts: TranscriptReader {
    let tool = AITool.devin
    let commands: Set<String> = ["devin"]
    var root = AgentFiles.data("devin/cli")

    func files() -> [URL] { [root.appendingPathComponent("sessions.db")].filter(AgentFiles.exists) }
    func companions(of file: URL) -> [URL] { [URL(fileURLWithPath: file.path + "-wal")] }

    func read(_ file: URL) -> [Transcript]? {
        guard let db = SQLiteFile(file) else { return nil }
        let rows = db.query("""
            SELECT id, working_directory, title, last_activity_at FROM sessions WHERE hidden IS NOT 1 ORDER BY last_activity_at DESC LIMIT 10
            """) ?? []
        let found = rows.compactMap { s -> Transcript? in
            guard let id = s.string("id") else { return nil }
            var t = Transcript(id: id)
            t.cwd = s.string("working_directory"); t.title = s.string("title")
            // A session is a tree, with branches where the user went back. `main_chain_id` is the last message of the one in use.
            let messages = db.query("""
                WITH RECURSIVE chain(node_id, parent_node_id, chat_message, created_at, depth) AS (
                    SELECT node_id, parent_node_id, chat_message, created_at, 0 FROM message_nodes
                    WHERE session_id = ?1 AND node_id = (SELECT main_chain_id FROM sessions WHERE id = ?1)
                    UNION ALL
                    SELECT m.node_id, m.parent_node_id, m.chat_message, m.created_at, depth + 1
                    FROM message_nodes m JOIN chain c ON m.node_id = c.parent_node_id WHERE m.session_id = ?1 AND depth < 11
                ) SELECT chat_message, created_at FROM chain ORDER BY depth DESC
                """, [id]) ?? []
            for m in messages { m.string("chat_message").flatMap(JSONFile.object).map { add($0, at: m.date("created_at"), to: &t) } }
            t.touch(s.date("last_activity_at"))
            return t
        }
        return db.failed ? nil : found
    }

    private func add(_ m: JSONObject, at: Date?, to t: inout Transcript) {
        let text = Transcript.text(m["content"])
        switch m.string("role") {
        // Notes of the program come in the user's name.
        case "user": if m.object("metadata")?.bool("is_user_input") != false { t.prompt(text, at: at) }
        case "tool": t.toolFinished(m.string("tool_call_id"), at: at)
        case "assistant":
            t.reply(text, at: at)
            let calls = m.objects("tool_calls")
            for call in calls {
                let function = call.object("function") ?? call
                let input = function.object("arguments") ?? function.string("arguments").flatMap(JSONFile.object) ?? [:]
                t.toolStarted(call.string("id"), function.string("name"), input, at: at)
                if function.string("name") == "ask_user_question" { t.ask(call.string("id"), .answer, Transcript.question(input), Transcript.choices(input), at: at) }
            }
            if calls.isEmpty { t.endTurn(at: at) }
        default: break
        }
    }
}
