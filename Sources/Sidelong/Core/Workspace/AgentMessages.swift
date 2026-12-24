import Foundation

/// What agents send. The other half is agent/agent.go; agent/README.md has the list.
enum AgentMessage {
    struct Hello: Decodable { let name: String, os: String, user: String, home: String, version: String, commit: Data? }
    struct Reveal: Decodable { let nonce: Data }
    struct Devices: Decodable { let list: [InputDevice]?, settling: Bool, visited: [InputDevice]? }
    struct DeviceName: Decodable { let device: String }

    struct Monitors: Decodable {
        struct Monitor: Decodable, Equatable, Sendable {
            let key: String, maker: String, product: Int, serial: UInt32, name: String
            /// What it shows now; nil when it doesn't answer.
            let input: Int?
            var identity: MonitorIdentity { .init(maker: maker, product: product, serial: serial, name: name) }
        }
        let list: [Monitor]?
    }

    struct Sessions: Decodable {
        let list: [Lenient<Session>]?
        let tools: [String]?
    }

    /// An item that a newer agent sends in a shape this version doesn't know is left out, not the whole list with it.
    struct Lenient<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    struct Session: Decodable {
        struct Command: Decodable { let pid: Int32, command: String, description: String?, started: Double }
        let id: String, tool: String, cwd: String, status: String
        let pid: Int32?, sessionId: String?, name: String?, title: String?, kind: String?, entrypoint: String?
        let ancestors: [String]?, isNested: Bool?, since: Double?, waitingFor: String?, needs: String?, pendingTool: String?
        let background: String?, lastEvent: String?, lastPrompt: String?, lastReply: String?, lastActivity: Double?
        let commands: [Command]?

        /// The same as a session of this Mac, with the computer in its id. It has no pid here, so nothing on this Mac is
        /// mistaken for it.
        func session(on computer: ComputerID) -> AgentSession? {
            guard let status = AgentSession.Status(rawValue: status) else { return nil }
            func date(_ ms: Double?) -> Date? { ms.map { Date(timeIntervalSince1970: $0 / 1000) } }
            let events: [String: AgentSession.LastEvent] = ["prompt": .prompt, "thinking": .thinking, "text": .text, "tool": .tool,
                                                             "toolResult": .toolResult, "turnEnd": .turnEnd]
            return AgentSession(
                id: "\(computer.raw)/\(id)", tool: AITool.all.first { $0.id == tool } ?? AITool(id: tool, name: tool), sessionId: sessionId,
                cwd: cwd, project: ProjectName.from(cwd: cwd.replacingOccurrences(of: "\\", with: "/")), name: name, title: title, kind: kind,
                entrypoint: entrypoint, ancestors: ancestors ?? [], isNested: isNested ?? false, status: status, since: date(since),
                waitingFor: waitingFor, needs: needs, pendingTool: pendingTool, background: background,
                lastEvent: lastEvent.flatMap { events[$0] }, lastPrompt: lastPrompt, lastReply: lastReply, lastActivity: date(lastActivity),
                commands: (commands ?? []).map {
                    .init(pid: $0.pid, command: $0.command, description: $0.description, started: Date(timeIntervalSince1970: $0.started / 1000))
                })
        }
    }
}
