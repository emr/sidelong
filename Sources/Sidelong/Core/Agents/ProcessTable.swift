import Foundation
import Darwin

/// A snapshot of this user's processes (one sysctl call), to check session pids and find what they run.
struct ProcessTable: Sendable {
    struct Process: Sendable { let pid: Int32; let ppid: Int32; let start: Date; let comm: String }
    private var byPid: [Int32: Process] = [:]
    private var childrenByParent: [Int32: [Process]] = [:]
    /// Each source asks for its tool's, so they're named once.
    private var byName: [String: [Process]] = [:]

    /// The processes that are called that: of a script, the script's name rather than that of node or python.
    func called(_ name: String) -> [Process] { byName[name] ?? [] }
    /// False when macOS didn't tell, so nothing is known of what runs.
    var isKnown: Bool { byPid[getpid()] != nil }

    init(_ processes: [Process]) {
        byPid = Dictionary(processes.map { ($0.pid, $0) }) { a, _ in a }
        childrenByParent = Dictionary(grouping: byPid.values, by: \.ppid)
        byName = Dictionary(grouping: byPid.values, by: ProcessNames.shared.name(of:))
    }

    init() {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else {
            self.init([])
            return
        }
        size += size / 8   // room for processes started since
        var buf = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard sysctl(&mib, 4, &buf, &size, nil, 0) == 0 else {
            self.init([])
            return
        }
        self.init(buf.prefix(size / MemoryLayout<kinfo_proc>.stride).map { k in
            let tv = k.kp_proc.p_starttime
            let comm = withUnsafeBytes(of: k.kp_proc.p_comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            return Process(pid: k.kp_proc.p_pid, ppid: k.kp_eproc.e_ppid,
                           start: Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1e6), comm: comm)
        })
    }

    /// The process exists and (when known) started no later than the session did, so a reused pid doesn't count.
    func isAlive(_ pid: Int32, startedAt: Date?) -> Bool { start(of: pid, sessionFrom: startedAt) != nil }

    /// When the process started; nil when it isn't alive.
    func start(of pid: Int32, sessionFrom: Date?) -> Date? {
        guard let p = byPid[pid], p.start <= sessionFrom?.addingTimeInterval(5) ?? .distantFuture else { return nil }
        return p.start
    }

    /// The processes `pid` started itself.
    func children(of pid: Int32) -> [Process] { childrenByParent[pid] ?? [] }

    struct Ancestor: Sendable { let pid: Int32; let path: String }

    /// The processes `pid` descends from and their executables, nearest first, without launchd. Stops at the first process
    /// in `stop`.
    func ancestors(of pid: Int32, stoppingAt stop: Set<Int32> = []) -> (found: [Ancestor], stopped: Bool) {
        var found: [Ancestor] = [], current = pid
        while found.count < 32, let parent = parent(of: current), parent > 1 {
            if stop.contains(parent) { return (found, true) }
            found.append(Ancestor(pid: parent, path: Self.executable(parent) ?? byPid[parent]?.comm ?? "?"))
            current = parent
        }
        return (found, false)
    }

    /// The server of tmux and its like has no app above it. What it runs shows in its client: the processes above it. With several
    /// clients it isn't known which one shows the session.
    func viewers(of ancestors: [Ancestor]) -> [Ancestor] {
        guard let server = ancestors.last, let name = server.path.split(separator: "/").last, ["tmux", "screen", "zellij"].contains(name)
        else { return [] }
        let clients = byPid.values.filter { $0.comm == name && $0.pid != server.pid && $0.ppid > 1 }
        guard clients.count == 1, let client = clients.first else { return [] }
        return self.ancestors(of: client.pid).found
    }

    /// Some parents belong to another user (Terminal's `login` runs as root), so they aren't in the table.
    private func parent(of pid: Int32) -> Int32? {
        if let p = byPid[pid] { return p.ppid }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    private static func executable(_ pid: Int32) -> String? {
        var buf = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buf, UInt32(buf.count))
        return length > 0 ? String(decoding: buf.prefix(Int(length)), as: UTF8.self) : nil
    }

    /// A process's arguments.
    static func arguments(_ pid: Int32) -> [String]? {
        startInfo(pid).map { info in arguments(in: info).map { String(decoding: info[$0], as: UTF8.self) } }
    }

    /// One variable a process was started with. The others can hold keys, so they're not returned. Nil for programs whose
    /// variables macOS hides, such as its own shells.
    static func variable(_ name: String, of pid: Int32) -> String? { startInfo(pid).flatMap { variable(name, in: $0) } }

    /// What a process was started with (KERN_PROCARGS2): argc, exec path, padding, argv, then the environment.
    private static func startInfo(_ pid: Int32) -> [UInt8]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        return Array(buf.prefix(size))
    }

    private static func arguments(in info: [UInt8]) -> [Range<Int>] {
        let argc = Int(info.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = MemoryLayout<Int32>.size
        while i < info.count, info[i] != 0 { i += 1 }   // exec path
        while i < info.count, info[i] == 0 { i += 1 }   // padding
        var found: [Range<Int>] = []
        while found.count < argc, i < info.count {
            let end = info[i...].firstIndex(of: 0) ?? info.count
            found.append(i..<end)
            i = end + 1
        }
        return found
    }

    static func variable(_ name: String, in info: [UInt8]) -> String? {
        guard var i = arguments(in: info).last.map({ $0.upperBound + 1 }) else { return nil }
        let prefix = Array((name + "=").utf8)
        while i < info.count {
            let end = info[i...].firstIndex(of: 0) ?? info.count
            if info[i..<end].starts(with: prefix) { return String(decoding: info[(i + prefix.count)..<end], as: UTF8.self) }
            i = end + 1
        }
        return nil
    }
}
