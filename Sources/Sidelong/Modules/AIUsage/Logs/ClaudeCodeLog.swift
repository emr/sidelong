import Foundation

/// Claude Code: transcripts in ~/.claude/projects/<escaped folder>/, subagents' in folders below.
struct ClaudeCodeLog: GrowingUsageLog {
    let tool = AITool.claudeCode
    var root = AgentFiles.folder("CLAUDE_CONFIG_DIR", ".claude").appendingPathComponent("projects")

    func files() -> [URL] { AgentFiles.list(root) { $0.pathExtension == "jsonl" } }

    func parse(_ lines: Data, of file: URL) -> [UsageEntry] {
        let folder = file.pathComponents.dropFirst(root.pathComponents.count).first
        var out: [UsageEntry] = []
        JSONFile.lines(lines, containing: ["\"usage\""]) { o in
            // "<synthetic>" messages are Claude Code's own.
            guard o.string("type") == "assistant", let message = o.object("message"), let usage = message.object("usage"),
                  let model = message.string("model"), model.hasPrefix("claude-") else { return }
            let writes = usage.object("cache_creation").map {
                $0.count("ephemeral_5m_input_tokens") + $0.count("ephemeral_1h_input_tokens")
            } ?? usage.count("cache_creation_input_tokens")
            // Resumed sessions and streaming repeat a response: its message and request ids tell. Subagents count
            // toward the project they ran in.
            let id = "\(message.string("id") ?? UUID().uuidString):\(o.string("requestId") ?? "")"
            if let e = entry(id, at: o.date("timestamp"), model: model, cwd: o.string("cwd"), project: folder,
                             input: usage.count("input_tokens"), cacheWrite: writes,
                             cacheRead: usage.count("cache_read_input_tokens"), output: usage.count("output_tokens")) {
                out.append(e)
            }
        }
        return out
    }
}
