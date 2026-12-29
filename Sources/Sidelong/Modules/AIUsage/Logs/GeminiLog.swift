import Foundation

/// Gemini CLI: ~/.gemini/tmp/<project>/chats/session-*.jsonl, or one .json object before that; subagents' in folders below.
struct GeminiLog: UsageLog {
    let tool = AITool.gemini
    var root = GeminiTranscripts().root

    func files() -> [URL] {
        AgentFiles.list(root) { ["json", "jsonl"].contains($0.pathExtension) && $0.pathComponents.contains("chats") }
    }

    func parse(_ file: URL) -> [UsageEntry]? {
        let project = GeminiTranscripts.cwd(file)
        var session = file.deletingPathExtension().lastPathComponent
        var messages: [JSONObject] = []
        if file.pathExtension == "json" {
            guard let o = JSONFile.object(file) else { return nil }     // it's being written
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
}
