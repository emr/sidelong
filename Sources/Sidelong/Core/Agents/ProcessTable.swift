import Foundation
import Darwin

/// A snapshot of this user's processes (one sysctl call), to check session pids and find what they run.
struct ProcessTable: Sendable {
    struct Process: Sendable { let pid: Int32; let ppid: Int32; let start: Date; let comm: String }
    private var byPid: [Int32: Process] = [:]
    private var childrenByParent: [Int32: [Process]] = [:]

    var all: [Process] { Array(byPid.values) }

    init() {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return }
        size += size / 8   // room for processes started since
        var buf = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard sysctl(&mib, 4, &buf, &size, nil, 0) == 0 else { return }
        for k in buf.prefix(size / MemoryLayout<kinfo_proc>.stride) {
            let tv = k.kp_proc.p_starttime
            let comm = withUnsafeBytes(of: k.kp_proc.p_comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            let p = Process(pid: k.kp_proc.p_pid, ppid: k.kp_eproc.e_ppid,
                         start: Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1e6),
                         comm: comm)
            byPid[p.pid] = p
            childrenByParent[p.ppid, default: []].append(p)
        }
    }

    /// The process exists and (when known) started no later than the session did, so a reused pid doesn't count.
    func isAlive(_ pid: Int32, startedAt: Date?) -> Bool {
        guard let p = byPid[pid] else { return false }
        guard let startedAt else { return true }
        return p.start <= startedAt.addingTimeInterval(5)
    }

    /// The processes `pid` started itself.
    func children(of pid: Int32) -> [Process] { childrenByParent[pid] ?? [] }

    /// The executables `pid` descends from, nearest first, without launchd. Stops at the first process in `stop`.
    func ancestors(of pid: Int32, stoppingAt stop: Set<Int32>) -> (paths: [String], stopped: Bool) {
        var paths: [String] = [], current = pid
        while paths.count < 32, let parent = parent(of: current), parent > 1 {
            if stop.contains(parent) { return (paths, true) }
            paths.append(Self.executable(parent) ?? byPid[parent]?.comm ?? "?")
            current = parent
        }
        return (paths, false)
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

    /// A process's arguments (KERN_PROCARGS2: argc, exec path, padding, then argv).
    static func arguments(_ pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = MemoryLayout<Int32>.size
        while i < size, buf[i] != 0 { i += 1 }   // exec path
        while i < size, buf[i] == 0 { i += 1 }   // padding
        var args: [String] = []
        while args.count < argc, i < size {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }
}
