import Foundation

/// Which transcripts are open sessions.
extension TranscriptSource {
    /// How late a tool may tell which process works on a session.
    private static let lag: TimeInterval = 20

    /// Matches transcripts (newest first) with the running processes. Where the tool doesn't tell, each process has one session
    /// in its folder, the latest one it has worked on. Editors and desktop apps run the tool outside any project, for many
    /// sessions at once: then those used in the last half hour count, and for a day the ones that wait for the user, that their
    /// server is known to work on, or that the app lists.
    static func sessions(_ tool: AITool, _ transcripts: [Transcript], _ running: [ToolProcess], tellsProcess: Bool = false, now: Date,
                         home: String = AgentFiles.home.path) -> [AgentSession] {
        var out: [AgentSession] = [], left: [(t: Transcript, by: ToolProcess?)] = [], taken: Set<Int32> = []
        for var t in transcripts where t.cwd != nil {
            // A server isn't the terminal it's in.
            if let p = t.process, running.contains(where: { $0.has(p.pid) && $0.kind != .one }) { (t.process, t.runner) = (nil, p) }
            if let p = t.process {
                taken.insert(p.pid)
                out.append(session(tool, t, pid: p.pid, now: now))
                continue
            }
            guard let last = t.runner else { left.append((t, nil)); continue }
            let by = running.first { $0.has(last.pid) && $0.started <= last.since.addingTimeInterval(5) }
            if let by {
                t.endTurn(unlessSince: by.started)
                if by.kind != .one {
                    if tellsProcess || !t.isNewer(than: last) || now.timeIntervalSince(t.turnStarted ?? now) < lag { left.append((t, by)); continue }
                } else if taken.insert(by.pid).inserted { out.append(session(tool, t.inTerminal, pid: by.pid, now: now)); continue }
            }
            // That process is gone, or went on to a newer one, or a server no longer works on it.
            if t.isNewer(than: last, isGone: by == nil && t.isOpen == true), t.isOpen != false {
                t.runner = nil      // another one goes on with it and doesn't say so: `codex exec`
                left.append((t, nil))
            } else if t.app != nil, by?.kind != .one {
                t.endTurn(unlessSince: .distantFuture)      // the app lists it again when it's back
                left.append((t, by))
            }
        }
        let servers = Set(left.compactMap { $0.by?.pid })
        let logs = transcripts.contains { $0.runner != nil }, tells = tellsProcess || logs || transcripts.contains { $0.isOpen != nil }
        let free = running.filter { p in p.kind != .app && !(p.kind == .daemon && tells) && !servers.contains(p.pid) && !taken.contains(where: p.has) }
        func isNew(_ t: Transcript) -> Bool { now.timeIntervalSince(t.began) < lag }
        let hasServer = running.contains { $0.kind == .server }
        // Those that a terminal can have. An app's own can be too new to know.
        func isFree(_ t: Transcript, _ by: ToolProcess?) -> Bool {
            if let by { return by.kind == .daemon && t.isOpen != false }
            return t.runner == nil && !(t.app != nil && t.isOpen == true && hasServer && isNew(t))
        }
        // Where the logs tell who works on a session, an open one that no process is known to work on is that of a single run, such as
        // `codex exec`, which has no logs. Without one it was killed. It can also be too new to know. No terminal has that of a run that's over.
        func fits(_ t: Transcript, _ by: ToolProcess?, _ processes: [ToolProcess]) -> Bool {
            if t.isRun, by == nil, t.isOpen == false { return false }
            guard logs, !tellsProcess, by == nil, t.isOpen == true, !isNew(t) else { return true }
            return processes.contains { $0.isRun && $0.started <= t.began.addingTimeInterval(5) }
        }
        // First what's open, then what may be, then an app's, unless it's known that a terminal went on with it. A closed one can be of a
        // terminal with an older version, which doesn't tell.
        func turn(_ t: Transcript, _ by: ToolProcess?) -> Int { t.app != nil && by == nil ? 2 : t.isOpen == true ? 0 : t.app != nil ? 2 : t.isOpen == nil ? 0 : 1 }
        var anywhere: [ToolProcess] = [], unused: [ToolProcess] = [], isSure = true
        for (cwd, processes) in Dictionary(grouping: free, by: \.cwd).sorted(by: { $0.key < $1.key }) {
            let since = processes.map(\.started).min()!.addingTimeInterval(-5), terminals = processes.filter { $0.kind == .one }
            let here = left.filter { isFree($0, $1) && same($0.cwd!, cwd) && $0.lastActivity ?? .distantPast >= since && fits($0, $1, processes) }
            var mine: [Transcript] = []
            for n in 0...2 {
                for (t, by) in here where turn(t, by) == n && mine.count < (t.isOpen == false ? terminals : processes).count { mine.append(t) }
            }
            // With several in one folder there's no telling which process is whose.
            let only = processes.count == 1 ? processes[0] : nil
            out += mine.map { session(tool, $0.inTerminal, pid: only?.pid, isShared: only?.kind != .one, now: now) }
            left.removeAll { l in mine.contains { $0.id == l.t.id } }
            if terminals.count > mine.count {
                unused += terminals.dropFirst(mine.count)
                isSure = isSure && mine.isEmpty
            }
            if !tellsProcess, cwd == "/" || cwd == home { anywhere += processes.filter { $0.kind != .one || mine.count < processes.count } }
        }
        // A terminal can have a session of another folder open. A tool that tells which process began it calls it open for longer: then
        // only a prompt since that is gone shows that another one has it.
        if let since = unused.map(\.started).min()?.addingTimeInterval(-5) {
            let mine = left.filter { t, by in
                t.isOpen == true && isFree(t, by) && (t.app == nil || by != nil) && fits(t, by, unused)
                    && (tellsProcess ? by == nil && t.began >= since : t.lastActivity ?? .distantPast >= since)
            }.prefix(unused.count).map(\.t)
            out += mine.map { session(tool, $0.inTerminal, pid: unused.count == 1 && isSure ? unused[0].pid : nil, now: now) }
            left.removeAll { l in mine.contains { $0.id == l.t.id } }
        }
        // Another program's server can be taken for that of an app, until it has a session.
        let apps = left.filter { $0.t.app != nil }.compactMap(\.by) + running.filter { $0.kind == .app }
        let inFolders = tellsProcess ? [] : free.filter { $0.kind != .one }
        for (var t, by) in left {
            let maybe = t.app == nil ? anywhere + inFolders.filter { same($0.cwd, t.cwd!) } : anywhere.filter { $0.kind != .one } + apps
            guard let started = by?.started ?? maybe.map(\.started).min() else { continue }
            t.endTurn(unlessSince: started)
            // What's done in an editor counts for a while, also when it shows another one meanwhile.
            if t.isOpen == false, t.app == nil, by?.kind != .server, t.turnOver != false { continue }
            let stays = t.app != nil || !t.asked.isEmpty || by != nil && !t.pending.isEmpty
            guard now.timeIntervalSince(t.lastActivity ?? .distantPast) < (stays ? 24 * 3600 : 30 * 60) else { continue }
            out.append(session(tool, t, pid: by?.kind == .server ? by?.pid : nil, isShared: true, now: now))
        }
        return out
    }

