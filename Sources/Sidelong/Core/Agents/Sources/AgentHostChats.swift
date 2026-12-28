import Foundation

/// The chats of an agent host: the background program of Grok Build's desktop app, which was called Cursor, and of version 2 of
/// its terminal tool. Each is a folder, sessions/<chat>, with meta.json and session.sqlite. In the latter, everything is stored by
/// its hash, from the chat's state (whose hash is in meta.json) down to a turn's steps, most of it as protocol buffers.
/// An open approval can't be told from a tool that takes long.
enum AgentHostChats {
    /// The databases of the hosts with their data in these folders. A second backend or host has a folder inside.
    static func files(_ roots: [URL]) -> [URL] {
        let more = roots.flatMap { root in ["backends", "hosts"].flatMap { folders(root.appendingPathComponent($0)) } }
        return (roots + more).flatMap { host -> [URL] in
            let chats = folders(host.appendingPathComponent("sessions")), helpers = chats.isEmpty ? [] : subagents(host) ?? []
            return chats.filter { !helpers.contains($0.lastPathComponent) }.map { $0.appendingPathComponent("session.sqlite") }.filter(AgentFiles.exists)
        }
    }

    private static func folders(_ url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
    }

    static func companions(of file: URL) -> [URL] {
        [URL(fileURLWithPath: file.path + "-wal"), file.deletingLastPathComponent().appendingPathComponent("meta.json")]
    }

    static func read(_ file: URL) -> [Transcript]? {
        let folder = file.deletingLastPathComponent(), id = folder.lastPathComponent
        guard let meta = JSONFile.object(folder.appendingPathComponent("meta.json")), let db = SQLiteFile(file),
              let helpers = subagents(folder.deletingLastPathComponent().deletingLastPathComponent()) else { return nil }
        guard let root = meta.string("latestRootBlobIdHex"), !helpers.contains(id) else { return [] }
        var t = Transcript(id: id)
        t.cwd = (meta["workspacePaths"] as? [String])?.first ?? AgentFiles.home.path
        t.title = meta.string("title")
        let state = State(blob(root, db)), turn = ProtoMessage(hex: state.lastTurn(db).flatMap { blob($0, db) })[1]
        let prompt = ProtoMessage(hex: turn.hex(1).first.flatMap { blob($0, db) }), run = turn[17]
        // Some prompts the app writes itself, such as when a background task is done.
        t.prompt(prompt.int(5) == 1 ? nil : prompt.string(1), at: prompt.milliseconds(25) ?? run.milliseconds(3))
        // The calls that haven't returned aren't steps yet, but their list also has others of the same reply.
        let calls = state.fields.json(4).flatMap { $0.objects("content") }
        var returned = Set(state.fields.strings(34) + calls.filter { $0.string("type") == "tool-result" }.compactMap { $0.string("toolCallId") })
        for step in turn.hex(2).suffix(8 + calls.count) {
            if let id = add(ProtoMessage(hex: blob(step, db)), db, to: &t) { returned.insert(id) }
        }
        for call in calls where call.string("type") == "tool-call" && !returned.contains(call.string("toolCallId") ?? "") {
            start(call.string("toolCallId"), call.string("toolName"), call.object("args") ?? [:], at: nil, &t)
        }
        // Until summer 2026 the messages had no times: such a chat is old, whatever its file's date is.
        guard turn.has(17) || t.lastActivity != nil else { return db.failed ? nil : [] }
        let end = run.milliseconds(4)
        switch run.int(2) {
        case 1: t.turnOver = false
        case 2: t.endTurn(at: end)
        case 3: t.endTurn(at: end, failure: "")
        case 4: t.endTurn(.interrupted, at: end)
        default: if t.pending.isEmpty { t.turnOver = nil }      // older ones don't tell
        }
        return db.failed ? nil : [t]
    }

    /// The state itself or, before it, its length and a JSON header that says where the lists are that it had inside before.
    private struct State {
        var header: JSONObject = [:]
        let fields: ProtoMessage

