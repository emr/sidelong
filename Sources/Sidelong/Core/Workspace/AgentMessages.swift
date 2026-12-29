import Foundation

/// What a workspace's Mac and its agents tell each other. The other half is agent/agent.go, or `WorkspaceMember` on another
/// Mac; agent/README.md has the list.
enum AgentMessage {
    /// Nil when it doesn't have the shape of `kind`.
    static func body<T: Decodable>(_ data: Data, _ kind: T.Type = T.self) -> T? { try? JSONDecoder().decode(kind, from: data) }

    struct Hello: Codable { let name: String, os: String, user: String, home: String, version: String, commit: Data? }
    struct Pair: Codable { let name: String, nonce: Data }
    struct Reveal: Codable { let nonce: Data }
    struct Devices: Codable {
        let list: [InputDevice]?, receivers: [InputDevice]?, settling: Bool, visited: [InputDevice]?

        init(_ all: [InputDevice], settling: Bool, visited: [InputDevice] = []) {
            // Apart, because a Mac with an older version would take receivers for keyboards.
            (list, receivers) = (all.filter { $0.isReceiver != true }, all.filter { $0.isReceiver == true })
            (self.settling, self.visited) = (settling, visited.isEmpty ? nil : visited)
        }

        /// A device of a kind that this version doesn't know is left out, not the whole list.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            (list, receivers, visited) = (c.lenient(.list), c.lenient(.receivers), c.lenient(.visited))
            settling = try c.decode(Bool.self, forKey: .settling)
        }

        var all: [InputDevice] {
            (list ?? []).compactMap(\.sorted) + (receivers ?? []).map { r in
                var r = r
                r.isReceiver = true
                return r
            }
        }
    }
    struct DeviceName: Codable { let device: String }
    struct Move: Codable { let to: ComputerID }
    struct Switch: Codable { let monitor: String, code: Int, lg: Int? }
    struct Send: Codable { let device: String, host: Int }

    struct Rules: Codable, Equatable {
        /// This computer's input on each shared monitor, by its key.
        var inputs: [String: WorkspaceConfig.Input] = [:]
        /// The keyboards on which a key press counts.
        var keys: [String] = []
        /// The receivers that move between the computers, with a USB switch.
        var receivers: [String]?
    }

    /// What another Mac shows of the workspace.
    struct Workspace: Codable, Equatable {
        struct Computer: Codable, Equatable, Identifiable { let id: ComputerID, name: String, os: String, isOn: Bool }
        let computers: [Computer], current: ComputerID?
        /// The one that this is sent to.
        let you: ComputerID
        let isSettingUp: Bool
    }

    struct Monitors: Codable {
        struct Monitor: Codable, Equatable, Sendable {
            let key: String, maker: String, product: Int, serial: UInt32, name: String
            /// What it shows now; nil when it doesn't answer.
            let input: Int?
            var identity: MonitorIdentity { .init(maker: maker, product: product, serial: serial, name: name) }
        }
        let list: [Monitor]?

        init(list: [Monitor]?) { self.list = list }
        init(from decoder: Decoder) throws { list = try decoder.container(keyedBy: CodingKeys.self).lenient(.list) }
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

    struct SessionList: Encodable { let list: [Session], tools: [String] }

    struct Session: Codable, Equatable {
        struct Command: Codable, Equatable { let pid: Int32, command: String, description: String?, started: Double }
        let id: String, tool: String, cwd: String, status: String
        let pid: Int32?, sessionId: String?, name: String?, title: String?, kind: String?, entrypoint: String?, group: String?
        let ancestors: [String]?, isNested: Bool?, since: Double?, waitingFor: String?, needs: String?, pendingTool: String?, failure: String?
        let background: String?, lastEvent: String?, lastPrompt: String?, lastReply: String?, lastActivity: Double?
        let commands: [Command]?

        /// The same as a session of this Mac, with the computer in its id. It has no pid here, so nothing on this Mac is
        /// mistaken for it.
        func session(on computer: ComputerID) -> AgentSession? {
            guard let status = AgentSession.Status(rawValue: status) else { return nil }
            func date(_ ms: Double?) -> Date? { ms.map { Date(timeIntervalSince1970: $0 / 1000) } }
            return AgentSession(
                id: "\(computer.raw)/\(id)", tool: AITool.all.first { $0.id == tool } ?? AITool(id: tool, name: tool), sessionId: sessionId,
                cwd: cwd, project: ProjectName.from(cwd: cwd.replacingOccurrences(of: "\\", with: "/")), group: group, name: name, title: title, kind: kind,
                entrypoint: entrypoint, ancestors: ancestors ?? [], isNested: isNested ?? false, isElsewhere: true, status: status, since: date(since),
                waitingFor: waitingFor, needs: needs, pendingTool: pendingTool, failure: failure, background: background,
                lastEvent: lastEvent.flatMap { Self.events[$0] }, lastPrompt: lastPrompt, lastReply: lastReply, lastActivity: date(lastActivity),
                commands: (commands ?? []).map {
                    .init(pid: $0.pid, command: $0.command, description: $0.description, started: Date(timeIntervalSince1970: $0.started / 1000))
                })
        }

        /// One of this Mac's own, to tell another one about.
        init(_ s: AgentSession) {
            func ms(_ date: Date?) -> Double? { date.map { ($0.timeIntervalSince1970 * 1000).rounded() } }
            (id, tool, cwd, status) = (s.id, s.tool.id, s.cwd, s.status.rawValue)
            (pid, sessionId, name, title, kind, entrypoint, group, failure) = (s.pid, s.sessionId, s.name, s.title, s.kind, s.entrypoint, s.group, s.failure)
            (ancestors, isNested, since, waitingFor, needs, pendingTool) = (s.ancestors, s.isNested, ms(s.since), s.waitingFor, s.needs, s.pendingTool)
            (background, lastPrompt, lastReply, lastActivity) = (s.background, s.lastPrompt, s.lastReply, ms(s.lastActivity))
            lastEvent = s.lastEvent.flatMap { e in Self.events.first { $0.value == e }?.key }
            commands = s.commands.map {
                .init(pid: $0.pid, command: AgentText.clean($0.command, max: 300), description: $0.description, started: ms($0.started) ?? 0)
            }
        }

        private static let events: [String: AgentSession.LastEvent] = [
            "prompt": .prompt, "thinking": .thinking, "text": .text, "tool": .tool, "toolResult": .toolResult, "turnEnd": .turnEnd,
            "failed": .failed, "limited": .limited, "interrupted": .interrupted,
        ]
    }
}

extension KeyedDecodingContainer {
    /// The items of a list that have a shape this version knows; nil without the list.
    func lenient<T: Decodable>(_ key: Key) -> [T]? {
        (try? decodeIfPresent([AgentMessage.Lenient<T>].self, forKey: key))?.map { $0.compactMap(\.value) }
    }
}
