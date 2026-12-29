import AppKit
import Network

/// Reads open agents (chats, bots, terminal agents) from Orca with its CLI: from the Orca app on this Mac, and from
/// the Orca servers paired with it (`orca environment list`), such as the one on the Linux PC. Read-only, except that `show`
/// switches the tab in Orca's window.
actor OrcaClient {
    struct Server: Equatable, Sendable {
        let id: String, name: String, host: String, port: UInt16
        /// What its problems are listed under.
        var title: String { "Orca on \(name)" }
    }
    struct Agent: Sendable {
        let id: String, name: String
        let title: String?, activity: String?, said: String?, folder: String?
        /// Orca's own: working, blocked, waiting or done.
        let state: String
        let since: Date?
        var isBot = false
        /// The command that shows it in Orca's window; nil when there's none, or when it runs on a server.
        var show: [String]? = nil
    }

    static var toolPath: String? {
        let inApp = "/Applications/Orca.app/Contents/Resources/bin/orca"
        return CommandLineTool.find([inApp, NSHomeDirectory() + inApp])
    }

    private struct Reply<T: Decodable>: Decodable { let result: T? }
    private struct Environments: Decodable {
        struct Environment: Decodable {
            struct Endpoint: Decodable { let id: String, endpoint: String }
            let id: String, name: String, endpoints: Lossy<Endpoint>, preferredEndpointId: String?
        }
        let environments: Lossy<Environment>
    }
    private struct Worktrees: Decodable {
        struct Worktree: Decodable {
            struct Agent: Decodable {
                let paneKey: String, state: String
                let orcaSessionId: String?, conversationName: String?, prompt: String?, lastAssistantMessage: String?
                let toolName: String?, stateStartedAt: Double?, updatedAt: Double?
            }
            let path: String?, workspaceKind: String?, displayName: String?, bot: String?, repo: String?, agents: Lossy<Agent>?
        }
        let worktrees: Lossy<Worktree>
    }

    /// The CLI only answers while the app runs.
    @MainActor static var isAppRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.lastPathComponent == "Orca.app" }
    }

    func servers() async throws -> [Server] { try Self.servers(await call(["environment", "list"])) }

    static func servers(_ data: Data) throws -> [Server] {
        let list: Environments = try decode(data)
        return list.environments.entries.compactMap { e in
            let endpoint = e.endpoints.entries.first { $0.id == e.preferredEndpointId } ?? e.endpoints.entries.first
            guard let url = endpoint.flatMap({ URL(string: $0.endpoint) }), let host = url.host(),
                  let port = UInt16(exactly: url.port ?? (["wss", "https"].contains(url.scheme) ? 443 : 80)) else { return nil }
            return Server(id: e.id, name: e.name, host: host, port: port)
        }
    }

    /// The agents open on this Mac, or on a paired server.
    func agents(on server: Server? = nil) async throws -> [Agent] {
        let target = server.map { ["--environment", $0.id] } ?? []
        return try Self.agents(await call(["worktree", "ps", "--limit", "200"] + target), isHere: server == nil)
    }

    static func agents(_ data: Data, isHere: Bool = true) throws -> [Agent] {
        let list: Worktrees = try decode(data)
        return list.worktrees.entries.flatMap { w in
            (w.agents?.entries ?? []).map { a in
                let name = w.bot ?? w.displayName ?? w.repo ?? "Agent"
                let said = a.lastAssistantMessage.map { AgentText.plain($0) }, asked = a.prompt.map { AgentText.plain($0) }
                let activity = a.state == "working" ? a.toolName.map { "Using \($0)" } ?? asked : said ?? asked
                return Agent(id: a.orcaSessionId ?? a.paneKey, name: name,
                             title: a.conversationName.flatMap { $0 == name || $0.isEmpty ? nil : $0 },
                             activity: activity, said: said, folder: w.path, state: a.state,
                             since: (a.stateStartedAt ?? a.updatedAt).map { Date(timeIntervalSince1970: $0 / 1000) }, isBot: w.bot != nil,
                             show: isHere ? showCommand(bot: w.bot, session: a.orcaSessionId, path: w.path, kind: w.workspaceKind) : nil)
            }
        }
    }

    /// A bot's chat has a tab of its own. Of other agents only the git worktree can be shown.
    static func showCommand(bot: String?, session: String?, path: String?, kind: String?) -> [String]? {
        if let bot, !bot.hasPrefix("-"), let session { return ["bot", "chats", "open", "chat:orca_session_id:\(session)", "--bot", bot, "--focus"] }
        if let path, kind == "git" { return ["worktree", "activate", "--worktree", "path:\(path)"] }
        return nil
    }

    /// Switches Orca's window to an agent. It doesn't bring Orca to the front.
    func show(_ agent: Agent) async {
        guard let tool = Self.toolPath, let command = agent.show else { return }
        _ = try? await CommandLineTool.run(tool, command, isUrgent: true)
    }

    /// Whether a server answers at all. The CLI waits 12 s for one that's off, so ask this first.
    nonisolated func isReachable(_ server: Server, timeout: TimeInterval = 1.5) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: server.port) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(server.host), port: port, using: .tcp)
        let queue = DispatchQueue(label: "runtimes.orca.probe")
        defer { connection.cancel() }
        return await withCheckedContinuation { continuation in
            // Everything below runs on `queue`, so only the first answer counts.
            var answered = false
            let answer = { (reachable: Bool) in
                guard !answered else { return }
                answered = true
                continuation.resume(returning: reachable)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: answer(true)
                case .failed, .waiting, .cancelled: answer(false)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { answer(false) }
        }
    }

    private func call(_ arguments: [String]) async throws -> Data {
        guard let tool = Self.toolPath else { throw CommandLineTool.Failure(message: "not installed") }
        return try await CommandLineTool.run(tool, arguments + ["--json"])
    }

    private static func decode<T: Decodable>(_ data: Data) throws -> T {
        // What's wrong with it says nothing to the user.
        guard let reply = try? JSONDecoder().decode(Reply<T>.self, from: data) else { throw CommandLineTool.Failure(message: "unexpected answer") }
        guard let result = reply.result else { throw CommandLineTool.Failure(message: "no answer") }
        return result
    }
}
