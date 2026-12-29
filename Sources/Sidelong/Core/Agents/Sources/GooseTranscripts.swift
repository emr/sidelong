import Foundation

/// Goose: ~/.local/share/goose/sessions/sessions.db.
struct GooseTranscripts: TranscriptReader {
    let tool = AITool.goose
    let commands: Set<String> = ["goose", "goosed"]
    var root = AgentFiles.data("goose/sessions")

    func files() -> [URL] { [root.appendingPathComponent("sessions.db")].filter(AgentFiles.exists) }
    func companions(of file: URL) -> [URL] { [SQLiteFile.writeAheadLog(of: file)] }

    func read(_ file: URL) -> [Transcript]? {
        guard let db = SQLiteFile(file) else { return nil }
        // Those that it delegated something to are part of another one. Older versions don't have them.
        let rows = (db.query("SELECT * FROM sessions ORDER BY updated_at DESC LIMIT 60") ?? []).filter { $0.string("session_type") != "sub_agent" }
        let found = rows.prefix(20).compactMap { s -> Transcript? in
            guard let id = s.string("id") else { return nil }
            var t = Transcript(id: id)
            t.cwd = s.string("working_dir"); t.title = s.string("description") ?? s.string("name")
            let messages = db.query("""
                SELECT role, content_json, created_timestamp FROM messages WHERE session_id = ? ORDER BY created_timestamp DESC, id DESC LIMIT 10
                """, [id]) ?? []
            for m in messages.reversed() {
                let content = (try? JSONSerialization.jsonObject(with: Data((m.string("content_json") ?? "").utf8))) as? [Any] ?? []
                let blocks = content.compactMap { $0 as? JSONObject }, at = m.date("created_timestamp")
                let words = Transcript.text(content)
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