        init(_ hex: String?) {
            let hex = hex ?? "", start = ProtoMessage.bytes(String(hex.prefix(10)))
            let length = start.count == 5 && start[4] == UInt8(ascii: "{") ? start[..<4].reversed().reduce(0) { $0 << 8 | Int($1) } : 0
            guard length > 0, hex.utf8.count >= 8 + 2 * length else { fields = ProtoMessage(hex: hex); return }
            header = JSONFile.object(Data(ProtoMessage.bytes(String(hex.dropFirst(8).prefix(2 * length))))) ?? [:]
            fields = ProtoMessage(hex: String(hex.dropFirst(8 + 2 * length)))
        }

        func lastTurn(_ db: SQLiteFile) -> String? {
            if let last = header.string("lastTurn") { return last }
            let rows = (header["turns"] as? [Any])?.compactMap { ($0 as? NSNumber)?.stringValue } ?? []
            guard rows.count == 2 else { return fields.hex(8).last }
            let keys = rows.map { "agentHost:turns:" + String(repeating: "0", count: max(0, 12 - $0.count)) + $0 }
            return db.query("SELECT lower(hex(value)) AS hash FROM cursorDiskKV WHERE key >= ? AND key < ? ORDER BY key DESC LIMIT 1", keys)?
                .first?.string("hash").map { String($0.prefix(64)) }
        }
    }

    private static func blob(_ hash: String, _ db: SQLiteFile) -> String? {
        db.query("SELECT hex(value) AS value FROM cursorDiskKV WHERE key = ? AND length(value) < 4000000", ["agentKv:blob:" + hash])?.first?.string("value")
    }

    /// The id of a tool call that has returned.
    private static func add(_ step: ProtoMessage, _ db: SQLiteFile, to t: inout Transcript) -> String? {
        if step.has(1) { t.reply(step[1].string(1), at: step[1].milliseconds(3) ?? step[1].milliseconds(2)); return nil }
        guard step.has(2) else { t.touch(step[3].milliseconds(4) ?? step[3].milliseconds(3)); return nil }
        var call = step[2]
        // One that's too large is somewhere else.
        if let full = call[34].hex(1).first { call = ProtoMessage(hex: blob(full, db))[2] }
        let id = call.string(57), done = call.milliseconds(60)
        guard let (kind, name) = tools.first(where: { call.has($0.key) }) else { t.touch(done); return done == nil ? nil : id }
        let input = call[kind][1]
        let words = name == question ? input[2].string(2) ?? input.string(1) : input.string(1)
        start(id, name, [name == question ? "question" : name == "Bash" ? "command" : "path": words ?? ""], at: call.milliseconds(59), &t)
        guard done != nil || call[kind].has(2) else { return nil }
        t.toolFinished(id, at: done)
        return id
    }

    /// The tools that say something about what goes on, by their number in a step.
    private static let tools = [1: "Bash", 3: "Delete", 8: "Read", 12: "Edit", 19: "Subagent", 23: question]
    private static let question = "AskQuestion"

    private static func start(_ id: String?, _ name: String?, _ input: JSONObject, at date: Date?, _ t: inout Transcript) {
        guard !t.pending.contains(where: { $0.id == id }) else { return }
        t.toolStarted(id, name, input, at: date)
        if name == question { t.ask(id, .answer, Transcript.question(input), Transcript.choices(input), at: date) }
    }

    /// The chats that another one started, which the host keeps next to the sessions. Nil when that can't be read right now.
    private static func subagents(_ host: URL) -> Set<String>? {
        let file = host.appendingPathComponent("data.sqlite")
        guard AgentFiles.exists(file) else { return [] }
        guard let db = SQLiteFile(file) else { return nil }
        let rows = db.query("""
            SELECT id FROM (SELECT substr(key, length(?) + 1) AS id, CAST(value AS TEXT) AS config FROM ItemTable WHERE substr(key, 1, length(?)) = ?)
            WHERE CASE WHEN json_valid(config) THEN json_extract(config, '$.parent.parentSessionId') NOT IN ('', id) ELSE 0 END
            """, Array(repeating: "agentHostDaemon:execConfig:", count: 3))
        return db.failed ? nil : Set((rows ?? []).compactMap { $0.string("id") })
    }
}
