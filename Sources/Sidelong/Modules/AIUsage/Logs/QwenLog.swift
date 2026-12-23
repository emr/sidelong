import Foundation

/// Qwen Code: ~/.qwen/projects/<escaped folder>/chats/*.jsonl.
struct QwenLog: UsageLog {
    let tool = AITool.qwen
    var root = AgentFiles.home.appendingPathComponent(".qwen/projects")

    func files() -> [URL] { AgentFiles.list(root) { $0.pathExtension == "jsonl" && $0.pathComponents.contains("chats") } }

    func parse(_ file: URL) -> [UsageEntry]? {
        var out: [UsageEntry] = []
        JSONFile.lines(file, containing: ["\"usageMetadata\""]) { o in
            guard o.string("type") == "assistant", let usage = o.object("usageMetadata") else { return }
            let prompt = usage.count("promptTokenCount"), read = min(usage.count("cachedContentTokenCount"), prompt)
            // Whether the output count includes reasoning depends on the model's API; the total always does.
            let output = max(usage.count("candidatesTokenCount"), usage.count("totalTokenCount") - prompt)
            // A branch copies the messages before it with their ids, under a session id of its own.
            if let e = entry(o.string("uuid") ?? "\(file.lastPathComponent):\(out.count)", at: o.date("timestamp"),
                             model: o.string("model"), cwd: o.string("cwd"),
                             input: prompt - read, cacheRead: read, output: output) { out.append(e) }
        }
        return out
    }
}
