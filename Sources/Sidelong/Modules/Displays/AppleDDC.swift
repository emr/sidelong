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
        /// Sends a message, the sender first. True only says that macOS took it.
        private let write: ([UInt8]) -> Bool
        /// The answer to the last question. Nil when nothing came through.
        private let read: () -> [UInt8]?
        /// One message at a time: an answer must not mix with another message.
        private let bus = NSLock()
        private let changesWaiting = LockedValue(0)
        private var isFreeAt = Date.distantPast
        /// The way of asking that this monitor answered last, and whether it answered the last question at all.
        private var manner = 0, isAnswering = false
        /// Whether messages get lost on the way: some adapters to HDMI swallow the first one or two after a pause or an answer,
        /// and macOS calls them sent all the same. Nil until a question has told. Once it's true, it stays.
        private var losesMessages: Bool?
        private let failed = LockedValue(false)

        init(edid: [UInt8]?, write: @escaping ([UInt8]) -> Bool, read: @escaping () -> [UInt8]?) {
            (self.edid, self.write, self.read) = (edid, write, read)
        }

        fileprivate convenience init?(_ entry: io_registry_entry_t) {
            guard let calls, let service = calls.create(kCFAllocatorDefault, entry)?.takeRetainedValue() else { return nil }
            var parent: io_registry_entry_t = 0
            IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            defer { if parent != 0 { IOObjectRelease(parent) } }
            // The address at the other end of the cable: 0x37, except for the chip that makes HDMI in some Macs.
            let address: UInt32 = property(parent, "EPICProviderClass") as? String == "AppleDCPMCDP29XX" ? 0xB7 : 0x37
            var edid = [UInt8](repeating: 0, count: 128)
            let hasRead = calls.read(service, 0x50, 0, &edid, 128) == kIOReturnSuccess
            self.init(edid: hasRead && MonitorIdentity(edid: edid) != nil ? edid : nil) { message in
                var body = Array(message.dropFirst())       // macOS puts the sender before it
                return calls.write(service, address, UInt32(message[0]), &body, UInt32(body.count)) == kIOReturnSuccess
            } read: {
                var reply = [UInt8](repeating: 0, count: DDCMessage.answerLength)
                return calls.read(service, address, UInt32(DDCMessage.computer), &reply, UInt32(reply.count)) == kIOReturnSuccess ? reply : nil
            }
        }

        /// Nothing goes through any more: the monitor was unplugged, or macOS made another port for it.
        var isDead: Bool { failed.withLock { $0 } }

        /// Some monitors need longer than usual to answer, and some take only a request whose checksum leaves the sender out.
        private static let manners: [(wait: TimeInterval, leavesSenderOut: Bool)] = [(0.05, false), (0.05, true), (0.15, false), (0.15, true)]

        func ask(_ control: DDCControl, isCancelled: () -> Bool) -> DDCMessage.Answer? {
            bus.withLock {
                var gotThrough = false
                defer { failed.withLock { $0 = !gotThrough } }
                // The way it answered last comes twice, before the others. Behind some adapters it leaves out several answers in a row,
                // though, so if it just answered that way, there's no use in others.
                let ways = [manner] + Self.manners.indices.map { isAnswering ? manner : (manner + $0) % Self.manners.count }
                isAnswering = false
                for (i, n) in ways.enumerated() {
                    if i > 0, isCancelled() || changesWaiting.withLock({ $0 > 0 }) { gotThrough = true; break }
                    let how = Self.manners[n]
                    var request = DDCMessage.request(control)
                    if how.leavesSenderOut { request[request.count - 1] ^= DDCMessage.computer }
                    // Most hear the first question. One that only answers a repeated one loses messages.
                    let isSingle = i == 0 && losesMessages != true
                    guard send(request, pauses: isSingle ? [0.05] : [0.05, 0.01]) else { continue }
                    Thread.sleep(forTimeInterval: how.wait)
                    let reply = read()
                    isFreeAt = Date()
                    guard let reply else { continue }
                    gotThrough = true
                    if let answer = DDCMessage.answer(in: reply, about: control) {
                        (manner, isAnswering) = (n, true)
                        if isSingle { losesMessages = false } else if i > 0, n == ways[0] { losesMessages = true }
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
                // Twice, because some monitors miss the first. Where more gets lost, two in quick succession hardly ever arrive, but
                // three with a pause do.
                let hasSent = send(DDCMessage.change(control, to: value), pauses: losesMessages == false ? [0.05, 0.01] : [0.05, 0.05, 0.05])
                failed.withLock { $0 = !hasSent }
            }
        }

        /// Sends a message once after each pause, which is how long the monitor gets after the message before. False when none went out.
        private func send(_ message: [UInt8], pauses: [TimeInterval]) -> Bool {
            pauses.map { pause in
                let wait = isFreeAt.timeIntervalSinceNow + pause
                if wait > 0 { Thread.sleep(forTimeInterval: min(wait, pause)) }
                defer { isFreeAt = Date() }
                return write(message)
            }
            .contains(true)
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
        /// `changes` when this was found.
        var change = 0
    }
    /// Held while it looks, which takes as long as the monitors do. So never on the main thread.
    private static let found = LockedValue(Found())
    private static let changes = LockedValue(0)

    /// Screens were connected, disconnected or rearranged.
    static func forget() { changes.withLock { $0 += 1 } }

    /// Nil when macOS has no port to it: a screen on a DisplayLink dock, on AirPlay, or one that isn't connected. `loosely`: only a part
    /// of its name may be known.
    static func port(to monitor: String, among screens: [DDC.Screen], loosely: Bool) -> Port? {
        found.withLock { found -> Port? in
            let change = changes.withLock { $0 }
            if found.change != change { (found.ports, found.free, found.at, found.change) = ([:], [], .distantPast, change) }
            func look() -> Port? {
                if let screen = DDC.find(monitor, in: screens) { return found.ports[screen.key] }
                func free(_ isIt: (Port) -> Bool) -> Port? {
                    let all = found.free.filter(isIt)
                    return all.count == 1 ? all[0] : nil
                }
                func name(_ p: Port) -> String { p.edid.flatMap(MonitorIdentity.init)?.name ?? "" }
                if let port = found.edids[monitor].map({ edid in free { $0.edid == edid } }) ?? free({ name($0) == monitor }) { return port }
                guard loosely else { return nil }
                return DDC.findLoosely(monitor, in: screens).map { found.ports[$0.key] } ?? free { DDC.isLoosely(monitor, name($0)) }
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
                func isTwin(_ other: DDC.Screen) -> Bool { other.key != s.key && isSame(other.identity, s.identity) }
                guard let i = Self.port(to: s.identity, at: s.location, in: nodes, except: taken, hasTwin: screens.contains(where: isTwin)),
                      let port = entries[i].port else { continue }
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

    /// Which port leads to a screen. `location`: the path of what draws it. `hasTwin`: another screen says the same about itself. Rather
    /// none than the wrong one.
    static func port(to screen: MonitorIdentity, at location: String, in nodes: [Node], except taken: Set<Int> = [], hasTwin: Bool = false) -> Int? {
        var known: [Int] = [], unread: [Int] = []
        for case (let i, .port(_, let identity)) in nodes.enumerated() where !taken.contains(i) {
            guard let identity else { unread.append(i); continue }
            if isSame(identity, screen) { known.append(i) }
        }
        func number(of port: Int) -> Int? { if case .port(let path, _) = nodes[port] { Self.number(after: "/dcpext", in: path) } else { nil } }
        // "…/dispext1@…" draws what goes through "…/dcpext1@…". Where they have no number, a port comes after its screen.
        let n = Self.number(after: "/dispext", in: location)
        // A twin's port may be the only one that could be read. The twin may be no screen of this Mac now.
        let isTwins = screen.serial == 0 && known.count == 1 && n != nil && number(of: known[0]) != n && unread.contains { number(of: $0) == n }
        if !hasTwin, !isTwins, known.count == 1 { return known[0] }
        let possible = known.isEmpty ? unread : hasTwin || isTwins ? (known + unread).sorted() : known
        guard let at = nodes.firstIndex(of: .screen(path: location)) else { return nil }
        if n != nil {
            let same = possible.filter { number(of: $0) == n }
            if same.count == 1 { return same[0] }
        }
        return possible.first { $0 > at && (n == nil || number(of: $0) == nil) }
    }

    private static func isSame(_ a: MonitorIdentity, _ b: MonitorIdentity) -> Bool { (a.maker, a.product, a.serial) == (b.maker, b.product, b.serial) }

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
        var entries: [io_registry_entry_t] = []
        // It ends early when the registry changes meanwhile, as it does while a monitor is plugged in.
        for _ in 0..<3 {
            entries.forEach { IOObjectRelease($0) }
            entries = []
            IOIteratorReset(all)
            while case let entry = IOIteratorNext(all), entry != 0 {
                if isPort(entry) || IOObjectConformsTo(entry, "IOMobileFramebuffer") != 0 { entries.append(entry) } else { IOObjectRelease(entry) }
            }
            if IOIteratorIsValid(all) != 0 { break }
        }
        defer { entries.forEach { IOObjectRelease($0) } }
        return entries.compactMap { entry -> (Node, Port?)? in
            guard let path = IORegistryEntryCopyPath(entry, kIOServicePlane)?.takeRetainedValue() as String? else { return nil }
            guard isPort(entry) else { return (.screen(path: path), nil) }
            guard property(entry, "Location") as? String == "External", let port = Port(entry) else { return nil }
            return (.port(path: path, port.edid.flatMap(MonitorIdentity.init)), port)
        }
    }

    private static func isPort(_ entry: io_registry_entry_t) -> Bool { IOObjectConformsTo(entry, "DCPAVServiceProxy") != 0 }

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
