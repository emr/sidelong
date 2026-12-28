import AppKit

/// One input of the shared monitor, i.e. one computer.
struct MonitorInput: Identifiable, Equatable {
    let id: String
    let name: String
    let symbol: String
    /// What the monitor reports for this input when read (VCP 0x60).
    let readCode: Int
    /// What to write to select it. Not always the read code: some monitors report one code and are selected with another.
    let writeCode: Int
}

/// The monitor shared between this Mac and a PC, from the user's setup file (DisplaysSetup.swift).
/// Without one, `isConfigured` is false and nothing here is used.
enum SharedMonitor {
    static let isConfigured = DisplaysSetup.current != nil
    /// Its name in System Settings → Displays.
    static let name = DisplaysSetup.current?.monitor ?? ""
    static let mac = input(id: "mac", name: "This Mac", symbol: "apple.logo",
                           write: DisplaysSetup.current?.macInput, read: DisplaysSetup.current?.macInputReads)
    static let pc = input(id: "pc", name: "PC", symbol: "pc",
                          write: DisplaysSetup.current?.pcInput, read: DisplaysSetup.current?.pcInputReads)
    static let inputs = [mac, pc]

    private static func input(id: String, name: String, symbol: String, write: Int?, read: Int?) -> MonitorInput {
        let write = write ?? -1
        return MonitorInput(id: id, name: name, symbol: symbol, readCode: (read ?? write) & 0xFF, writeCode: write)
    }
}

/// A way to one monitor, for messages of DDC/CI. Blocking.
protocol DDCLink: Sendable {
    /// Nil without a valid answer. `isCancelled`: something more urgent is waiting to get through.
    func ask(_ control: DDCControl, isCancelled: () -> Bool) -> DDCMessage.Answer?
    /// Doesn't tell whether the monitor did it: some get only a part of what's sent.
    func change(_ control: DDCControl, to value: Int)
}

/// DDC/CI: brightness, contrast and inputs of monitors that aren't Apple's, on an Apple chip with `AppleDDC` and on an Intel Mac
/// with `IntelDDC`. Blocking: call off the main actor.
///
/// On the way to HDMI, in some adapters or a MacBook, DDC can be lossy: writes seem to work even when the monitor never got them,
/// and many reads get no answer. Those that do are accurate, so a switch is a burst of the same write, then a read to confirm,
/// repeated. A level is sent once, and again as long as `LevelCheck` says so.
///
/// A monitor goes by its UUID, which also tells two of one model apart, or by its name.
enum DDC {
    /// This Mac has no way to the monitor.
    struct NoLink: LocalizedError {
        let monitor: String
        var errorDescription: String? { "\(monitor) isn't connected to this Mac." }
    }

    /// Lets a switch stop a status read that's running, so the switch doesn't wait behind it.
    final class ReadCancellation: Sendable {
        private let cancelled = LockedValue(false)
        func cancel() { cancelled.withLock { $0 = true } }
        fileprivate var isCancelled: Bool { cancelled.withLock { $0 } }
    }

    // MARK: Inputs

    /// Current input code, or nil if the monitor didn't answer (or the read was cancelled). The code is one byte: what some
    /// monitors send in the other one means nothing.
    static func readInput(_ monitor: String, cancellation: ReadCancellation? = nil) throws -> Int? {
        guard case .value(let code, _) = try link(to: monitor).ask(.input, isCancelled: { cancellation?.isCancelled ?? false }) else { return nil }
        return code & 0xFF
    }

    /// Switches until a read confirms it (up to about 15 s). Returns whether it took.
    /// The first burst usually works: the screen changes within ~0.3 s; the rest is confirmation.
    static func switchInput(_ monitor: String, to input: MonitorInput) throws -> Bool {
        for _ in 0..<6 {
            try selectInput(monitor, input.writeCode)
            Thread.sleep(forTimeInterval: 1)   // let the monitor settle before asking
            if try readInput(monitor) == input.readCode { return true }
        }
        return false
    }

    /// Asks for an input without confirming it: the writes are repeated, because some get lost. `lg`: LG's own command.
    static func selectInput(_ monitor: String, _ code: Int, lg: Bool = false) throws {
        for i in 0..<3 {
            if i > 0 { Thread.sleep(forTimeInterval: 0.1) }
            try link(to: monitor).change(lg ? .lgInput : .input, to: code)
        }
    }

    // MARK: Brightness and contrast

    enum Level: Equatable {
        case percent(Int)
        /// The monitor doesn't have this control.
        case unsupported
    }

    /// Nil if the monitor didn't answer.
    static func readLevel(_ monitor: String, _ control: DDCControl) throws -> Level? {
        try readLevel(over: link(to: monitor), monitor, control)
    }

    static func writeLevel(_ monitor: String, _ control: DDCControl, _ percent: Int) throws {
        try writeLevel(over: link(to: monitor), monitor, control, percent)
    }

