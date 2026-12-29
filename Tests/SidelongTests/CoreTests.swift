import SwiftUI
import XCTest
@testable import Sidelong

final class CoreTests: XCTestCase {
    func testTimestamps() {
        let expected = utc("2026-02-28T22:30:00Z")
        for text in ["2026-02-28T22:30:00Z", "2026-02-28 22:30:00", "2026-03-01T00:30:00+02:00", "2026-02-28T17:00:00.000000-0530", "1772317800", "1772317800000"] {
            XCTAssertEqual(Timestamp.parse(text), expected, text)
        }
        XCTAssertEqual(Timestamp.parse("2024-02-29T00:00:00Z"), utc("2024-02-29T00:00:00Z"))
        for text in ["", "yesterday", "2026-13-01T00:00:00Z", "2026-02-28"] { XCTAssertNil(Timestamp.parse(text), text) }
        for far in [1e15, 1e30, "1e30"] as [Any] { XCTAssertNil(Timestamp.parse(far), "\(far)") }
    }

    func testModelNames() {
        for (model, name) in [
            ("claude-opus-5-5", "Opus 5.5"), ("claude-haiku-4-5-20251001", "Haiku 4.5"), ("anthropic/claude-sonnet-5.6", "Sonnet 5.6"),
            ("gpt-5.2-codex", "GPT-5.2 Codex"), ("gpt-4o-2024-08-06", "GPT-4o"), ("google/gemini-3-pro", "Gemini 3 Pro"), ("grok-5", "Grok 5"), ("", ""),
        ] { XCTAssertEqual(ModelName.display(model), name) }
    }

