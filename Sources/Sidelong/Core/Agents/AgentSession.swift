import Foundation

/// One session of an AI coding tool in this account (an "agent"). Its tool's `AgentSessionSource` reads it; what a tool
/// doesn't report stays nil.
struct AgentSession: Identifiable, Equatable, Sendable {
    enum Status: String, Sendable {
        /// Blocked on the user: a permission prompt, a question, a dialog.
        case waiting
        /// A turn is running, or work it delegated (subagents, background tasks) is.
        case busy
        /// The turn is over but a background shell command (a dev server, a watcher) is still running.
        case shell
        /// Done; waiting for the next prompt.
        case idle

        /// Sort order: what needs attention first.
        var rank: Int {
            switch self { case .waiting: 0; case .busy: 1; case .shell: 2; case .idle: 3 }
        }
    }

    /// What the transcript says happened last.
    enum LastEvent: Sendable {
        case prompt, thinking, text, tool, toolResult, turnEnd
        /// The turn ended with an error, because a limit is used up, or because the user stopped it. Not every tool logs that.
        case failed, limited, interrupted
    }

    /// A shell command the session is running right now (foreground or background).
    struct Command: Identifiable, Equatable, Sendable {
        let pid: Int32
        let command: String
        /// What the agent said the command does, when known.
        var description: String?
        let started: Date
        var id: Int32 { pid }

        /// The description, else the command without leading setup (`source …`, `export …`, `cd …`).
        var display: String { description ?? Self.essential(command) }

        static func essential(_ cmd: String) -> String {
            let parts = cmd.components(separatedBy: " && ")
            let setup = try! NSRegularExpression(pattern: #"^\s*(source|\.|export|cd|set|unset|ulimit)\s|^\s*\w+=\S*\s*$"#)
            let kept = parts.drop { setup.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
            return kept.isEmpty ? cmd : kept.joined(separator: " && ")
        }
    }

    /// "<tool id>:<session id or pid>".
    let id: String
    let tool: AITool
    var pid: Int32? = nil
    /// The process has other sessions too, and goes on when this one is closed.
    var isShared = false
    var sessionId: String? = nil
    /// The id claude.ai knows it by, when it's connected there (Remote Control).
    var bridgeSessionId: String? = nil
    let cwd: String
    let project: String
    /// What the app that runs it calls its project.
    var group: String? = nil
    /// The session's name, given by the user or the tool.
    var name: String? = nil
    /// The title generated for the conversation.
    var title: String? = nil
    /// How it runs, e.g. "interactive" or "background".
    var kind: String? = nil
    /// What the tool says started it, e.g. "cli" or the name of the app that runs it.
    var entrypoint: String? = nil
    /// The id the app that runs it gave it, e.g. the Claude desktop app.
    var hostSessionId: String? = nil
    /// Opens it in the app that runs it.
    var link: URL? = nil
    /// Executables of the processes it descends from, nearest first, up to launchd or the session that started it.
    /// Empty when it outlived them or its pid isn't known. Filled in by `AgentStore`.
    var ancestors: [String] = []
    /// The same of what shows it, when it runs in tmux, which has no app above it.
    var viewers: [String] = []
    /// Another session started it.
    var isNested = false
    /// When its process started, for one whose id is made from the process id.
    var started: Date? = nil
    /// It runs on another computer of the workspace.
    var isElsewhere = false
    let status: Status
    /// When `status` last changed.
    var since: Date? = nil
    /// For `.waiting`: what kind of answer it needs ("permission prompt", "input needed", …).
    var waitingFor: String? = nil
    /// A short description of what it needs from you, when the tool gives one.
    var needs: String? = nil
    /// The tool call that hasn't returned yet, e.g. "Bash: Build the app".
    var pendingTool: String? = nil
    /// Why it stopped, if with an error.
    var failure: String? = nil
    /// While it waits: what exactly it asks. Only for the screen, because a command can hold secrets: it's never saved, sent to
    /// another computer or put in a notification.
    var ask: AgentAsk? = nil
    /// The most recent command started in the background.
    var background: String? = nil
    var lastEvent: LastEvent? = nil
    var lastPrompt: String? = nil
    var lastReply: String? = nil
    var lastActivity: Date? = nil
    var permissionMode: String? = nil
    /// Shell commands running now, newest first.
    var commands: [Command] = []

    /// Idle sessions that finished within this long stay in the main list ("Done"), above the folded idle ones.
    static let recentlyDoneWindow: TimeInterval = 30 * 60

    /// Running or needing you (not idle): these highlight their project.
    var isActive: Bool { status != .idle }
    /// Its turn stopped with an error, which is the last thing it said.
    var hasFailed: Bool { (status == .idle || status == .shell) && (lastEvent == .failed || lastEvent == .limited) }
}

/// What an agent wants a permission for, or an answer to, as it is rather than as the agent describes it.
struct AgentAsk: Equatable, Sendable {
    /// The command to run, or the file to change.
    var what: String? = nil
    /// The answers to choose from.
    var choices: [String] = []
    /// It asks this many other questions after the one with these answers.
    var more = 0
}

extension AgentAsk {
    /// The answers to the first of so many questions; nil when there are none to choose from.
    init?(choices: [String], questions: Int) {
        guard !choices.isEmpty else { return nil }
        self.init(choices: choices.prefix(6).map { AgentText.clean($0, max: 80) }, more: max(questions - 1, 0))
    }
}

enum ProjectName {
    /// The project a working directory belongs to: its folder name. Agents in isolated worktrees
    /// (<project>/.claude/worktrees/agent-…) count under <project>.
    static func from(cwd: String) -> String {
        let path = cwd.components(separatedBy: "/.claude/worktrees/").first ?? cwd
        return URL(fileURLWithPath: path).lastPathComponent
    }
}