    /// /tmp and /var are links to /private/tmp and /private/var; tools log either.
    private static func same(_ a: String, _ b: String) -> Bool {
        func plain(_ p: String) -> Substring { p.hasPrefix("/private/") ? p.dropFirst("/private".count) : p[...] }
        return plain(a) == plain(b)
    }

    private static func session(_ tool: AITool, _ t: Transcript, pid: Int32?, isShared: Bool = false, now: Date) -> AgentSession {
        let quiet = now.timeIntervalSince(t.lastActivity ?? .distantPast)
        let busy = switch t.turnOver {
        // Some tools try again by themselves after an error.
        case true?: t.failure != nil && quiet < 15
        // Still going, unless it was stopped without a note: an agent rarely says nothing for ten minutes.
        case false?: !t.pending.isEmpty || quiet < 10 * 60
        case nil: !t.pending.isEmpty || quiet < 60
        }
        // Some tools log a request also when it's approved right away, by a rule.
        let question = t.asked.first { now.timeIntervalSince($0.since ?? .distantPast) >= 2 }
        return AgentSession(id: "\(tool.id):\(t.id)", tool: tool, pid: pid, isShared: isShared && pid != nil, sessionId: t.id, cwd: t.cwd ?? "?",
                            project: ProjectName.from(cwd: t.cwd ?? "?"), group: t.group, title: t.title.map { AgentText.clean($0, max: 120) }, entrypoint: t.app, link: t.link,
                            status: question != nil ? .waiting : busy ? .busy : .idle,
                            since: question.map { $0.since ?? t.lastActivity } ?? (busy ? t.turnStarted ?? t.lastActivity : t.lastActivity),
                            waitingFor: question?.kind.rawValue, pendingTool: question.map(\.text) ?? (busy ? t.pending.last?.summary : nil),
                            failure: question != nil || busy ? nil : t.failure, ask: question?.ask, lastEvent: t.lastEvent,
                            lastPrompt: t.lastPrompt, lastReply: t.lastReply, lastActivity: t.lastActivity)
    }
}
