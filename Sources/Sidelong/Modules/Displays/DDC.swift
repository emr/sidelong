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
    /// Product name as `m1ddc display list` shows it.
    static let name = DisplaysSetup.current?.monitor ?? ""
    static let mac = input(id: "mac", name: "This Mac", symbol: "apple.logo",
                           write: DisplaysSetup.current?.macInput, read: DisplaysSetup.current?.macInputReads)
    static let pc = input(id: "pc", name: "PC", symbol: "pc",
                          write: DisplaysSetup.current?.pcInput, read: DisplaysSetup.current?.pcInputReads)
    static let inputs = [mac, pc]

    private static func input(id: String, name: String, symbol: String, write: Int?, read: Int?) -> MonitorInput {
        let write = write ?? -1
        return MonitorInput(id: id, name: name, symbol: symbol, readCode: read ?? write, writeCode: write)
    }
}

/// DDC/CI through a command-line tool: `m1ddc` (`brew install m1ddc`), or else BetterDisplay's `betterdisplaycli` for
/// those who already use that app. A Mac with an Intel processor needs neither (IntelDDC). Blocking: call off the main actor.
///
/// Through a MacBook's HDMI port DDC can be lossy: `m1ddc set` reports "Writing N" even when the monitor never
/// got it, and about half of reads get no reply. Reads that do answer are accurate, so a switch is a burst of
/// identical writes, then a read to confirm, repeated. What didn't work in testing:
/// - Selecting the monitor by serial (`display serial=…`) or UUID: reads work, writes are ignored.
///   Only its index from `display list` (`display 1`) switches inputs, so the index is looked up (and kept until the screens change).
/// - One write per attempt with reads in between: most attempts are dropped.
///
/// `name` can also be the display's UUID, for one of several of the same model: `display list` shows both.
enum DDC {
    enum Failure: LocalizedError {
        case toolMissing, betterDisplayNotRunning, displayNotFound(String)
        var errorDescription: String? {
            switch self {
            case .toolMissing: "m1ddc isn't installed. Run: brew install m1ddc"
            case .betterDisplayNotRunning: "BetterDisplay isn't running."
            case .displayNotFound(let n): "\(n) isn't connected to this Mac."
            }
        }
    }

    private enum Tool { case m1ddc(String), betterDisplay(String), intel }

    /// Looked up until there is one, so the user doesn't have to restart Sidelong after installing it.
    private static var tool: Tool? {
        if IntelDDC.isIntelMac { return .intel }
        return foundTool.withLock { found in
            if found == nil { found = installed("m1ddc").map(Tool.m1ddc) ?? installed("betterdisplaycli").map(Tool.betterDisplay) }
            return found
        }
    }
    private static let foundTool = LockedValue<Tool?>(nil)

