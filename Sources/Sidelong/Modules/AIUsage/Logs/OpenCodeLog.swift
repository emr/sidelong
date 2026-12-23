import Foundation

/// OpenCode: ~/.local/share/opencode/opencode*.db. Version 2 has tables of its own and keeps the older ones beside them.
struct OpenCodeLog: UsageLog {
    let tool = AITool.openCode
    var root = AgentFiles.data("opencode")

    func files() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "db" && $0.lastPathComponent.hasPrefix("opencode") }
    }
    func companions(of file: URL) -> [URL] { [URL(fileURLWithPath: file.path + "-wal")] }

    func parse(_ file: URL) -> [UsageEntry] {
        guard let db = SQLiteFile(file) else { return [] }
        // A message moved to the new tables keeps its id, so it's counted once.
        func rows(_ messages: String, _ sessions: String, _ model: String, _ condition: String) -> [JSONObject] {
            guard db.hasTable(messages), db.hasTable(sessions) else { return [] }
            return db.query("""
                SELECT m.id, m.session_id, m.time_created, s.directory, json_extract(m.data, '\(model)') AS model,
                       json_extract(m.data, '$.tokens') AS tokens
                FROM \(messages) m LEFT JOIN \(sessions) s ON s.id = m.session_id
                WHERE json_valid(m.data) AND \(condition)
                """) ?? []
        }
        return (rows("session_message", "session_v2", "$.model.id", "m.type IN ('assistant', 'compaction')")
            + rows("message", "session", "$.modelID", "json_extract(m.data, '$.role') = 'assistant'"))
            .compactMap { r in
                guard let tokens = r.string("tokens").flatMap(JSONFile.object) as JSONObject? else { return nil }
                let cache = tokens.object("cache") ?? [:]
                return entry("\(r.string("session_id") ?? ""):\(r.string("id") ?? "")", at: r.date("time_created"),
                             model: r.string("model"), cwd: r.string("directory"), input: tokens.count("input"),
                             cacheWrite: cache.count("write"), cacheRead: cache.count("read"),
                             output: tokens.count("output") + tokens.count("reasoning"))
            }
    }
}
