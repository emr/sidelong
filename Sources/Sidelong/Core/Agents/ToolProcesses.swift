import Foundation
import Darwin

/// A running coding tool.
struct ToolProcess: Equatable, Sendable {
    /// One in a terminal has one session. A server has those of the app that started it, of any folder, and a daemon those of
    /// whatever connects to it, such as the tool in a terminal. An app has the ones that say they're of it.
    enum Kind: Sendable { case one, server, daemon, app }

    let pid: Int32
    let cwd: String
    let started: Date
    var kind = Kind.one
    /// The programs it started, if it's their launcher.
    var programs: Set<Int32> = []

    func has(_ pid: Int32) -> Bool { pid == self.pid || programs.contains(pid) }
}

extension ProcessTable {
    /// The processes of the tool whose command is called one of `names`. A launcher and the program it starts count once.
    /// One with an argument of `servers` is a server.
    func tools(named names: Set<String>, servers words: Set<String> = []) -> [ToolProcess] {
        let hits = all.filter { names.contains(ProcessNames.shared.name(of: $0)) }
        let servers = words.isEmpty ? [] : hits.map(\.pid).filter { Self.arguments($0)?.dropFirst().contains(where: words.contains) ?? false }
        return Self.tools(hits, servers: Set(servers), folder: Self.workingDirectory)
    }

    static func tools(_ hits: [Process], servers: Set<Int32>, folder: (Int32) -> String?) -> [ToolProcess] {
        let pids = Set(hits.map(\.pid))
        func isStarted(by launcher: Int32, _ p: Process) -> Bool { p.ppid == launcher && servers.contains(p.pid) == servers.contains(launcher) }
        return hits.filter { !(pids.contains($0.ppid) && isStarted(by: $0.ppid, $0)) }.compactMap { p in
            guard let cwd = folder(p.pid) else { return nil }
            // The first one in a terminal starts the daemon.
            let isDaemon = p.ppid <= 1 || pids.contains(p.ppid)
            return ToolProcess(pid: p.pid, cwd: cwd, started: p.start, kind: !servers.contains(p.pid) ? .one : isDaemon ? .daemon : .server,
                               programs: Set(hits.filter { isStarted(by: p.pid, $0) }.map(\.pid)))
        }
    }

    static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }
}

/// What a process is called: for a script, the script's name rather than that of node or python. Arguments cost a system
/// call per process, so they're read once.
private final class ProcessNames: @unchecked Sendable {
    static let shared = ProcessNames()
    private struct Known { let start: Date; let name: String }
    private static let interpreters: Set<String> = ["node", "bun", "deno"]
    private let lock = NSLock()
    private var known: [Int32: Known] = [:]

    func name(of p: ProcessTable.Process) -> String {
        guard Self.interpreters.contains(p.comm) || p.comm.lowercased().hasPrefix("python") else { return p.comm }
        lock.lock(); defer { lock.unlock() }
        if let k = known[p.pid], k.start == p.start { return k.name }
        let arguments = ProcessTable.arguments(p.pid) ?? []
        // A program that gives its process a title overwrites its arguments with it: "kimi-code" instead of "node …".
        let title = arguments.first.map { URL(fileURLWithPath: $0).lastPathComponent } ?? p.comm
        let isTitled = !Self.interpreters.contains(title) && !title.lowercased().hasPrefix("python")
        let name = isTitled ? title : Self.commandName(arguments.dropFirst().first { !$0.isEmpty && !$0.hasPrefix("-") } ?? p.comm)
        if known.count > 2000 { known = [:] }
        known[p.pid] = Known(start: p.start, name: name)
        return name
    }

    /// "/opt/homebrew/bin/gemini" -> "gemini", "…/node_modules/@acme/tool/dist/index.js" -> "tool". Oh My Pi's package is called as Pi's is.
    private static func commandName(_ script: String) -> String {
        var url = URL(fileURLWithPath: script)
        if ["js", "mjs", "cjs", "py", "ts"].contains(url.pathExtension) { url.deletePathExtension() }
        let generic: Set<String> = ["index", "main", "cli", "dist", "bin", "bundle", "build", "lib", "npm-loader", "__main__"]
        while generic.contains(url.lastPathComponent), url.pathComponents.count > 2 { url.deleteLastPathComponent() }
        return url.lastPathComponent == "pi-coding-agent" && url.pathComponents.contains("@oh-my-pi") ? "omp" : url.lastPathComponent
    }
}
