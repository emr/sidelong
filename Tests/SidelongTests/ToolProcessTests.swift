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

    /// The same as in the agent's TestNames (agent/internal/sessions/sessions_test.go).
    func testWhatAScriptIsCalled() {
        let modules = "/x/lib/node_modules"
        for (name, arguments) in ["gemini": ["node", "/usr/local/bin/gemini"], "tool": ["node", "--flag", "\(modules)/@acme/tool/dist/index.js"], "kimi-code": ["kimi-code"],
                                  "pi-coding-agent": ["node", "\(modules)/@earendil-works/pi-coding-agent/dist/bundle/cli.js"], "node": ["node"],
                                  "omp": ["bun", "\(modules)/@oh-my-pi/pi-coding-agent/dist/cli.js"], "vibe": ["/opt/x/Python", "-u", "/opt/x/bin/vibe"]] {
            XCTAssertEqual(ProcessNames.name(of: "node", arguments), name)
        }
        // Qwen Code's own installer, pnpm and npm.
        for script in ["/Users/me/.local/lib/qwen-code/lib/cli-entry.js", "\(modules)/@qwen-code/qwen-code/cli-entry.js", "\(modules)/@qwen-code/qwen-code/dist/cli.js", "/usr/local/bin/qwen"] {
            XCTAssertTrue(QwenTranscripts().commands.contains(ProcessNames.name(of: "node", ["/x/node", script])), script)
        }
    }

    func testProcessesByName() {
        let table = ProcessTable([.init(pid: 10, ppid: 1, start: Date(), comm: "codex"), .init(pid: 11, ppid: 10, start: Date(), comm: "codex"), .init(pid: 12, ppid: 1, start: Date(), comm: "zsh")])
        XCTAssertEqual(Set(table.called("codex").map(\.pid)), [10, 11])
        XCTAssertEqual(table.called("vibe").count, 0)
    }

    func testThisProcess() {
        let processes = ProcessTable(), pid = ProcessInfo.processInfo.processIdentifier
        XCTAssertNotNil(processes.start(of: pid, sessionFrom: Date()))
        XCTAssertNil(processes.start(of: pid, sessionFrom: Date(timeIntervalSince1970: 0)))
        XCTAssertTrue(processes.isAlive(pid, startedAt: nil))
    }
}
