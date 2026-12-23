import Foundation

/// Goose: ~/.local/share/goose/sessions/sessions.db, one row per request since 1.42 and totals per session before.
struct GooseLog: UsageLog {
    let tool = AITool.goose
    var root = AgentFiles.data("goose/sessions")

    func files() -> [URL] { [root.appendingPathComponent("sessions.db")].filter(AgentFiles.exists) }
    func companions(of file: URL) -> [URL] { [URL(fileURLWithPath: file.path + "-wal")] }

    func parse(_ file: URL) -> [UsageEntry]? {
        guard let db = SQLiteFile(file) else { return nil }
        var out: [UsageEntry] = []
        var listed = Set<String>()
        let requests = !db.hasTable("usage_ledger") ? [] : db.query("""
            SELECT u.*, s.working_dir, s.model_config_json FROM usage_ledger u LEFT JOIN sessions s ON s.id = u.session_id
            """) ?? []
        for r in requests {
            let session = r.string("session_id") ?? ""
            listed.insert(session)
            let read = r.count("cache_read_tokens"), write = r.count("cache_write_tokens")
            if let e = entry("\(session):\(r.count("id"))", at: r.date("created_timestamp"), model: r.string("model") ?? Self.model(r),
                             cwd: r.string("working_dir"), input: max(0, r.count("input_tokens") - read - write),
                             cacheWrite: write, cacheRead: read, output: r.count("output_tokens")) { out.append(e) }
        }
        for s in db.query("SELECT * FROM sessions") ?? [] where !listed.contains(s.string("id") ?? "") {
            if let e = entry(s.string("id") ?? "", at: s.date("updated_at") ?? s.date("created_at"), model: Self.model(s),
                             cwd: s.string("working_dir"), input: s.count("accumulated_input_tokens"),
                             output: s.count("accumulated_output_tokens")) { out.append(e) }
        }
        return db.failed ? nil : out
    }

    private static func model(_ row: JSONObject) -> String? {
        let config: JSONObject? = row.string("model_config_json").flatMap(JSONFile.object)
        return config?.string("model_name")
    }
}
