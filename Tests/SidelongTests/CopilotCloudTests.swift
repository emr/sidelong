import XCTest
@testable import Sidelong

/// Made-up tasks of GitHub's Copilot cloud agent.
final class CopilotCloudTests: XCTestCase {
    private let now = utc("2026-01-02T12:00:00Z")

    func testWhatTheAPISays() throws {
        let read = try CopilotCloud.tasks(Data("""
            {"tasks": [
                {"id": "t1", "name": "Draw the map", "state": "in_progress", "session_count": 1, "created_at": "2026-01-02T11:00:00Z",
                 "updated_at": "2026-01-02T11:50:00Z", "html_url": "https://github.com/me/atlas-web/tasks/t1", "repository": {"id": 7}},
                {"id": "t2", "name": "Water it", "state": "waiting_for_user", "session_count": 2, "created_at": "2026-01-01T11:00:00Z",
                 "updated_at": "2026-01-02T11:55:00Z", "repository": {"id": 8}},
                {"id": "t3", "state": "a new one", "created_at": "2026-01-01T11:00:00Z"},
                {"id": "t4", "state": "completed", "created_at": "2026-01-02T10:00:00Z", "html_url": "https://example.com/me/atlas-web/tasks/t4"}],
             "total_active_count": 4}
            """.utf8))
        XCTAssertEqual(read.map(\.repository), [7, 8, nil])
        XCTAssertEqual(read.map(\.task), [
            .init(id: "t1", title: "Draw the map", repository: "atlas-web", state: .working, started: utc("2026-01-02T11:00:00Z"),
                  updated: utc("2026-01-02T11:50:00Z"), url: URL(string: "https://github.com/me/atlas-web/tasks/t1")),
            .init(id: "t2", title: "Water it", repository: nil, state: .needsYou, started: nil, updated: utc("2026-01-02T11:55:00Z"), url: nil),
            .init(id: "t4", title: nil, repository: nil, state: .done, started: utc("2026-01-02T10:00:00Z"), updated: utc("2026-01-02T10:00:00Z"), url: nil),
        ])
        XCTAssertThrowsError(try CopilotCloud.tasks(Data(#"{"message": "Not Found"}"#.utf8)))
        XCTAssertThrowsError(try CopilotCloud.tasks(Data()))
    }

    func testWhatTheCommandPrints() {
        let list = CopilotCloud.list(Data("""
            [{"id": "s1", "name": "Draw the map", "state": "IN_PROGRESS", "repository": "me/atlas-web", "createdAt": "2026-01-02T11:00:00Z",
              "updatedAt": "2026-01-02T11:50:00Z", "pullRequestUrl": "https://github.com/me/atlas-web/pull/3"},
             {"id": "s2", "name": "", "state": "failed", "repository": "", "createdAt": "2026-01-02T11:00:00Z", "updatedAt": null, "pullRequestUrl": ""}]
            """.utf8))
        XCTAssertEqual(list, [
            .init(id: "s1", title: "Draw the map", repository: "atlas-web", state: .working, started: utc("2026-01-02T11:00:00Z"),
                  updated: utc("2026-01-02T11:50:00Z"), url: URL(string: "https://github.com/me/atlas-web/pull/3")),
            .init(id: "s2", title: nil, repository: nil, state: .failed, started: utc("2026-01-02T11:00:00Z"), updated: utc("2026-01-02T11:00:00Z"), url: nil),
        ])
        XCTAssertNil(CopilotCloud.list(Data("{}".utf8)))
    }

    func testRow() throws {
        func task(_ state: CopilotCloud.Task.State, id: String? = nil, minutes: Double = 5) -> CopilotCloud.Task {
            .init(id: id ?? state.rawValue, title: "Draw the map", repository: "atlas-web", state: state, started: now - 3600, updated: now - minutes * 60, url: nil)
        }
        XCTAssertNil(CopilotCloud.row([], now: now))
        let all: [CopilotCloud.Task.State] = [.queued, .working, .needsYou, .done, .failed, .timedOut, .stopped, .paused]
        let host = try XCTUnwrap(CopilotCloud.row(all.map { task($0) } + [task(.done, id: "old", minutes: 90)], now: now))
        XCTAssertTrue(host.isCloud)
        XCTAssertEqual(host.sessions.map(\.state), [.queued, .running, .needsYou, .done, .done, .done])
        XCTAssertEqual(host.sessions.map(\.isFailed), [false, false, false, false, true, true])
        XCTAssertEqual(host.sessions[1].since, now - 3600)
        XCTAssertEqual(host.sessions[2].since, now - 300)
        XCTAssertEqual(host.idle.map(\.id), ["copilot-cloud:cancelled", "copilot-cloud:idle", "copilot-cloud:old"])
        // They're on Copilot's card, next to its sessions on this Mac.
        let platforms = PlatformStatus.all(on: [host], now: now)
        XCTAssertEqual(platforms.map(\.platform), [.tool(.copilot)])
        XCTAssertEqual(platforms[0].groups.count, 9)
        XCTAssertEqual(host.sessions[1].historyIds(on: host), ["copilot-cloud:in_progress"])
    }

    func testWhenItsRefused() {
        func isRefused(_ message: String) -> Bool { CopilotCloud.isRefused(CommandLineTool.Failure(message: message)) }
        for m in ["To get started with GitHub CLI, please run: gh auth login", "gh: Bad credentials (HTTP 401)", "gh: Not Found (HTTP 404)"] { XCTAssertTrue(isRefused(m), m) }
        XCTAssertTrue(CopilotCloud.isRefused(CommandLineTool.Failure(message: "gh: It…", output: "gh: It's a long story (HTTP 403)")))
        for m in ["no answer", "unexpected EOF", "gh: Bad Gateway (HTTP 502)", "gh: API rate limit exceeded for user ID 1. (HTTP 403)",
                  "error connecting to api.github.com"] { XCTAssertFalse(isRefused(m), m) }
    }

    func testPace() {
        func wait(_ states: CopilotCloud.Task.State...) -> TimeInterval {
            CopilotCloud.wait(after: states.map { .init(id: "t", title: nil, repository: nil, state: $0, started: nil, updated: nil, url: nil) })
        }
        XCTAssertEqual(wait(.done, .needsYou), 60)
        XCTAssertEqual(wait(.done, .failed), 5 * 60)
        XCTAssertEqual(wait(), 15 * 60)
    }
}
