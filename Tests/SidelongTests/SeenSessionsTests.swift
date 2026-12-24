import XCTest
@testable import Sidelong

/// A card goes away once its session was opened, and comes back for the next question.
final class SeenSessionsTests: XCTestCase {
    private let start = utc("2026-01-02T09:00:00Z")
    private var alerts = ClaudeCloud.Alerts()
    private var seen = SeenSessions()

    private func session(_ source: RuntimeSession.Source, _ id: String = "line", since: Date? = nil,
                         local status: AgentSession.Status? = nil, _ localSince: Date? = nil) -> RuntimeSession {
        let local = status.map {
            AgentSession(id: "tool", tool: .claudeCode, cwd: "/tmp", project: "tmp", status: $0, since: localSince)
        }
        return RuntimeSession(id: id, source: source, agent: "Garden", title: nil, state: .needsYou, since: since, folder: nil,
                              local: local)
    }

    private func read(_ state: ClaudeProjectsClient.Thread.State, at date: Date) {
        alerts.update([ClaudeProjectsClient.Thread(id: "line", project: "Garden", title: nil, state: state, since: start, url: nil,
                                                   sessions: [])], now: date)
    }

    private func open(_ s: RuntimeSession) { seen.insert(s.question(projects: alerts)) }

    /// What happens to the marks whenever the rows are made.
    private func isSeen(_ s: RuntimeSession, isRead: Bool = false) -> Bool {
        seen.update(s, projects: alerts, isRead: isRead)
        return seen.contains(s.question(projects: alerts))
    }

    func testNextQuestion() {
        let first = session(.local, "tool", since: start, local: .waiting, start)
        XCTAssertFalse(isSeen(first))
        open(first)
        XCTAssertTrue(isSeen(first))
        XCTAssertFalse(isSeen(session(.local, "tool", since: start + 4, local: .waiting, start + 4)))
        seen.remove(first.alertIds)
        XCTAssertFalse(isSeen(first), "it went on in between")
    }

    func testWithoutADate() {
        open(session(.multica))
        XCTAssertTrue(isSeen(session(.multica)))
        XCTAssertFalse(isSeen(session(.multica, "other")))
    }

    /// The cloud's state is up to a minute old, so it still says that a thread needs the user after they answered.
    func testCloudThreadOnThisMac() {
        read(.working, at: start - 30)
        open(session(.claudeProjects, local: .waiting, start))
        read(.needsYou, at: start + 15)
        XCTAssertTrue(isSeen(session(.claudeProjects, local: .waiting, start)))
        XCTAssertTrue(isSeen(session(.claudeProjects, local: .busy, start + 20)), "answered, but the cloud lags")
        XCTAssertFalse(isSeen(session(.claudeProjects, local: .waiting, start + 40)), "the next question")
    }

    func testCloudThread() {
        read(.working, at: start)
        read(.needsYou, at: start + 20)
        open(session(.claudeProjects))
        read(.needsYou, at: start + 40)
        XCTAssertTrue(isSeen(session(.claudeProjects)))
        read(.working, at: start + 60)
        read(.needsYou, at: start + 80)
        XCTAssertFalse(isSeen(session(.claudeProjects)), "it asks again without a new reply")
    }

    /// The user looked at the thread itself instead of tapping its card.
    func testReadThread() {
        read(.working, at: start)
        read(.needsYou, at: start + 20)
        XCTAssertFalse(isSeen(session(.claudeProjects)))
        XCTAssertTrue(isSeen(session(.claudeProjects), isRead: true))
        XCTAssertTrue(isSeen(session(.claudeProjects)), "marked as unread again, without a new reply")
        read(.working, at: start + 40)
        read(.needsYou, at: start + 60)
        XCTAssertFalse(isSeen(session(.claudeProjects)))
    }

    func testPromptOnThisMacInAReadThread() {
        read(.working, at: start)
        read(.needsYou, at: start + 20)
        XCTAssertFalse(isSeen(session(.claudeProjects, local: .waiting, start + 10), isRead: true), "the thread doesn't show it")
        seen = SeenSessions()
        XCTAssertTrue(isSeen(session(.claudeProjects, local: .busy, start + 25), isRead: true))
        XCTAssertFalse(isSeen(session(.claudeProjects, local: .waiting, start + 30), isRead: true), "asked after it went on")
    }

    /// Turned off and on: what waits at the first reading has no real date.
    func testCloudStartsAgain() {
        read(.needsYou, at: start)
        open(session(.claudeProjects))
        seen.remove(["line"])
        alerts = ClaudeCloud.Alerts()
        read(.needsYou, at: start + 60)
        XCTAssertFalse(isSeen(session(.claudeProjects)))
    }

    /// Orca's line for a session is read a little later than the session itself.
    func testLineFoundLater() {
        open(session(.local, "tool", since: start, local: .waiting, start))
        XCTAssertTrue(isSeen(session(.orca, since: start + 3, local: .waiting, start)))
        XCTAssertTrue(isSeen(session(.orca, since: start + 3)))
        XCTAssertFalse(isSeen(session(.orca, since: start + 60)))
    }
}
