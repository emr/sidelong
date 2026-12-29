import Foundation

/// What runs agents, as the user knows it. Each has a card of its own.
enum AgentPlatform: Hashable, Sendable, Identifiable {
    case claudeProjects, multica, orca
    /// The Codex and Work threads of the ChatGPT app on a computer, by project. Its chats and their projects are only on the web.
    case chatGPT
    /// A coding tool that something else than Multica or Orca started, such as a terminal.
    case tool(AITool)

    init(_ source: RuntimeSession.Source, session: AgentSession?) {
        self = switch source {
        case .claudeProjects: .claudeProjects
        case .multica: .multica
        case .orca: .orca
        case .copilotCloud: .tool(.copilot)
        case .local: session?.entrypoint == CodexTranscripts.chatGPT ? .chatGPT : .tool(session?.tool ?? .claudeCode)
        }
    }

    static let all = [claudeProjects, multica, orca, chatGPT] + AITool.all.map(tool)

    var id: String {
        switch self {
        case .claudeProjects: "claude-projects"
        case .multica: "multica"
        case .orca: "orca"
        case .chatGPT: "chatgpt"
        case .tool(let tool): tool.id
        }
    }

    var name: String {
        switch self {
        case .claudeProjects: RuntimeSession.Source.claudeProjects.rawValue
        case .multica: RuntimeSession.Source.multica.rawValue
        case .orca: RuntimeSession.Source.orca.rawValue
        case .chatGPT: "ChatGPT"
        case .tool(let tool): tool.name
        }
    }
}

/// How a platform's agents are doing, wherever they run.
struct PlatformStatus: Identifiable, Equatable {
    /// From the most urgent to the least. `seen` still needs the user, who knows about it.
    enum Mark: Int, CaseIterable, Sendable { case needsYou, seen, failed, running, background, finished, queued, idle }

    struct Item: Identifiable, Equatable {
        let session: RuntimeSession
        /// The user knows what it asks, or that it's done.
        let isSeen: Bool
        var id: String { session.id }
        var mark: Mark {
            switch session.state {
            case .needsYou: session.isFailed ? .failed : isSeen ? .seen : .needsYou
            case .running: .running
            case .background: .background
            case .queued: .queued
            case .done: isSeen ? .idle : session.isFailed ? .failed : .finished
            }
        }
        /// It's over, also with an error, which the card of the results tells.
        var isNews: Bool { session.state == .done && !isSeen }
        /// It has a card of its own.
        var isQuestion: Bool { session.state == .needsYou && !isSeen }
    }

    /// A project with its threads, an agent with its runs, or a bot with its chats. A coding tool's session is one by itself.
    struct Group: Identifiable, Equatable {
        let id: String
        let name: String
        var emoji: String? = nil
        /// Where it runs, without what else runs there.
        let host: RuntimeHost
        /// The most urgent first.
        var items: [Item]

        var mark: Mark { items.first?.mark ?? .idle }
        var lastActive: Date { items.compactMap(\.session.since).max() ?? .distantPast }
        func count(_ mark: Mark) -> Int { items.filter { $0.mark == mark }.count }
        /// The checklists of all that's at work here, as one. None if something works without one.
        var steps: RuntimeSession.Steps? {
            let running = items.filter { $0.mark == .running }, all = running.compactMap(\.session.steps)
            return all.isEmpty || all.count < running.count ? nil : .init(done: all.reduce(0) { $0 + $1.done }, total: all.reduce(0) { $0 + $1.total })
        }
        /// The one thing that goes on here, or that there is; nil when there are several.
        var only: Item? {
            let live = items.filter { $0.mark != .idle }, all = live.isEmpty ? items : live
            return all.count == 1 ? all[0] : nil
        }
    }

    /// What a card of the platform is about. What needs the user or is done has other cards, so it's idle besides.
    enum Kind { case working, waiting, idle }

    let platform: AgentPlatform
    /// Those at work first, by name, so that each stays where it is while they work. Then the ones that aren't, the latest first.
    var groups: [Group]

    var id: String { platform.id }
    var items: [Item] { groups.flatMap(\.items) }
    func count(_ mark: Mark) -> Int { items.filter { $0.mark == mark }.count }
    /// What nothing has taken up yet, by id.
    var queue: Set<String> { Set(items.filter { $0.mark == .queued }.map(\.id)) }

