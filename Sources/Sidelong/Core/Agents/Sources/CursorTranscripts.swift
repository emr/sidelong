import Foundation

/// The desktop app that was called Cursor until November 2026, now Grok Build. Its chats are in
/// ~/Library/Application Support/Cursor/User/globalStorage/state.vscdb, or in its new window's background program (`AgentHostChats`),
/// which copies them there.
struct CursorTranscripts: TranscriptReader {
    /// `Transcript.app` for its chats.
    static let app = "cursor"

    let tool = AITool.cursor
    let commands: Set<String> = ["Cursor", "Grok Build"]
    let isApp = true
    var root: URL { AgentFiles.home.appendingPathComponent("Library/Application Support/Cursor") }
    var database = AgentFiles.home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    var hosts = [".grok/agent-host-daemon", ".cursor-agents", ".molten-glass"].map(AgentFiles.home.appendingPathComponent)

    /// A URL remembers the date of its file, so it's a new one each time.
    func files() -> [URL] { [URL(fileURLWithPath: database.path)].filter(AgentFiles.exists) + AgentHostChats.files(hosts) }

    func companions(of file: URL) -> [URL] {
        file == database ? [SQLiteFile.writeAheadLog(of: file)] : AgentHostChats.companions(of: file)
    }

    func read(_ file: URL) -> [Transcript]? {
        (file == database ? chats(file) : AgentHostChats.read(file))?.map { t in
            var t = t
            t.app = Self.app; t.asksForGood = true
            return t
        }
    }

    /// Chats that were copied to the new window go on there.
    func complete(_ transcripts: [Transcript]) -> [Transcript] {
        var known: Set<String> = []
        return transcripts.filter { known.insert($0.id).inserted }
    }

    private func chats(_ file: URL) -> [Transcript]? {
        guard let db = SQLiteFile(file) else { return nil }
        guard db.hasTable("composerHeaders") else { return db.failed ? nil : [] }
        let rows = db.query("""
            WITH chats AS (
                SELECT composerId, lastUpdatedAt, json_extract(value, '$.name') AS name,
                       coalesce(json_extract(value, '$.workspaceIdentifier.uri.fsPath'), json_extract(value, '$.workspaceIdentifier.uri.path')) AS folder,
                       coalesce(json_extract(value, '$.workspaceIdentifier.configPath.fsPath'), json_extract(value, '$.workspaceIdentifier.configPath.path')) AS workspace,
                       json_extract(value, '$.hasBlockingPendingActions') AS blocked, json_extract(value, '$.hasPendingPlan') AS plan
                FROM composerHeaders WHERE isArchived IS NOT 1 AND isSubagent IS NOT 1
                    AND lastUpdatedAt > (SELECT max(lastUpdatedAt) - 86400000 FROM composerHeaders)
                    AND CASE WHEN json_valid(value) THEN json_extract(value, '$.isDraft') IS NOT 1 ELSE 0 END
                ORDER BY blocked IS 1 OR plan IS 1 DESC, lastUpdatedAt DESC LIMIT 10)
            SELECT composerId AS id, lastUpdatedAt AS updated, blocked, plan, name, folder, workspace,
                   json_extract(CAST(d.value AS TEXT), '$.status') AS status,
                   json_array_length(CAST(d.value AS TEXT), '$.generatingBubbleIds') AS generating
            FROM chats JOIN cursorDiskKV d ON d.key = 'composerData:' || composerId AND json_valid(CAST(d.value AS TEXT))
            """) ?? []
        let found = rows.compactMap { row -> Transcript? in
            guard let id = row.string("id") else { return nil }
            var t = Transcript(id: id)
            t.cwd = Self.folder(row); t.title = row.string("name")
            for m in messages(of: id, db) { Self.add(m, to: &t) }
            let updated = [row.date("updated"), t.lastActivity].compactMap { $0 }.max(), isStopped = row.string("status") == "aborted"
            if row.count("blocked") == 1 {
                if t.asked.isEmpty { t.ask(t.held?.id, .approval, nil, at: t.pending.last?.started ?? updated) }
            } else if row.count("generating") > 0 || row.string("status") == "generating" {
                t.turnOver = false
            } else if t.asked.isEmpty || isStopped {
                t.endTurn(isStopped ? .interrupted : .turnEnd, at: updated)
                if row.count("plan") == 1 { t.ask(nil, .approval, "Plan", at: updated) }
            }
            t.touch(updated)
            return t
        }
        return db.failed ? nil : found
    }

    /// Of a workspace with several folders, where its file is. Windows without a folder, and workspaces that weren't saved, have none.
    private static func folder(_ row: JSONObject) -> String {
        if let folder = row.string("folder") { return folder }
        guard let file = row.string("workspace"), file.hasSuffix(".code-workspace") else { return AgentFiles.home.path }
        return URL(fileURLWithPath: file).deletingLastPathComponent().path
    }

    /// The last prompt and the last few messages after it.
    private func messages(of chat: String, _ db: SQLiteFile) -> [JSONObject] {
        let last = db.query("""
            SELECT json_extract(m.value, '$.bubbleId') AS id, json_extract(m.value, '$.type') AS type
            FROM cursorDiskKV d, json_each(CAST(d.value AS TEXT), '$.fullConversationHeadersOnly') m WHERE d.key = ? ORDER BY m.key DESC LIMIT 500
            """, ["composerData:" + chat]) ?? []
        let prompt = last.firstIndex { $0.count("type") == Self.user }
        let ids = (last[..<(prompt ?? last.endIndex)].prefix(8) + last[(prompt ?? last.endIndex)...].prefix(1)).compactMap { $0.string("id") }
        return ids.reversed().compactMap { id in
            db.query("""
                SELECT json_extract(j, '$.type') AS type, json_extract(j, '$.text') AS text, json_extract(j, '$.createdAt') AS at,
                       json_extract(j, '$.toolFormerData.toolCallId') AS call, json_extract(j, '$.toolFormerData.name') AS tool,
                       json_extract(j, '$.toolFormerData.status') AS status, json_extract(j, '$.toolFormerData.additionalData.status') AS answer,
                       ifnull(json_extract(j, '$.toolFormerData.params'), json_extract(j, '$.toolFormerData.rawArgs')) AS input
                FROM (SELECT CAST(value AS TEXT) AS j FROM cursorDiskKV WHERE key = ?) WHERE json_valid(j)
                """, ["bubbleId:\(chat):\(id)"])?.first
        }
    }

    private static let user = 1

    private static func add(_ m: JSONObject, to t: inout Transcript) {
        let at = m.date("at"), call = m.string("call")
        if m.count("type") == user { return t.prompt(m.string("text"), at: at) }
        t.reply(m.string("text"), at: at)
        guard let tool = m.string("tool") else { return }
        let input = m.string("input").flatMap(JSONFile.object) as JSONObject? ?? [:], status = m.string("status") ?? ""
        t.toolStarted(call, tool, input, at: at)
        if tool == "ask_question", m.string("answer") == "pending", !["cancelled", "error"].contains(status) {
            t.askQuestion(call, input, at: at)
        } else if status != "loading" { t.toolFinished(call, at: at) }
    }
}
