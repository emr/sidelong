import Foundation
import IOKit.hid

/// This Mac's external keyboards and mice, for the workspace. Listing them and sending a Logitech device away need no
/// permission; key presses need Input Monitoring, and are only read when the user chose a keyboard for that.
@MainActor
final class MacInputs {
    /// The whole list, each time it changes. `settling`: just after the start or after sleep, when devices come by themselves.
    var onChange: ((_ list: [InputDevice], _ settling: Bool) -> Void)?
    /// A key was pressed on one of `watched`. Never which one.
    var onKey: ((_ device: String) -> Void)?

    /// Keyboards whose key presses count.
    var watched: Set<String> = [] {
        didSet {
            guard watched != oldValue, manager != nil else { return }
            // Opening the devices is what needs the permission.
            if oldValue.isEmpty || watched.isEmpty { restart() }
        }
    }

    /// A Logitech device is here, but macOS doesn't let Sidelong talk to it.
    var isBlocked: Bool { cannotAsk || cannotSend && !Self.hasPermission }
    private var cannotAsk = false
    private var cannotSend = false
    private(set) var list: [InputDevice] = []
    private var manager: IOHIDManager?
    private var devices: [IOHIDDevice] = []
    private var settledAt = Date.distantPast
    /// What the Logitech devices themselves say, by id. `unit` is nil for one that has nothing to say.
    private var described: [String: (unit: String?, hosts: Int?, host: Int?)] = [:]
    private var serials: [String: String] = [:]
    private var asking: Set<String> = []
    /// Those that are asked again after a while.
    private var waiting: [String: UUID] = [:]
    /// Those that can't be opened, e.g. because another program has them to itself.
    private var unreachable: Set<String> = []
    private var isUpdating = false
    private let queue = DispatchQueue(label: "workspace.logitech", qos: .userInteractive)

    static var hasPermission: Bool { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted }
    static func requestPermission() { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }

    func start() {
        guard manager == nil else { return }
        settle(3)
        open()
    }

    func stop() {
        close()
        devices = []
        list = []
    }

    /// macOS can go on listing a device that left while the Mac slept, so they're all asked again.
    func wokeUp() {
        settle(10)
        described = [:]
        waiting = [:]
        if manager != nil { update() }
    }

    private func settle(_ seconds: TimeInterval) { settledAt = max(settledAt, Date().addingTimeInterval(seconds)) }

