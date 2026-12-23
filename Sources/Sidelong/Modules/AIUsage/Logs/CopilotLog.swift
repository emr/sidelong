import Foundation

/// GitHub Copilot CLI: one row per request in ~/.copilot/session-store.db.
struct CopilotLog: UsageLog {
    let tool = AITool.copilot
    var root = AgentFiles.folder("COPILOT_HOME", ".copilot")

    func files() -> [URL] { [root.appendingPathComponent("session-store.db")].filter(AgentFiles.exists) }
    func companions(of file: URL) -> [URL] { [URL(fileURLWithPath: file.path + "-wal")] }

    func parse(_ file: URL) -> [UsageEntry]? {
        guard let db = SQLiteFile(file) else { return nil }
        guard db.hasTable("assistant_usage_events") else { return db.failed ? nil : [] }
        let rows = db.query("SELECT e.*, s.cwd, s.repository FROM assistant_usage_events e LEFT JOIN sessions s ON s.id = e.session_id") ?? []
        if db.failed { return nil }
        return rows.compactMap { r in
            let read = r.count("cache_read_tokens"), write = r.count("cache_write_tokens")
            return entry("\(r.string("session_id") ?? ""):\(r.count("id"))", at: r.date("created_at"), model: r.string("model"),
                         cwd: r.string("cwd") ?? r.string("repository"), input: max(0, r.count("input_tokens") - read - write),
                         cacheWrite: write, cacheRead: read, output: r.count("output_tokens"))
        }
    }
}
