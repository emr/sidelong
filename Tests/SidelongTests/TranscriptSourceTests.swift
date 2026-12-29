import XCTest
@testable import Sidelong

/// Which of a tool's files are read, and when again.
final class TranscriptSourceTests: XCTestCase {
    private var home: FakeHome!
    private let now = Date()

    override func setUpWithError() throws { home = try FakeHome() }

    private final class Reads: @unchecked Sendable { var files: [String] = [] }

    /// A tool whose files have one word: "over" and "asks" are sessions, "helper" is none, and "half" is still being written.
    private struct Reader: TranscriptReader {
        let tool = AITool.codex, commands: Set<String> = [], root: URL, reads = Reads()
        func files() -> [URL] { AgentFiles.list(root) { $0.pathExtension == "log" } }
        func read(_ file: URL) -> [Transcript]? {
            let id = file.deletingPathExtension().lastPathComponent
            reads.files.append(id)
            var t = Transcript(id: id)
            t.prompt("Go", at: nil)
            switch try? String(contentsOf: file, encoding: .utf8) {
            case "over": t.endTurn(at: nil)
            case "asks": t.ask("a", .answer, "Which map?", at: nil)
            case "helper": return []
            default: return nil
            }
            return [t]
        }
    }

    /// It was written so many seconds ago.
    private func write(_ id: String, _ word: String, _ ago: TimeInterval) throws {
        let file = try home.write("\(id).log", word)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-ago)], ofItemAtPath: file.path)
    }

    func testAWaitingSessionStaysWhateverOthersDo() throws {
        let source = TranscriptSource(Reader(root: home.url))
        func ids(_ source: TranscriptSource, for processes: Int = 0, after seconds: TimeInterval = 0) -> Set<String> {
            Set(source.transcripts(for: processes, now: now.addingTimeInterval(seconds)).map(\.id))
        }
        try write("waits", "asks", 1000)
        for i in 0..<19 { try write("old\(i)", "over", 900 - Double(i)) }
        XCTAssertEqual(ids(source).count, 20)
        for i in 0..<30 { try write("helper\(i)", "helper", 100 - Double(i)) }
        for i in 0..<5 { try write("new\(i)", "over", 200 - Double(i)) }
        XCTAssertEqual(ids(source, after: 10).count, 20, "the folder isn't listed that often")
        let later = ids(source, after: 30)
        XCTAssertEqual(later.count, 21)
        XCTAssertTrue(later.isSuperset(of: (0..<5).map { "new\($0)" } + ["waits", "old18"]), "files without a session don't count")
        XCTAssertFalse(later.contains("old0"))
        try write("waits", "over", 999)
        XCTAssertTrue(ids(source, after: 60).contains("waits"))
        XCTAssertEqual(ids(source, after: 61), later.subtracting(["waits"]), "once it's over, it's like the others")
        // Each running process can have one.
        XCTAssertEqual(ids(TranscriptSource(Reader(root: home.url)), for: 5).count, 25)
        XCTAssertEqual(ids(source, after: 8 * 86400), [], "all are too old")
    }

    func testAFileIsReadAgainWhenItChanges() throws {
        let reader = Reader(root: home.url), source = TranscriptSource(reader)
        func look(_ seconds: TimeInterval = 0) -> [String] {
            reader.reads.files = []
            _ = source.transcripts(now: now.addingTimeInterval(seconds))
            return reader.reads.files
        }
        try write("a", "over", 10)
        try write("b", "helper", 5)
        XCTAssertEqual(look(), ["b", "a"])
        XCTAssertEqual(look(5), [])
        XCTAssertEqual(look(30), [])
        try write("a", "half", 3)
        XCTAssertEqual(look(35), ["a"])
        XCTAssertEqual(source.transcripts(now: now.addingTimeInterval(36)).map(\.turnOver), [true], "what was read before stays")
        XCTAssertEqual(look(37), ["a"], "until it can be read")
        try write("b", "asks", 2)
        XCTAssertEqual(Set(look(38)), ["a", "b"], "a helper's file can become a session's")
    }

    /// The service sends the title of a session after the log's last line, and another program writes it down.
    func testATitleThatComesLater() throws {
        let kimi = "sessions/wd/s1/", grok = "sessions/%2Ftmp%2Fgarden/s2/"
        try home.write(kimi + "agents/main/wire.jsonl", #"{"type":"turn.prompt","time":\#(Int(now.timeIntervalSince1970 * 1000)),"turnId":1,"input":[{"type":"text","text":"Go"}]}"#)
        try home.write(grok + "updates.jsonl", #"{"timestamp":\#(Int(now.timeIntervalSince1970)),"params":{"update":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"Go"}}}}"#)
        for (reader, file, state) in [(KimiTranscripts(root: home.url), kimi + "state.json", { #"{"workDir":"/tmp/garden","title":"\#($0)"}"# }),
                                      (GrokTranscripts(root: home.url), grok + "summary.json", { #"{"info":{"id":"s2","cwd":"/tmp/garden"},"generated_title":"\#($0)"}"# })]
                                     as [(any TranscriptReader, String, (String) -> String)] {
            let source = TranscriptSource(reader)
            func titles() -> [String?] { source.transcripts().map(\.title) }
            try home.write(file, state("Go"))
            XCTAssertEqual(titles(), ["Go"])
            try home.write(file, state("Water the plants"))
            XCTAssertEqual(titles(), ["Water the plants"])
            try home.write(file, String(state("Weed").dropLast(9)))
            XCTAssertEqual(titles(), ["Water the plants"], "it's being written")
            try home.write(file, state("Weed"))
            XCTAssertEqual(titles(), ["Weed"])
            XCTAssertEqual(source.transcripts().first?.cwd, "/tmp/garden")
        }
    }
}