    var kind: Kind {
        if items.contains(where: { $0.mark == .running || $0.mark == .background }) { return .working }
        return items.contains { $0.session.state == .needsYou && !$0.isQuestion } ? .waiting : .idle
    }

    /// Other cards tell of everything here already, because it needs the user or is done.
    var isToldElsewhere: Bool { items.allSatisfy { $0.isQuestion || $0.isNews } }

    /// What did nothing for longer isn't shown anymore, except Multica's agents, which are a team.
    static let lately: TimeInterval = 24 * 3600

    static func isShown(_ s: RuntimeSession, now: Date) -> Bool { s.source == .multica || now.timeIntervalSince(s.since ?? .distantPast) < lately }

    /// One for each platform that has agents. `isSeen` says whether the user knows what a session asks, or that it's done.
    /// An idle one can still have a result that they don't know of.
    static func all(on hosts: [RuntimeHost], now: Date, isSeen: (RuntimeSession) -> Bool = { _ in false }) -> [PlatformStatus] {
        var groups: [AgentPlatform: [Group]] = [:]
        for h in hosts {
            var place = h
            (place.sessions, place.idle) = ([], [])
            for item in h.sessions.map({ Item(session: $0, isSeen: isSeen($0)) }) + h.idle.map({ Item(session: $0.session, isSeen: isSeen($0.session)) })
            where item.mark != .idle || isShown(item.session, now: now) {
                let s = item.session, platform = s.platform
                let id = if case .tool = platform { s.id } else { "\(h.id)|\(s.agent)" }
                if let i = groups[platform]?.firstIndex(where: { $0.id == id }) {
                    groups[platform]?[i].items.append(item)
                } else {
                    groups[platform, default: []].append(Group(id: id, name: s.agent, emoji: s.emoji, host: place, items: [item]))
                }
            }
        }
        // Another computer can have a tool that this version doesn't know.
        let unknown = groups.keys.filter { !AgentPlatform.all.contains($0) }.sorted { $0.name < $1.name }
        return (AgentPlatform.all + unknown).compactMap { p in
            guard var found = groups[p] else { return nil }
            for i in found.indices {
                found[i].items.sort { a, b in
                    a.mark != b.mark ? a.mark.rawValue < b.mark.rawValue : (a.session.since ?? .distantPast, a.id) > (b.session.since ?? .distantPast, b.id)
                }
            }
            let byName = found.sorted { ($0.name.lowercased(), $0.host.id, $0.id) < ($1.name.lowercased(), $1.host.id, $1.id) }
            return PlatformStatus(platform: p, groups: byName.filter { $0.mark != .idle }
                                  + byName.filter { $0.mark == .idle }.sorted { $0.lastActive > $1.lastActive })
        }
    }
}

extension [PlatformStatus.Group] {
    /// The `count` most urgent ones, in the same order.
    func mostUrgent(_ count: Int) -> [PlatformStatus.Group] {
        let ids = Set(enumerated().sorted { ($0.element.mark.rawValue, $0.offset) < ($1.element.mark.rawValue, $1.offset) }.prefix(count).map(\.element.id))
        return filter { ids.contains($0.id) }
    }
}

/// What needs the user, for a card of its own: a session, or all the threads of a Claude project that do.
struct AgentQuestion: Identifiable, Equatable {
    let id: String
    let host: RuntimeHost
    /// The one that has waited longest first.
    var sessions: [RuntimeSession]

    static func all(on hosts: [RuntimeHost], isSeen: (RuntimeSession) -> Bool) -> [AgentQuestion] {
        var questions: [AgentQuestion] = []
        for h in hosts {
            for s in h.sessions.filter({ $0.state == .needsYou && !isSeen($0) }).sorted(by: { ($0.since ?? .distantPast) < ($1.since ?? .distantPast) }) {
                let id = s.source == .claudeProjects ? "\(h.id)|\(s.agent)" : s.id
                if let i = questions.firstIndex(where: { $0.id == id }) {
                    questions[i].sessions.append(s)
                } else {
                    questions.append(AgentQuestion(id: id, host: h, sessions: [s]))
                }
            }
        }
        return questions
    }
}
