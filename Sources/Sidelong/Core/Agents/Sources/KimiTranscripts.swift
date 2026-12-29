import Foundation

/// Kimi Code: ~/.kimi-code/sessions/<folder>/<session>/agents/main/wire.jsonl and state.json. Older versions don't log
/// the end of a turn; then a session counts as running while its log grows.
struct KimiTranscripts: TranscriptReader {
    let tool = AITool.kimi
    let commands: Set<String> = ["kimi", "kimi-code"]
    var root = AgentFiles.folder("KIMI_CODE_HOME", ".kimi-code")
    private let wire = TurnLog(["\"turn.prompt\"", "\"turn.ended\""], begins: { $0.string("type") == "turn.prompt" }, ends: { $0.string("type") == "turn.ended" })

    /// The logs of all agents. A session is told by its main one's.
    static func logs(in root: URL) -> [URL] { AgentFiles.list(root.appendingPathComponent("sessions")) { $0.lastPathComponent == "wire.jsonl" } }

    func files() -> [URL] { Self.logs(in: root).filter { $0.deletingLastPathComponent().lastPathComponent == "main" } }

    private static func session(_ file: URL) -> URL { file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    /// The title comes from the service, after the log's last line.
    func companions(of file: URL) -> [URL] { [Self.session(file).appendingPathComponent("state.json")] }

    func read(_ file: URL) -> [Transcript]? {
        guard let end = wire.end(of: file), let state = Self.about(companions(of: file)[0]) else { return nil }
        var t = Transcript(id: Self.session(file).lastPathComponent)
        t.cwd = state.string("workDir") ?? state.string("cwd"); t.title = state.string("title")
        var logsEnds = false
        func read(_ o: JSONObject) {
            let at = o.date("time")
            switch o.string("type") {
            case "turn.prompt", "turn.steer":
                t.prompt(Transcript.text(o["input"]), at: at)
                if o["turnId"] != nil { logsEnds = true }
            case "turn.ended":
                logsEnds = true
                switch o.string("reason") {
                case "failed": t.endTurn(at: at, failure: o.object("error")?.string("message") ?? "")
                case "cancelled": t.endTurn(.interrupted, at: at)
                default: t.endTurn(at: at)
                }
            case "interaction.request":
                let request = o.object("request") ?? [:]
                switch o.string("kind") {
                case "approval":
                    // What it shows the user: a command, a path, an address, or for other tools' own calls all of their input.
                    let shown = request.object("display"), input = shown?.object("detail") ?? shown ?? request.object("input") ?? [:]
                    t.ask(o.string("id"), .approval, Transcript.summary(request.string("toolName") ?? "tool", input), Transcript.whole(input), at: at)
                case "question":
                    t.askQuestion(o.string("id"), request, at: at)
                default: t.touch(at)
                }
            case "interaction.resolved": t.answered(o.string("id"), at: at)
            case "turn.cancel" where o.string("target") != "queued": t.endTurn(.interrupted, at: at)
            default: t.touch(at)
            }
        }
        end.before.forEach(read)
        JSONFile.lines(end.tail, read)
        if !logsEnds { t.turnOver = nil }
        return [t]
    }
}
