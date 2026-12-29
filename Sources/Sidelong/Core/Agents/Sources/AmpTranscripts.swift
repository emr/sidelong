import Foundation

/// Amp: ~/.local/share/amp/threads/*.json.
struct AmpTranscripts: TranscriptReader {
    let tool = AITool.amp
    let commands: Set<String> = ["amp"]
    var root = AgentFiles.data("amp/threads")

    func files() -> [URL] { AgentFiles.list(root) { $0.pathExtension == "json" } }

    func read(_ file: URL) -> [Transcript]? {
        guard let thread = JSONFile.object(file) else { return nil }     // it's being written
        var t = Transcript(id: thread.string("id") ?? file.lastPathComponent)
        t.cwd = Self.cwd(thread); t.title = thread.string("title")
        for m in thread.objects("messages").suffix(10) {
            let words = Transcript.text(m["content"]), at = m.date("timestamp") ?? m.object("usage")?.date("timestamp")
            if m.string("role") == "assistant" {
                t.reply(words, at: at)
                switch m.object("state")?.string("stopReason") {
                case "tool_use": t.turnOver = false
                case nil: break
                default: t.endTurn(at: at)
                }
            } else if let words { t.prompt(words, at: at) }
        }
        return [t]
    }

    /// The folder the thread was started in.
    static func cwd(_ thread: JSONObject) -> String? {
        thread.object("env")?.object("initial")?.objects("trees").first?.string("uri").flatMap { URL(string: $0)?.path }
    }
}
