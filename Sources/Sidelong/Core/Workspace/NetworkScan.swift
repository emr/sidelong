import Darwin
import Foundation
import Network

/// A computer on the local network that could join the workspace.
struct FoundComputer: Identifiable, Equatable, Sendable {
    let address: String
    var name: String?
    /// "linux" or "windows"; nil when it can't be told.
    var os: String?
    var id: String { address }
}

/// Looks for computers on the local network, while the user sets up the workspace: it tries the ports on which computers
/// share files, screens and shells. A computer whose firewall closes them all isn't found, so the setup can also do without.
/// macOS asks the user for permission the first time.
enum NetworkScan {
    /// Remote Desktop and Windows' own services only run on Windows; SSH mostly on Linux and Macs.
    private static let windowsPorts: [UInt16] = [3389, 135], otherPorts: [UInt16] = [22, 445]

    /// Calls `found` for each one, for some seconds.
    static func run(found: @escaping @Sendable (FoundComputer) -> Void) async {
        let addresses = neighbours()
        await withTaskGroup(of: Void.self) { group in
            var left = addresses[...]
            // A few at a time: routers don't like hundreds of connections at once.
            for _ in 0..<32 { if let a = left.popFirst() { group.addTask { await look(at: a, found) } } }
            while await group.next() != nil {
                guard !Task.isCancelled else { return group.cancelAll() }
                if let a = left.popFirst() { group.addTask { await look(at: a, found) } }
            }
        }
    }

    private static func look(at address: String, _ found: @Sendable (FoundComputer) -> Void) async {
        var open: Set<UInt16> = []
        await withTaskGroup(of: UInt16?.self) { group in
            for port in windowsPorts + otherPorts { group.addTask { await isOpen(address, port) ? port : nil } }
            for await port in group { if let port { open.insert(port) } }
        }
        guard !open.isEmpty else { return }
        let name = name(of: address)
        // A Mac or a storage box answers here too: SSH greets with its system's name on most Linux systems.
        var os = open.isDisjoint(with: windowsPorts) ? nil : "windows"
        if os == nil, open.contains(22), let greeting = await greeting(address) {
            guard !greeting.localizedCaseInsensitiveContains("windows") else {
                return found(FoundComputer(address: address, name: name, os: "windows"))
            }
            if ["ubuntu", "debian", "raspbian"].contains(where: greeting.localizedCaseInsensitiveContains) { os = "linux" }
        }
        found(FoundComputer(address: address, name: name, os: os))
    }

    /// The other addresses of this Mac's networks: at most the 254 around its own, also in a larger network.
    static func neighbours() -> [String] {
        let own = Set(interfaces())
        var seen = own
        return own.sorted().flatMap { a in (1...254).map { a & 0xFFFF_FF00 | $0 } }.filter { seen.insert($0).inserted }.map(text)
    }

    /// This Mac's own addresses on Wi-Fi and Ethernet.
    private static func interfaces() -> [UInt32] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        return sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap { $0?.pointee }.compactMap { i in
            let flags = Int32(bitPattern: i.ifa_flags)
            guard let a = i.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  flags & IFF_BROADCAST != 0, String(cString: i.ifa_name).hasPrefix("en") else { return nil }
            let address = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            return address >> 16 == 0xA9FE ? nil : address     // no network, only an address it gave itself
        }
    }

    /// This Mac's address in the network of another computer, or in any.
    static func ownAddress(near other: String? = nil) -> String? {
        let all = interfaces().map(text)
        let network = other?.split(separator: ".").dropLast().joined(separator: ".")
        return all.first { $0.split(separator: ".").dropLast().joined(separator: ".") == network } ?? all.first
    }

    private static func text(_ a: UInt32) -> String { "\(a >> 24).\(a >> 16 & 255).\(a >> 8 & 255).\(a & 255)" }

    /// The name the network knows it by, e.g. from the router or Bonjour.
    private static func name(of address: String) -> String? {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, address, &a.sin_addr) == 1 else { return nil }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let ok = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &name, socklen_t(name.count), nil, 0, NI_NAMEREQD)
            }
        }
        return ok == 0 ? String(cString: name).split(separator: ".").first.map(String.init) : nil
    }

    private static func isOpen(_ address: String, _ port: UInt16) async -> Bool {
        await connect(address, port, timeout: 1) { _, done in done(true) } ?? false
    }

    private static func greeting(_ address: String) async -> String? {
        await connect(address, 22, timeout: 2) { connection, done in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 255) { data, _, _, _ in
                done(data.map { String(decoding: $0, as: UTF8.self) } ?? "")
            }
        }
    }

    /// Runs `ready` once connected; nil when that fails or takes too long.
    private static func connect<T: Sendable>(_ address: String, _ port: UInt16, timeout: TimeInterval,
                                             _ ready: @escaping @Sendable (NWConnection, @escaping @Sendable (T?) -> Void) -> Void) async -> T? {
        let connection = NWConnection(host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let queue = DispatchQueue(label: "workspace.scan")
        defer { connection.cancel() }
        return await withCheckedContinuation { continuation in
            let once = Once(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: ready(connection) { once.finish($0) }
                // "Waiting" also while macOS asks the user for permission, so only the time limit ends that.
                case .failed, .cancelled: once.finish(nil)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { once.finish(nil) }
        }
    }

    /// Only the first answer counts.
    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T?, Never>?
        init(_ c: CheckedContinuation<T?, Never>) { continuation = c }
        func finish(_ value: T?) {
            let c = lock.withLock { () -> CheckedContinuation<T?, Never>? in defer { continuation = nil }; return continuation }
            c?.resume(returning: value)
        }
    }
}
