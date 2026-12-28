import XCTest
@testable import Sidelong

/// What an agent asks the user.
final class AgentTextTests: XCTestCase {
    func testTheCommandBehindADescription() {
        let command = "npm test -- --watch=false"
        XCTAssertEqual(AgentText.ask("Bash", ["command": command, "description": "Run the tests"])?.what, command)
        XCTAssertNil(AgentText.ask("Bash", ["command": command]), "the summary has it already")
        XCTAssertEqual(AgentText.ask("Bash", ["command": "cd web\nnpm test"])?.what, "cd web\nnpm test")
        XCTAssertEqual(AgentText.ask("Edit", ["file_path": "/tmp/atlas/README.md"])?.what, "/tmp/atlas/README.md")
        XCTAssertNil(AgentText.ask("WebSearch", ["query": "tides"]))
        let long = AgentText.ask("Bash", ["command": "cat > notes.txt" + String(repeating: " word", count: 200) + " && rm -rf build", "description": "Write notes"])?.what
        XCTAssertEqual(long?.count, 423)
        XCTAssertEqual(long?.hasPrefix("cat > notes.txt word"), true)
        XCTAssertEqual(long?.hasSuffix(" && rm -rf build"), true, "how it ends matters as much")
        let lines = (1...30).map { "echo \($0)" }.joined(separator: "\n")
        XCTAssertEqual(AgentText.ask("Bash", ["command": lines])?.what?.components(separatedBy: "\n").suffix(5), ["…", "echo 27", "echo 28", "echo 29", "echo 30"])
    }

    func testWhatItAsksOfSeveral() {
        func tail(_ lines: String...) -> ClaudeCodeSource.Tail { ClaudeCodeSource.parse(Data(lines.joined(separator: "\n").utf8)) }
        func use(_ id: String, _ name: String, _ input: String) -> String {
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
        }
        let agent = use("a", "Task", #"{"description":"Look around"}"#)
        let push = use("p", "Bash", #"{"command":"git push","description":"Publish"}"#), test = use("t", "Bash", #"{"command":"npm test","description":"Run the tests"}"#)
        let done = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"p","content":"ok"}]}}"#
        let both = tail(agent, push, test)
        XCTAssertEqual(both.asks?.ask?.what, "git push", "one after the other, and a subagent never asks")
        XCTAssertEqual(both.asks?.summary, "Bash: Publish")
        XCTAssertEqual(both.pendingTool, "Bash: Run the tests")
        XCTAssertEqual(tail(agent, push, test, done).asks?.ask?.what, "npm test")
        XCTAssertEqual(tail(agent).asks?.summary, "Subagent: Look around")
    }

    func testAClaudeCodeTranscriptThatEndsWithALongLine() throws {
        let home = try FakeHome()
        func line(_ type: String, _ content: String) -> String { #"{"type":"\#(type)","message":{"role":"\#(type)","content":[\#(content)]}}"# + "\n" }
        let before = line("user", #"{"type":"text","text":"Look at the picture"}"#)
            + line("assistant", #"{"type":"text","text":"Looking."},{"type":"tool_use","id":"p","name":"Read","input":{"file_path":"/tmp/garden.png"}}"#)
        for length in [1000, 1_000_000, 2_500_000] {
            let picture = line("user", #"{"type":"tool_result","tool_use_id":"p","content":"\#(String(repeating: "x", count: length))"}"#)
            for after in ["", #"{"type":"last-prompt","lastPrompt":"Look at the picture"}"# + "\n"] {
                let tail = ClaudeCodeSource.parseTail(try home.write("\(length).jsonl", before + picture + after))
                XCTAssertEqual(tail.lastEvent, .toolResult, "\(length) \(after)")
                XCTAssertNil(tail.pendingTool)
            }
        }
    }

    func testClaudeCodeInAnotherFolder() throws {
        let home = try FakeHome(), pid = getpid()
        try home.write("sessions/\(pid).json", #"{"pid":\#(pid),"sessionId":"s","cwd":"/tmp/garden","status":"busy"}"#)
        try home.write("projects/-tmp-garden/s.jsonl", #"{"type":"ai-title","aiTitle":"Water the plants"}"# + "\n")
        let found = ClaudeCodeSource(root: home.url).scan(ProcessTable())
        XCTAssertEqual(found.map(\.sessionId), ["s"])
        XCTAssertEqual(found.first?.title, "Water the plants")
    }

    func testTheChoicesOfAQuestion() {
        let input: [String: Any] = ["questions": [["question": "Which one?", "options": [["label": "The first", "description": "Quick"], ["label": "The second"]]]]]
        XCTAssertEqual(AgentText.ask("AskUserQuestion", input), AgentAsk(choices: ["The first", "The second"]))
        XCTAssertNil(AgentText.ask("AskUserQuestion", ["questions": [["question": "What?"]]]))
        let two: [String: Any] = ["questions": [["question": "Which?", "options": [["label": "This"]]], ["question": "Now?", "options": [["label": "Yes"]]]]]
        XCTAssertEqual(AgentText.ask("AskUserQuestion", two), AgentAsk(choices: ["This"], more: 1))
    }
}
