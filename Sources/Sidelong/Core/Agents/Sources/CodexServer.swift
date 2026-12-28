import Foundation

/// The server in the background that runs the sessions of Codex in a terminal, for what the logs don't tell: whether one
/// waits for the user. It speaks JSON-RPC in WebSocket messages on a socket in Codex's folder. This only asks for the state of
/// sessions, and never loads, continues or answers one.
struct CodexServer {
    enum State: Equatable, Sendable { case working, waiting(Transcript.Question.Kind), idle }

    /// Codex's folder.
    let root: URL

    var pid: Int32? { JSONFile.object(root.appendingPathComponent("app-server-daemon/daemon.pid"))?.whole("pid") }

    /// The states of sessions that the server runs. Its first client gives the server's requests to OpenAI their name, so ask
    /// only for sessions that Codex itself has there.
    func states(of mine: [String]) -> [String: State] {
        guard !mine.isEmpty, let connection = Connection(root.appendingPathComponent("app-server-control/app-server-control.sock")) else { return [:] }
        connection.send(["id": 0, "method": "initialize", "params": ["clientInfo": ["name": "sidelong", "title": "Sidelong", "version": "1"]]])
        connection.send(["method": "initialized"])
        for (i, id) in mine.enumerated() { connection.send(["id": i + 1, "method": "thread/read", "params": ["threadId": id]]) }
        var found: [String: State] = [:], open = Set(1...mine.count)
        while !open.isEmpty, let answer = connection.receive() {
            // Its own requests and events have a method.
            guard answer["method"] == nil, let id = answer.whole("id") as Int?, open.remove(id) != nil,
                  let status = answer.object("result")?.object("thread")?.object("status") else { continue }
            let flags = status["activeFlags"] as? [String] ?? []
            switch status.string("type") {
            case "active":
                found[mine[id - 1]] = flags.contains("waitingOnApproval") ? .waiting(.approval) : flags.contains("waitingOnUserInput") ? .waiting(.answer) : .working
            case "idle", "notLoaded", "systemError": found[mine[id - 1]] = .idle
            default: break
            }
        }
        return found
    }

    /// The process that wrote each session's latest log line, and when. Older versions don't log that. The one inside an app can be
    /// of another version than the one in the terminal, with a database of its own.
    static func runners(of sessions: [String], in root: URL) -> [String: Transcript.Process] {
        guard !sessions.isEmpty else { return [:] }
        var found: [String: Transcript.Process] = [:]
        for logs in databases("logs", in: root).compactMap(SQLiteFile.init) {
            for id in sessions {
                guard let rows = logs.query("SELECT process_uuid AS process, ts FROM logs WHERE thread_id = ? ORDER BY ts DESC, ts_nanos DESC, id DESC LIMIT 1", [id])
                else { break }
                // "pid:4711:<a random id>"
                guard let parts = rows.first?.string("process")?.split(separator: ":"), parts.count == 3, let pid = Int32(parts[1]), let at = rows[0].date("ts"),
                      at > found[id]?.since ?? .distantPast else { continue }
                found[id] = .init(pid: pid, since: at)
            }
        }
        return found
    }

