import Foundation

/// What a session's own files say about it.
struct Transcript: Equatable, Sendable {
    let id: String
    var cwd: String?
    var title: String?
    var lastPrompt: String?
    var lastReply: String?
    var lastEvent: AgentSession.LastEvent?
    var turnStarted: Date?
    var lastActivity: Date?
    /// Whether the agent is done with the last prompt; nil when the files don't tell.
    var turnOver: Bool?
    /// Why the last turn stopped, if with an error.
    private(set) var failure: String?
    /// Tool calls that haven't returned, by call id.
    private(set) var pending: [PendingTool] = []
    /// What the agent asked and has no answer to yet.
    private(set) var asked: [Question] = []
    /// They're still open when the app starts again.
    var asksForGood = false
    /// The process that has it open, for a tool that tells.
    var process: Process?
    /// The process that worked on it last, and when, for a tool that only tells that.
    var runner: Process?
    /// Whether a process has it open; nil when the tool doesn't tell. A killed one can be called open for a while.
    var isOpen: Bool?
    /// It was begun by a single run, such as `codex exec`, not in a terminal's window.
    var isRun = false
    /// The app that runs it, for one outside a terminal, what that calls its project, and the link that opens it there.
    var app: String?
    var group: String?
    var link: URL?

    /// `whole` is what `summary` leaves out of it.
    struct PendingTool: Equatable, Sendable {
        let id: String, summary: String
        var started: Date? = nil, whole: AgentAsk? = nil
    }

    struct Process: Equatable, Sendable { let pid: Int32, since: Date }

    struct Question: Equatable, Sendable {
        enum Kind: String, Sendable { case approval = "permission prompt", answer = "input needed" }
        let id: String, kind: Kind
        /// What is to be approved, or the question.
        let text: String?
        let since: Date?
        var ask: AgentAsk? = nil
    }

    init(id: String) { self.id = id }

    mutating func prompt(_ text: String?, at date: Date?) {
        if let text { lastPrompt = AgentText.clean(text) }
        lastEvent = .prompt; turnOver = false; failure = nil; turnStarted = date; pending = []; asked = []
        touch(date)
    }

    /// It waits for the user. `id` is that of the request or of the tool call it's about, `ask` what `text` leaves out.
    mutating func ask(_ id: String?, _ kind: Question.Kind, _ text: String?, _ ask: AgentAsk? = nil, at date: Date?) {
        // Of a question only the tool's name says nothing.
        let known = pending.last { $0.id == id && (kind == .approval || $0.summary.contains(": ")) }
        asked.removeAll { $0.id == id ?? "" }
        asked.append(Question(id: id ?? "", kind: kind, text: (text ?? known?.summary).map { AgentText.clean($0, max: 240) }, since: date,
                              ask: ask ?? (kind == .approval ? known?.whole : nil)))
        turnOver = false
        touch(date)
    }

    /// What comes next in the log isn't known.
    mutating func forgetCalls() { pending = []; asked = [] }

    /// The call that waits for the user when the tool only tells that one does. With several there's no telling: also one that asks for
    /// more rights can be next in line, or allowed already. Naming another one would have the user approve what they didn't read.
    var held: PendingTool? { pending.count == 1 ? pending[0] : nil }

    mutating func answered(_ id: String?, at date: Date?) {
        asked.removeAll { $0.id == id ?? "" }
        touch(date)
    }

    mutating func reply(_ text: String?, at date: Date?) {
        touch(date)
        // The last paragraph: where a question or the outcome usually is.
        guard let text = text?.components(separatedBy: "\n\n").last(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return }
        lastReply = AgentText.plain(text, max: 300); lastEvent = .text
    }

    mutating func toolStarted(_ id: String?, _ name: String?, _ input: JSONObject, at date: Date?) {
        pending.append(PendingTool(id: id ?? "", summary: Self.summary(name ?? "tool", input), started: date, whole: Self.whole(input)))
        lastEvent = .tool; turnOver = false; failure = nil
        touch(date)
    }

    mutating func toolFinished(_ id: String?, at date: Date?) {
        pending.removeAll { $0.id == id ?? "" }
        asked.removeAll { $0.id == id ?? "" }
        lastEvent = .toolResult
        touch(date)
    }

    /// `failure` is what went wrong, for a turn that stopped with an error.
    mutating func endTurn(_ end: AgentSession.LastEvent = .turnEnd, at date: Date?, failure: String? = nil) {
        lastEvent = failure != nil && end == .turnEnd ? .failed : end
        turnOver = true; pending = []; asked = []
        self.failure = failure.map { AgentText.plain($0, max: 300) }.map { $0.isEmpty ? "Stopped with an error" : $0 }
        touch(date)
    }

    /// Whatever went on before its process started stopped with an earlier one.
    mutating func endTurn(unlessSince start: Date) {
        if turnOver == false, !asksForGood || asked.isEmpty, lastActivity ?? .distantPast < start.addingTimeInterval(-5) { endTurn(.interrupted, at: nil) }
    }

    mutating func touch(_ date: Date?) { lastActivity = date ?? lastActivity }

    /// When its last prompt came, as far as that's known.
    var began: Date { turnStarted ?? lastActivity ?? .distantPast }

    /// Its last prompt came after `process` last worked on it. That is logged late, so while it still runs, a few seconds don't count.
    func isNewer(than process: Process, isGone: Bool = false) -> Bool { began > process.since.addingTimeInterval(isGone ? 0 : 5) }

