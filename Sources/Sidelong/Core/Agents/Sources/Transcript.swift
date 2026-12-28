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

    /// The agent asks the user with a tool, whose arguments have the question.
    mutating func askQuestion(_ id: String?, _ input: JSONObject, at date: Date?) {
        ask(id, .answer, Self.question(input), Self.choices(input), at: date)
    }

    /// What came of them isn't known.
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
}
