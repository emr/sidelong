import Foundation

/// Gemini CLI: ~/.gemini/tmp/<project>/chats/session-*.jsonl, or one .json object before that; subagents' in folders below.
struct GeminiLog: UsageLog {
    let tool = AITool.gemini
    var root = AgentFiles.home.appendingPathComponent(".gemini/tmp")

    func files() -> [URL] {
        AgentFiles.list(root) { ["json", "jsonl"].contains($0.pathExtension) && $0.pathComponents.contains("chats") }
    }

    func parse(_ file: URL) -> [UsageEntry]? {
        let project = Self.cwd(file)
        var session = file.deletingPathExtension().lastPathComponent
        var messages: [JSONObject] = []
        if file.pathExtension == "json" {
            guard let o = JSONFile.object(file) else { return [] }
            session = o.string("sessionId") ?? session
            messages = o.objects("messages")
        } else {
            JSONFile.lines(file, containing: ["\"sessionId\"", "\"tokens\""]) { o in
                if let id = o.string("sessionId") { session = id }
                messages.append(o)
            }
        }
        return messages.enumerated().compactMap { i, m in
            guard m.string("type") == "gemini", let tokens = m.object("tokens") else { return nil }
            let input = tokens.count("input"), read = min(tokens.count("cached"), input)
            return entry("\(session):\(m.string("id") ?? "\(i)")", at: m.date("timestamp"), model: m.string("model"), cwd: project,
                         input: input - read, cacheRead: read, output: tokens.count("output") + tokens.count("thoughts"))
        }
    }

    /// The project's folder, which Gemini CLI writes next to its chats.
    static func cwd(_ file: URL) -> String? {
        var folder = file.deletingLastPathComponent()
        while folder.lastPathComponent != "chats", folder.pathComponents.count > 2 { folder.deleteLastPathComponent() }
        let root = folder.deletingLastPathComponent().appendingPathComponent(".project_root")
        let path = (try? String(contentsOf: root, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.flatMap { $0.isEmpty ? nil : $0 }
    }
}
