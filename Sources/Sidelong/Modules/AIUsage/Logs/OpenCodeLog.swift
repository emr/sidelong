import Foundation

/// OpenCode: ~/.local/share/opencode/opencode*.db. Version 2 has tables of its own and keeps the older ones beside them. Kilo
/// Code is made from it: ~/.local/share/kilo/kilo*.db.
struct OpenCodeLog: UsageLog {
    var tool = AITool.openCode
    /// What the files' names start with.
    var name = OpenCodeTranscripts().name
    var root = OpenCodeTranscripts().root

    static let kilo = OpenCodeLog(tool: .kilo, name: OpenCodeTranscripts.kilo.name, root: OpenCodeTranscripts.kilo.root)

    func files() -> [URL] { OpenCodeTranscripts(name: name, root: root).files() }
    func companions(of file: URL) -> [URL] { OpenCodeTranscripts(name: name, root: root).companions(of: file) }

    func parse(_ file: URL) -> [UsageEntry]? { parse(file, since: .distantPast) }

    func parse(_ file: URL, since start: Date) -> [UsageEntry]? {
        guard let db = SQLiteFile(file) else { return nil }
        func rows(_ messages: String, _ sessions: String, _ model: String, _ condition: String) -> [JSONObject] {
            guard db.hasTable(messages), db.hasTable(sessions) else { return [] }
            return db.query("""
                SELECT m.time_created, s.directory, json_extract(m.data, '\(model)') AS model,
                       json_extract(m.data, '$.tokens') AS tokens
                FROM \(messages) m LEFT JOIN \(sessions) s ON s.id = m.session_id
                WHERE m.time_created >= \(Int(start.timeIntervalSince1970 * 1000)) AND json_valid(m.data) AND \(condition)
                """) ?? []
        }
        let all = (rows("session_message", "session_v2", "$.model.id", "m.type IN ('assistant', 'compaction')")
            + rows("message", "session", "$.modelID", "json_extract(m.data, '$.role') = 'assistant'"))
            .compactMap { r -> UsageEntry? in
                guard let tokens = r.string("tokens").flatMap(JSONFile.object) as JSONObject? else { return nil }
                let cache = tokens.object("cache") ?? [:]
                let input = tokens.count("input"), write = cache.count("write"), read = cache.count("read")
                let output = tokens.count("output") + tokens.count("reasoning")
                // The same message can be in both versions' tables, and a fork copies those before it under new ids. The
                // time and the tokens stay the same.
                return entry("\(r.count("time_created")):\(input):\(write):\(read):\(output)", at: r.date("time_created"),
                             model: r.string("model"), cwd: r.string("directory"), input: input, cacheWrite: write, cacheRead: read,
                             output: output)
            }
        return db.failed ? nil : all
    }
}