    /// Sends a device to another of its computers. `failed` is called when it can't be.
    func send(_ id: String, to host: Int, failed: @escaping @MainActor (Error) -> Void) {
        guard let name = list.first(where: { $0.id == id })?.name else { return }
        let serial = serials[id]
        queue.async {
            let result = Result { try LogiHost.send(name, serial: serial, to: host) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case .success: self.cannotSend = false
                    case .failure(let error):
                        if case LogiHost.Failure.notAllowed = error { self.cannotSend = true }
                        failed(error)
                    }
                }
            }
        }
    }

    // MARK: IOKit

    private func open() {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        // Touchscreens too, to leave out the mouse that comes with each.
        let usages = [(kHIDPage_GenericDesktop, kHIDUsage_GD_Keyboard), (kHIDPage_GenericDesktop, kHIDUsage_GD_Mouse),
                      (kHIDPage_Digitizer, kHIDUsage_Dig_TouchScreen)]
        IOHIDManagerSetDeviceMatchingMultiple(m, usages.map { [kIOHIDDeviceUsagePageKey: $0.0, kIOHIDDeviceUsageKey: $0.1] } as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(m, { context, _, _, device in
            MacInputs.with(context) { $0.devices.append(device); $0.waiting = [:]; $0.updateSoon() }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { context, _, _, device in
            MacInputs.with(context) { $0.devices.removeAll { $0 == device }; $0.updateSoon() }
        }, context)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        if !watched.isEmpty {
            IOHIDManagerRegisterInputValueCallback(m, { context, _, _, value in
                MacInputs.with(context) { $0.received(value) }
            }, context)
            IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = m
    }

    private func close() {
        guard let m = manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = nil
    }

    /// The devices are found again one by one, which isn't news.
    private func restart() {
        close()
        settle(2)
        devices = []
        open()
    }

    /// Callbacks come on the main run loop.
    nonisolated private static func with(_ context: UnsafeMutableRawPointer?, _ body: @MainActor (MacInputs) -> Void) {
        guard let context else { return }
        let inputs = Unmanaged<MacInputs>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { body(inputs) }
    }

    /// A device has several parts, which come one after the other.
    private func updateSoon() {
        guard !isUpdating else { return }
        isUpdating = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated { self?.isUpdating = false; self?.update() }
        }
    }

    private func update() {
        let touchscreens = Set(devices.filter(Self.isTouchscreen).map(Self.place))
        var new: [InputDevice] = [], silent: [InputDevice] = []
        for d in devices where !touchscreens.contains(Self.place(d)) {
            guard var device = Self.describe(d), !new.contains(where: { $0.id == device.id }) else { continue }
            serials[device.id] = Self.property(d, kIOHIDSerialNumberKey)
            if let known = described[device.id] {
                (device.unit, device.hosts, device.host) = known
            } else if device.vendor == LogiHost.vendorID, device.bus == "bluetooth" {
                silent.append(device)
                // It's here once it answers, or as far as anyone can tell.
                if !cannotAsk, !unreachable.contains(device.id) { continue }
            }
            new.append(device)
        }
        if silent.isEmpty { cannotAsk = false }
        for d in silent where waiting[d.id] == nil { ask(d) }
        new.sort { $0.id < $1.id }
        guard new != list else { return }
        list = new
        onChange?(new, Date() < settledAt)
    }

    /// Asks a Logitech device for its own number and channel, until it answers or goes away.
    private func ask(_ d: InputDevice, attempt: Int = 0) {
        guard asking.insert(d.id).inserted else { return }
        waiting[d.id] = nil
        let serial = serials[d.id]
        queue.async {
            let answer = Result { try LogiHost.describe(d.name, serial: serial) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.asking.remove(d.id)
                    switch answer {
                    case .success(let (unit, hosts, host)):
                        self.described[d.id] = (unit, hosts, host)
                        (self.cannotAsk, self.cannotSend) = (false, false)
                        self.unreachable.remove(d.id)
                    // An older one that doesn't speak this protocol.
                    case .failure(LogiHost.Failure.unsupported): self.described[d.id] = (nil, nil, nil)
                    case .failure(let error):
                        if case LogiHost.Failure.notAllowed = error, !self.cannotAsk {
                            self.cannotAsk = true
                            self.updateSoon()
                        } else if case LogiHost.Failure.notConnected = error, attempt == 5 {
                            self.unreachable.insert(d.id)
                            self.updateSoon()
                        }
                        let turn = UUID()
                        self.waiting[d.id] = turn
                        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt < 5 ? 1 : 15)) {
                            MainActor.assumeIsolated {
                                guard self.waiting[d.id] == turn else { return }
                                self.waiting[d.id] = nil
                                guard self.manager != nil, self.described[d.id] == nil,
                                      self.devices.contains(where: { Self.describe($0)?.id == d.id }) else { return }
                                self.ask(d, attempt: attempt + 1)
                            }
                        }
                        return
                    }
                    self.update()
                }
            }
        }
    }

    private static func property<T>(_ device: IOHIDDevice, _ key: String) -> T? { IOHIDDeviceGetProperty(device, key as CFString) as? T }

    private static func isTouchscreen(_ device: IOHIDDevice) -> Bool {
        let usages = (property(device, kIOHIDDeviceUsagePairsKey) as [[String: Int]]?) ?? []
        return usages.contains { $0[kIOHIDDeviceUsagePageKey] == kHIDPage_Digitizer && $0[kIOHIDDeviceUsageKey] == kHIDUsage_Dig_TouchScreen }
    }

    /// The parts of one device have the same.
    private static func place(_ device: IOHIDDevice) -> [Int] {
        [kIOHIDVendorIDKey, kIOHIDProductIDKey, kIOHIDLocationIDKey].map { property(device, $0) ?? 0 }
    }

    /// Nil for what isn't a keyboard or mouse that can change computers: the Mac's own, touchscreens, and wireless receivers,
    /// which stay plugged in wherever their keyboard or mouse goes.
    private static func describe(_ device: IOHIDDevice) -> InputDevice? {
        func property<T>(_ key: String) -> T? { Self.property(device, key) }
        let transport: String = property(kIOHIDTransportKey) ?? "", name: String = property(kIOHIDProductKey) ?? ""
        let isBluetooth = transport.hasPrefix("Bluetooth")
        guard isBluetooth || transport == "USB", property("Built-In") != true, !name.contains("Internal"),
              name.range(of: "receiver|dongle|lightspeed|touch ?screen", options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let vendor: Int = property(kIOHIDVendorIDKey) ?? 0, product: Int = property(kIOHIDProductIDKey) ?? 0
        let isMouse = property(kIOHIDPrimaryUsageKey) == kHIDUsage_GD_Mouse
        let says = { (pattern: String) in name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        let kind: InputDevice.Kind = says("mouse|trackpad|trackball|mx master|mx anywhere|mx vertical|mx ergo") ? .mouse
            : says(#"keyboard|\bkeys\b|keychron"#) ? .keyboard : isMouse ? .mouse : .keyboard
        let bus = isBluetooth ? "bluetooth" : "usb"
        // Two of the same model differ in their Bluetooth address, or in the port they're plugged into.
        let own = isBluetooth ? property(kIOHIDSerialNumberKey) ?? "" : String(property(kIOHIDLocationIDKey) ?? 0)
        let hash = own.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return InputDevice(id: "\(bus):\(vendor):\(product):\(name):\(String(hash, radix: 16))", kind: kind, name: name, bus: bus, vendor: vendor, product: product)
    }

    private func received(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == kHIDPage_KeyboardOrKeypad, (4...0xE7).contains(IOHIDElementGetUsage(element)),
              IOHIDValueGetIntegerValue(value) != 0, let d = Self.describe(IOHIDElementGetDevice(element)), watched.contains(d.id)
        else { return }
        onKey?(d.id)
    }
}