    /// Codex's databases have a number: "state_5.sqlite". It goes up when their shape changes. The newest one comes first. The user can
    /// keep them in another folder, with a setting or an environment variable, and the logs in one of their own.
    static func databases(_ name: String, in root: URL) -> [URL] {
        let settings = settings(root), home = ProcessInfo.processInfo.environment["CODEX_SQLITE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
        func folder(_ path: String) -> URL {
            let full = (path as NSString).expandingTildeInPath
            return full.hasPrefix("/") ? URL(fileURLWithPath: full) : root.appendingPathComponent(full)
        }
        let folders = [name == "logs" ? settings["log_dir"].map(folder) : nil, (settings["sqlite_home"] ?? home).map(folder) ?? root].compactMap { $0 }
        return folders.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }.compactMap { file -> (URL, Int)? in
            guard file.pathExtension == "sqlite", file.lastPathComponent.hasPrefix(name + "_") else { return nil }
            return Int(file.deletingPathExtension().lastPathComponent.dropFirst(name.count + 1)).map { (file, $0) }
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Those with a text in config.toml, before its tables.
    private static func settings(_ root: URL) -> [String: String] {
        let text = (try? String(contentsOf: root.appendingPathComponent("config.toml"), encoding: .utf8)) ?? ""
        var found: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("[") { break }
            if let hit = line.wholeMatch(of: #/\s*(\w+)\s*=\s*(?:"([^"]+)"|'([^']+)')\s*(?:#.*)?/#), let value = hit.2 ?? hit.3 { found[String(hit.1)] = String(value) }
        }
        return found
    }

    /// A WebSocket on a Unix socket, for a few small messages.
    private final class Connection {
        private static let limit = 4 << 20
        private let socket: Int32
        private let deadline = Date().addingTimeInterval(2)
        private var received: [UInt8] = []

        init?(_ file: URL) {
            #if canImport(Darwin)
            socket = Foundation.socket(AF_UNIX, SOCK_STREAM, 0)
            #else
            socket = Foundation.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
            #endif
            guard socket >= 0 else { return nil }
            var address = sockaddr_un(), wait = timeval(tv_sec: 1, tv_usec: 0)
            address.sun_family = sa_family_t(AF_UNIX)
            let path = Array(file.resolvingSymlinksInPath().path.utf8), size = socklen_t(MemoryLayout<timeval>.size)
            let fits = withUnsafeMutableBytes(of: &address.sun_path) { room in
                guard path.count < room.count else { return false }
                room.copyBytes(from: path)
                return true
            }
            setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &wait, size)
            setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &wait, size)
            #if canImport(Darwin)
            var on: Int32 = 1
            setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            #endif
            let isConnected = fits && withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            } == 0
            let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
            guard isConnected, write(Array("""
                GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\
                Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n
                """.utf8)), let head = readHead(), head.hasPrefix("HTTP/1.1 101") else { return nil }
        }

        deinit { if socket >= 0 { close(socket) } }

        func send(_ message: JSONObject) {
            guard let text = try? JSONSerialization.data(withJSONObject: message) else { return }
            // A whole text message. Those of a client are masked.
            var frame: [UInt8] = [0x81]
            switch text.count {
            case ..<126: frame.append(0x80 | UInt8(text.count))
            case ..<65536: frame += [0xFE, UInt8(text.count >> 8), UInt8(text.count & 0xFF)]
            default: return
            }
            let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
            _ = write(frame + mask + zip(0..., text).map { $1 ^ mask[$0 % 4] })
        }

        /// The next message; nil when there's none in time.
        func receive() -> JSONObject? {
            var text: [UInt8] = []
            while let head = read(2) {
                var length = Int(head[1] & 0x7F)
                if length > 125 {
                    guard let long = read(length == 126 ? 2 : 8), long.count == 2 || long[0] == 0 else { return nil }
                    length = long.reduce(0) { $0 << 8 | Int($1) }
                }
                guard length + text.count <= Self.limit, let part = read(length) else { return nil }
                switch head[0] & 0x0F {
                case 0, 1: text += part     // the first part, or another
                case 8: return nil
                default: continue
                }
                if head[0] & 0x80 != 0 { return JSONFile.object(Data(text)) ?? [:] }
            }
            return nil
        }

        private func readHead() -> String? {
            var head: [UInt8] = []
            while head.count < 8192, let next = read(1) {
                head += next
                if head.suffix(4) == [13, 10, 13, 10] { return String(decoding: head, as: UTF8.self) }
            }
            return nil
        }

        private func read(_ count: Int) -> [UInt8]? {
            var buffer = [UInt8](repeating: 0, count: 16 << 10)
            while received.count < count {
                guard Date() < deadline else { return nil }
                let n = recv(socket, &buffer, buffer.count, 0)
                guard n > 0 else { return nil }
                received += buffer[..<n]
            }
            defer { received.removeFirst(count) }
            return Array(received[..<count])
        }

        private func write(_ bytes: [UInt8]) -> Bool {
            #if canImport(Darwin)
            let flags: Int32 = 0
            #else
            let flags = Int32(MSG_NOSIGNAL)
            #endif
            var sent = 0
            while sent < bytes.count {
                let n = bytes[sent...].withUnsafeBytes { Foundation.send(socket, $0.baseAddress, $0.count, flags) }
                guard n > 0, Date() < deadline else { return false }
                sent += n
            }
            return true
        }
    }
}
