import XCTest
@testable import Sidelong

/// What Claude Code's files say about its sessions, with made-up ones.
final class ClaudeCodeSourceTests: XCTestCase {
    private var home: FakeHome!

    override func setUpWithError() throws { home = try FakeHome() }

    private func tail(_ lines: String...) -> ClaudeCodeTail { ClaudeCodeTail(Data(lines.joined(separator: "\n").utf8)) }
    private func line(_ role: String, _ blocks: String, _ more: String = "") -> String {
        #"{"type":"\#(role)","timestamp":"2026-01-02T10:00:00.250Z"\#(more),"message":{"role":"\#(role)","content":[\#(blocks)]}}"#
    }
    private func text(_ words: String) -> String { #"{"type":"text","text":"\#(words)"}"# }
    private func use(_ id: String, _ name: String, _ input: String) -> String { #"{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}"# }
    private func result(_ id: String, _ words: String = "ok") -> String { #"{"type":"tool_result","tool_use_id":"\#(id)","content":"\#(words)"}"# }

    private func session(_ more: String = #""status":"busy""#) throws {
        try home.write("sessions/7.json", #"{"pid":7,"sessionId":"s","cwd":"/tmp/garden",\#(more)}"#)
    }
    private func transcript(_ lines: [String], end: String = "\n") throws {
        try home.write("projects/-tmp-garden/s.jsonl", lines.joined(separator: "\n") + end)
    }
    private let processes = ProcessTable([.init(pid: 7, ppid: 1, start: Date(timeIntervalSince1970: 0), comm: "claude")])

    func testWhatItAsksOfSeveral() {
        let agent = line("assistant", use("a", "Task", #"{"description":"Look around"}"#))
        let push = line("assistant", use("p", "Bash", #"{"command":"git push","description":"Publish"}"#))
        let test = line("assistant", use("t", "Bash", #"{"command":"npm test","description":"Run the tests"}"#))
        let both = tail(agent, push, test)
        XCTAssertEqual(both.asks?.ask?.what, "git push", "one after the other, and a subagent never asks")
        XCTAssertEqual(both.asks?.summary, "Bash: Publish")
        XCTAssertEqual(both.pendingTool, "Bash: Run the tests")
        XCTAssertEqual(tail(agent, push, test, line("user", result("p"))).asks?.ask?.what, "npm test")
        XCTAssertEqual(tail(agent).asks?.summary, "Subagent: Look around")
    }

    func testATranscriptThatEndsWithALongLine() throws {
        let before = line("user", text("Look at the picture")) + "\n" + line("assistant", text("Looking.") + "," + use("p", "Read", #"{"file_path":"/tmp/garden.png"}"#)) + "\n"
        for length in [1000, 1_000_000, 2_500_000] {
            let picture = line("user", result("p", String(repeating: "x", count: length))) + "\n"
            for after in ["", #"{"type":"last-prompt","lastPrompt":"Look at the picture"}"# + "\n"] {
                let tail = ClaudeCodeSource.end(of: try home.write("\(length).jsonl", before + picture + after))?.tail
                XCTAssertEqual(tail?.lastEvent, .toolResult, "\(length) \(after)")
                XCTAssertNil(tail?.pendingTool)
            }
        }
        XCTAssertNil(ClaudeCodeSource.end(of: home.folder("none.jsonl")))
    }

    /// Newer versions don't write it in a line of its own.
    func testTheLastPrompt() {
        let end = #"{"type":"last-prompt","leafUuid":"x","sessionId":"s"}"#
        XCTAssertEqual(tail(#"{"type":"user","message":{"content":"Water the plants\nand the lawn"}}"#, end).lastPrompt, "Water the plants and the lawn")
        let picture = #"{"type":"image","source":{}},"# + text("Like this one") + "," + text("<ide_opened_file>x</ide_opened_file>")
        let t = tail(line("assistant", use("a", "Bash", #"{"command":"make"}"#)), line("user", picture), end)
        XCTAssertEqual(t.lastPrompt, "Like this one")
        XCTAssertEqual(t.lastEvent, .prompt)
        XCTAssertNil(t.asks?.summary, "it's not about what came before")
        let others = [line("user", text("A reminder"), #","isMeta":true"#), line("user", text("In short"), #","isCompactSummary":true"#), line("user", text("<task-notification>")),
                      line("user", text("[Request interrupted by user]")), line("user", text("A helper's"), #","isSidechain":true"#), line("user", result("a"))]
        for other in others { XCTAssertEqual(tail(line("user", text("Weed")), other).lastPrompt, "Weed", other) }
        XCTAssertEqual(tail(#"{"type":"last-prompt","lastPrompt":"Weed"}"#).lastPrompt, "Weed", "older versions do")
    }

    func testAReplyWithoutItsMarks() {
        XCTAssertEqual(tail(line("assistant", text(#"## Outcome\n\n**Done.** See `garden.swift`"#))).lastReply, "Done. See garden.swift")
        var t = Transcript(id: "a")
        t.reply("## Outcome\n\n**Done.** See `garden.swift`\n\n", at: nil)
        XCTAssertEqual(t.lastReply, "Done. See garden.swift", "as of every tool")
    }

    func testTheUsersOwnNameComesFirst() throws {
        try session(#""status":"busy","name":"garden-3f","nameSource":"derived""#)
        let title = #"{"type":"ai-title","aiTitle":"Water the plants"}"#, named = #"{"type":"custom-title","customTitle":"Summer"}"#
        let source = ClaudeCodeSource(root: home.url)
        XCTAssertEqual(source.scan(processes).map(\.name), [nil], "made up from the folder's")
        try transcript([title])
        XCTAssertEqual(source.scan(processes).map(\.title), ["Water the plants"])
        try transcript([title, named, title])
        XCTAssertEqual(source.scan(processes).map(\.title), ["Summer"])
        try transcript([title, named, title, #"{"type":"custom-title","customTitle":""}"#])
        XCTAssertEqual(source.scan(processes).map(\.title), ["Water the plants"], "the user took it off again")
        try session(#""status":"busy","name":"summer""#)
        XCTAssertEqual(source.scan(processes).map(\.name), ["summer"])
    }

    /// It's read from its end once, and then only what's new.
    func testATranscriptThatGrows() throws {
        try session()
        let source = ClaudeCodeSource(root: home.url)
        var lines = [line("user", text("Weed")), line("assistant", use("a", "Task", #"{"description":"Look around"}"#))]
        try transcript(lines)
        XCTAssertEqual(source.scan(processes).first?.pendingTool, "Subagent: Look around")
        // The last line is still being written.
        let more = line("assistant", use("b", "Bash", #"{"command":"make","description":"Dig"}"#))
        try transcript(lines + [String(more.prefix(60))], end: "")
        XCTAssertEqual(source.scan(processes).first?.pendingTool, "Subagent: Look around")
        lines.append(more)
        try transcript(lines)
        XCTAssertEqual(source.scan(processes).first?.pendingTool, "Bash: Dig")
        lines.append(line("user", result("b")))
        try transcript(lines)
        XCTAssertEqual(source.scan(processes), ClaudeCodeSource(root: home.url).scan(processes))
        // More of the helper's work than is ever read from the end.
        lines += Array(repeating: line("assistant", text(String(repeating: "x", count: 100_000)), #","isSidechain":true"#), count: 110)
        try transcript(lines)
        XCTAssertEqual(source.scan(processes).first?.pendingTool, "Subagent: Look around")
        XCTAssertNil(ClaudeCodeSource(root: home.url).scan(processes).first?.pendingTool, "it's too far back")
        // Another file in its place.
        try transcript([line("user", text("Rest"))])
        XCTAssertEqual(source.scan(processes).first?.lastPrompt, "Rest")
        XCTAssertNil(source.scan(processes).first?.pendingTool)
        // One that's gone is read anew when it comes back.
        try FileManager.default.removeItem(at: home.folder("sessions/7.json"))
        XCTAssertEqual(source.scan(processes), [])
        try session()
        XCTAssertEqual(source.scan(processes).first?.lastPrompt, "Rest")
    }

    func testWhatItsCommandsDo() {
        func ran(_ n: Int) -> String { line("assistant", use("\(n)", "Bash", #"{"command":"make \#(n)","description":"Step \#(n)"}"#)) }
        var t = tail(ran(0))
        for n in 1...60 { t.read(Data(ran(n).utf8)) }
        t.forgetCommands(but: ["make 0"])
        XCTAssertEqual(t.description(of: "make 0"), "Step 0", "it still runs")
        XCTAssertNil(t.description(of: "make 5"))
        XCTAssertEqual(t.description(of: "make 60"), "Step 60")
        t.read(Data(line("assistant", use("x", "Bash", #"{"command":"make 60","description":"Once more"}"#)).utf8))
        XCTAssertEqual(t.description(of: "make 60"), "Once more")
    }

    /// A word that a later version may bring isn't the end of the work.
    func testAStatusThatIsntKnown() {
        func status(_ word: String?, _ tail: ClaudeCodeTail, tempo: String? = nil, after seconds: TimeInterval = 5) -> AgentSession.Status {
            ClaudeCodeSource.status(word, tempo: tempo, tail, now: utc("2026-01-02T10:00:00Z").addingTimeInterval(seconds))
        }
        let calling = tail(line("assistant", use("a", "Bash", #"{"command":"make"}"#))), replied = tail(line("assistant", text("Done.")))
        let over = tail(line("assistant", text("Done.")), #"{"type":"system","subtype":"turn_duration"}"#)
        for word in ["waiting", "busy", "shell", "idle"] { XCTAssertEqual(status(word, calling).rawValue, word) }
        XCTAssertEqual(status("idle", calling, tempo: "blocked"), .waiting)
        for word in ["compacting", nil] {
            XCTAssertEqual(status(word, calling), .busy)
            XCTAssertEqual(status(word, calling, after: 700), .idle)
            XCTAssertEqual(status(word, replied), .busy)
            XCTAssertEqual(status(word, replied, after: 70), .idle)
            XCTAssertEqual(status(word, over), .idle)
            XCTAssertEqual(status(word, ClaudeCodeTail()), .idle)
        }
    }

    func testAnotherFolder() throws {
        let pid = getpid()
        try home.write("sessions/\(pid).json", #"{"pid":\#(pid),"sessionId":"s","cwd":"/tmp/garden","status":"busy"}"#)
        try home.write("projects/-tmp-garden/s.jsonl", #"{"type":"ai-title","aiTitle":"Water the plants"}"# + "\n")
        let found = ClaudeCodeSource(root: home.url).scan(ProcessTable())
        XCTAssertEqual(found.map(\.sessionId), ["s"])
        XCTAssertEqual(found.first?.title, "Water the plants")
    }
}
