import AppKit
import IOKit
import IOKit.graphics
import IOKit.i2c

/// DDC/CI on a Mac with an Intel processor, where macOS itself lets an app talk to a monitor (IOI2CInterface.h). Blocking: call
/// off the main actor.
enum IntelDDC {
    /// Also false for an Intel build that runs on an Apple chip with Rosetta.
    static let isIntelMac: Bool = {
        var isAppleChip: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &isAppleChip, &size, nil, 0) != 0 || isAppleChip == 0
    }()

    struct Link: DDCLink {
        let display: CGDirectDisplayID

        /// Nil for a display without DDC, such as AirPlay.
        init?(display: CGDirectDisplayID) {
            self.display = display
            guard let framebuffer = framebuffer(of: display) else { return nil }
            IOObjectRelease(framebuffer)
        }

        func ask(_ control: DDCControl, isCancelled: () -> Bool) -> DDCMessage.Answer? {
            guard let framebuffer = framebuffer(of: display) else { return nil }
            defer { IOObjectRelease(framebuffer) }
            // Some monitors need longer than usual to answer, and an answer can get lost.
            for delay in [usualDelay(framebuffer), 40_000_000, 40_000_000] where !isCancelled() {
                let answer = transfer(framebuffer) {
                    send(DDCMessage.request(control), waitingForReply: delay, over: $0, $1).flatMap { DDCMessage.answer(in: $0, about: control) }
                }
                if let answer { return answer }
            }
            return nil
        }

        func change(_ control: DDCControl, to value: Int) {
            guard let framebuffer = framebuffer(of: display) else { return }
            defer { IOObjectRelease(framebuffer) }
            _ = transfer(framebuffer) { send(DDCMessage.change(control, to: value), waitingForReply: nil, over: $0, $1) }
        }
    }

    // MARK: Finding the monitor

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
        var reply = [UInt8](repeating: 0, count: delay == nil ? 0 : DDCMessage.answerLength)
        var r = IOI2CRequest()
        r.sendAddress = 0x6E
        r.sendTransactionType = IOOptionBits(kIOI2CSimpleTransactionType)
        r.replyTransactionType = IOOptionBits(kIOI2CNoTransactionType)
        if let delay {
            guard let type = replyType(interface) else { return nil }
            r.replyTransactionType = type
            r.replyAddress = 0x6F
            r.replySubAddress = DDCMessage.computer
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
