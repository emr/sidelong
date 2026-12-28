import Foundation
import IOKit.hid

/// The keyboards and mice on a Logitech receiver (Bolt, Unifying or Lightspeed) that's plugged into this Mac. The
/// receiver tells when one comes or goes, over a part of its own that's neither keyboard nor mouse, so macOS asks for no permission.
///
/// A thread of its own keeps it open and waits for what it says.
final class LogiReceiver: @unchecked Sendable {
    /// Its devices, each time that changes. Nil while it can't tell.
    private let changed: @MainActor ([InputDevice]?) -> Void
    /// It can't be opened, because macOS doesn't allow it.
    private let refused: @MainActor () -> Void
    private let service: io_service_t
    /// Where it's plugged in, to tell its devices apart that have no number of their own.
    private let place: String

    private struct Shared {
        var loop: CFRunLoop?
        var isOver = false
        /// What to do once the thread isn't busy.
        var jobs: [() -> Void] = []
    }
    private let shared = LockedValue(Shared())
    private var isOver: Bool { shared.withLock { $0.isOver } }

    // Only for the thread.
    private var askedAt = Date.distantPast
    private var receiver: HIDPP.Receiver?
    private var numbers: [String: UInt8] = [:]

    /// Whether this is the part of a receiver that can tell. Some small receivers have it in one with their mouse. Nothing on those has
    /// Easy-Switch, and macOS would ask for a permission.
    static func canTell(_ device: IOHIDDevice) -> Bool {
        let usages = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]] ?? []
        return !usages.isEmpty && usages.allSatisfy { ($0[kIOHIDDeviceUsagePageKey] ?? 0) >= 0xFF00 } && HIDChannel.speaksHIDPP(device)
    }

    /// Nil if it's gone already. The closures are called on the main actor.
    init?(_ device: IOHIDDevice, changed: @escaping @MainActor ([InputDevice]?) -> Void, refused: @escaping @MainActor () -> Void) {
        service = IOHIDDeviceGetService(device)
        guard service != 0, IOObjectRetain(service) == KERN_SUCCESS else { return nil }
        (self.changed, self.refused) = (changed, refused)
        place = String(IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? Int ?? 0, radix: 16)
        let thread = Thread { self.run() }
        thread.name = "workspace.receiver"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    deinit { IOObjectRelease(service) }

    /// It was unplugged, or nobody wants to know any more.
    func stop() {
        shared.withLock { $0.isOver = true }
        perform {}
    }

    /// The Mac slept, so the receiver may have been without power.
    func wokeUp() { perform { self.askedAt = .distantPast } }

    /// Sends a device to another of its computers.
    func send(_ id: String, to host: Int, done: @escaping @MainActor (Error?) -> Void) {
        perform {
            var failure: Error?
            do {
                guard let receiver = self.receiver, let number = self.numbers[id] else { throw HIDPP.Failure.gone }
                try receiver.send(number, to: host)
            } catch { failure = error }
            let result = failure
            DispatchQueue.main.async { MainActor.assumeIsolated { done(result) } }
        }
    }

    private func perform(_ job: @escaping () -> Void) {
        shared.withLock { shared in
            shared.jobs.append(job)
            guard let loop = shared.loop else { return }
            // Ends the wait for what the receiver says.
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(loop) }
            CFRunLoopWakeUp(loop)
        }
    }

    private func runJobs() {
        while let job = shared.withLock({ $0.jobs.isEmpty ? nil : $0.jobs.removeFirst() }) { job() }
    }

    private func run() {
        shared.withLock { $0.loop = CFRunLoopGetCurrent() }
        var failures = 0
        while !isOver {
            do { try listen { failures = 0 } } catch {
                if case LogiHost.Failure.notAllowed = error { DispatchQueue.main.async { MainActor.assumeIsolated { self.refused() } } }
                tell(nil)
                runJobs()
                // It may need a moment after it was plugged in.
                failures += 1
                if !isOver { Thread.sleep(forTimeInterval: failures < 5 ? 1 : 15) }
            }
        }
        shared.withLock { $0.loop = nil }
        runJobs()
    }

    private func listen(_ works: () -> Void) throws {
        // A new one each time: it isn't the one on the main thread's run loop, and it would go on calling a channel that's closed.
        guard let device = IOHIDDeviceCreate(kCFAllocatorDefault, service) else { throw HIDPP.Failure.gone }
        let channel = try HIDChannel(device)
        defer { channel.close() }
        let receiver = HIDPP.Receiver(channel)
        self.receiver = receiver
        defer { self.receiver = nil }
        askedAt = .distantPast
        var told: [InputDevice]?
        while !isOver {
            // It goes silent when it was without power, or when another program wants it to.
            if Date().timeIntervalSince(askedAt) > 60 {
                try receiver.start(again: askedAt == .distantPast)
                askedAt = Date()
                works()
            }
            if told != nil { try receiver.wait(60) }
            runJobs()
            let now = inputs(receiver)
            if now != told { tell(now) }
            told = now
        }
    }

    private func tell(_ devices: [InputDevice]?) {
        DispatchQueue.main.async { MainActor.assumeIsolated { if !self.isOver { self.changed(devices) } } }
    }

    private func inputs(_ receiver: HIDPP.Receiver) -> [InputDevice] {
        numbers = [:]
        return receiver.devices.sorted { $0.key < $1.key }.compactMap { number, d in
            guard d.kind != nil || d.hosts != nil else { return nil }
            let id = "receiver:" + (d.unit ?? "\(place):\(number)")
            numbers[id] = number
            return InputDevice(id: id, kind: d.kind ?? .mouse, name: d.name, bus: "receiver", vendor: HIDPP.vendorID, product: d.product,
                               unit: d.unit, hosts: d.hosts, host: d.host)
        }
    }
}
