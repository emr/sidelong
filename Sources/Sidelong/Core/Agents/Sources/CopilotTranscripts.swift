import Foundation

/// GitHub Copilot in the terminal, in VS Code and in its own app: ~/.copilot/session-state/<session>/events.jsonl and
/// workspace.yaml. While a session is open, there's a file with the process id next to them.
struct CopilotTranscripts: TranscriptReader {
    let tool = AITool.copilot
    let commands: Set<String> = ["copilot"]
    let tellsProcess = true
    var root = AgentFiles.folder("COPILOT_HOME", ".copilot")

    private var sessions: URL { root.appendingPathComponent("session-state") }

    func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: sessions, includingPropertiesForKeys: nil)) ?? []).map { $0.appendingPathComponent("events.jsonl") }
    }
    func companions(of file: URL) -> [URL] { [file.deletingLastPathComponent().appendingPathComponent("workspace.yaml")] }

    func read(_ file: URL) -> [Transcript]? {
        guard let ends = JSONFile.ends(file, head: 64 << 10, tail: 256 << 10) else { return [] }
        var t = Transcript(id: file.deletingLastPathComponent().lastPathComponent)
        JSONFile.lines(ends.head, containing: ["\"session.start\""]) { t.cwd = $0.object("data")?.object("context")?.string("cwd") ?? t.cwd }
        for line in ((try? String(contentsOf: companions(of: file)[0], encoding: .utf8)) ?? "").split(separator: "\n") {
            let value = line.drop { $0 != ":" }.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            guard !value.isEmpty else { continue }
            if line.hasPrefix("cwd:") { t.cwd = value }
            if line.hasPrefix("name:") { t.title = value }
        }
        var goesOn = false      // the answer that just ended has tool calls, so there will be another one
        // Helpers in the background work on after the answer, and again when the agent writes to them.
        var isAnswered = false
        var atWork: [String: Bool] = [:]    // those at work, with whether their answer goes on
        func helped(_ at: Date?, wasStopped: Bool = false) {
            t.touch(at)
            guard isAnswered else { return }
            if !atWork.isEmpty { t.turnOver = false } else if t.turnOver != true { t.endTurn(wasStopped ? .interrupted : .turnEnd, at: at) }
        }
        JSONFile.lines(ends.tail) { o in
            let at = o.date("timestamp"), data = o.object("data") ?? [:], helper = o.string("agentId") ?? ""
            switch o.string("type") {
            case "permission.requested", "program.permission_requested":
                let what = data.object("permissionRequest") ?? [:], call = t.pending.last { $0.id == what.string("toolCallId") }, line = what.string("fullCommandText")
                // The user's own hook has already decided.
                guard data.bool("resolvedByHook") != true else { return }
                t.ask(data.string("requestId"), .approval, line.map { "Bash: \($0)" } ?? call?.summary ?? what.string("intention"),
                      line.flatMap { Transcript.whole(["command": $0]) } ?? call?.whole, at: at)
            case "permission.completed": t.answered(data.string("requestId"), at: at)
            case "subagent.started" where data.string("executionMode") == "background":
                if !helper.isEmpty { atWork[helper] = true }
                t.touch(at)
            case "subagent.completed", "subagent.failed":
                atWork[helper] = nil
                helped(at, wasStopped: data.bool("cancelled") == true)
            case let type where !helper.isEmpty:
                switch type {
                case "user.message", "assistant.turn_start": atWork[helper] = true
                case "assistant.message": if atWork[helper] != nil { atWork[helper] = !data.objects("toolRequests").isEmpty }
                case "assistant.turn_end": if atWork[helper] == false { atWork[helper] = nil }
                case "session.error": atWork[helper] = nil
                default: break
                }
                helped(at)
            case "session.resume" where data.bool("sessionWasActive") != true: atWork = [:]    // none outlived the process
            // Skills and other agents write in the user's name.
            case "user.message" where data.string("source") == nil: isAnswered = false; t.prompt(data.string("content"), at: at)
            case "assistant.turn_start": t.turnOver = false; goesOn = false; isAnswered = false; t.touch(at)
            case "assistant.message":
                t.reply(data.string("content"), at: at)
                goesOn = !data.objects("toolRequests").isEmpty
            case "tool.execution_start":
                let id = data.string("toolCallId"), name = data.string("toolName"), input = data.object("arguments") ?? [:]
                t.toolStarted(id, name, input, at: at)
                if name == "ask_user" { t.ask(id, .answer, Transcript.question(input), Transcript.choices(input), at: at) }
                if name == "exit_plan_mode" { t.ask(id, .approval, "Plan", at: at) }
            case "tool.execution_complete": t.toolFinished(data.string("toolCallId"), at: at)
            case "assistant.turn_end" where t.pending.isEmpty && !goesOn && t.turnOver != true:
                isAnswered = true
                helped(at)
            case "session.error":
                isAnswered = false
                let isLimit = data.string("errorType") == "quota" || ["user_weekly_rate_limited", "user_global_rate_limited"].contains(data.string("errorCode"))
                t.endTurn(isLimit ? .limited : .failed, at: at, failure: data.string("message") ?? "")
            case "abort", "session.shutdown":
                isAnswered = false
                if t.turnOver != true { t.endTurn(.interrupted, at: at) }
            default: break
            }
        }
        return [t]
    }

    func complete(_ transcripts: [Transcript]) -> [Transcript] {
        transcripts.map { t in
            var t = t
            let files = (try? FileManager.default.contentsOfDirectory(at: sessions.appendingPathComponent(t.id), includingPropertiesForKeys: nil)) ?? []
            t.process = files.lazy.compactMap { file -> Transcript.Process? in    // "inuse.4711.lock"
                let parts = file.lastPathComponent.split(separator: ".")
                guard parts.count == 3, parts[0] == "inuse", parts[2] == "lock", let pid = Int32(parts[1]) else { return nil }
                return .init(pid: pid, since: AgentFiles.Stamp([file]).modified)
            }.max { $0.since < $1.since }
            if t.process == nil { t.isOpen = false }
            return t
        }
    }
}
