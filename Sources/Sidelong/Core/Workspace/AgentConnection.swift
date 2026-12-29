import CryptoKit
import Foundation
import Network

/// The connection between a workspace's Mac and an agent, or another Mac: the handshake, then messages. Its work happens on a queue of its own; the closures are set and
/// called on the main actor.
final class AgentConnection: @unchecked Sendable {
    typealias Key = Curve25519.KeyAgreement.PrivateKey

    /// The handshake is done: the other side's key, and the hash that the pairing code is made of.
    @MainActor var onReady: (@MainActor (_ key: Data, _ handshake: Data) -> Void)?
    @MainActor var onMessage: (@MainActor (_ type: String, _ message: Data) -> Void)?
    @MainActor var onClose: (@MainActor () -> Void)?

    private let connection: NWConnection
    private let isAgent: Bool
    private let queue = DispatchQueue(label: "workspace.agent")
    private var handshake: Noise.Handshake
    private var stream: MessageStream?
    private var pinger: DispatchSourceTimer?
    private var lastHeard = Date()
    private var isClosed = false

    /// `isAgent`: this Mac does what an agent does, which begins the handshake, whichever side connected.
    init(_ connection: NWConnection, key: Key, isAgent: Bool = false) {
        self.connection = connection
        self.isAgent = isAgent
        handshake = Noise.Handshake(isInitiator: isAgent, key: key)
    }

    /// This Mac's own key, which the others know it by. In a file, because the Keychain asks again after every update of an
    /// app without an Apple certificate.
    /// A new one is only made when there's none: one that can't be read right now stays, and a damaged one is kept as workspace.key.old.
    static func ownKey(in folder: URL) throws -> Key {
        let file = folder.appendingPathComponent("workspace.key")
        if FileManager.default.fileExists(atPath: file.path) {
            let data = try Data(contentsOf: file)
            if let key = try? Key(rawRepresentation: data) { return key }
            let old = folder.appendingPathComponent("workspace.key.old")
            try? FileManager.default.removeItem(at: old)
            try FileManager.default.moveItem(at: file, to: old)
        }
        let key = Key()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Only the user may read it, also while it's being written.
        let new = folder.appendingPathComponent(".workspace.key.\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: new.path, contents: key.rawRepresentation, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        guard rename(new.path, file.path) == 0 else {
            try? FileManager.default.removeItem(at: new)
            throw CocoaError(.fileWriteUnknown)
        }
        return key
    }

    static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        return NWParameters(tls: nil, tcp: tcp)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        connection.start(queue: queue)
        queue.async {
            if self.isAgent, let first = try? self.handshake.write() { self.connection.send(content: MessageStream.frame(first), completion: .idempotent) }
            self.readFrame()
        }
        // Whoever connects gets a few seconds for the handshake, and then has to say something now and then.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard stream != nil, Date().timeIntervalSince(lastHeard) < 20 else { return finish() }
            write(["type": "ping"])
        }
        timer.resume()
        pinger = timer
    }

    func send(_ type: String, _ body: [String: Any] = [:]) {
        let message = body.merging(["type": type]) { _, new in new }
        // Encoded here, so nothing mutable crosses to the queue.
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        queue.async { self.write(data) }
    }

    func send(_ type: String, encoding body: some Encodable) {
        guard let data = try? JSONEncoder().encode(body), let object = JSONFile.object(data) else { return }
        send(type, object)
    }

    /// Closes after what was sent before has gone out.
    func close() { queue.async { self.finish(waiting: true) } }

    private func write(_ message: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: message) { write(data) }
    }

    private func write(_ message: Data) {
        guard !isClosed, stream != nil, let frames = try? stream!.frames(for: message) else { return }
        connection.send(content: frames, completion: .contentProcessed { [weak self] error in if error != nil { self?.finish() } })
    }

    private func readFrame() {
        read(2) { [weak self] head in
            let size = Int(head[0]) << 8 | Int(head[1])
            guard size > 0 else { self?.finish(); return }
            self?.read(size) { frame in
                guard let self else { return }
                do { try self.received(frame) } catch { return self.finish() }
                self.readFrame()
            }
        }
    }

    private func read(_ count: Int, _ body: @escaping ([UInt8]) -> Void) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, _, _ in
            guard let self, !isClosed else { return }
            guard let data, data.count == count else { return finish() }
            body([UInt8](data))
        }
    }

    private func received(_ frame: [UInt8]) throws {
        lastHeard = Date()
        guard stream != nil else {
            try handshake.read(Data(frame))
            if !handshake.isDone { connection.send(content: MessageStream.frame(try handshake.write()), completion: .idempotent) }
            if handshake.isDone, let key = handshake.peerKey {
                stream = MessageStream(handshake)
                let hash = handshake.hash
                DispatchQueue.main.async { MainActor.assumeIsolated { self.onReady?(key, hash) } }
            }
            return
        }
        guard let message = try stream!.message(from: Data(frame)) else { return }
        guard let type = JSONFile.object(message)?.string("type") else { throw Noise.Failure.badMessage }
        guard type != "ping" else { return }
        // Looked up there, after `onReady` has set it: the first message can come right behind the handshake.
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onMessage?(type, message) } }
    }

    private func finish(waiting: Bool = false) {
        guard !isClosed else { return }
        isClosed = true
        pinger?.cancel()
        if waiting {
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in connection.cancel() })
        } else {
            connection.cancel()
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onClose?() } }
    }
}
