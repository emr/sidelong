import Foundation

/// Antigravity in a terminal: ~/.gemini/antigravity-cli/conversations/<session>.db, with a protocol buffer for each step.
/// conversation_summaries.db next to that folder has the titles. Older sessions are encrypted (.pb), so they don't show.
struct AntigravityTranscripts: TranscriptReader {
    let tool = AITool.antigravity
    let commands: Set<String> = ["agy"]
    let server: String? = "server"
    var root = AgentFiles.home.appendingPathComponent(".gemini/antigravity-cli")

    func files() -> [URL] {
        let all = try? FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("conversations"), includingPropertiesForKeys: nil)
        return (all ?? []).filter { $0.pathExtension == "db" }
    }

    func companions(of file: URL) -> [URL] { [URL(fileURLWithPath: file.path + "-wal")] }

    func read(_ file: URL) -> [Transcript]? {
        guard let db = SQLiteFile(file) else { return nil }
        var t = Transcript(id: file.deletingPathExtension().lastPathComponent)
        let about = ProtoMessage(hex: db.query("SELECT hex(data) AS data FROM trajectory_metadata_blob WHERE id = 'main'")?.first?.string("data"))
        t.cwd = about.string(7).flatMap(URL.init(string:)).flatMap { $0.isFileURL || $0.scheme == nil ? $0.path : nil }
        // The last prompt, what came last and whatever isn't done.
        let steps = db.query("""
            WITH turn AS (SELECT max(idx) AS first, (SELECT max(idx) FROM steps) AS last FROM steps WHERE step_type = \(Kind.prompt))
            SELECT step_type, status, hex(metadata) AS about,
                   CASE WHEN step_type IN (\(Kind.prompt), \(Kind.reply), \(Kind.error)) OR status = \(Self.waiting) THEN hex(step_payload) END AS step
            FROM steps, turn
            WHERE step_format = 0 AND length(step_payload) < 1000000
              AND (idx = first OR idx > first AND (idx > last - 8 OR status NOT IN (\(Self.over.map(String.init).joined(separator: ",")))))
            ORDER BY idx
            """) ?? []
        var run: String?
        for s in steps {
            let about = ProtoMessage(hex: s.string("about"))
            run = about.string(12) ?? run
            Self.add(ProtoMessage(hex: s.string("step")), about, s.count("step_type"), s.count("status"), to: &t)
        }
        let end = ProtoMessage(hex: db.query("SELECT hex(data) AS data FROM executor_metadata ORDER BY idx DESC LIMIT 1")?.first?.string("data"))
        if let run, end.string(9) == run {
            switch end.int(1) {
            case 2: t.endTurn(.interrupted, at: nil)
            case 1, 3, 6, 11: t.endTurn(at: nil, failure: t.failure ?? "")
            default: t.endTurn(at: nil)
            }
        }
        return db.failed ? nil : [t]
    }

    private enum Kind { static let prompt = 14, reply = 15, error = 17 }
    /// Done, invalid, cleared, canceled, failed or interrupted.
    private static let over = [3, 4, 5, 6, 7, 12], waiting = 9

    private static func add(_ step: ProtoMessage, _ about: ProtoMessage, _ kind: Int, _ status: Int, to t: inout Transcript) {
        let at = about.timestamp(8) ?? about.timestamp(1)
        switch kind {
        case Kind.prompt: t.prompt(step[19].string(2), at: at)
        case Kind.reply:
            if t.failure != nil { t.endTurn(at: at) }    // it tried again
            t.reply(step[20].string(1), at: at)
            t.turnOver = false
        case Kind.error: t.endTurn(at: at, failure: step[24][3].string(2) ?? step[24][3].string(1) ?? "")
        default:
            let call = about[4], id = call.string(1), input = call.json(3).first ?? [:]
            guard id != nil else { return t.touch(at) }
            t.toolStarted(id, call.string(2), input, at: at)
            if over.contains(status) { t.toolFinished(id, at: at) }
            if status == waiting {
                let isQuestion = step[56].has(22) || step[56].has(20)
                t.ask(id, isQuestion ? .answer : .approval, isQuestion ? Transcript.question(input) : nil, at: at)
            }
        }
    }

    /// The titles, and which are of subagents.
    func complete(_ transcripts: [Transcript]) -> [Transcript] {
        guard !transcripts.isEmpty, let db = SQLiteFile(root.appendingPathComponent("conversation_summaries.db")) else { return transcripts }
        let rows = db.query("""
            SELECT conversation_id AS id, title, parent_conversation_id AS parent FROM conversation_summaries
            WHERE conversation_id IN (\(transcripts.map { _ in "?" }.joined(separator: ",")))
            """, transcripts.map(\.id)) ?? []
        return transcripts.compactMap { t in
            guard let row = rows.first(where: { $0.string("id") == t.id }) else { return t }
            guard row.string("parent") == nil else { return nil }
            var t = t
            t.title = row.string("title")
            return t
        }
    }
}
