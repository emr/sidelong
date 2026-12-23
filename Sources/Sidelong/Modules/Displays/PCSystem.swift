import Foundation
import Network

/// Which operating system the PC is running. On a dual-boot PC the mouse has a channel for each, so this decides where the mouse goes when the monitor moves to the PC.
enum PCSystem: String {
    case windows, linux, off

    var name: String {
        switch self {
        case .windows: "Windows"
        case .linux: "Linux"
        case .off: "Off"
        }
    }

    /// The mouse's host for this system (0-based: channel 1 is host 0), from the user's setup.
    var mouseHost: Int? {
        switch self {
        case .windows: Self.host(channel: DisplaysSetup.current?.mouseWindowsChannel)
        case .linux: Self.host(channel: DisplaysSetup.current?.mouseLinuxChannel)
        case .off: nil
        }
    }

    private static func host(channel: Int?) -> Int? {
        channel.flatMap { (1...3).contains($0) ? $0 - 1 : nil }
    }

    /// The PC's address, from the user's setup. Both systems of a dual-boot PC are expected to share it.
    static let host = DisplaysSetup.current?.pcHost

    /// Tells the systems apart without anything installed on the PC: Linux answers ping with TTL 64, Windows
    /// with 128 (on the same network there are no hops to subtract). Windows' firewall often drops ping, so
    /// no answer falls back to its Remote Desktop port. Blocking, up to ~3 s: call off the main actor.
    static func detect() -> PCSystem {
        guard let host else { return .off }
        if let ttl = pingTTL(host) { return ttl > 64 ? .windows : .linux }
        return tcpOpen(host, port: 3389) ? .windows : .off
    }

    private static func pingTTL(_ host: String) -> Int? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/ping")
        p.arguments = ["-c", "1", "-t", "1", "-n", host]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, let text = String(data: data, encoding: .utf8),
              let range = text.range(of: #"ttl=(\d+)"#, options: .regularExpression) else { return nil }
        return Int(text[range].dropFirst(4))
    }

    private static func tcpOpen(_ host: String, port: UInt16, timeout: TimeInterval = 1.5) -> Bool {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let done = DispatchSemaphore(value: 0)
        let result = Locked(false)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: result.set(true); done.signal()
            case .failed, .waiting, .cancelled: done.signal()
            default: break
            }
        }
        connection.start(queue: DispatchQueue(label: "displays.pc.probe"))
        _ = done.wait(timeout: .now() + timeout)
        connection.cancel()
        return result.get()
    }

    private final class Locked<T>: @unchecked Sendable {
        private var value: T
        private let lock = NSLock()
        init(_ v: T) { value = v }
        func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
        func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    }
}
