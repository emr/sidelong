import Foundation

/// Qwen Code: ~/.qwen/projects/<escaped folder>/chats/*.jsonl.
struct QwenTranscripts: TranscriptReader {
    let tool = AITool.qwen
    let commands: Set<String> = ["qwen", "qwen-code", "qwen-aot"]
    var root = AgentFiles.home.appendingPathComponent(".qwen/projects")

    func files() -> [URL] { AgentFiles.list(root) { $0.pathExtension == "jsonl" && $0.pathComponents.contains("chats") } }

    func read(_ file: URL) -> [Transcript]? {
        guard let ends = JSONFile.ends(file, head: 0, tail: 512 << 10) else { return nil }
        var t = Transcript(id: file.deletingPathExtension().lastPathComponent)
        JSONFile.lines(ends.tail) { o in
            t.cwd = o.string("cwd") ?? t.cwd
            let at = o.date("timestamp"), parts = o.object("message")?.objects("parts") ?? []
            let words = parts.filter { $0.bool("thought") != true }.compactMap { $0.string("text") }.joined()
            switch o.string("type") {
            case "user" where !words.isEmpty: t.prompt(words, at: at)
            case "tool_result": for p in parts { t.toolFinished(p.object("functionResponse")?.string("id"), at: at) }
            case "assistant":
                t.reply(words, at: at)
                let calls = parts.compactMap { $0.object("functionCall") }
                for call in calls { t.toolStarted(call.string("id"), call.string("name"), call.object("args") ?? [:], at: at) }
                if calls.isEmpty, !words.isEmpty { t.endTurn(at: at) }
            default: break
            }
        }
        return [t]
    }
}