    private static func installed(_ name: String) -> String? {
        ["/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Lets a switch stop a status read that's running, so the switch doesn't wait behind it (~1 s per read).
    final class ReadCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        func cancel() { lock.withLock { cancelled = true; process?.terminate() } }
        fileprivate var isCancelled: Bool { lock.withLock { cancelled } }
        fileprivate func track(_ p: Process?) { lock.withLock { process = p } }
    }

    /// Current input code, or nil if the monitor didn't answer (or the read was cancelled).
    static func readInput(_ name: String, attempts: Int = 3, cancellation: ReadCancellation? = nil) throws -> Int? {
        for i in 0..<attempts {
            if cancellation?.isCancelled == true { return nil }
            if let v = try get(name, "input", tracking: cancellation) { return v }
            if i < attempts - 1 { Thread.sleep(forTimeInterval: 0.3) }
        }
        return nil
    }

    /// Switches until a read confirms it (up to about 15 s). Returns whether it took.
    /// The first burst usually works: the screen changes within ~0.3 s; the rest is confirmation.
    static func switchInput(_ name: String, to input: MonitorInput) throws -> Bool {
        for _ in 0..<6 {
            for _ in 0..<3 {
                try set(name, "input", input.writeCode)
                Thread.sleep(forTimeInterval: 0.1)
            }
            Thread.sleep(forTimeInterval: 1.0)   // let the monitor settle before asking
            if try readInput(name, attempts: 2) == input.readCode { return true }
        }
        return false
    }

    /// Asks for an input without confirming it: the writes are repeated, because some get lost. `lg`: LG's own command.
    static func selectInput(_ name: String, _ code: Int, lg: Bool = false) throws {
        for i in 0..<3 {
            if i > 0 { Thread.sleep(forTimeInterval: 0.1) }
            try set(name, lg ? lgInput : "input", code)
        }
    }

    /// m1ddc's name for it.
    private static let lgInput = "input-alt"

    static var isInstalled: Bool { tool != nil }

    /// A 0–100 control such as "luminance" or "contrast"; nil if the monitor didn't answer.
    static func readLevel(_ name: String, _ control: String, attempts: Int = 2) throws -> Int? {
        for i in 0..<attempts {
            if let v = try get(name, control) { return v }
            if i < attempts - 1 { Thread.sleep(forTimeInterval: 0.2) }
        }
        return nil
    }

    /// Writes a control without confirming it. On the lossy HDMI link the write is repeated a few times
    /// (repeating a set is harmless); elsewhere once.
    static func writeLevel(_ name: String, _ control: String, _ value: Int) throws {
        let repeats = name == SharedMonitor.name ? 3 : 1
        for i in 0..<repeats {
            try set(name, control, value)
            if i < repeats - 1 { Thread.sleep(forTimeInterval: 0.05) }
        }
    }

    /// Reads a control once, by m1ddc's name for it ("input", "luminance", "contrast"); nil without an answer.
    private static func get(_ name: String, _ control: String, tracking: ReadCancellation? = nil) throws -> Int? {
        switch tool {
        case .m1ddc(let path):
            try run(path, ["--read-wait", "150", "display", index(of: name, path), "get", control], tracking: tracking).flatMap { Int($0) }
        case .betterDisplay(let path):
            try runBetterDisplay(path, ["get", betterDisplayName(name), "-ddc", "-vcp=\(vcp(control))", "-value"], tracking: tracking)
                .flatMap { Int($0) }
        case .intel: try IntelDDC.read(name, control) { tracking?.isCancelled ?? false }
        case nil: throw Failure.toolMissing
        }
    }

    private static func set(_ name: String, _ control: String, _ value: Int) throws {
        switch tool {
        case .m1ddc(let path): _ = try run(path, ["display", index(of: name, path), "set", control, String(value)])
        case .betterDisplay(let path):
            let what = control == lgInput ? ["-ddcAlt=\(value)", "-vcp=inputSelectAlt"] : ["-ddc=\(value)", "-vcp=\(vcp(control))"]
            _ = try runBetterDisplay(path, ["set", betterDisplayName(name)] + what)
        case .intel: try IntelDDC.write(name, control, value)
        case nil: throw Failure.toolMissing
        }
    }

    private static func betterDisplayName(_ name: String) -> String { UUID(uuidString: name) == nil ? "-name=\(name)" : "-UUID=\(name)" }

    /// BetterDisplay's name for a control.
    private static func vcp(_ control: String) -> String { control == "input" ? "inputSelect" : control }

    /// The CLI only passes requests on to the app, and waits 15 s for one that isn't running.
    private static func runBetterDisplay(_ path: String, _ args: [String], tracking: ReadCancellation? = nil) throws -> String? {
        guard NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.lastPathComponent == "BetterDisplay.app" })
        else { throw Failure.betterDisplayNotRunning }
        return try run(path, args, tracking: tracking)
    }

    /// The display's number in `m1ddc display list` ("[1] DELL U2723QE (…)"), remembered until the screens change
    /// (`forgetIndexes`): listing costs a whole m1ddc run, which polling the input every half second can't afford.
    private static func index(of name: String, _ m1ddc: String) throws -> String {
        if let known = indexes.withLock({ $0[name] }) { return known }
        let list = try run(m1ddc, ["display", "list"]) ?? ""
        for line in list.split(separator: "\n") where line.contains(name) {
            if let open = line.firstIndex(of: "["), let close = line.firstIndex(of: "]"), open < close {
                let n = String(line[line.index(after: open)..<close])
                indexes.withLock { $0[name] = n }
                return n
            }
        }
        throw Failure.displayNotFound(name)
    }

    private static let indexes = LockedValue<[String: String]>([:])

    /// Displays were connected, disconnected or rearranged: their numbers may have changed.
    static func forgetIndexes() {
        indexes.withLock { $0.removeAll() }
        IntelDDC.forgetDisplays()
    }

    /// Runs a tool; its trimmed stdout when it exits 0, otherwise nil.
    private static func run(_ tool: String, _ args: [String], tracking: ReadCancellation? = nil) throws -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try p.run()
        tracking?.track(p)
        defer { tracking?.track(nil) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A value shared between the main actor and the DDC queues.
final class LockedValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func withLock<R>(_ body: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}
