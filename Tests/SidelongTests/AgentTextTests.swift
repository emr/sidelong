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

    func testTheChoicesOfAQuestion() {
        let input: [String: Any] = ["questions": [["question": "Which one?", "options": [["label": "The first", "description": "Quick"], ["label": "The second"]]]]]
        XCTAssertEqual(AgentText.ask("AskUserQuestion", input), AgentAsk(choices: ["The first", "The second"]))
        XCTAssertNil(AgentText.ask("AskUserQuestion", ["questions": [["question": "What?"]]]))
        let two: [String: Any] = ["questions": [["question": "Which?", "options": [["label": "This"]]], ["question": "Now?", "options": [["label": "Yes"]]]]]
        XCTAssertEqual(AgentText.ask("AskUserQuestion", two), AgentAsk(choices: ["This"], more: 1))
    }
}
