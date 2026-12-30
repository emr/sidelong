import XCTest
@testable import Sidelong

/// The answers of Claude's Projects service, with made-up projects.
final class ClaudeProjectsTests: XCTestCase {
    private let project = ClaudeProjectsClient.Project(id: "chan_1", name: "Garden", lastActivity: nil)

    func testProjects() {
        let projects = ClaudeProjectsService.projects(json(#"""
            {"data":[{"id":"chan_1","name":"Garden","archived_at":null,"last_activity_at":"2026-01-02T09:00:00Z","membership":{"role":"owner"}},
                     {"id":"chan_2","name":"Kitchen","last_activity_at":"2026-01-02T10:00:00Z","membership":{"role":"owner"}},
                     {"id":"chan_3","name":"Archived","archived_at":"2026-01-01T00:00:00Z","membership":{"role":"owner"}},
                     {"id":"chan_4","name":"Someone else's","membership":null},
                     {"id":"../chan_5","name":"Not an id","membership":{"role":"owner"}}]}
            """#))
        XCTAssertEqual(projects?.filter { !$0.isArchived }.map(\.name), ["Kitchen", "Garden"])
        XCTAssertEqual(projects?.filter(\.isArchived).map(\.name), ["Archived"])
        XCTAssertEqual(projects?.first?.lastActivity, utc("2026-01-02T10:00:00Z"))
        XCTAssertNil(ClaudeProjectsService.projects(json(#"{"error":"changed"}"#)))
    }

    func testThreadStates() {
        let threads = ClaudeProjectsClient.threads(json(#"""
            {"sections":[
              {"status":"needs_input","data":[{"id":"a","thread_status":"needs_input","thread_any_session_working":true}]},
              {"status":"working","data":[{"id":"b","thread_any_session_working":true},{"id":"a","thread_status":"needs_input"}]},
              {"status":"failed","data":[{"id":"c","thread_status":"failed"}]},
              {"status":"idle","data":[{"id":"d","thread_status":"idle"},{"id":"e","thread_status":"idle","thread_waits_on_live_prompt":true}]},
              {"status":"resolved","data":[{"id":"f","thread_status":"resolved"},{"id":"g","thread_status":"resolved","thread_any_session_working":true}]},
              {"status":"archived"}]}
            """#), of: project)
        XCTAssertEqual(threads?.map(\.id), ["a", "b", "c", "d", "e", "g"])
        XCTAssertEqual(threads?.map(\.state), [.needsYou, .working, .failed, .quiet, .needsYou, .working])
        XCTAssertNil(ClaudeProjectsClient.threads(json(#"{"data":[]}"#), of: project))
    }

    func testReadThreads() {
        let threads = ClaudeProjectsClient.threads(json(#"""
            {"sections":[{"status":"needs_input","data":[
                           {"id":"a","has_unread":false,"thread_waits_on_live_prompt":false},
                           {"id":"b","has_unread":true,"thread_waits_on_live_prompt":false},
                           {"id":"c","has_unread":false},
                           {"id":"d","has_unread":false,"thread_waits_on_live_prompt":true},
                           {"id":"f","has_unread":false,"thread_waits_on_live_prompt":false,"open_decisions":[{"id":"x"}]}]},
                         {"status":"failed","data":[{"id":"e","has_unread":false,"thread_waits_on_live_prompt":false}]}]}
            """#), of: project)
        XCTAssertEqual(threads?.map(\.isRead), [true, false, false, false, false, false])
        XCTAssertEqual(threads?.map(\.isPrompt), [false, false, false, true, false, false])
    }

    func testThreadsThatAreReady() {
        let threads = ClaudeProjectsClient.threads(json(#"""
            {"sections":[{"status":"idle","data":[
              {"id":"a","thread_status":"review_ready","has_unread":false,"thread_waits_on_live_prompt":false},
              {"id":"b","thread_status":"idle","bound_sessions":[{"id":"cse_1","status_bucket":"review_ready"}]},
              {"id":"c","thread_status":"idle","bound_sessions":[{"id":"cse_2","status_bucket":"completed"}]},
              {"id":"d","thread_status":"working","bound_sessions":[{"id":"cse_3","status_bucket":"review_ready"}]}]}]}
            """#), of: project)
        XCTAssertEqual(threads?.map(\.state), [.ready, .ready, .quiet, .working])
        XCTAssertEqual(threads?.map(\.isRead), [true, false, false, false])
    }

    func testSteps() {
        let threads = ClaudeProjectsClient.threads(json(#"""
            {"sections":[{"status":"working","data":[
              {"id":"a","bound_sessions":[{"id":"cse_1"},{"id":"cse_2","steps_completed":"5","steps_total":"8"}]},
              {"id":"b","bound_sessions":[{"id":"cse_3","steps_completed":9,"steps_total":8}]},
              {"id":"c","bound_sessions":[{"id":"cse_4","steps_completed":"0","steps_total":"0"}]}]}]}
            """#), of: project)
        XCTAssertEqual(threads?.map(\.steps), [.init(done: 5, total: 8), .init(done: 8, total: 8), nil])
    }

    func testIcons() {
        XCTAssertEqual(["🌊", "🗺️", "👩‍🌾", "1", "leaf", "", "é"].map(ClaudeProjectsService.emoji), ["🌊", "🗺️", "👩‍🌾", nil, nil, nil, nil])
        let projects = ClaudeProjectsService.projects(json(#"{"data":[{"id":"a","name":"Garden","icon":"🌱","membership":{}},{"id":"b","name":"Kitchen","icon":"pot","membership":{}}]}"#))
        XCTAssertEqual(projects?.map(\.emoji), ["🌱", nil])
        XCTAssertEqual(ClaudeProjectsClient.threads(json(#"{"sections":[{"status":"idle","data":[{"id":"t"}]}]}"#), of: projects![0])?.first?.emoji, "🌱")
    }

    func testThreadDetails() {
        let threads = ClaudeProjectsClient.threads(json(#"""
            {"sections":[{"status":"idle","data":[
              {"id":"a","body":"Private words","created_at":"2026-01-02T08:00:00Z","last_reply_at":"2026-01-02T09:00:00Z",
               "bound_sessions":[{"id":"cse_01abc","title":"Water the plants"}],"thread_url":"https://claude.ai/code/project/chan_1?thread=a"},
              {"id":"b","created_at":"2026-01-02T08:00:00Z","bound_sessions":[],"thread_url":"/code/project/chan_1?thread=b"},
              {"id":"c","thread_url":"https://claude.ai.example.com/x"},{"id":"d","thread_url":"file:///etc/hosts"}]}]}
            """#), of: project)
        XCTAssertEqual(threads?.map(\.title), ["Water the plants", nil, nil, nil])
        XCTAssertEqual(threads?.map(\.since), [utc("2026-01-02T09:00:00Z"), utc("2026-01-02T08:00:00Z"), nil, nil])
        XCTAssertEqual(threads?.map { $0.url?.absoluteString },
                       ["https://claude.ai/code/project/chan_1?thread=a", "https://claude.ai/code/project/chan_1?thread=b", nil, nil])
        XCTAssertEqual(threads?.first?.project, "Garden")
        XCTAssertEqual(threads?.first?.sessions, ["01abc"])
    }
}
