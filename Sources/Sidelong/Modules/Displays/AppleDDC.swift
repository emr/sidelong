import Foundation
import CoreGraphics
import IOKit

/// DDC/CI on a Mac with an Apple chip, through macOS's private IOAVService. Nothing has to be installed for it. Blocking:
/// call off the main actor.
///
/// macOS has a port for each cable, but doesn't say which screen is behind it. The monitor's own description (EDID), read over
/// the same port, does. For two of one model without serial numbers, the port's place in the I/O registry has to.
enum AppleDDC {
    /// A cable to a monitor.
    final class Port: DDCLink, @unchecked Sendable {
        /// What the monitor says about itself, in its own format. Nil when it couldn't be read.
        let edid: [UInt8]?
        private let service: CFTypeRef
        /// The address at the other end of the cable: 0x37, except for the chip that makes HDMI in some Macs.
        private let address: UInt32
        /// One message at a time: an answer must not mix with another message.
        private let bus = NSLock()
        private let changesWaiting = LockedValue(0)
        private var isFreeAt = Date.distantPast
        /// The way of asking that this monitor answered last.
        private var manner = 0
        private let failed = LockedValue(false)

        fileprivate init?(_ entry: io_registry_entry_t) {
            guard let service = calls?.create(kCFAllocatorDefault, entry)?.takeRetainedValue() else { return nil }
            self.service = service
            var parent: io_registry_entry_t = 0
            IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            defer { if parent != 0 { IOObjectRelease(parent) } }
            address = property(parent, "EPICProviderClass") as? String == "AppleDCPMCDP29XX" ? 0xB7 : 0x37
            var edid = [UInt8](repeating: 0, count: 128)
            let hasRead = calls?.read(service, 0x50, 0, &edid, 128) == kIOReturnSuccess
            self.edid = hasRead && MonitorIdentity(edid: edid) != nil ? edid : nil
        }

        /// Nothing goes through any more: the monitor was unplugged, or macOS made another port for it.
        var isDead: Bool { failed.withLock { $0 } }

        /// Some monitors need longer than usual to answer, and some take only a request whose checksum leaves the sender out.
        private static let manners: [(wait: TimeInterval, leavesSenderOut: Bool)] = [(0.05, false), (0.05, true), (0.15, false), (0.15, true)]

        func ask(_ control: DDCControl, isCancelled: () -> Bool) -> DDCMessage.Answer? {
            bus.withLock {
                var gotThrough = false
                defer { failed.withLock { $0 = !gotThrough } }
                for i in Self.manners.indices {
                    if i > 0, isCancelled() || changesWaiting.withLock({ $0 > 0 }) { gotThrough = true; break }
                    let n = (manner + i) % Self.manners.count, how = Self.manners[n]
                    var request = DDCMessage.request(control)
                    if how.leavesSenderOut { request[request.count - 1] ^= DDCMessage.computer }
                    guard send(request, pause: 0.05) else { continue }
                    Thread.sleep(forTimeInterval: how.wait)
                    var reply = [UInt8](repeating: 0, count: DDCMessage.answerLength)
                    guard calls?.read(service, address, UInt32(DDCMessage.computer), &reply, UInt32(reply.count)) == kIOReturnSuccess else { continue }
                    gotThrough = true
                    if let answer = DDCMessage.answer(in: reply, about: control) {
                        manner = n
                        return answer
                    }
                }
                return nil
            }
        }

        func change(_ control: DDCControl, to value: Int) {
            changesWaiting.withLock { $0 += 1 }
            bus.withLock {
                changesWaiting.withLock { $0 -= 1 }
                let message = DDCMessage.change(control, to: value)
                // Twice, because some monitors miss the first.
                let sent = [send(message, pause: 0.05), send(message, pause: 0.01)]
                failed.withLock { $0 = !sent.contains(true) }
            }
        }

        /// `pause`: how long the monitor needs after the message before.
        private func send(_ message: [UInt8], pause: TimeInterval) -> Bool {
            let wait = isFreeAt.timeIntervalSinceNow + pause
            if wait > 0 { Thread.sleep(forTimeInterval: min(wait, pause)) }
            defer { isFreeAt = Date() }
            var body = Array(message.dropFirst())       // macOS puts the sender before it
            return calls?.write(service, address, UInt32(message[0]), &body, UInt32(body.count)) == kIOReturnSuccess
        }
    }

    // MARK: Finding the port

    private struct Found {
        var screens: [DDC.Screen] = []
        var ports: [String: Port] = [:]
        /// Ports without a screen: the monitor shows another computer now, and macOS let go of it.
        var free: [Port] = []
        var at = Date.distantPast
        /// What was behind each screen's port so far, to know the monitor again when it's no screen any more.
        var edids: [String: [UInt8]] = [:]
    }
    private static let found = LockedValue(Found())

    /// Screens were connected, disconnected or rearranged.
    static func forget() { found.withLock { ($0.ports, $0.free, $0.at) = ([:], [], .distantPast) } }

