import Foundation

/// Sessions of a tool that logs its work but not which sessions are open: a session is, when the tool runs in the folder
/// of one of its latest transcripts, or the app that runs it is open. Not every tool logs that it waits for an approval: then
/// that can't be told from a tool call that takes long.
final class TranscriptSource: AgentSessionSource, @unchecked Sendable {
    let tool: AITool
    private struct Cached { let stamp: AgentFiles.Stamp; let transcripts: [Transcript] }

    private let reader: any TranscriptReader
    private let lock = NSLock()
    private var recent: [URL] = []
    private var listed = Date.distantPast
    private var cache: [String: Cached] = [:]

    init(_ reader: any TranscriptReader) { self.reader = reader; tool = reader.tool }

    func scan(_ processes: ProcessTable) -> [AgentSession] {
        let running = processes.tools(named: reader.commands, servers: reader.servers, runs: reader.runs).map { p in
            var p = p
            if reader.isApp { p.kind = .app }
            return p
        }
        guard !running.isEmpty || reader.tellsProcess else { return [] }   // costs nothing for tools that aren't in use
        let transcripts = reader.complete(transcripts()).compactMap { t in
            guard let p = t.process else { return reader.tellsProcess && t.isOpen == false ? nil : t }
            return t.ran(since: processes.start(of: p.pid, sessionFrom: p.since))
        }
        return Self.sessions(tool, transcripts, Self.unlisted(running, reader.terminals()), tellsProcess: reader.tellsProcess, now: Date())
    }

    /// Without the terminals that the tool tells of: they have the session that it says, or none yet.
    static func unlisted(_ running: [ToolProcess], _ terminals: Set<Int32>) -> [ToolProcess] {
        running.filter { p in p.kind != .one || !terminals.contains(where: p.has) }
    }

    /// The latest transcripts, newest first. The folders are listed every 20 s, the files in use looked at every time.
    func transcripts(now: Date = Date()) -> [Transcript] {
        lock.lock(); defer { lock.unlock() }
        if now.timeIntervalSince(listed) > 20 {
            recent = reader.files().map { ($0, stamp($0).modified) }.filter { now.timeIntervalSince($0.1) < 7 * 86400 }
                .sorted { $0.1 > $1.1 }.prefix(20).map(\.0)
            listed = now
        }
        var fresh: [String: Cached] = [:]
        for file in recent {
            let stamp = stamp(file)
            if let hit = cache[file.path], hit.stamp == stamp { fresh[file.path] = hit; continue }
            guard let read = reader.read(file) else { fresh[file.path] = cache[file.path]; continue }
            let transcripts = read.map { t in
                var t = t
                t.lastActivity = t.lastActivity ?? stamp.modified
                return t
            }
            fresh[file.path] = Cached(stamp: stamp, transcripts: transcripts)
        }
        cache = fresh
        return fresh.values.flatMap(\.transcripts).sorted { $0.lastActivity ?? .distantPast > $1.lastActivity ?? .distantPast }
    }

    private func stamp(_ file: URL) -> AgentFiles.Stamp { AgentFiles.Stamp([file] + reader.companions(of: file)) }
}