    /// By monitor and control, because not every monitor counts to 100.
    private static let scales = LockedValue(savedMaximums.mapValues { LevelScale(maximum: $0) })
    /// Above 100. Saved, because a monitor that's rather dark doesn't show again that it means it.
    private static var savedMaximums: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: "displays.levels.maximums") as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "displays.levels.maximums") }
    }

    /// The monitor told a value and its maximum.
    private static func saw(_ value: Int, of maximum: Int, _ key: String) -> LevelScale {
        scales.withLock { scales in
            var scale = scales[key] ?? LevelScale()
            scale.saw(value, of: maximum)
            let isNews = scale.maximum != scales[key]?.maximum ?? 100
            scales[key] = scale
            if isNews { savedMaximums[key] = scale.maximum > 100 ? scale.maximum : nil }
            return scale
        }
    }

    static func readLevel(over link: DDCLink, _ monitor: String, _ control: DDCControl) -> Level? {
        switch link.ask(control, isCancelled: { false }) {
        case .value(let value, let maximum):
            return .percent(saw(value, of: maximum, "\(monitor)|\(control)").percent(value))
        case .unsupported: return .unsupported
        case nil: return nil
        }
    }

    static func writeLevel(over link: DDCLink, _ monitor: String, _ control: DDCControl, _ percent: Int) {
        let key = "\(monitor)|\(control)"
        if scales.withLock({ $0[key] }) == nil { _ = readLevel(over: link, monitor, control) }
        // One that doesn't answer isn't asked again before each change.
        let scale = scales.withLock { scales in
            scales[key] = scales[key] ?? LevelScale()
            return scales[key]!
        }
        // All the way up is where it shows whether the monitor means its unusual maximum.
        if percent == 100, let doubtful = scale.doubtful {
            link.change(control, to: doubtful)
            if case .value(let value, let maximum) = link.ask(control, isCancelled: { false }) {
                let isReal = value > 100
                _ = saw(value, of: isReal ? maximum : 100, key)
                if isReal { return }
            }
        }
        link.change(control, to: scale.value(percent))
    }

    // MARK: Finding the monitor

    /// A screen that's connected with a cable.
    struct Screen: Equatable {
        let id: CGDirectDisplayID
        let name: String
        let key: String
        let identity: MonitorIdentity
        /// On an Apple chip: `AppleDDC.location`.
        let location: String
    }

    /// Until the screens change, because listing them waits for the main thread.
    private static let known = LockedValue<[Screen]?>(nil)

    /// Screens were connected, disconnected or rearranged. On the main thread, like looking for them, so what's remembered is
    /// never from before a change.
    @MainActor static func screensChanged() {
        known.withLock { $0 = nil }
        AppleDDC.forget()
    }

    private static func screens() -> [Screen] {
        if let known = known.withLock({ $0 }) { return known }
        func look() -> [Screen] {
            let all = ScreenInfo.all().filter { !$0.isBuiltIn }.compactMap { s in
                (IntelDDC.isIntelMac ? "" : AppleDDC.location(of: s.id)).map {
                    Screen(id: s.id, name: s.name, key: s.key, identity: s.identity, location: $0)
                }
            }
            known.withLock { $0 = all }
            return all
        }
        return Thread.isMainThread ? look() : DispatchQueue.main.sync(execute: look)
    }

    private static func link(to monitor: String) throws -> DDCLink {
        // The user wrote this one.
        let loosely = SharedMonitor.isConfigured && monitor == SharedMonitor.name, all = screens()
        if IntelDDC.isIntelMac {
            let screen = find(monitor, in: all) ?? (loosely ? findLoosely(monitor, in: all) : nil)
            if let screen, let link = IntelDDC.Link(display: screen.id) { return link }
        } else if let port = AppleDDC.port(to: monitor, among: all, loosely: loosely) {
            return port
        }
        throw NoLink(monitor: monitor)
    }

    /// macOS numbers two of the same model: "DELL U2723QE (1)".
    static func find(_ monitor: String, in screens: [Screen]) -> Screen? {
        screens.first { $0.key.caseInsensitiveCompare(monitor) == .orderedSame || $0.name == monitor }
            ?? screens.first { $0.name.hasPrefix(monitor + " (") }
    }

    /// For the name in the setup file. A part of it was enough for m1ddc, which calls a monitor "DELL U2723QE (AAAA0000-…)".
    static func findLoosely(_ monitor: String, in screens: [Screen]) -> Screen? {
        screens.first { !$0.key.isEmpty && monitor.contains($0.key) } ?? screens.first { isLoosely(monitor, $0.name) }
    }

    static func isLoosely(_ monitor: String, _ name: String) -> Bool {
        !monitor.isEmpty && !name.isEmpty && (name.contains(monitor) || monitor.contains(name))
    }
}

/// How far a monitor counts for a control. Most say 100. A few count to 255 or so, and others say that but mean 100.
struct LevelScale: Equatable {
    private(set) var maximum = 100
    /// A larger maximum that the monitor told, but hasn't shown to mean yet.
    private(set) var doubtful: Int?

    mutating func saw(_ value: Int, of told: Int) {
        if told > 100, value <= 100, maximum <= 100 { (maximum, doubtful) = (100, told) }
        else { (maximum, doubtful) = (told > 0 && told >= value ? told : 100, nil) }
    }

    func percent(_ value: Int) -> Int { min(100, Int((Double(value) * 100 / Double(maximum)).rounded())) }
    func value(_ percent: Int) -> Int { Int((Double(percent) * Double(maximum) / 100).rounded()) }
}

/// Whether a monitor has got a change. Some miss it, or don't answer every question.
struct LevelCheck {
    enum Next { case arrived, again, givesUp }
    let wanted: Int
    /// How often it's asked.
    let most: Int
    private var rounds = 0

    init(wanted: Int, most: Int) { (self.wanted, self.most) = (wanted, most) }

    /// What it told now, nil without an answer. `again`: send it once more, and ask again.
    mutating func next(_ told: Int?) -> Next {
        rounds += 1
        if told == wanted { return .arrived }
        // Not every monitor has every step. This is the nearest one.
        if let told, abs(told - wanted) <= 3, rounds >= 3 { return .arrived }
        return rounds < most ? .again : .givesUp
    }
}

/// A value shared between the main actor and the DDC queues.
final class LockedValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func withLock<R>(_ body: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}