    /// What there is of it when its process runs since `start`, or not any more. Then it was closed with it, unless the tool
    /// calls it open: another process has it now, or it crashed.
    func ran(since start: Date?) -> Transcript? {
        var t = self
        if let start { t.endTurn(unlessSince: start) } else { t.process = nil }
        return start != nil || isOpen == true ? t : nil
    }

    /// One of an app that was continued in a terminal is no longer the app's.
    var inTerminal: Transcript {
        var t = self
        (t.app, t.link) = (nil, nil)
        return t
    }

    /// The words of a message: plain text, or the text blocks in a list of blocks.
    static func text(_ content: Any?) -> String? {
        let words = content as? String ?? (content as? [Any])?.compactMap { block -> String? in
            guard let block = block as? JSONObject, block["type"] == nil || ["text", "Text", "input_text", "output_text"].contains(block.string("type") ?? "")
            else { return nil }
            return block.string("text")
        }.joined(separator: "\n\n")
        return words.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The question in the arguments of the tool that asks the user.
    static func question(_ input: JSONObject) -> String? {
        input.objects("questions").first.flatMap { $0.string("question") ?? $0.string("prompt") } ?? input.string("question") ?? input.string("message")
    }

    /// The answers to choose from, of the first question.
    static func choices(_ input: JSONObject) -> AgentAsk? {
        let questions = input.objects("questions"), first = questions.first ?? input
        let choices = (first["options"] as? [Any] ?? first["choices"] as? [Any] ?? field(input)).compactMap { c -> String? in
            c as? String ?? (c as? JSONObject).flatMap { $0.string("label") ?? $0.string("title") ?? $0.string("text") }
        }
        return choices.isEmpty ? nil : AgentAsk(choices: choices.prefix(6).map { AgentText.clean($0, max: 80) }, more: max(questions.count - 1, 0))
    }

    /// The answers of a form with one field, which is how Copilot asks. The order of several isn't known here.
    private static func field(_ input: JSONObject) -> [Any] {
        guard let fields = input.object("requestedSchema")?.object("properties"), fields.count == 1, let field = fields.first?.value as? JSONObject else { return [] }
        let one = field.object("items") ?? field
        return ["enumNames", "enum", "oneOf", "anyOf"].lazy.compactMap { one[$0] as? [Any] }.first ?? []
    }

    /// "Bash: npm test", "read_file: main.swift".
    static func summary(_ name: String, _ input: JSONObject) -> String {
        if let line = command(input) { return AgentText.toolSummary("Bash", ["command": line]) }
        if let path = path(input) { return "\(name): \(URL(fileURLWithPath: path).lastPathComponent)" }
        return AgentText.toolSummary(name, input)
    }

    /// All of the command or the path that `summary` shortens.
    static func whole(_ input: JSONObject) -> AgentAsk? {
        if let line = command(input) { return AgentText.ask("Bash", ["command": line]) }
        return path(input).flatMap { AgentText.ask("Edit", ["file_path": $0]) }
    }

    // Tools name their commands and arguments differently.
    private static func command(_ input: JSONObject) -> String? {
        for key in ["command", "cmd", "CommandLine"] {
            if let line = input.string(key) { return line }
            if let words = input[key] as? [String], !words.isEmpty {   // ["bash", "-lc", "npm test"]
                let program = words[0].lowercased().split { $0 == "/" || $0 == "\\" }.last.map { $0.hasSuffix(".exe") ? String($0.dropLast(4)) : String($0) } ?? ""
                return words.count == 3 && shells.contains(program) && (words[1].hasPrefix("-") || program == "cmd") ? words[2] : words.joined(separator: " ")
            }
        }
        return (input["commands"] as? [String]).flatMap { $0.isEmpty ? nil : $0.joined(separator: "; ") }
    }

    private static let shells = ["bash", "sh", "zsh", "fish", "dash", "powershell", "pwsh", "cmd"]

    private static func path(_ input: JSONObject) -> String? {
        ["file_path", "path", "absolute_path", "filePath", "target_file", "AbsolutePath", "TargetFile", "relativeWorkspacePath", "targetFile"]
            .lazy.compactMap { input.string($0) }.first
    }
}

/// Reads one tool's session files. Add one per tool, and list it in `AgentSources.all`.
protocol TranscriptReader: Sendable {
    var tool: AITool { get }
    /// What its command-line program is called.
    var commands: Set<String> { get }
    /// The words in its arguments that make it a server, which runs the sessions of any folder.
    var servers: Set<String> { get }
    /// The words that make it a single run, which works on one prompt from start to end.
    var runs: Set<String> { get }
    /// The commands are of an app that runs its sessions, which say so (`Transcript.app`).
    var isApp: Bool { get }
    /// It tells which process has a session open (`Transcript.process`, set by `complete`), whatever that is called.
    var tellsProcess: Bool { get }
    /// Of a tool that tells: the processes of its terminals, also before their first prompt.
    func terminals() -> Set<Int32>
    func files() -> [URL]
    func companions(of file: URL) -> [URL]
    /// The sessions in a file: one, or for a database the latest few. Nil when it can't be read right now.
    func read(_ file: URL) -> [Transcript]?
    /// Adds what the tool keeps apart from the transcripts (newest first), such as titles. At every look, so it must be quick.
    func complete(_ transcripts: [Transcript]) -> [Transcript]
}

extension TranscriptReader {
    var servers: Set<String> { [] }
    var runs: Set<String> { [] }
    var isApp: Bool { false }
    var tellsProcess: Bool { false }
    func terminals() -> Set<Int32> { [] }
    func companions(of file: URL) -> [URL] { [] }
    func complete(_ transcripts: [Transcript]) -> [Transcript] { transcripts }
}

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
