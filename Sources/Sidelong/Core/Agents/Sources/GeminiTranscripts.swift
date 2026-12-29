import Foundation

/// Gemini CLI: ~/.gemini/tmp/<project>/chats/session-*.jsonl. A message is written again when it changes.
struct GeminiTranscripts: TranscriptReader {
    let tool = AITool.gemini
    let commands: Set<String> = ["gemini"]
    var root = AgentFiles.home.appendingPathComponent(".gemini/tmp")

    func files() -> [URL] {
        AgentFiles.list(root) { $0.pathExtension == "jsonl" && $0.deletingLastPathComponent().lastPathComponent == "chats" }
    }

    func read(_ file: URL) -> [Transcript]? {
        guard let ends = JSONFile.ends(file, head: 64 << 10, tail: 512 << 10) else { return nil }
        var id: String?
        JSONFile.lines(ends.head, containing: ["\"sessionId\""]) { id = id ?? $0.string("sessionId") }
        var t = Transcript(id: id ?? file.lastPathComponent)
        t.cwd = Self.cwd(file)
        JSONFile.lines(ends.tail) { o in
            let at = o.date("timestamp")
            switch o.string("type") {
            case "user": t.prompt(Transcript.text(o["content"]), at: at)
            case "gemini":
                t.reply(Transcript.text(o["content"]), at: at)
                let calls = o.objects("toolCalls")
                for call in calls {
                    t.toolFinished(call.string("id"), at: at)
                    if !["success", "error", "cancelled"].contains(call.string("status") ?? "") {
                        t.toolStarted(call.string("id"), call.string("name"), call.object("args") ?? [:], at: at)
                    }
                }
                // An answer without tool calls is the last one.
                if calls.isEmpty, Transcript.text(o["content"]) != nil { t.endTurn(at: at) }
            default: break
            }
        }
        return [t]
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
