import Foundation

/// Mistral Vibe: ~/.vibe/logs/session/unified/<session>/listing-summary.json has its state, journal/*.jsonl what happens.
/// While a session is open, active/<session>.lock.json tells its process.
struct VibeTranscripts: TranscriptReader {
    let tool = AITool.vibe
    let commands: Set<String> = []      // it tells which sessions are open
    let tellsProcess = true
    var root = AgentFiles.folder("VIBE_HOME", ".vibe")

    private let journal = TurnLog(["\"role\":\"user\""], begins: Self.isPrompt)

    private var logs: URL { root.appendingPathComponent("logs/session") }

    func files() -> [URL] {
        let sessions = (try? FileManager.default.contentsOfDirectory(at: logs.appendingPathComponent("unified"), includingPropertiesForKeys: nil)) ?? []
        return sessions.map { $0.appendingPathComponent("listing-summary.json") }.filter(AgentFiles.exists)
    }

    /// The journal's newest two parts: a turn can go on in a second one.
    func companions(of file: URL) -> [URL] {
        let parts = (try? FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent().appendingPathComponent("journal"), includingPropertiesForKeys: nil)) ?? []
        return parts.filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.suffix(2)
    }

    func read(_ file: URL) -> [Transcript]? {
        guard let entry = JSONFile.object(file)?.object("entry"), let session = entry.object("session"), let metadata = entry.object("metadata")
        else { return nil }     // it's being written
        // Those that another session started are part of it.
        guard metadata.string("parent_session_id") == nil else { return [] }
        let id = session.string("id").flatMap { $0.contains("/") ? nil : $0 }    // it's the name of a file as well
        var t = Transcript(id: id ?? file.deletingLastPathComponent().lastPathComponent)
        t.cwd = metadata.string("cwd"); t.title = session.string("title") ?? session.string("preview")
        var lastTurn: String?
        for part in companions(of: file) {
            guard let end = journal.end(of: part) else { continue }
            func read(_ o: JSONObject) {
                add(o, to: &t)
                for d in o.object("payload")?.objects("delta") ?? [] {
                    lastTurn = d.object("state")?.object("latestTurn")?.string("status") ?? lastTurn
                }
            }
            if !end.isWhole { t.forgetCalls() }
            end.before.forEach(read)
            JSONFile.lines(end.tail, containing: ["\"projection_delta\"", "\"callback_re"], read)
        }
        let status = session.object("status"), at = session.date("updatedAt")
        switch status?.string("type") {
        case "running": t.turnOver = false; t.touch(at)
        case _ where lastTurn == "in_progress": t.turnOver = false     // the entry comes a second later
        case "failed": t.endTurn(at: at, failure: status?.string("message")?.components(separatedBy: "\n").first ?? "")
        default: t.endTurn(lastTurn == "interrupted" ? .interrupted : .turnEnd, at: at)
        }
        return [t]
    }

    @Sendable private static func isPrompt(_ o: JSONObject) -> Bool {
        (o.object("payload")?.objects("delta") ?? []).contains { $0.object("entry")?.string("type") == "message" && $0.object("entry")?.string("role") == "user" }
    }

    private func add(_ o: JSONObject, to t: inout Transcript) {
        guard let p = o.object("payload") else { return }
        switch o.string("type") {
        case "callback_registered":
            let what = p.object("routing") ?? [:], detail = what.object("detail") ?? [:], effect = detail.object("effect") ?? [:]
            if p.string("kind") == "approval" {
                t.ask(p.string("callback_id"), .approval, Transcript.summary(Self.name(effect), effect.object("input") ?? [:]),
                      Transcript.whole(effect.object("input") ?? [:]), at: what.date("createdAt"))
            } else { t.ask(p.string("callback_id"), .answer, Transcript.question(detail), Transcript.choices(detail), at: what.date("createdAt")) }
        case "callback_resolved": t.answered(p.string("callback_id"), at: nil)
        default:
            for entry in p.objects("delta").compactMap({ $0.object("entry") }) {
                let at = entry.date("updatedAt"), id = entry.string("id"), detail = entry.object("detail") ?? [:]
                switch (entry.string("type"), entry.string("role")) {
                case ("message", "user"): t.prompt(Transcript.text(entry["content"]), at: at)
                case ("message", "assistant"): t.reply(Transcript.text(entry["content"]), at: at)
                case ("effect", _):     // a tool call; it comes again when it's done
                    t.toolFinished(id, at: at)
                    guard entry.object("state")?.string("status") == "running" else { continue }
                    let name = Self.name(detail), input = detail.object("input") ?? [:]
                    t.toolStarted(id, name, input, at: at)
                    if name == "ask_user_question" { t.ask(id, .answer, Transcript.question(input), Transcript.choices(input), at: at) }
                default: break
                }
            }
        }
    }

    /// "file_system.bash" -> "bash"
    private static func name(_ detail: JSONObject) -> String { detail.string("toolName")?.components(separatedBy: ".").last ?? "tool" }

    func complete(_ transcripts: [Transcript]) -> [Transcript] {
        transcripts.map { t in
            var t = t
            let lock = JSONFile.object(logs.appendingPathComponent("active/\(t.id).lock.json"))
            if let pid: Int32 = lock?.whole("process_id"), let since = lock?.date("acquired_at") { t.process = .init(pid: pid, since: since) } else { t.isOpen = false }
            return t
        }
    }
}
