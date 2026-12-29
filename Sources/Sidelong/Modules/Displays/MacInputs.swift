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

    /// macOS doesn't let Sidelong talk to a Logitech device that's here, or hear the keyboards whose key presses count.
    var isBlocked: Bool {
        Self.isBlocked(cannotAsk: cannotAsk, cannotOpenReceiver: cannotOpenReceiver, cannotSend: cannotSend, watches: !watched.isEmpty,
                       isAllowed: InputMonitoring.isAllowed)
    }

    static func isBlocked(cannotAsk: Bool, cannotOpenReceiver: Bool, cannotSend: Bool, watches: Bool, isAllowed: Bool) -> Bool {
        cannotAsk || cannotOpenReceiver || (cannotSend || watches) && !isAllowed
    }

    /// Whether Input Monitoring was allowed when the devices were opened. macOS can take it away with an update, and once the user has
    /// allowed it again, they're opened again.
    private var openedAllowed = true

    /// Called every second or so.
    func noticePermission() {
        guard manager != nil, !watched.isEmpty, !openedAllowed, InputMonitoring.isAllowed else { return }
        restart()
    }
    private var cannotAsk = false
    private var cannotSend = false
    private var cannotOpenReceiver = false
    private(set) var list: [InputDevice] = []
    private var manager: IOHIDManager?
    private var devices: [IOHIDDevice] = []
    /// The Logitech receivers that tell what's on them, and what they told.
    private var receivers: [IOHIDDevice: (LogiReceiver, [InputDevice])] = [:]
    /// Their ids, once they have told something.
    private var telling: Set<String> = []
    private var settledAt = Date.distantPast
    /// What the Logitech devices themselves say, by id. Empty for one that has nothing to say.
    private var described: [String: HIDPP.Description] = [:]
    private var serials: [String: String] = [:]
    private var asking: Set<String> = []
    /// Those that are asked again after a while.
    private var waiting: [String: UUID] = [:]
    /// Those that can't be opened, e.g. because another program has them to itself.
    private var unreachable: Set<String> = []
    private var isUpdating = false
    private let queue = DispatchQueue(label: "workspace.logitech", qos: .userInteractive)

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
        for (receiver, _) in receivers.values { receiver.wokeUp() }
        if manager != nil { update() }
    }

    private func settle(_ seconds: TimeInterval) { settledAt = max(settledAt, Date().addingTimeInterval(seconds)) }

    /// Sends a device to another of its computers. `failed` is called when it can't be.
    func send(_ id: String, to host: Int, failed: @escaping @MainActor (Error) -> Void) {
        if let (receiver, _) = receivers.values.first(where: { $0.1.contains { $0.id == id } }) {
            return receiver.send(id, to: host) { if let error = $0 { failed(error) } }
        }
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
        // Touchscreens too, to leave out the mouse that comes with each. And what Logitech's receivers have besides.
        let wanted = [[kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard],
                      [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse],
                      [kIOHIDDeviceUsagePageKey: kHIDPage_Digitizer, kIOHIDDeviceUsageKey: kHIDUsage_Dig_TouchScreen],
                      [kIOHIDDeviceUsagePageKey: 0xFF00, kIOHIDVendorIDKey: HIDPP.vendorID, kIOHIDTransportKey: "USB"]] as [[String: Any]]
        IOHIDManagerSetDeviceMatchingMultiple(m, wanted as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(m, { context, _, _, device in
            MacInputs.with(context) { $0.devices.append(device); $0.waiting = [:]; $0.listen(to: device); $0.updateSoon() }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { context, _, _, device in
            MacInputs.with(context) {
                $0.devices.removeAll { $0 == device }
                $0.receivers.removeValue(forKey: device)?.0.stop()
                $0.updateSoon()
            }
        }, context)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        openedAllowed = InputMonitoring.isAllowed
        if !watched.isEmpty {
            IOHIDManagerRegisterInputValueCallback(m, { context, _, _, value in
                MacInputs.with(context) { $0.received(value) }
            }, context)
            IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = m
    }

    private func listen(to device: IOHIDDevice) {
        guard receivers[device] == nil, let d = Self.describe(device), d.isReceiver == true, LogiReceiver.canTell(device) else { return }
        let receiver = LogiReceiver(device) { [weak self] found in
            guard let self, receivers[device] != nil else { return }
            receivers[device]?.1 = found ?? []
            if found != nil {
                telling.insert(d.id)
                cannotOpenReceiver = false
            }
            update()
        } refused: { [weak self] in
            self?.cannotOpenReceiver = true
        }
        if let receiver { receivers[device] = (receiver, []) }
    }

    private func close() {
        for (receiver, _) in receivers.values { receiver.stop() }
        (receivers, cannotOpenReceiver) = ([:], false)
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
        let touchscreens = Set(devices.filter { Self.has(kHIDPage_Digitizer, kHIDUsage_Dig_TouchScreen, $0) }.map(Self.place))
        let keyboards = Set(devices.filter { Self.has(kHIDPage_GenericDesktop, kHIDUsage_GD_Keyboard, $0) }.map(Self.place))
        var new: [InputDevice] = [], silent: [InputDevice] = []
        for d in devices where !touchscreens.contains(Self.place(d)) {
            guard var device = Self.describe(d), !new.contains(where: { $0.id == device.id }) else { continue }
            serials[device.id] = d.property(kIOHIDSerialNumberKey)
            if device.isReceiver == true {
                device.unit = device.receiverUnit(serial: serials[device.id] ?? "")
                if telling.contains(device.id) { device.tells = true }
                // A keyboard may be on it, when it has a part for one.
                if InputDevice.Kind(named: device.name) == nil { device.kind = keyboards.contains(Self.place(d)) ? .keyboard : .mouse }
            }
            if let known = described[device.id] {
                (device.unit, device.hosts, device.host) = (known.unit, known.hosts, known.host)
            } else if device.vendor == HIDPP.vendorID, device.bus == "bluetooth" {
                silent.append(device)
                // It's here once it answers, or as far as anyone can tell.
                if !cannotAsk, !unreachable.contains(device.id) { continue }
            }
            new.append(device)
        }
        new += receivers.values.flatMap(\.1)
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
                    case .success(let answer):
                        self.described[d.id] = answer
                        (self.cannotAsk, self.cannotSend) = (false, false)
                        self.unreachable.remove(d.id)
                    // An older one that doesn't speak this protocol.
                    case .failure(LogiHost.Failure.unsupported): self.described[d.id] = .init()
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

    private static func has(_ page: Int, _ usage: Int, _ device: IOHIDDevice) -> Bool {
        let usages: [[String: Int]] = device.property(kIOHIDDeviceUsagePairsKey) ?? []
        return usages.contains { $0[kIOHIDDeviceUsagePageKey] == page && $0[kIOHIDDeviceUsageKey] == usage }
    }

    /// The parts of one device have the same.
    private static func place(_ device: IOHIDDevice) -> [Int] {
        [kIOHIDVendorIDKey, kIOHIDProductIDKey, kIOHIDLocationIDKey].map { device.property($0) ?? 0 }
    }

    /// Nil for what isn't a keyboard or mouse that can change computers, such as the Mac's own.
    private static func describe(_ device: IOHIDDevice) -> InputDevice? {
        let transport: String = device.property(kIOHIDTransportKey) ?? "", name: String = device.property(kIOHIDProductKey) ?? ""
        let isBluetooth = transport.hasPrefix("Bluetooth")
        guard isBluetooth || transport == "USB", device.property("Built-In") != true, !name.contains("Internal") else { return nil }
        let vendor: Int = device.property(kIOHIDVendorIDKey) ?? 0, product: Int = device.property(kIOHIDProductIDKey) ?? 0
        let page: Int = device.property(kIOHIDPrimaryUsagePageKey) ?? 0, bus = isBluetooth ? "bluetooth" : "usb"
        // Two of the same model differ in their Bluetooth address, or in the port they're plugged into.
        let own = isBluetooth ? device.property(kIOHIDSerialNumberKey) ?? "" : String(device.property(kIOHIDLocationIDKey) ?? 0)
        let isMouse = page == kHIDPage_GenericDesktop && device.property(kIOHIDPrimaryUsageKey) == kHIDUsage_GD_Mouse
        let d = InputDevice(id: "\(bus):\(vendor):\(product):\(name):\(InputDevice.hash(own))", kind: .init(named: name) ?? (isMouse ? .mouse : .keyboard),
                            name: name, bus: bus, vendor: vendor, product: product).sorted
        // Of Logitech's other devices, such as headsets, the manager lists some too.
        let isInput = has(kHIDPage_GenericDesktop, kHIDUsage_GD_Keyboard, device) || has(kHIDPage_GenericDesktop, kHIDUsage_GD_Mouse, device)
        return d?.isReceiver == true || isInput ? d : nil
    }

    /// A key went down. The numbers below 4 aren't keys.
    static func isKeyPress(_ value: IOHIDValue) -> Bool {
        let element = IOHIDValueGetElement(value)
        return IOHIDElementGetUsagePage(element) == kHIDPage_KeyboardOrKeypad && (4...0xE7).contains(IOHIDElementGetUsage(element))
            && IOHIDValueGetIntegerValue(value) != 0
    }

    private func received(_ value: IOHIDValue) {
        guard Self.isKeyPress(value), let d = Self.describe(IOHIDElementGetDevice(IOHIDValueGetElement(value))) else { return }
        var id = d.id
        if telling.contains(id), !watched.contains(id) {
            // With two keyboards on it, it could be either.
            let behind = receivers.first { Self.describe($0.key)?.id == id }?.value.1.filter { $0.kind == .keyboard } ?? []
            guard behind.count == 1 else { return }
            id = behind[0].id
        }
        if watched.contains(id) { onKey?(id) }
    }
}
