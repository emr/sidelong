import Foundation

/// Codex's own databases, with what its logs of the sessions don't tell: which process works on one, and what it's called.
struct CodexDatabases {
    /// `project` is the one that the ChatGPT app files it under.
    struct Name { let title: String?, project: String? }

    /// Codex's folder.
    let root: URL
    private let lastRunners = LastAnswers<Transcript.Process>(), lastNames = LastAnswers<Name>()

    init(root: URL) { self.root = root }

    /// The process that wrote each session's latest log line, and when. Older versions don't log that. The one inside an app can be
    /// of another version than the one in the terminal, with a database of its own.
    func runners(of sessions: [String]) -> [String: Transcript.Process] {
        guard !sessions.isEmpty else { return [:] }
        var found: [String: Transcript.Process] = [:], isComplete = true
        for file in files("logs") {
            guard let logs = SQLiteFile(file) else { isComplete = false; continue }
            defer { if logs.failed { isComplete = false } }
            for id in sessions {
                guard let rows = logs.query("SELECT process_uuid AS process, ts FROM logs WHERE thread_id = ? ORDER BY ts DESC, ts_nanos DESC, id DESC LIMIT 1", [id])
                else { break }
                // "pid:4711:<a random id>"
                guard let parts = rows.first?.string("process")?.split(separator: ":"), parts.count == 3, let pid = Int32(parts[1]), let at = rows[0].date("ts"),
                      at > found[id]?.since ?? .distantPast else { continue }
                found[id] = .init(pid: pid, since: at)
            }
        }
        return lastRunners.filled(found, isComplete: isComplete)
    }

    /// What the sessions are called. Older versions have less in it, or no database.
    func names(of sessions: [String]) -> [String: Name] {
        guard !sessions.isEmpty, let file = files("state").first else { return [:] }
        guard let db = SQLiteFile(file) else { return lastNames.filled([:], isComplete: false) }
        let columns = db.columns("threads"), hasProjects = columns.contains("project_id") && db.hasTable("projects")
        var found: [String: Name] = [:]
        if columns.contains("id"), columns.contains("title") {
            let rows = db.query("""
                SELECT t.id AS id, \(columns.contains("name") ? "t.name" : "NULL") AS name, t.title AS title,
                       \(hasProjects ? "p.name" : "NULL") AS project
                FROM threads t \(hasProjects ? "LEFT JOIN projects p ON p.id = t.project_id" : "")
                WHERE t.id IN (\(sessions.map { _ in "?" }.joined(separator: ",")))
                """, sessions) ?? []
            for row in rows { if let id = row.string("id") { found[id] = Name(title: row.string("name") ?? row.string("title"), project: row.string("project")) } }
        }
        return lastNames.filled(found, isComplete: !db.failed)
    }

    /// Codex's databases have a number: "state_5.sqlite". It goes up when their shape changes. The newest one comes first. The user can
    /// keep them in another folder, with a setting or an environment variable, and the logs in one of their own.
    func files(_ name: String) -> [URL] {
        let settings = settings(), home = ProcessInfo.processInfo.environment["CODEX_SQLITE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
        func folder(_ path: String) -> URL {
            let full = (path as NSString).expandingTildeInPath
            return full.hasPrefix("/") ? URL(fileURLWithPath: full) : root.appendingPathComponent(full)
        }
        let folders = [name == "logs" ? settings["log_dir"].map(folder) : nil, (settings["sqlite_home"] ?? home).map(folder) ?? root].compactMap { $0 }
        return folders.flatMap(AgentFiles.inside).compactMap { file -> (URL, Int)? in
            guard file.pathExtension == "sqlite", file.lastPathComponent.hasPrefix(name + "_") else { return nil }
            return Int(file.deletingPathExtension().lastPathComponent.dropFirst(name.count + 1)).map { (file, $0) }
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Those with a text in config.toml, before its tables.
    private func settings() -> [String: String] {
        let text = (try? String(contentsOf: root.appendingPathComponent("config.toml"), encoding: .utf8)) ?? ""
        var found: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("[") { break }
            if let hit = line.wholeMatch(of: #/\s*(\w+)\s*=\s*(?:"([^"]+)"|'([^']+)')\s*(?:#.*)?/#), let value = hit.2 ?? hit.3 { found[String(hit.1)] = String(value) }
        }
        return found
    }
}
