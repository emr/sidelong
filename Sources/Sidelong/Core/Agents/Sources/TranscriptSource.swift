import Foundation

/// Sessions of a tool that logs its work but not which sessions are open: a session is, when the tool runs in the folder
/// of one of its latest transcripts, or the app that runs it is open. Not every tool logs that it waits for an approval: then
/// that can't be told from a tool call that takes long.
final class TranscriptSource: AgentSessionSource, @unchecked Sendable {
    let tool: AITool
    private struct Cached {
        let file: URL, stamp: AgentFiles.Stamp, transcripts: [Transcript]
        /// One of them is in the middle of its work, or waits for the user.
        var isAtWork: Bool { transcripts.contains { $0.turnOver == false || !$0.pending.isEmpty || !$0.asked.isEmpty } }
    }

    private let reader: any TranscriptReader
    private let lock = NSLock()
    /// The files of the last week, newest first, and when they were listed.
    private var files: [URL] = [], listed = Date.distantPast
    private var cache: [String: Cached] = [:]
    /// Files without a session of the user, such as those of subagents. They're read again when they change.
    private var others: [String: AgentFiles.Stamp] = [:]

    init(_ reader: any TranscriptReader) { self.reader = reader; tool = reader.tool }

    func scan(_ processes: ProcessTable) -> [AgentSession] {
        let running = processes.tools(named: reader.commands, servers: reader.servers, runs: reader.runs).map { p in
            var p = p
            if reader.isApp { p.kind = .app }
            return p
        }
        guard !running.isEmpty || reader.tellsProcess else { return [] }   // costs nothing for tools that aren't in use
        let transcripts = reader.complete(transcripts(for: running.count)).compactMap { t in
            guard let p = t.process else { return reader.tellsProcess && t.isOpen == false ? nil : t }
            return t.ran(since: processes.start(of: p.pid, sessionFrom: p.since))
        }
        return Self.sessions(tool, transcripts, Self.unlisted(running, reader.terminals()), tellsProcess: reader.tellsProcess, now: Date())
    }

    /// Without the terminals that the tool tells of: they have the session that it says, or none yet.
    static func unlisted(_ running: [ToolProcess], _ terminals: Set<Int32>) -> [ToolProcess] {
        running.filter { p in p.kind != .one || !terminals.contains(where: p.has) }
    }

    /// The latest transcripts, newest first: those of the 20 newest files and one more for each process, and older ones as long as they're
    /// at work, because a session that waits for the user writes nothing, however many others do. The folders are listed every 20 s, the
    /// files in use looked at every time.
    func transcripts(for processes: Int = 0, now: Date = Date()) -> [Transcript] {
        lock.lock(); defer { lock.unlock() }
        if abs(now.timeIntervalSince(listed)) > 20 { list(now) }
        var used: [String: Cached] = [:], found: [Transcript] = [], reads = 0
        func look(at file: URL) {
            let stamp = stamp(file), path = file.path
            guard Self.isRecent(stamp, now), others[path] != stamp else { return }
            var known = cache[path]
            if known?.stamp != stamp, reads < 60 {
                reads += 1
                // What was read before stays while it can't be read.
                if let read = reader.read(file) {
                    guard !read.isEmpty else { return others[path] = stamp }
                    known = Cached(file: file, stamp: stamp, transcripts: read.map { t in
                        var t = t
                        t.lastActivity = t.lastActivity ?? stamp.modified
                        return t
                    })
                }
            }
            guard let known else { return }
            used[path] = known
            found += known.transcripts
        }
        for (i, file) in files.enumerated() {
            guard used.count < 20 + processes else { break }
            // There can be hundreds without a session.
            if i < 20 || others[file.path] == nil { look(at: file) }
        }
        for (path, known) in cache where used[path] == nil && known.isAtWork && used.count < 60 + processes { look(at: known.file) }
        cache = used
        return found.sorted { $0.lastActivity ?? .distantPast > $1.lastActivity ?? .distantPast }
    }

    private func list(_ now: Date) {
        let all = reader.files().map { ($0, stamp($0, justListed: true)) }.filter { Self.isRecent($0.1, now) }
        let stamps = Dictionary(all.map { ($0.0.path, $0.1) }) { a, _ in a }
        files = all.sorted { $0.1.modified > $1.1.modified }.map(\.0)
        others = others.filter { stamps[$0.key] == $0.value }
        listed = now
    }

    private static func isRecent(_ stamp: AgentFiles.Stamp, _ now: Date) -> Bool { now.timeIntervalSince(stamp.modified) < 7 * 86400 }

    private func stamp(_ file: URL, justListed: Bool = false) -> AgentFiles.Stamp {
        AgentFiles.Stamp([file] + reader.companions(of: file), justListed: justListed)
    }
}
