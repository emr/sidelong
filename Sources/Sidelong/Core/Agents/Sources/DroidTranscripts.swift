import Foundation

/// Factory's Droid: ~/.factory/sessions/<escaped folder>/<session>.jsonl.
struct DroidTranscripts: TranscriptReader {
    let tool = AITool.droid
    let commands: Set<String> = ["droid"]
    var root = AgentFiles.home.appendingPathComponent(".factory/sessions")

    func files() -> [URL] { AgentFiles.list(root) { $0.pathExtension == "jsonl" } }

    func read(_ file: URL) -> [Transcript]? {
        guard let ends = JSONFile.ends(file, head: 64 << 10, tail: 256 << 10) else { return nil }
        var t = Transcript(id: file.deletingPathExtension().lastPathComponent)
        JSONFile.lines(ends.head, containing: ["\"session_start\""]) { t.cwd = $0.string("cwd") ?? t.cwd; t.title = $0.string("title") }
        JSONFile.lines(ends.tail, containing: ["\"message\""]) { o in
            guard let message = o.object("message") else { return }
            let at = o.date("timestamp"), blocks = message.objects("content")
            let words = Transcript.text(message["content"])
            let calls = blocks.filter { $0.string("type") == "tool_use" }
            if message.string("role") == "assistant" {
                t.reply(words, at: at)
                for call in calls { t.toolStarted(call.string("id"), call.string("name"), call.object("input") ?? [:], at: at) }
                if calls.isEmpty, words != nil { t.endTurn(at: at) }
            } else {
                for b in blocks where b.string("type") == "tool_result" { t.toolFinished(b.string("tool_use_id"), at: at) }
                if let words, !words.hasPrefix("<") { t.prompt(words, at: at) }
            }
        }
        return [t]
    }
}
