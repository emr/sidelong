import Foundation

/// Grok Build: ~/.grok/sessions/<escaped folder>/<session>/updates.jsonl, events.jsonl for the approvals, and summary.json.
/// ~/.grok/active_sessions.json has those open in terminals with their processes. Version 2 has its sessions in ~/.grok/agent-host.
struct GrokTranscripts: TranscriptReader {
    let tool = AITool.grok
    let commands: Set<String> = ["grok"]
    /// An editor's `grok agent stdio` has all of its threads. `grok agent leader` runs those of the terminals.
    let servers: Set<String> = ["agent"]
    let tellsProcess = true
    var root = AgentFiles.folder("GROK_HOME", ".grok")
    private let log = Log()

    /// The logs of all sessions but version 2's.
    static func logs(in root: URL) -> [URL] {
        AgentFiles.list(root.appendingPathComponent("sessions")) { $0.lastPathComponent == "updates.jsonl" }
    }

    func files() -> [URL] { Self.logs(in: root) + AgentHostChats.files([root.appendingPathComponent("agent-host")]) }

    func companions(of file: URL) -> [URL] {
        file.pathExtension == "sqlite" ? AgentHostChats.companions(of: file) : [file.deletingLastPathComponent().appendingPathComponent("events.jsonl")]
    }

    func read(_ file: URL) -> [Transcript]? {
        if file.pathExtension == "sqlite" { return AgentHostChats.read(file) }
        let folder = file.deletingLastPathComponent()
        let summary = JSONFile.object(folder.appendingPathComponent("summary.json")) ?? [:]
        guard let ends = JSONFile.ends(file, head: 0, tail: 256 << 10) else { return [] }
        var t = Transcript(id: summary.object("info")?.string("id") ?? folder.lastPathComponent)
        t.cwd = Self.cwd(of: folder, summary)
        t.title = summary.string("generated_title") ?? summary.string("session_summary")
        var words = "", speaker = ""   // messages come in chunks
        JSONFile.lines(ends.tail) { o in
            guard let u = o.object("params")?.object("update"), let kind = u.string("sessionUpdate") else { return }
            let at = o.date("timestamp"), text = u.object("content")?.string("text") ?? ""
            words = kind == speaker ? words + text : text
            speaker = kind
            switch kind {
            case "user_message_chunk": t.prompt(words, at: at)
            case "agent_message_chunk": t.reply(words, at: at); t.turnOver = false
            case "agent_thought_chunk": t.lastEvent = .thinking; t.turnOver = false; t.touch(at)
            case "tool_call":
                let id = u.string("toolCallId"), input = u.object("rawInput") ?? [:]
                t.toolStarted(id, u.string("title"), input, at: at)
                switch u.object("_meta")?.object("x.ai/tool")?.string("name") ?? u.string("title") {
                case "ask_user_question": t.ask(id, .answer, Transcript.question(input), Transcript.choices(input), at: at)
                case "exit_plan_mode": t.ask(id, .approval, "Plan", at: at)
                default: break
                }
            case "tool_call_update" where ["completed", "failed"].contains(u.string("status") ?? ""):
                t.toolFinished(u.string("toolCallId"), at: at)
            case "turn_completed":
                let reason = u.string("stop_reason")
                t.endTurn(reason == "cancelled" ? .interrupted : .turnEnd, at: at, failure: reason == "error" ? u.string("agent_result") ?? "" : nil)
            default: break
            }
        }
        // It writes down a call right before it asks for it, and the next one after the answer.
        if t.turnOver == false, t.asked.isEmpty, let since = approval(in: companions(of: file)[0]) { t.ask(t.pending.last?.id, .approval, nil, at: since) }
        return [t]
    }

    /// The folder a session works in, as its summary says; else the one that the folder around it is named after.
    static func cwd(of folder: URL, _ summary: JSONObject) -> String? {
        summary.object("info")?.string("cwd") ?? folder.deletingLastPathComponent().lastPathComponent.removingPercentEncoding
    }

    /// Since when a tool call waits for an approval. The requests have no id, but come one after the other.
    private func approval(in file: URL) -> Date? {
        var since: Date?
        guard let ends = JSONFile.ends(file, head: 0, tail: 32 << 10) else { return nil }
        JSONFile.lines(ends.tail, containing: ["\"permission_re", "\"turn_"]) { since = $0.string("type") == "permission_requested" ? $0.date("ts") : nil }
        return since
    }

    private var open: [JSONObject] {
        let data = try? Data(contentsOf: root.appendingPathComponent("active_sessions.json"))
        return data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [Any] }?.compactMap { $0 as? JSONObject } ?? []
    }

    /// Every terminal is in the list. A `grok -p` or an editor's `grok agent` isn't.
    func terminals() -> Set<Int32> { Set(open.compactMap { $0.whole("pid") }) }

    func complete(_ transcripts: [Transcript]) -> [Transcript] {
        let open = open, log = transcripts.isEmpty ? [:] : log.read(root.appendingPathComponent("logs/unified.jsonl"))
        return transcripts.map { t in
            var t = t
            if let o = open.last(where: { $0.string("session_id") == t.id }), let pid: Int32 = o.whole("pid"), let since = o.date("opened_at") {
                t.process = .init(pid: pid, since: since)
            } else if let last = log[t.id], !AgentFiles.exists(root.appendingPathComponent("agent-host/sessions/\(t.id)")) {
                t.runner = last.process
                if last.isEnd { t.isOpen = false }
            }
            return t
        }
    }

    /// Grok's own log. Each line has the process that wrote it and, if it's about one, the session.
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var stamp = AgentFiles.Stamp([]), latest: [String: (process: Transcript.Process, isEnd: Bool)] = [:]

        /// The last line of each session.
        func read(_ file: URL) -> [String: (process: Transcript.Process, isEnd: Bool)] {
            lock.lock(); defer { lock.unlock() }
            let now = AgentFiles.Stamp([file])
            guard now != stamp else { return latest }
            // Only what's new, with a line that may have been half written.
            let new = stamp.size > 0 && now.size >= stamp.size ? now.size - stamp.size + (8 << 10) : 1 << 20
            stamp = now
            JSONFile.lines(JSONFile.ends(file, head: 0, tail: min(new, 1 << 20))?.tail ?? Data(), containing: ["\"sid\""]) { o in
                guard let id = o.string("sid"), let pid: Int32 = o.whole("pid"), let at = o.date("ts") else { return }
                latest[id] = (.init(pid: pid, since: at), o.string("msg")?.hasPrefix("session_end") == true)
            }
            return latest
        }
    }
}
