import Foundation
import Darwin

/// A running coding tool.
struct ToolProcess: Equatable, Sendable {
    /// The folder of one that runs sessions of any project.
    static let anywhere = "/"
    let pid: Int32
    let cwd: String
    let started: Date
}

extension ProcessTable {
    /// The processes of the tool whose command is called one of `names`. A launcher and the program it starts count once.
    /// One with the argument `server` stays in the folder where it happened to be started, whatever it works on.
    func tools(named names: Set<String>, server: String? = nil) -> [ToolProcess] {
        let hits = all.filter { names.contains(ProcessNames.shared.name(of: $0)) }
        let pids = Set(hits.map(\.pid))
        return hits.filter { !pids.contains($0.ppid) }.compactMap { p in
            let isServer = server.map { Self.arguments(p.pid)?.dropFirst().contains($0) ?? false } ?? false
            return (isServer ? ToolProcess.anywhere : Self.workingDirectory(p.pid)).map { ToolProcess(pid: p.pid, cwd: $0, started: p.start) }
        }
    }

    /// When the first process with one of these names was started.
    func started(named names: Set<String>) -> Date? { all.lazy.filter { names.contains($0.comm) }.map(\.start).min() }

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

    /// "/opt/homebrew/bin/gemini" -> "gemini", "…/node_modules/@acme/tool/dist/index.js" -> "tool".
    private static func commandName(_ script: String) -> String {
        var url = URL(fileURLWithPath: script)
        if ["js", "mjs", "cjs", "py", "ts"].contains(url.pathExtension) { url.deletePathExtension() }
        let generic: Set<String> = ["index", "main", "cli", "dist", "bin", "bundle", "build", "lib", "npm-loader", "__main__"]
        while generic.contains(url.lastPathComponent), url.pathComponents.count > 2 { url.deleteLastPathComponent() }
        return url.lastPathComponent
    }
}