    /// Nil when macOS has no port to it: a screen on a DisplayLink dock, on AirPlay, or one that isn't connected.
    static func port(to monitor: String, among screens: [DDC.Screen]) -> Port? {
        found.withLock { found -> Port? in
            func look() -> Port? {
                if let screen = DDC.find(monitor, in: screens) { return found.ports[screen.key] }
                let edid = found.edids[monitor]
                let same = found.free.filter { p in edid.map { $0 == p.edid } ?? (p.edid.flatMap(MonitorIdentity.init)?.name == monitor) }
                return same.count == 1 ? same[0] : nil
            }
            let port = found.screens == screens ? look() : nil
            if let port, !port.isDead { return port }
            // Looking takes a while, and a monitor that isn't there is asked for again and again.
            guard found.screens != screens || found.at.timeIntervalSinceNow < -5 else { return port }
            (found.screens, found.at) = (screens, Date())
            let entries = registry()
            let nodes = entries.map(\.node)
            var taken: Set<Int> = []
            found.ports = [:]
            for s in screens {
                guard let i = Self.port(to: s.identity, at: s.location, in: nodes, except: taken), let port = entries[i].port else { continue }
                taken.insert(i)
                found.ports[s.key] = port
                if let edid = port.edid { found.edids[s.key] = edid }
            }
            found.free = entries.indices.filter { !taken.contains($0) }.compactMap { entries[$0].port }
            return look()
        }
    }

    /// Something in the I/O registry, in the registry's order.
    enum Node: Equatable {
        /// What draws a screen.
        case screen(path: String)
        /// A cable, with what the monitor there says about itself.
        case port(path: String, MonitorIdentity?)
    }

    /// Which port leads to a screen. `location`: the path of what draws it. Rather none than the wrong one.
    static func port(to screen: MonitorIdentity, at location: String, in nodes: [Node], except taken: Set<Int> = []) -> Int? {
        var known: [Int] = [], possible: [Int] = []
        for case (let i, .port(_, let identity)) in nodes.enumerated() where !taken.contains(i) {
            guard let identity else { possible.append(i); continue }
            if (identity.maker, identity.product, identity.serial) == (screen.maker, screen.product, screen.serial) { known.append(i) }
        }
        if known.count == 1 { return known[0] }
        possible = known.isEmpty ? possible : known
        guard let at = nodes.firstIndex(of: .screen(path: location)) else { return nil }
        // "…/dispext1@…" draws what goes through "…/dcpext1@…". Where they have no number, a port comes after its screen.
        if let n = number(after: "/dispext", in: location) {
            let same = possible.filter { if case .port(let path, _) = nodes[$0] { number(after: "/dcpext", in: path) == n } else { false } }
            if same.count == 1 { return same[0] }
        }
        return possible.first { $0 > at }
    }

    private static func number(after prefix: String, in path: String) -> Int? {
        path.range(of: prefix).flatMap { Int(path[$0.upperBound...].prefix { $0.isNumber }) }
    }

    private static func registry() -> [(node: Node, port: Port?)] {
        guard calls != nil else { return [] }
        var all: io_iterator_t = 0
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        guard IORegistryEntryCreateIterator(root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &all) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(all) }
        var nodes: [(Node, Port?)] = []
        while case let entry = IOIteratorNext(all), entry != 0 {
            defer { IOObjectRelease(entry) }
            let isPort = IOObjectConformsTo(entry, "DCPAVServiceProxy") != 0
            guard isPort || IOObjectConformsTo(entry, "IOMobileFramebuffer") != 0,
                  let path = IORegistryEntryCopyPath(entry, kIOServicePlane)?.takeRetainedValue() as String? else { continue }
            if !isPort { nodes.append((.screen(path: path), nil)); continue }
            guard property(entry, "Location") as? String == "External", let port = Port(entry) else { continue }
            nodes.append((.port(path: path, port.edid.flatMap(MonitorIdentity.init)), port))
        }
        return nodes
    }

    private static func property(_ entry: io_registry_entry_t, _ name: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    // MARK: macOS's private calls

    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    /// The service, the address there, for a write who sends it, the bytes and how many.
    private typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias Describe = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?

    private static let coreDisplay = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_NOW)
    private static func call<T>(_ name: String, as type: T.Type) -> T? { dlsym(coreDisplay, name).map { unsafeBitCast($0, to: type) } }

    /// Looked up at run time. If one is ever missing, monitors just have no sliders.
    private static let calls: (create: Create, read: Transfer, write: Transfer)? = {
        guard let create = call("IOAVServiceCreateWithService", as: Create.self), let read = call("IOAVServiceReadI2C", as: Transfer.self),
              let write = call("IOAVServiceWriteI2C", as: Transfer.self) else { return nil }
        return (create, read, write)
    }()
    private static let describe = call("CoreDisplay_DisplayCreateInfoDictionary", as: Describe.self)

    /// The path in the I/O registry of what draws a screen. Nil for one that isn't connected with a cable of this Mac, and for
    /// the stand-ins that macOS lists while the displays sleep or another account is in front.
    static func location(of display: CGDirectDisplayID) -> String? {
        (describe?(display)?.takeRetainedValue() as NSDictionary?)?["IODisplayLocation"] as? String
    }
}
