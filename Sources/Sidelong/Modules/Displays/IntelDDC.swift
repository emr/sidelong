import AppKit
import IOKit
import IOKit.graphics
import IOKit.i2c

/// DDC/CI on a Mac with an Intel processor. m1ddc only works on Apple chips, but there macOS itself lets an app talk to
/// a monitor (IOI2CInterface.h), so nothing has to be installed. `DDC` uses it for the same names and controls.
/// Blocking: call off the main actor.
enum IntelDDC {
    /// Also false for an Intel build that runs on an Apple chip with Rosetta.
    static let isIntelMac: Bool = {
        var isAppleChip: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &isAppleChip, &size, nil, 0) != 0 || isAppleChip == 0
    }()

    /// Nil without a valid answer. `isCancelled`: a switch is waiting to get through.
    static func read(_ name: String, _ control: String, isCancelled: () -> Bool) throws -> Int? {
        guard let code = codes[control] else { return nil }
        let display = try display(name)
        guard let framebuffer = framebuffer(of: display) else { throw DDC.Failure.displayNotFound(name) }
        defer { IOObjectRelease(framebuffer) }
        // Some monitors need longer than usual to answer.
        for delay in [usualDelay(framebuffer), 40_000_000] where !isCancelled() {
            let answer = transfer(framebuffer) { send(request(code), waitingForReply: delay, over: $0, $1).flatMap { value(in: $0, of: code) } }
            if let answer { return answer }
        }
        return nil
    }

    static func write(_ name: String, _ control: String, _ value: Int) throws {
        guard let code = codes[control] else { return }
        let display = try display(name)
        guard let framebuffer = framebuffer(of: display) else { throw DDC.Failure.displayNotFound(name) }
        defer { IOObjectRelease(framebuffer) }
        _ = transfer(framebuffer) { send(change(code, to: value), waitingForReply: nil, over: $0, $1) }
    }

    // MARK: Messages

    /// By m1ddc's names for them. The last one is LG's own.
    private static let codes: [String: UInt8] = ["luminance": 0x10, "contrast": 0x12, "input": 0x60, "input-alt": 0xF4]

    static func request(_ code: UInt8) -> [UInt8] { message(from: 0x51, [0x01, code]) }

    /// LG monitors only take their own command from another sender. The agent sends the same (agent/internal/monitor/ddc.go).
    static func change(_ code: UInt8, to value: Int) -> [UInt8] {
        message(from: code == 0xF4 ? 0x50 : 0x51, [0x03, code, UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }

    private static func message(from sender: UInt8, _ payload: [UInt8]) -> [UInt8] {
        let m = [sender, 0x80 | UInt8(payload.count)] + payload
        return m + [m.reduce(0x6E, ^)]
    }

    /// The value in a monitor's answer; nil if it's garbled, about something else, or says the monitor doesn't have the control.
    static func value(in reply: [UInt8], of code: UInt8) -> Int? {
        // Some LG monitors put the sender where the length (0x88) belongs, but count the length in the checksum.
        guard reply.count >= 11, reply[0] == 0x6E, reply[1] == 0x88 || reply[1] == 0x51, reply[2] == 0x02, reply[3] == 0,
              reply[4] == code, reply[2..<10].reduce(0x50 ^ 0x6E ^ 0x88, ^) == reply[10] else { return nil }
        return Int(reply[8]) << 8 | Int(reply[9])
    }

    // MARK: Finding the monitor

    /// By name until the screens change, because finding one waits for the main thread.
    private static let known = LockedValue<[String: CGDirectDisplayID]>([:])
    static func forgetDisplays() { known.withLock { $0.removeAll() } }

    private static func display(_ name: String) throws -> CGDirectDisplayID {
        if let id = known.withLock({ $0[name] }) { return id }
        // NSScreen is for the main thread. So is forgetting, so what's remembered here is never from before a change.
        guard let id = Thread.isMainThread ? look(for: name) : DispatchQueue.main.sync(execute: { look(for: name) })
        else { throw DDC.Failure.displayNotFound(name) }
        return id
    }

    private static func look(for name: String) -> CGDirectDisplayID? {
        let screens = ScreenInfo.all().filter { !$0.isBuiltIn }.map { s in
            (s.id, s.name, CGDisplayCreateUUIDFromDisplayID(s.id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String })
        }
        guard let id = find(name, in: screens) else { return nil }
        known.withLock { $0[name] = id }
        return id
    }

    /// `name` is a display's name or UUID. macOS numbers two of the same model: "DELL U2723QE (1)".
    static func find(_ name: String, in displays: [(id: CGDirectDisplayID, name: String, uuid: String?)]) -> CGDirectDisplayID? {
        (displays.first { $0.uuid?.caseInsensitiveCompare(name) == .orderedSame || $0.name == name }
            ?? displays.first { $0.name.hasPrefix(name + " (") })?.id
    }

    private typealias ServiceForDisplay = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<io_service_t>) -> Void
    /// Private, so it's looked up at run time. It's the only way to tell two monitors of one model without serial numbers apart.
    private static let serviceForDisplay = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSServiceForDisplayNumber")   // RTLD_DEFAULT
        .map { unsafeBitCast($0, to: ServiceForDisplay.self) }

    /// The graphics card's side of a display, to be released by the caller. Nil for one without DDC, such as AirPlay.
    private static func framebuffer(of display: CGDirectDisplayID) -> io_service_t? {
        var service: io_service_t = 0
        serviceForDisplay?(display, &service)
        if service != 0 {
            // It belongs to macOS, so releasing it takes a reference of our own.
            IOObjectRetain(service)
            if hasBus(service) { return service }
            IOObjectRelease(service)
        }
        var all: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOFramebuffer"), &all) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(all) }
        var found: [io_service_t] = []
        while case let f = IOIteratorNext(all), f != 0 {
            if hasBus(f), shows(f, display) { found.append(f) } else { IOObjectRelease(f) }
        }
        // Two that look the same: better none than the wrong one.
        guard found.count == 1 else {
            found.forEach { IOObjectRelease($0) }
            return nil
        }
        return found[0]
    }

    private static func hasBus(_ framebuffer: io_service_t) -> Bool {
        var count: IOItemCount = 0
        return IOFBGetI2CInterfaceCount(framebuffer, &count) == KERN_SUCCESS && count > 0
    }

    private static func shows(_ framebuffer: io_service_t, _ display: CGDirectDisplayID) -> Bool {
        let info = IODisplayCreateInfoDictionary(framebuffer, IOOptionBits(kIODisplayOnlyPreferredName)).takeRetainedValue() as NSDictionary
        func number(_ key: String) -> UInt32 { (info[key] as? NSNumber)?.uint32Value ?? 0 }
        return number(kDisplayVendorID) == CGDisplayVendorNumber(display) && number(kDisplayProductID) == CGDisplayModelNumber(display)
            && number(kDisplaySerialNumber) == CGDisplaySerialNumber(display)
    }

    // MARK: Talking to it

    /// One message at a time: an answer must not mix with another message.
    private static let busy = NSLock()

    /// Tries the connections of a framebuffer until `body` gets a result over one.
    private static func transfer<T>(_ framebuffer: io_service_t, _ body: (io_service_t, IOI2CConnectRef) -> T?) -> T? {
        busy.lock()
        defer { busy.unlock() }
        var count: IOItemCount = 0
        guard IOFBGetI2CInterfaceCount(framebuffer, &count) == KERN_SUCCESS else { return nil }
        for bus in 0..<count {
            var interface: io_service_t = 0
            guard IOFBCopyI2CInterfaceForBus(framebuffer, IOOptionBits(bus), &interface) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(interface) }
            var connection: IOI2CConnectRef?
            guard IOI2CInterfaceOpen(interface, 0, &connection) == KERN_SUCCESS, let connection else { continue }
            defer { IOI2CInterfaceClose(connection, 0) }
            let result = body(interface, connection)
            // The time a monitor needs before the next message.
            Thread.sleep(forTimeInterval: 0.05)
            if let result { return result }
        }
        return nil
    }

    /// Sends a message, and returns the monitor's answer (empty if none is asked for); nil if it failed.
    private static func send(_ message: [UInt8], waitingForReply delay: UInt64?, over interface: io_service_t, _ connection: IOI2CConnectRef) -> [UInt8]? {
        var message = message
        var reply = [UInt8](repeating: 0, count: delay == nil ? 0 : 11)
        var r = IOI2CRequest()
        r.sendAddress = 0x6E
        r.sendTransactionType = IOOptionBits(kIOI2CSimpleTransactionType)
        r.replyTransactionType = IOOptionBits(kIOI2CNoTransactionType)
        if let delay {
            guard let type = replyType(interface) else { return nil }
            r.replyTransactionType = type
            r.replyAddress = 0x6F
            r.replySubAddress = 0x51
            r.minReplyDelay = delay
        }
        let ok = message.withUnsafeMutableBytes { out in
            reply.withUnsafeMutableBytes { back in
                r.sendBuffer = vm_address_t(bitPattern: out.baseAddress)
                r.sendBytes = UInt32(out.count)
                if delay != nil {
                    r.replyBuffer = vm_address_t(bitPattern: back.baseAddress)
                    r.replyBytes = UInt32(back.count)
                }
                return IOI2CSendRequest(connection, 0, &r) == KERN_SUCCESS && r.result == KERN_SUCCESS
            }
        }
        return ok ? reply : nil
    }

    /// How this graphics driver can take an answer. Asking for a way it doesn't know can freeze the Mac, so nil when it doesn't say.
    private static func replyType(_ interface: io_service_t) -> IOOptionBits? {
        let types = IORegistryEntryCreateCFProperty(interface, kIOI2CTransactionTypesKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber
        return types.flatMap { replyType(supported: $0.uint64Value) }
    }

    static func replyType(supported types: UInt64) -> IOOptionBits? {
        [kIOI2CDDCciReplyTransactionType, kIOI2CSimpleTransactionType].first { types & (1 << UInt64($0)) != 0 }.map { IOOptionBits($0) }
    }

    /// In nanoseconds. AMD's drivers don't wait for the monitor themselves (known from ddcctl).
    private static func usualDelay(_ framebuffer: io_service_t) -> UInt64 {
        let path = IORegistryEntryCopyPath(framebuffer, kIOServicePlane)?.takeRetainedValue() as String? ?? ""
        return path.localizedCaseInsensitiveContains("/AMD") ? 30_000_000 : 10
    }
}
