import Foundation

enum HostOS: String, CaseIterable, Sendable {
    case mac, windows, linux

    var name: String {
        switch self { case .mac: "Mac"; case .windows: "Windows"; case .linux: "Linux" }
    }

    /// The system a name mentions, e.g. "Windows (Work account)".
    init?(mentionedIn text: String) {
        guard let os = Self.allCases.first(where: { text.localizedCaseInsensitiveContains($0.name) }) else { return nil }
        self = os
    }
}

/// A user's home folder. Agents report the folder they work in, which tells whose account on which system they run in.
struct HomeFolder: Equatable, Sendable {
    let path: String
    let os: HostOS
    let user: String

    init?(in path: String) {
        for (os, pattern) in [(HostOS.mac, #"^/Users/([^/]+)"#), (.linux, #"^/home/([^/]+)"#),
                              (.windows, #"^[A-Za-z]:[\\/]Users[\\/]([^\\/]+)"#)] {
            guard let r = path.range(of: pattern, options: .regularExpression) else { continue }
            self.path = String(path[r])
            self.os = os
            user = self.path.components(separatedBy: CharacterSet(charactersIn: "/\\")).last ?? ""
            return
        }
        return nil
    }
}

/// Something an agent is working on (or just finished) in a runtime.
struct RuntimeSession: Identifiable, Equatable, Sendable {
    enum Source: String, Sendable {
        case multica = "Multica", orca = "Orca", local = "This account", claudeProjects = "Claude Projects"
    }
    enum State: Int, Sendable {
        case needsYou, running
        /// The turn is over, but a command it started (a dev server, a watcher) is still running.
        case background
        case queued, done
    }

    let id: String
    let source: Source
    let agent: String
    /// The issue's key, e.g. "ABC-12".
    var key: String? = nil
    let title: String?
    var state: State
    var since: Date?
    /// What it's doing now, or the last thing it said.
    var activity: String?
    let folder: String?
    /// The coding tool's session behind it, when it runs in this account.
    var local: AgentSession? = nil
    /// Where it can be opened, for one that runs in the cloud.
    var url: URL? = nil

    /// Where it comes from: "Claude Code", or "Multica · Claude Code" when Multica started it.
    var origin: String {
        [source == .local ? nil : source.rawValue, local?.tool.name].compactMap { $0 }.joined(separator: " · ")
    }
}

extension RuntimeSession {
    /// A session found by its tool first gets Orca's or Multica's id once their line for it is read, and stays the same one.
    var alertIds: Set<String> { Set([id, local?.id].compactMap { $0 }) }

    /// The tool itself knows best when it stopped. The time of a Claude Projects thread is that of its last reply.
    func needsYouSince(projects: ClaudeCloud.Alerts) -> Date? {
        if let local, local.status == .waiting, let since = local.since { return since }
        return source == .claudeProjects ? projects.since[id] ?? since : since
    }
}

extension RuntimeSession.State {
    /// Nil for a session that finished a while ago.
    init?(_ s: AgentSession, now: Date) {
        switch s.status {
        case .waiting: self = .needsYou
        case .busy: self = .running
        case .shell: self = .background
        case .idle:
            guard s.recentlyDone(now: now) else { return nil }
            self = .done
        }
    }
}

/// An agent with nothing running.
struct IdleAgent: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    var title: String? = nil
    /// "Multica", "Orca" or the coding tool.
    let origin: String
    var folder: String? = nil
    let lastActive: Date?
}

/// One user account on one machine that agents run in.
struct RuntimeHost: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var os: HostOS?
    var user: String?
    var device: String?
    /// The account this app runs in.
    var isCurrent = false
    /// Not a machine of the user's: Claude's cloud.
    var isCloud = false
    var isOnline: Bool
    /// When it was last online; nil while it is.
    var lastSeen: Date?
    /// The agent CLIs Multica can start there.
    var tools: [String] = []
    var sessions: [RuntimeSession] = []
    var idle: [IdleAgent] = []

    /// The name without what the system's icon already says: "Windows (Work account)" is "Work".
    var shortName: String {
        guard let os, name.localizedCaseInsensitiveContains(os.name) else { return name }
        let short = name.replacingOccurrences(of: os.name, with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "account", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ()-·"))
        return short.isEmpty ? name : short
    }

    func count(_ state: RuntimeSession.State) -> Int { sessions.filter { $0.state == state }.count }
}
