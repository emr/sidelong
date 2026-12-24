import CryptoKit
import Foundation
import Network

/// One agent's connection: the handshake, then messages. Its work happens on a queue of its own; the closures are set and
/// called on the main actor.
final class AgentConnection: @unchecked Sendable {
    typealias Key = Curve25519.KeyAgreement.PrivateKey

    /// The handshake is done: the agent's key, and the hash that the pairing code is made of.
    @MainActor var onReady: (@MainActor (_ key: Data, _ handshake: Data) -> Void)?
    @MainActor var onMessage: (@MainActor (_ type: String, _ message: Data) -> Void)?
    @MainActor var onClose: (@MainActor () -> Void)?

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "workspace.agent")
    private var handshake: Noise.Handshake
    private var stream: MessageStream?
    private var pinger: DispatchSourceTimer?
    private var lastHeard = Date()
    private var isClosed = false

    init(_ connection: NWConnection, key: Key) {
        self.connection = connection
        handshake = Noise.Handshake(isInitiator: false, key: key)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        connection.start(queue: queue)
        queue.async { self.readFrame() }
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
            if handshake.isDone, let key = handshake.peerKey {
                stream = MessageStream(handshake)
                let hash = handshake.hash
                DispatchQueue.main.async { MainActor.assumeIsolated { self.onReady?(key, hash) } }
            } else {
                connection.send(content: MessageStream.frame(try handshake.write()), completion: .idempotent)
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
