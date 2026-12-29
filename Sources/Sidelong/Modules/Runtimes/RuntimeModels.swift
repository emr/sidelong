import Foundation

enum HostOS: String, CaseIterable, Sendable {
    case mac, windows, linux

    var name: String {
        switch self { case .mac: "Mac"; case .windows: "Windows"; case .linux: "Linux" }
    }

    /// The system a name mentions, e.g. "Windows (Work account)" or "Anna's MacBook". A "Build machine" isn't a Mac.
    init?(mentionedIn text: String) {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        guard let os = Self.allCases.first(where: { os in words.contains(where: os.isMeant) }) else { return nil }
        self = os
    }

    private func isMeant(by word: Substring) -> Bool {
        switch self {
        case .mac: ["mac", "macos", "imac", "macmini", "macstudio", "macpro"].contains(word) || word.hasPrefix("macbook")
        case .windows: word.hasPrefix("windows")
        case .linux: word.hasSuffix("linux")
        }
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
    enum Source: String, Codable, CaseIterable, Sendable {
        case multica = "Multica", orca = "Orca", local = "This account", claudeProjects = "Claude Projects", copilotCloud = "GitHub Copilot"
    }
    enum State: Int, Sendable {
        case needsYou, running
        /// The turn is over, but a command it started (a dev server, a watcher) is still running.
        case background
        case queued, done
    }

    /// How far a checklist is.
    struct Steps: Equatable, Sendable { let done: Int, total: Int }

    let id: String
    let source: Source
    let agent: String
    /// Multica or Orca, for a session of this account's tools that they started, but whose line there isn't known.
    var launcher: Source? = nil
    /// The issue's key, e.g. "ABC-12".
    var key: String? = nil
    let title: String?
    var state: State
    var since: Date?
    /// What it's doing now, or the last thing it said.
    var activity: String?
    /// The last thing it said, when a tool other than its own tells that.
    var said: String? = nil
    let folder: String?
    /// The coding tool's session behind it, when it runs in this account.
    var local: AgentSession? = nil
    /// Where it can be opened, for one that runs in the cloud.
    var url: URL? = nil
    /// The user has already read what it asks, or what it said when it was done.
    var isRead = false
    /// It stopped with an error.
    var isFailed = false
    /// The checklist of a Claude Projects thread, and its project's icon.
    var steps: Steps? = nil
    var emoji: String? = nil
    /// A chat with one of Orca's bots, not an agent in a git worktree.
    var isBot = false

    var platform: AgentPlatform { AgentPlatform(launcher ?? source, session: local) }

    /// The project it works in, as the tools' logs name it.
    var project: String? { local?.project ?? folder.map(ProjectName.from(cwd:)) }
}

extension RuntimeSession {
    /// A session found by its tool first gets Orca's or Multica's id once their line for it is read, and stays the same one.
    var ids: Set<String> { Set([id, local?.id].compactMap { $0 }) }
    func isSame(as other: RuntimeSession) -> Bool {
        id == other.id || id == other.local?.id || local.map { $0.id == other.id || $0.id == other.local?.id } ?? false
    }

    /// It's done, or it stopped with an error. What it started, such as a server, may still run then.
    var isOver: Bool { state == .done || state == .background && isFailed }
    /// Its tool on that computer dates it, not Claude's cloud or Orca.
    var isDatedByTool: Bool { local.map { $0.since == since } ?? false }

    /// The tool itself knows best when it stopped. The time of a Claude Projects thread is that of its last reply.
    func needsYouSince(projects: ClaudeCloud.Waits) -> Date? {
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
    let source: RuntimeSession.Source
    var launcher: RuntimeSession.Source? = nil
    var folder: String? = nil
    let lastActive: Date?
    var local: AgentSession? = nil
    var url: URL? = nil
    var emoji: String? = nil
    var isBot = false
    var isRead = false
    var said: String? = nil
    /// Why its last piece of work stopped, if with an error that `local` doesn't tell.
    var failure: String? = nil

    /// What it did last.
    var session: RuntimeSession {
        RuntimeSession(id: id, source: source, agent: name, launcher: launcher, title: title, state: .done, since: lastActive, activity: failure ?? local?.headline,
                       said: said, folder: folder, local: local, url: url, isRead: isRead, isFailed: failure != nil || local?.hasFailed == true, emoji: emoji, isBot: isBot)
    }
}

/// One user account on one machine that agents run in.
struct RuntimeHost: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var os: HostOS?
    var user: String?
    /// The account this app runs in.
    var isCurrent = false
    /// Not a machine of the user's: Claude's or GitHub's cloud.
    var isCloud = false
    /// The one of the workspace that it is. The user can switch the desk to it.
    var computer: ComputerID? = nil
    var isOnline: Bool
    /// When it was last online; nil while it is.
    var lastSeen: Date?
    var sessions: [RuntimeSession] = []
    var idle: [IdleAgent] = []

    /// What a computer is called whose name nobody knows.
    static func name(_ os: HostOS, _ user: String) -> String { "\(os.name) (\(user))" }

    /// The name without what the system's icon already says: "Windows (Work account)" is "Work". A name of its own stays whole, such
    /// as "Mac mini".
    var shortName: String {
        guard let os, let system = name.range(of: "^\(os.name) *([(·]|- )", options: [.regularExpression, .caseInsensitive]) else { return name }
        let short = name[system.upperBound...].replacingOccurrences(of: "account", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ()-·"))
        return short.isEmpty ? name : short
    }

    func count(_ state: RuntimeSession.State) -> Int { sessions.filter { $0.state == state }.count }
}
