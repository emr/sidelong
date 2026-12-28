import XCTest
@testable import Sidelong

/// Which processes of a tool belong together.
final class ToolProcessTests: XCTestCase {
    func testLaunchersServersAndDaemons() {
        let started = Date()
        let hits = [(10, 2), (11, 10), (12, 11), (20, 2), (21, 20), (30, 1), (40, 2)].map {
            ProcessTable.Process(pid: $0.0, ppid: $0.1, start: started, comm: "codex")
        }
        let found = ProcessTable.tools(hits, servers: [12, 20, 21, 30]) { $0 == 40 ? nil : "/x" }
        XCTAssertEqual(found.map(\.pid), [10, 12, 20, 30])
        XCTAssertEqual(found.map(\.kind), [.one, .daemon, .server, .daemon])
        XCTAssertEqual(found.map(\.programs), [[11], [], [21], []])
        XCTAssertTrue(found[0].has(10) && found[0].has(11) && !found[0].has(12))
        XCTAssertEqual(ProcessTable.tools(hits, servers: [12, 20, 21, 30], runs: [10, 11]) { $0 == 40 ? nil : "/x" }.map(\.isRun), [true, false, false, false])
    }

    func testThisProcess() {
        let processes = ProcessTable(), pid = ProcessInfo.processInfo.processIdentifier
        XCTAssertNotNil(processes.start(of: pid, sessionFrom: Date()))
        XCTAssertNil(processes.start(of: pid, sessionFrom: Date(timeIntervalSince1970: 0)))
        XCTAssertTrue(processes.isAlive(pid, startedAt: nil))
    }
}
