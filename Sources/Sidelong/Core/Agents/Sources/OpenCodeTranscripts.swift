import Foundation

/// OpenCode: ~/.local/share/opencode/opencode*.db. Version 2 has tables of its own. Kilo Code is made from it. Neither writes
/// down that it waits for an approval.
struct OpenCodeTranscripts: TranscriptReader {
    var tool = AITool.openCode
    var commands: Set<String> = ["opencode"]
    let servers: Set<String> = ["serve", "web"]
    /// What the files' names start with.
    var name = "opencode"
    var root = AgentFiles.data("opencode")

    static let kilo = OpenCodeTranscripts(tool: .kilo, commands: ["kilo", "kilocode"], name: "kilo", root: AgentFiles.data("kilo"))

    func files() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "db" && $0.lastPathComponent.hasPrefix(name) }
    }
    func companions(of file: URL) -> [URL] { [URL(fileURLWithPath: file.path + "-wal")] }

    func read(_ file: URL) -> [Transcript]? {
        guard let db = SQLiteFile(file) else { return nil }
        let new = db.hasTable("session_v2") && db.hasTable("session_message"), hasParts = !new && db.hasTable("part")
        let sessions = db.query("""
            SELECT id, title, directory FROM \(new ? "session_v2" : "session") WHERE parent_id IS NULL
            ORDER BY time_updated DESC LIMIT 10
            """) ?? []
        let found = sessions.compactMap { s -> Transcript? in
            guard let id = s.string("id") else { return nil }
            var t = Transcript(id: id)
            t.cwd = s.string("directory"); t.title = s.string("title").flatMap { $0.hasPrefix("New session - ") ? nil : $0 }
            let messages = db.query("""
                SELECT id, \(new ? "type" : "json_extract(data, '$.role')") AS role, time_created,
                       json_extract(data, '$.time.completed') AS completed, json_extract(data, '$.finish') AS finish,
                       json_extract(data, '$.error.name') AS error, json_extract(data, '$.error.data.message') AS reason
                FROM \(new ? "session_message" : "message") WHERE session_id = ? ORDER BY time_created DESC LIMIT 6
                """, [id]) ?? []
            // One whose first prompt was never sent would hide the session that goes on in its folder.
            guard !messages.isEmpty else { return nil }
            for m in messages.reversed() { add(m, hasParts ? parts(of: m, db) : [], to: &t) }
            return t
        }
        return db.failed ? nil : found
    }

    private func parts(of message: JSONObject, _ db: SQLiteFile) -> [JSONObject] {
        db.query("""
            SELECT json_extract(data, '$.type') AS type, json_extract(data, '$.text') AS text, json_extract(data, '$.callID') AS call,
                   json_extract(data, '$.tool') AS tool, json_extract(data, '$.state.input') AS input, time_created
            FROM part WHERE message_id = ? AND json_extract(data, '$.synthetic') IS NOT 1
                AND (type = 'text' OR type = 'tool' AND json_extract(data, '$.state.status') IN ('pending', 'running'))
            ORDER BY time_created
            """, [message.string("id") ?? ""]) ?? []
    }

    private func add(_ m: JSONObject, _ parts: [JSONObject], to t: inout Transcript) {
        let text = parts.filter { $0.string("type") == "text" }.compactMap { $0.string("text") }.joined(separator: "\n\n")
        switch m.string("role") {
        case "user": t.prompt(text.isEmpty ? nil : text, at: m.date("time_created"))
        case "assistant":
            t.lastEvent = .text
            t.reply(text, at: m.date("completed") ?? m.date("time_created"))
            // Each step of a turn is a message of its own; "tool-calls" means another one follows.
            if let error = m.string("error") {
                if error == "MessageAbortedError" { t.endTurn(.interrupted, at: nil) } else { t.endTurn(at: nil, failure: m.string("reason") ?? error) }
            } else if m.date("completed") != nil, m.string("finish") != "tool-calls" { t.endTurn(at: nil) } else { t.turnOver = false }
            guard t.turnOver == false else { return }
            for call in parts where call.string("type") == "tool" {
                let name = call.string("tool"), input = call.string("input").flatMap(JSONFile.object) as JSONObject? ?? [:]
                t.toolStarted(call.string("call"), name, input, at: call.date("time_created"))
                if name == "question" { t.ask(call.string("call"), .answer, Transcript.question(input), Transcript.choices(input), at: call.date("time_created")) }
            }
        default: break
        }
    }
}
