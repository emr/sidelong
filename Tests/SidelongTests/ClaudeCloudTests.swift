import XCTest
@testable import Sidelong

/// Reading Claude Projects from a made-up service, and what's shown of it.
final class ClaudeCloudTests: XCTestCase {
    private typealias Client = ClaudeProjectsClient
    private typealias Response = PrivateRequest.Response

    /// Answers by path, and what was asked.
    private final class Service: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String: Response] = [:]
        private var log: [String] = []
        /// Runs before each answer.
        var onAsk: (@Sendable (String) -> Void)?
        /// These never answer.
        var silent: Set<String> = []

        /// What was asked since the last call.
        func asked() -> [String] { lock.withLock { defer { log = [] }; return log } }
        func set(_ path: String, status: Int = 200, retryAfter: TimeInterval? = nil, _ json: String = "{}") {
            lock.withLock { answers[path] = Response(status: status, json: JSONFile.object(json), retryAfter: retryAfter) }
        }
        func answer(_ url: URL) throws -> Response {
            let path = String(url.absoluteString.dropFirst("https://api.anthropic.com/v1/code/channels".count))
            onAsk?(path)
            return try lock.withLock {
                log.append(path)
                if silent.contains(path) { throw URLError(.timedOut) }
                return answers[path] ?? Response(status: 404, json: nil, retryAfter: nil)
            }
        }
        func setProjects(_ ids: [String], activity: String = "2026-01-02T09:00:00Z") {
            let rows = ids.map { #"{"id":"\#($0)","name":"\#($0)","last_activity_at":"\#(activity)","membership":{}}"# }
            set("?scope=all", #"{"data":[\#(rows.joined(separator: ","))]}"#)
        }
        func setThreads(_ project: String, _ status: String) {
            set("/\(project)/threads", #"{"sections":[{"status":"\#(status)","data":[{"id":"\#(project)-t"}]}]}"#)
        }
    }

    private let now = utc("2026-01-02T10:00:00Z")

    private func makeClient(_ service: Service, expires: Date? = nil) -> Client {
        Client(service: .init(login: { ClaudeLogin(token: "made-up", plan: nil, expires: expires) }, organization: { nil },
                              fetch: { url, _ in try service.answer(url) }))
    }

    private func readFailure(_ client: Client) async -> Client.Failure? {
        do { _ = try await client.read(now: now); return nil } catch { return error as? Client.Failure }
    }

    // MARK: Reading

    func testStatusCodes() async {
        let service = Service(), client = makeClient(service)
        for (status, expected) in [(401, Client.Failure.expired), (403, .refused), (500, .http(500)), (200, .badResponse)] {
            service.set("?scope=all", status: status)
            let failure = await readFailure(client)
            XCTAssertEqual(failure, expected)
        }
        service.set("?scope=all", status: 429, retryAfter: 900)
        let limited = await readFailure(client)
        XCTAssertEqual(limited, .rateLimited(900))
    }

    func testEveryRequestHasTheHeadersTheServiceNeeds() async throws {
        let service = Service()
        service.setProjects(["a"])
        service.setThreads("a", "idle")
        // Header by header what a request that worked had.
        let expected = ["Authorization": "Bearer made-up", "anthropic-beta": "oauth-2025-04-20",
                        "anthropic-version": "2023-06-01", "x-organization-uuid": "org"]
        let client = Client(service: .init(login: { ClaudeLogin(token: "made-up", plan: nil, expires: nil) }, organization: { "org" },
                                           fetch: { url, headers in
            XCTAssertEqual(headers, expected)
            return try service.answer(url)
        }))
        let reading = try await client.read(now: now)
        XCTAssertEqual(reading.threads.count, 1)
        XCTAssertEqual(service.asked().count, 2)
    }

    func testAnExpiredLoginIsNotSent() async {
        let service = Service()
        let expired = await readFailure(makeClient(service, expires: now.addingTimeInterval(-1)))
        XCTAssertEqual(expired, .expiredBefore)
        XCTAssertEqual(service.asked(), [])
        let missing = await readFailure(Client(service: .init(login: { nil }, organization: { nil }, fetch: { url, _ in try service.answer(url) })))
        XCTAssertEqual(missing, .notSignedIn)
    }

    func testOneFailingProjectKeepsItsThreadsAndTheOthers() async throws {
        let service = Service(), client = makeClient(service)
        service.setProjects(["a", "b"])
        service.setThreads("a", "needs_input")
        service.setThreads("b", "idle")
        var reading = try await client.read(now: now)
        XCTAssertEqual(reading.threads.map(\.id), ["a-t", "b-t"])
        XCTAssertNil(reading.problem)

        // One project that may not be read says nothing about the account.
        for status in [500, 403] {
            service.setProjects(["a", "b"], activity: "2026-01-02T09:\(status == 500 ? 10 : 20):00Z")
            service.set("/a/threads", status: status)
            reading = try await client.read(now: now.addingTimeInterval(status == 500 ? 60 : 1000))
            XCTAssertEqual(reading.threads.map(\.id), ["a-t", "b-t"])
            XCTAssertEqual(reading.problem, .http(status))
            XCTAssertEqual(reading.missing, ["a"])
        }
    }

    func testOneSilentProjectKeepsItsThreadsAndTheOthers() async throws {
        let service = Service(), client = makeClient(service), all = ["a", "b", "c", "d"]
        service.setProjects(all)
        for p in all { service.setThreads(p, "idle") }
        _ = try await client.read(now: now)
        _ = service.asked()
        service.silent = ["/a/threads"]
        service.setProjects(all, activity: "2026-01-02T09:10:00Z")
        var reading = try await client.read(now: now + 60)
        XCTAssertEqual(service.asked().count, 5, "the others are read all the same")
        XCTAssertEqual(reading.threads.map(\.id), ["a-t", "b-t", "c-t", "d-t"])
        XCTAssertEqual(reading.problem, .noAnswer)
        XCTAssertEqual(reading.missing, ["a"])
        reading = try await client.read(now: now + 120)
        XCTAssertEqual(service.asked(), ["?scope=all"], "each try takes half a minute")
        XCTAssertEqual(reading.missing, ["a"])
        // Two of them, so it's the service.
        service.silent = Set(all.map { "/\($0)/threads" })
        service.setProjects(all, activity: "2026-01-02T09:20:00Z")
        reading = try await client.read(now: now + 600)
        XCTAssertEqual(service.asked().count, 3)
        XCTAssertEqual(reading.missing, Set(all))
        XCTAssertEqual(reading.threads.count, 4)
        // Without an answer to the list there's no reading at all.
        service.silent = ["?scope=all"]
        do { _ = try await client.read(now: now + 1200); XCTFail() } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
    }

    func testAskedToWaitPartway() async throws {
        let service = Service(), client = makeClient(service)
        service.setProjects(["a", "b", "c"])
        service.setThreads("a", "working")
        service.set("/b/threads", status: 429)
        var reading = try await client.read(now: now)
        XCTAssertEqual(reading.threads.map(\.id), ["a-t"])
        XCTAssertEqual(reading.problem, .rateLimited(nil))
        XCTAssertEqual(reading.missing, ["b", "c"])
        XCTAssertEqual(service.asked(), ["?scope=all", "/a/threads", "/b/threads"])
        // The ones that had no turn go first.
        service.setThreads("b", "idle")
        service.setThreads("c", "idle")
        reading = try await client.read(now: now.addingTimeInterval(300))
        XCTAssertEqual(service.asked(), ["?scope=all", "/b/threads", "/c/threads", "/a/threads"])
        XCTAssertEqual(reading.threads.count, 3)
        XCTAssertNil(reading.problem)
    }

    func testReadsOnlyWhatMayHaveChanged() async throws {
        let service = Service(), client = makeClient(service)
        service.setProjects(["quiet", "waiting", "working"])
        service.setThreads("quiet", "idle")
        service.setThreads("waiting", "needs_input")
        service.setThreads("working", "working")
        func asked(after seconds: TimeInterval, isUrgent: Bool = false) async throws -> Set<String> {
            _ = try await client.read(now: now.addingTimeInterval(seconds), isUrgent: isUrgent)
            return Set(service.asked().dropFirst())
        }
        var paths = try await asked(after: 0)
        XCTAssertEqual(paths.count, 3)
        paths = try await asked(after: 20)
        XCTAssertEqual(paths, ["/working/threads"])
        paths = try await asked(after: 40, isUrgent: true)
        XCTAssertEqual(paths, ["/working/threads", "/waiting/threads"])
        paths = try await asked(after: 100)
        XCTAssertEqual(paths, ["/working/threads", "/waiting/threads"])
        paths = try await asked(after: 300)
        XCTAssertEqual(paths.count, 3)
        service.setProjects(["quiet"], activity: "2026-01-02T10:05:00Z")
        paths = try await asked(after: 301)
        XCTAssertEqual(paths, ["/quiet/threads"])
    }

    func testAFinishedThreadIsFollowedForAWhile() async throws {
        let service = Service(), client = makeClient(service)
        service.setProjects(["a"])
        service.set("/a/threads", #"{"sections":[{"data":[{"id":"t","thread_status":"review_ready","last_reply_at":"2026-01-02T09:45:00Z"}]}]}"#)
        func isAsked(after minutes: Double) async throws -> Bool {
            _ = try await client.read(now: now.addingTimeInterval(minutes * 60))
            return service.asked().count > 1
        }
        var asked: [Bool] = []
        for minutes in [0, 1, 2, 14, 16, 17, 18, 19] as [Double] { asked.append(try await isAsked(after: minutes)) }
        XCTAssertEqual(asked, [true, true, true, true, false, false, false, true], "every minute, then every five")
    }

    func testCancellingStopsTheRequests() async {
        let service = Service(), client = makeClient(service), now = self.now
        service.setProjects(["a", "b", "c"])
        for p in ["a", "b", "c"] { service.setThreads(p, "idle") }
        service.onAsk = { path in if path == "/a/threads" { withUnsafeCurrentTask { $0?.cancel() } } }
        let task = Task { try await client.read(now: now) }
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(service.asked(), ["?scope=all", "/a/threads"])
    }

    // MARK: What next

    private func thread(_ state: Client.Thread.State, _ id: String = "t", since: Date? = nil, sessions: Set<String> = []) -> Client.Thread {
        Client.Thread(id: id, project: "Garden", title: "Water the plants", state: state, since: since, url: nil, sessions: sessions)
    }

    func testNext() {
        let old = [thread(.quiet)], new = [thread(.working)]
        func next(_ failure: Error) -> ClaudeCloud.Step { ClaudeCloud.next(old, .failure(failure)) }
        XCTAssertEqual(ClaudeCloud.next(old, .success(.init(threads: new))), .init(threads: new, wait: 20))
        XCTAssertEqual(ClaudeCloud.next(new, .success(.init(threads: old))), .init(threads: old, wait: 60))
        XCTAssertEqual(next(URLError(.notConnectedToInternet)), .init(threads: old, problem: "Can't be reached.", wait: 60))
        for failure in [URLError(.timedOut), Client.Failure.http(500), Client.Failure.rateLimited(nil)] as [Error] {
            XCTAssertEqual(ClaudeCloud.next(old, .failure(failure), failing: 3599).threads, old)
            XCTAssertEqual(ClaudeCloud.next(old, .failure(failure), failing: 3601).threads, [], "nobody knows any more")
        }

        let partial = ClaudeCloud.next(old, .success(.init(threads: new, problem: .http(500))))
        XCTAssertEqual(partial.threads, new)
        XCTAssertNotNil(partial.problem)
        let limited = ClaudeCloud.next(old, .success(.init(threads: new, problem: .rateLimited(900))))
        XCTAssertEqual(limited.threads, new)
        XCTAssertEqual(limited.wait, 900)
        XCTAssertTrue(limited.isBreak)
        XCTAssertEqual(next(Client.Failure.rateLimited(nil)).wait, ClaudeCloud.errorWait)
        XCTAssertEqual(next(Client.Failure.rateLimited(nil)).threads, old)

        XCTAssertEqual(next(Client.Failure.http(500)).threads, old)
        for failure in [Client.Failure.expired, .refused, .notSignedIn, .expiredBefore] {
            XCTAssertEqual(next(failure).threads, [])
            XCTAssertNotNil(next(failure).problem)
            XCTAssertTrue(next(failure).needsUser)
            XCTAssertFalse(next(failure).isBreak)
        }
        XCTAssertFalse([next(Client.Failure.http(500)), next(Client.Failure.rateLimited(nil)), partial, limited].contains(where: \.needsUser))
        XCTAssertEqual(next(Client.Failure.expired).wait, ClaudeCloud.errorWait)
        XCTAssertEqual(next(Client.Failure.expiredBefore).wait, 30)
    }

    // MARK: The row

    func testRow() {
        XCTAssertNil(ClaudeCloud.row([], sessions: [], now: now).host)
        let recent = now.addingTimeInterval(-60), old = now.addingTimeInterval(-86400)
        let threads = [thread(.needsYou, "a", since: old), thread(.failed, "b", since: recent), thread(.working, "c", since: old),
                       thread(.quiet, "d", since: recent)] + (0..<9).map { thread(.quiet, "old\($0)", since: old) }
        let host = ClaudeCloud.row(threads, sessions: [], now: now).host
        XCTAssertEqual(host?.sessions.map(\.id).sorted(), ["a", "b", "c", "d"])
        func state(_ id: String) -> RuntimeSession.State? { host?.sessions.first { $0.id == id }?.state }
        XCTAssertEqual(["a", "b", "c", "d"].map(state), [.needsYou, .needsYou, .running, .done])
        XCTAssertEqual(host?.sessions.first { $0.id == "b" }?.activity, "Stopped with an error")
        XCTAssertEqual(host?.idle.count, ClaudeCloud.maxIdle)
        XCTAssertEqual(ClaudeCloud.row(threads, sessions: [], now: now).others.count, 9 - ClaudeCloud.maxIdle)
    }

    func testAThreadOnThisMacShowsOnce() {
        func session(_ id: String, _ bridge: String?, _ status: AgentSession.Status) -> AgentSession {
            AgentSession(id: id, tool: .claudeCode, bridgeSessionId: bridge, cwd: "/tmp/garden", project: "garden", status: status, since: now)
        }
        let sessions = [session("other", "session_01other", .busy), session("same", "session_01abc", .busy), session("plain", nil, .busy)]
        let quiet = ClaudeCloud.row([thread(.quiet, since: now, sessions: [Client.bareId("cse_01abc")])], sessions: sessions, now: now)
        XCTAssertEqual(quiet.merged, ["same"])
        XCTAssertEqual(quiet.host?.sessions.map(\.state), [.running])
        XCTAssertEqual(quiet.host?.sessions.first?.local?.id, "same")
        // What needs the user in the thread isn't hidden by a session that runs.
        let waiting = ClaudeCloud.row([thread(.needsYou, sessions: ["01abc"])], sessions: sessions, now: now)
        XCTAssertEqual(waiting.host?.sessions.map(\.state), [.needsYou])
    }

    func testAReadThreadStillShowsAPromptOnThisMac() {
        var read = thread(.needsYou, sessions: ["01abc"])
        read.isRead = true
        for (status, isRead) in [(AgentSession.Status.busy, true), (.waiting, false)] {
            let session = AgentSession(id: "same", tool: .claudeCode, bridgeSessionId: "session_01abc", cwd: "/tmp/garden",
                                       project: "garden", status: status, since: now)
            XCTAssertEqual(ClaudeCloud.row([read], sessions: [session], now: now).host?.sessions.map(\.isRead), [isRead])
        }
    }

    func testAThreadThatFailedOnThisMac() {
        func isFailed(reply: TimeInterval, _ status: AgentSession.Status = .idle) -> Bool? {
            let session = AgentSession(id: "same", tool: .claudeCode, bridgeSessionId: "session_01abc", cwd: "/tmp/garden", project: "garden", status: status,
                                       since: now.addingTimeInterval(-600), lastEvent: .failed, lastActivity: now.addingTimeInterval(-600))
            return ClaudeCloud.row([thread(.ready, since: now.addingTimeInterval(-reply), sessions: ["01abc"])], sessions: [session], now: now)
                .host?.sessions.first?.isFailed
        }
        XCTAssertEqual(isFailed(reply: 3600), true)
        XCTAssertEqual(isFailed(reply: 590), true)
        XCTAssertEqual(isFailed(reply: 3600, .shell), true)
        XCTAssertEqual(isFailed(reply: 60), false, "it went on elsewhere")
    }

    func testAThreadThatWentOnInTheTerminalIsNews() {
        func row(_ state: Client.Thread.State, reply: TimeInterval, end: TimeInterval, _ status: AgentSession.Status = .idle) -> RuntimeSession? {
            var read = thread(state, since: now.addingTimeInterval(-reply), sessions: ["01abc"])
            read.isRead = true
            let session = AgentSession(id: "same", tool: .claudeCode, bridgeSessionId: "session_01abc", cwd: "/tmp/garden", project: "garden", status: status,
                                       since: now.addingTimeInterval(-end), lastActivity: now.addingTimeInterval(-end))
            return ClaudeCloud.row([read], sessions: [session], now: now).host?.sessions.first
        }
        for state in [Client.Thread.State.quiet, .ready] {
            let later = row(state, reply: 86400, end: 60)
            XCTAssertEqual(later?.state, .done)
            XCTAssertEqual(later?.since, now.addingTimeInterval(-60))
            XCTAssertEqual(later?.isRead, false)
            XCTAssertEqual(row(state, reply: 70, end: 60)?.isRead, true, "the end of the turn that wrote the reply")
        }
        for status in [AgentSession.Status.idle, .shell] {
            XCTAssertEqual(row(.needsYou, reply: 86400, end: 60, status)?.isRead, true, "a question that was read stays read")
        }
        XCTAssertEqual(row(.ready, reply: 86400, end: 60, .shell)?.isRead, false)
        XCTAssertNil(row(.ready, reply: 86400, end: 3600), "finished more than a day ago")
        // The terminal's session isn't news of its own any more, but what the user read is from before it.
        var ready = thread(.ready, since: now - 7200, sessions: ["01abc"])
        let session = AgentSession(id: "same", tool: .claudeCode, bridgeSessionId: "session_01abc", cwd: "/tmp/garden", project: "garden", status: .idle,
                                   since: now - 3600, lastActivity: now - 3600)
        let unread = ClaudeCloud.row([ready], sessions: [session], now: now).host
        XCTAssertEqual(unread?.sessions.map(\.since), [now - 3600])
        ready.isRead = true
        let idle = ClaudeCloud.row([ready], sessions: [session], now: now).host
        XCTAssertEqual(idle?.sessions.count, 0)
        XCTAssertEqual(idle?.idle.map(\.isRead), [false])
        XCTAssertEqual(idle?.idle.map(\.lastActive), [now - 3600])
    }

    // MARK: Notifications

    func testWhenAThreadBeganToNeedTheUser() {
        func thread(_ state: Client.Thread.State, reply: Date?) -> Client.Thread {
            Client.Thread(id: "t", project: "Garden", title: nil, state: state, since: reply, url: nil)
        }
        let reply = now.addingTimeInterval(-3600)
        var alerts = ClaudeCloud.Waits()
        alerts.update([thread(.needsYou, reply: reply)], now: now)
        XCTAssertEqual(alerts.since["t"], .distantPast, "it did so before Sidelong started")
        alerts.update([thread(.working, reply: reply)], now: now)
        XCTAssertNil(alerts.since["t"])
        // The last reply is still the old one.
        alerts.update([thread(.needsYou, reply: reply)], now: now)
        XCTAssertEqual(alerts.since["t"], now)
        let later = now.addingTimeInterval(60)
        alerts.update([thread(.needsYou, reply: reply)], now: later)
        alerts.update([], now: later)
        XCTAssertEqual(alerts.since["t"], now)
        alerts.update([thread(.needsYou, reply: later)], now: later)
        XCTAssertEqual(alerts.since["t"], later, "it asks again")
        XCTAssertEqual(alerts.delay["t"], 0)
        // A project that couldn't be read, or an expired login: it may have asked long before.
        alerts.update([thread(.working, reply: later)], now: later)
        alerts.update([thread(.working, reply: later)], missing: ["Garden"], now: later.addingTimeInterval(100))
        alerts.update([thread(.working, reply: later)], missing: ["Garden"], now: later.addingTimeInterval(200))
        XCTAssertEqual(alerts.read("Garden"), later)
        XCTAssertEqual(alerts.read("Kitchen"), later + 200)
        let other = Client.Thread(id: "u", project: "Kitchen", title: nil, state: .needsYou, since: later, url: nil)
        alerts.update([thread(.needsYou, reply: later), other], now: later.addingTimeInterval(300))
        XCTAssertEqual(alerts.delay["t"], 300)
        XCTAssertEqual(alerts.delay["u"], 100, "the other project was read all the time")
    }
}
