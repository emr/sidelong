import Foundation

/// Pi and the tools made from it, which write the same files: <root>/<folder>/<time>_<session>.jsonl.
struct PiTranscripts: TranscriptReader {
    let tool: AITool
    let commands: Set<String>
    let root: URL

    static let pi = PiTranscripts(tool: .pi, commands: ["pi", "pi-coding-agent"], root: AgentFiles.folder("PI_CODING_AGENT_DIR", ".pi/agent").appendingPathComponent("sessions"))
    static let ohMyPi = PiTranscripts(tool: .ohMyPi, commands: ["omp"], root: AgentFiles.home.appendingPathComponent(".omp/agent/sessions"))
    static let auggie = PiTranscripts(tool: .auggie, commands: ["auggie", "auggie-v2"], root: AgentFiles.home.appendingPathComponent(".augment/sessions-v2"))

    private static let questions: Set<String> = ["ask", "ask-user", "ask_user", "ask_user_question", "question"]

    /// Those of subagents are in folders further down.
    func files() -> [URL] {
        func list(_ folder: URL) -> [URL] { (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] }
        return list(root).flatMap(list).filter { $0.pathExtension == "jsonl" }
    }

    func read(_ file: URL) -> [Transcript]? {
        guard let ends = JSONFile.ends(file, head: 64 << 10, tail: 256 << 10) else { return [] }
        var header: JSONObject?, title: String?
        JSONFile.lines(ends.head, containing: ["\"session\"", "\"title\""]) { o in
            if o.string("type") == "session" { header = header ?? o }
            if o.string("type") == "title" { title = o.string("title") }
        }
        guard let header else { return [] }
        var t = Transcript(id: header.string("id") ?? file.lastPathComponent)
        t.cwd = header.string("cwd"); t.title = title ?? header.string("title")
        var inside: [String: [String]] = [:]    // the calls that a call made; only that one has a result after a crash
        JSONFile.lines(ends.tail) { o in
            let at = o.date("timestamp"), data = o.object("data") ?? [:]
            switch (o.string("type"), o.string("customType")) {
            case ("message", _):
                let message = o.object("message") ?? [:]
                add(message, at: at, to: &t)
                if message.string("role") == "toolResult", let calls = message.string("toolCallId").flatMap({ inside[$0] }) { calls.forEach { t.answered($0, at: at) } }
            case ("session_info", _): t.title = o.string("name") ?? t.title
            case ("custom", "tool_approval_requested"):
                let call = data.string("toolCallId")
                if let call, let parent = data.string("parentToolCallId") { inside[parent, default: []].append(call) }
                t.ask(call, .approval, t.pending.contains { $0.id == call } ? nil : data.string("toolName"), at: at)
            case ("custom", "tool_approval_resolved"): t.answered(data.string("toolCallId"), at: at)
            case ("custom", "session_exit"): if t.turnOver != true { t.endTurn(.interrupted, at: at) }
            default: break
            }
        }
        return [t]
    }

    private func add(_ m: JSONObject, at: Date?, to t: inout Transcript) {
        let text = Transcript.text(m["content"])
        switch m.string("role") {
        case "user": t.prompt(text, at: at)
        case "toolResult": t.toolFinished(m.string("toolCallId"), at: at)
        case "assistant":
            t.reply(text, at: at)
            switch m.string("stopReason") {
            case "error": return t.endTurn(at: at, failure: m.string("errorMessage") ?? "")
            case "stop", "length": return t.endTurn(at: at)
            case "aborted": return t.endTurn(.interrupted, at: at)
            default: t.turnOver = false
            }
            for call in m.objects("content") where call.string("type") == "toolCall" {
                let input = call.object("arguments") ?? [:], id = call.string("id"), name = call.string("name") ?? "tool"
                t.toolStarted(id, name, input, at: at)
                if Self.questions.contains(name) {
                    let form = input.string("html").map(HTMLForm.init)
                    t.ask(id, .answer, form?.question ?? Transcript.question(input), form?.ask ?? Transcript.choices(input), at: at)
                }
            }
        default: break
        }
    }
}
