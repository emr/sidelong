import Foundation

/// Codex's own databases, with what its logs of the sessions don't tell: which process works on one, and what it's called.
struct CodexDatabases {
    /// Codex's folder.
    let root: URL

    /// The process that wrote each session's latest log line, and when. Older versions don't log that. The one inside an app can be
    /// of another version than the one in the terminal, with a database of its own.
    func runners(of sessions: [String]) -> [String: Transcript.Process] {
        guard !sessions.isEmpty else { return [:] }
        var found: [String: Transcript.Process] = [:]
        for logs in files("logs").compactMap(SQLiteFile.init) {
            for id in sessions {
                guard let rows = logs.query("SELECT process_uuid AS process, ts FROM logs WHERE thread_id = ? ORDER BY ts DESC, ts_nanos DESC, id DESC LIMIT 1", [id])
                else { break }
                // "pid:4711:<a random id>"
                guard let parts = rows.first?.string("process")?.split(separator: ":"), parts.count == 3, let pid = Int32(parts[1]), let at = rows[0].date("ts"),
                      at > found[id]?.since ?? .distantPast else { continue }
                found[id] = .init(pid: pid, since: at)
            }
        }
        return found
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