    func testEndsOfAFileAreWholeLines() throws {
        let home = try FakeHome()
        let file = try home.write("a.jsonl", (0..<100).map { #"{"n":\#($0)}"# }.joined(separator: "\n"))
        let ends = try XCTUnwrap(JSONFile.ends(file, head: 25, tail: 25))
        var first: [Int] = [], last: [Int] = []
        JSONFile.lines(ends.head) { first.append($0.count("n")) }
        JSONFile.lines(ends.tail) { last.append($0.count("n")) }
        XCTAssertEqual(first, [0, 1, 2])
        XCTAssertEqual(last, [98, 99])
        let end = try XCTUnwrap(JSONFile.ends(file, head: 0, tail: 25))
        XCTAssertEqual(end.head.count, 0)
        XCTAssertEqual(end.tail, ends.tail)
        XCTAssertEqual(JSONFile.ends(file, head: 0, tail: 4).map { String(decoding: $0.tail, as: UTF8.self) }, #"{"n":99}"#, "at least the last line")
    }

    func testLinesWithOneOfTheMarkers() {
        func found(_ text: String, _ markers: [String] = []) -> [Int] {
            var all: [Int] = []
            JSONFile.lines(Data(text.utf8), containing: markers) { all.append($0.count("n")) }
            return all
        }
        let text = "{\"n\":1}\n\n{\"n\":2,\"a\":0}\n[3]\n{\"n\":4,\"b\":0}\n{\"n\":5,\"a\":"
        XCTAssertEqual(found(text), [1, 2, 4], "without what's no object or still being written")
        XCTAssertEqual(found(text, ["\"a\""]), [2])
        XCTAssertEqual(found(text, ["\"a\"", "\"b\""]), [2, 4])
        XCTAssertEqual(found(text, [text + "more"]), [])
        XCTAssertEqual(found(""), [])
        XCTAssertEqual(found("\n\n"), [])
        // A part of other data has indexes of its own.
        var part: [Int] = []
        JSONFile.lines(Data(text.utf8).dropFirst(9)) { part.append($0.count("n")) }
        XCTAssertEqual(part, [2, 4])
    }

    func testAGrowingFileIsReadFromWhereItEnded() throws {
        let home = try FakeHome()
        var file = GrowingFile()
        func read(_ text: String) throws -> String {
            let new = try XCTUnwrap(file.read(home.write("a.log", text)))
            return (new.isMore ? "+" : "") + String(decoding: new.lines, as: UTF8.self)
        }
        XCTAssertNil(file.read(home.folder("missing")))
        XCTAssertEqual(try read("one"), "one")
        XCTAssertEqual(try read("one\ntwo\nthr"), "one\ntwo\nthr", "there was no whole line yet")
        XCTAssertEqual(try read("one\ntwo\nthree\n"), "+three\n")
        XCTAssertEqual(try read("one\ntwo\nthree\n"), "+")
        XCTAssertEqual(try read("one\nTWO\nthree\nfour\n"), "one\nTWO\nthree\nfour\n", "another file")
        XCTAssertEqual(try read("one\n"), "one\n")
        let long = String(repeating: "x", count: 1000) + "\n"
        XCTAssertEqual(try read("one\n" + long), "+" + long)
        XCTAssertEqual(try read("one\n" + long + "two\n"), "+two\n")
    }

    func testCompactNumbers() {
        XCTAssertEqual([0, 950, 1000, 12_300, 999_949, 999_950, 4_500_000, 999_950_000, 1_250_000_000].map(Fmt.compact),
                       ["0", "950", "1.0K", "12.3K", "999.9K", "1.0M", "4.5M", "1.00B", "1.25B"])
    }

    func testTimesInWords() {
        for time in [0, 60, 14 * 60, 3600, 2 * 3600 + 5 * 60, 26 * 3600, 48 * 3600] as [TimeInterval] {
            XCTAssertFalse(Fmt.spoken(Fmt.duration(time)).contains("0"), Fmt.duration(time))
        }
        XCTAssertEqual(["<1m", "1m", "14m", "1h 00m", "2h 05m", "1d 02h", "3d", "now", "2h ago"].map(Fmt.spoken),
                       ["less than a minute", "1 minute", "14 minutes", "1 hour", "2 hours 5 minutes", "1 day 2 hours", "3 days", "now", "2 hours ago"])
    }

    // MARK: What's worth a line

    func testTroubleIsToldOnceItLasts() {
        let start = utc("2026-01-02T10:00:00Z")
        func failing(at seconds: [TimeInterval]) -> Trouble? { seconds.reduce(nil) { Trouble("Offline \(Int($1))", after: $0, now: start + $1) } }
        XCTAssertNil(failing(at: [0])?.line)
        XCTAssertNil(failing(at: [0, 300, 599])?.line)
        XCTAssertEqual(failing(at: [0, 300, 600])?.line, "Offline 600")
        // The first try in the morning, when the last one was in the evening.
        XCTAssertNil(failing(at: [0, 300, 9 * 3600])?.line)
        XCTAssertNil(failing(at: [0, 300, 9 * 3600, 9 * 3600 + 60])?.line)
        // What needs the user, and what they asked for. It then stays until it works.
        let asked = Trouble("Key rejected", atOnce: true, after: nil, now: start)
        XCTAssertEqual(asked.line, "Key rejected")
        XCTAssertEqual(Trouble("Offline", after: asked, now: start + 60).line, "Offline")
    }

    // MARK: Costs

    func testOpenAICost() {
        let day = #""start_time":1767312000"#
        let rows = OpenAICost.rows(
            usage: [JSONFile.object(#"{\#(day),"results":[{"model":"gpt-6-2026-01-01","input_tokens":100,"input_cached_tokens":60,"output_tokens":5,"num_model_requests":2}]}"#)!],
            cost: [JSONFile.object(#"{\#(day),"results":[{"line_item":"gpt-6-2026-01-01, input_tokens","amount":{"value":"0.25","currency":"usd"}},{"line_item":"gpt-6-2026-01-01, output_tokens","amount":{"value":0.5}}]}"#)!])
        XCTAssertEqual(rows, [CostRow(day: utc("2026-01-02T00:00:00Z"), model: "GPT-6", usd: 0.75, tokens: 105)])
    }

    func testAnthropicCost() {
        let start = #""starting_at":"2026-01-02T00:00:00Z","group":{"model":"claude-opus-5-5"}"#
        let rows = AnthropicCost.rows(usage: [JSONFile.object(#"{\#(start),"usage":{"total_tokens":105,"cache_read_input_tokens":60,"output_tokens":5,"requests":2}}"#)!],
                                      cost: [JSONFile.object(#"{\#(start),"cost":{"amount":"41280.000000"}}"#)!])
        XCTAssertEqual(rows.first?.usd, 412.8)
        XCTAssertEqual(rows.first?.model, "Opus 5.5")
    }

    func testOpenRouterCost() {
        let rows = OpenRouterCost.rows([JSONFile.object(#"{"date":"2026-01-02","model":"openai/gpt-6","usage":1.5,"requests":3,"prompt_tokens":10,"completion_tokens":2,"cached_tokens":4}"#)!])
        XCTAssertEqual(rows, [CostRow(day: utc("2026-01-02T00:00:00Z"), model: "GPT-6", usd: 1.5, tokens: 12)])
    }

    @MainActor
    func testDaysWithoutUseKeepTheirPlace() {
        func part(_ value: Double) -> BarPart { BarPart(value: value, color: .blue) }
        let days = DayBar.last(4, until: utc("2026-01-02T12:00:00Z"), in: .utc, [
            (utc("2026-01-02T01:00:00Z"), part(1)), (utc("2026-01-02T02:00:00Z"), part(2)), (utc("2025-12-31T23:00:00Z"), part(3)),
            (utc("2025-12-29T23:00:00Z"), part(4)), (utc("2026-01-03T00:00:00Z"), part(5)),
        ])
        XCTAssertEqual(days.map(\.total), [0, 3, 0, 3])
        XCTAssertEqual(days[3].parts.map(\.value), [1, 2])
    }

    func testShortToolNames() {
        XCTAssertEqual([AITool.claudeCode, .codex, .gemini, .grok, .openCode].map(\.shortName), ["Claude", "Codex", "Gemini", "Grok", "OpenCode"])
    }
}
