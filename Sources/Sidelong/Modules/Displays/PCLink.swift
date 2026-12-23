import Foundation
import Network

/// A line-based TCP link to the PC's kvm-follow watcher, so each side hears at once when the other takes the
/// monitor and can hand over the mouse straight away instead of noticing on its next monitor read.
///
/// This Mac connects out (so it needs no incoming firewall rule) and reconnects
/// every few seconds while the PC is off or rebooting. The PC never gets control of anything here: it only says
/// what it's running and when it's taking the monitor, and this Mac moves its own mouse. Monitor reads stay as the
/// fallback when the link is down.
///
/// Lines: Mac → PC "hello mac", "monitor mac" (this Mac is taking the monitor: send the mouse here).
///        PC → Mac "hello linux" / "hello windows", "monitor pc" (the PC is taking it: send the mouse there).
@MainActor
final class PCLink {
    static let port: UInt16 = 24810

    var onSystem: ((PCSystem) -> Void)?
    var onPCTakesMonitor: (() -> Void)?
    var onConnectedChange: ((Bool) -> Void)?
    private(set) var isConnected = false

    private var connection: NWConnection?
    private var buffer = Data()
    private var retry: Timer?
    private var running = false
    private let queue = DispatchQueue(label: "displays.pclink")

    func start() {
        guard !running else { return }
        running = true
        connect()
    }

    func stop() {
        running = false
        retry?.invalidate(); retry = nil
        connection?.cancel(); connection = nil
        setConnected(false)
    }

    /// Tells the PC this Mac is taking the monitor. Dropped if the link is down (the PC's monitor reads catch it).
    func macTakesMonitor() { send("monitor mac") }

    private func connect() {
        guard running, connection == nil, let host = PCSystem.host else { return }
        let options = NWProtocolTCP.Options()
        options.enableKeepalive = true
        options.keepaliveIdle = 5
        options.keepaliveInterval = 2
        options.keepaliveCount = 3
        options.connectionTimeout = 2
        options.noDelay = true
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: Self.port)!,
                             using: NWParameters(tls: nil, tcp: options))
        connection = c
        buffer = Data()
        c.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.stateChanged(c, state) }
        }
        c.start(queue: queue)
    }

    private func stateChanged(_ c: NWConnection, _ state: NWConnection.State) {
        guard c === connection else { return }
        switch state {
        case .ready:
            setConnected(true)
            send("hello mac")
            receive(c)
        case .failed, .waiting, .cancelled:
            dropAndRetry()
        default:
            break
        }
    }

    private func dropAndRetry() {
        connection?.cancel()
        connection = nil
        setConnected(false)
        guard running, retry == nil else { return }
        retry = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.retry = nil; self?.connect() }
        }
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, c === self.connection else { return }
                if let data { self.received(data) }
                if isComplete || error != nil { self.dropAndRetry() } else { self.receive(c) }
            }
        }
    }

    private func received(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[..<newline], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            buffer.removeSubrange(...newline)
            switch line {
            case "hello linux": onSystem?(.linux)
            case "hello windows": onSystem?(.windows)
            case "monitor pc": onPCTakesMonitor?()
            default: break
            }
        }
        if buffer.count > 4096 { buffer.removeAll() }
    }

    private func send(_ line: String) {
        guard isConnected, let c = connection else { return }
        c.send(content: Data((line + "\n").utf8), completion: .contentProcessed { _ in })
    }

    private func setConnected(_ connected: Bool) {
        guard connected != isConnected else { return }
        isConnected = connected
        onConnectedChange?(connected)
    }
}
