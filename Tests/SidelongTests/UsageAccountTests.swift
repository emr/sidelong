import XCTest
@testable import Sidelong

/// What the services tell about tokens that are in no log here, with made-up answers.
final class UsageAccountTests: XCTestCase {
    private let now = utc("2026-03-10T15:00:00Z")

    private func used(_ day: String, _ tokens: Int, _ tool: AITool = .claudeCode, model: String? = "claude-opus-5-5", project: String? = "Multica") -> DayUsage {
        DayUsage(day: Day(day)!, tool: tool, model: model, project: project, tokens: tokens)
    }

    private func entry(_ time: String, _ tokens: Int, _ tool: AITool = .claudeCode, model: String = "claude-opus-5-5") -> UsageEntry {
        UsageEntry(key: time, tool: tool, timestamp: utc(time), model: model, project: "atlas-web", input: tokens)
    }

    // MARK: Days

    func testDay() {
        let day = Day("2026-03-10")!
        XCTAssertEqual(Day("2026-03-10T23:00:00Z"), day)
        XCTAssertNil(Day("yesterday"))
        XCTAssertNil(Day(nil))
        XCTAssertEqual(Day("1970-01-02"), Day(1))
        XCTAssertEqual(day.start(in: .utc), utc("2026-03-10T00:00:00Z"))
        // Midnight is at another time on each side of the Earth, and the day is the same.
        for name in ["Pacific/Kiritimati", "Pacific/Pago_Pago", "Europe/Istanbul", "America/Havana"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: name)!
            for d in [day, Day("2026-03-08")!, Day("2026-11-01")!] {
                let start = d.start(in: calendar)
                XCTAssertEqual(start, calendar.startOfDay(for: start), name)
                XCTAssertEqual(Day(of: start, in: calendar.timeZone), d, name)
                XCTAssertEqual(Day(of: start - 1, in: calendar.timeZone), d - 1, name)
            }
        }
    }

    // MARK: Services

    func testMulticaCountsWhatIsElsewhere() throws {
        let all: [MulticaAccount.Runtime] = try MulticaCLI.list(Data(#"""
            [{"id":"here","daemon_id":"d1","owner_id":"me","status":"online","provider":"claude"},
             {"id":"here, without a log","daemon_id":"d1","owner_id":"me","status":"online","provider":"pi"},
             {"id":"there","daemon_id":"d2","owner_id":"me","status":"online"},
             {"id":"asleep","daemon_id":"d3","owner_id":"me","status":"offline","last_seen_at":"2026-03-08T09:00:00Z"},
             {"id":"gone","daemon_id":"d4","owner_id":"me","status":"offline","last_seen_at":"2026-02-01T09:00:00Z"},
             {"id":"cloud","owner_id":"me","status":"online"},
             {"id":"a colleague's","daemon_id":"d5","owner_id":"you","status":"online"},
             {"id":"nobody's","daemon_id":"d6","status":"online"}]
            """#.utf8))
        func ids(here: String?, user: String?) -> [String]? { MulticaAccount.elsewhere(all, here: here, user: user, since: Day("2026-03-09")!)?.map(\.id) }
        XCTAssertEqual(ids(here: "d1", user: nil), ["here, without a log", "there", "asleep", "cloud"])
        XCTAssertEqual(ids(here: nil, user: "me"), ["here", "here, without a log", "there", "asleep", "cloud"], "no daemon in this account")
        XCTAssertNil(ids(here: nil, user: nil), "whose they are isn't known")
        XCTAssertEqual(MulticaAccount.elsewhere([], here: nil, user: nil, since: Day(0))?.count, 0)
    }

    func testMulticaUsage() throws {
        // The counts behind "uncosted" are the same tokens again.
        let rows: [MulticaAccount.Row] = try MulticaCLI.list(Data(#"""
            [{"date":"2026-03-10","provider":"claude","model":"claude-opus-5-5","input_tokens":1,"output_tokens":20,"cache_read_tokens":300,"cache_write_tokens":4000,"uncosted_input_tokens":1,"uncosted_output_tokens":20},
             {"date":"2026-03-10","provider":"claude","model":"claude-opus-5-5","input_tokens":10000},
             {"date":"2026-03-09","provider":"trowel","model":"","input_tokens":5},
             {"date":"2026-03-09","provider":"codex","model":"gpt-6","input_tokens":0}]
            """#.utf8))
        XCTAssertEqual(try MulticaAccount.usage(rows), [used("2026-03-09", 5, AITool(id: "multica-trowel", name: "Trowel"), model: nil), used("2026-03-10", 14321)])
        let changed: [MulticaAccount.Row] = try MulticaCLI.list(Data(#"[{"date":"Tuesday","provider":"claude","input_tokens":5}]"#.utf8))
        XCTAssertThrowsError(try MulticaAccount.usage(changed), "it doesn't count too little without a word")
        XCTAssertEqual(["claude", "Codex", "gemini", "copilot", "cursor", "opencode", "grok", "kimi"].map { MulticaAccount.tool($0) },
                       [.claudeCode, .codex, .gemini, .copilot, .cursor, .openCode, .grok, .kimi])
    }

    func testCodexAccount() throws {
        let answer = json(#"""
            {"profile":{"username":"rose"},"stats":{"lifetime_tokens":999,"daily_usage_buckets":[
             {"start_date":"2026-03-08","tokens":7},{"start_date":"2026-03-09","tokens":50},{"start_date":"2026-03-10","tokens":600},{"start_date":"2026-03-11","tokens":0}]}}
            """#)
        XCTAssertEqual(try CodexAccount().parse(answer, since: Day("2026-03-09")!),
                       [used("2026-03-09", 50, .codex, model: nil, project: nil), used("2026-03-10", 600, .codex, model: nil, project: nil)])
        for changed in [#"{"profile":{}}"#, #"{"stats":{"lifetime_tokens":999}}"#, #"{"stats":{"daily_usage_buckets":[{"day":"2026-03-09","tokens":7}]}}"#] {
            XCTAssertThrowsError(try CodexAccount().parse(json(changed), since: Day(0)))
        }
    }

    func testCursorAccount() throws {
        let page = try CursorAccount().parse(json(#"""
            {"totalUsageEventsCount":205,"usageEventsDisplay":[
             {"timestamp":"1773154800000","model":"composer-2","tokenUsage":{"inputTokens":1,"outputTokens":20,"cacheReadTokens":300,"cacheWriteTokens":4000,"totalCents":1.5}},
             {"timestamp":"1773097200000","model":"gpt-6","tokenUsage":{"outputTokens":7}},
             {"timestamp":"1773097200000","model":"gpt-6","requestsCosts":1}]}
            """#), in: TimeZone(secondsFromGMT: 3 * 3600)!)
        XCTAssertEqual(page.usage, [used("2026-03-10", 4321, .cursor, model: "composer-2", project: nil), used("2026-03-10", 7, .cursor, model: "gpt-6", project: nil)],
                       "11 PM in London is the next day further east")
        XCTAssertEqual(page.count, 3)
        XCTAssertEqual(page.total, 205)
        let empty = try CursorAccount().parse(json("{}"), in: .gmt)
        XCTAssertEqual(empty.count, 0)
        XCTAssertNil(empty.total)
        XCTAssertThrowsError(try CursorAccount().parse(json(#"{"error":"?"}"#), in: .gmt))
    }

    /// An account with Cursor's new billing has its requests in another list.
    func testCursorBilling() async throws {
        let start = utc("2026-02-01T00:00:00Z"), now = utc("2026-03-10T15:00:00Z"), days = [used("2026-02-20", 4321, .cursor, model: "composer-2", project: nil),
                                                                                         used("2026-03-10", 7, .cursor, model: nil, project: nil)]
        let item = #"{"billingItemId":"1","product":"cursor","chargeCategory":"usage","eventTime":"2026-02-20T10:00:00.000Z","displayExtras":{"model":"composer-2"},"#
            + #""usage":{"prompt-text-tokens":"1","completion-text-tokens":20,"cached-prompt-text-tokens":300,"cache-write-text-tokens":"4000"}}"#
        var asked: [String] = []
        let billed = try await CursorAccount().read(since: start, now: now, in: .gmt) { url, body in
            XCTAssertNil(body, "the old list isn't needed")
            let query = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
            asked.append("\(query["startTime"]!) \(query["endTime"]!) \(query["cursor"] ?? "")")
            XCTAssertFalse(url.absoluteString.contains("+"), "it would arrive as a space")
            let page = switch asked.count {
            case 1: #"{"data":[\#(item)],"pagination":{"hasMore":true,"nextCursor":"a+b="}}"#
            case 2: #"{"data":[{"billingItemId":"2","product":"cursor","chargeCategory":"subscription","eventTime":"2026-02-21T10:00:00.000Z"},"#
                + #"{"billingItemId":"3","product":"other","eventTime":"2026-02-21T10:00:00.000Z","usage":{"prompt-text-tokens":5}}],"pagination":{"hasMore":false,"nextCursor":"no"}}"#
            default: #"{"data":[\#(item),{"eventTime":"2026-03-10T10:00:00.000Z","usage":{"completion-text-tokens":7}}]}"#
            }
            return .init(status: 200, json: json(page), retryAfter: nil)
        }
        XCTAssertEqual(billed.days, days, "each once, and only Cursor's tokens")
        XCTAssertEqual(asked, ["2026-02-01T00:00:00Z 2026-03-03T00:00:00Z ", "2026-02-01T00:00:00Z 2026-03-03T00:00:00Z a+b=", "2026-03-03T00:00:00Z 2026-03-10T15:00:00Z "],
                       "a month at once, page by page")

        // The others don't have the new list, or it's empty.
        for (status, answer) in [(404, "{}"), (400, #"{"error":"missing_team_id"}"#), (200, #"{"data":[]}"#)] {
            let old = try await CursorAccount().read(since: start, now: now, in: .gmt) { _, body in
                guard body != nil else { return .init(status: status, json: json(answer), retryAfter: nil) }
                return .init(status: 200, json: json(#"{"totalUsageEventsCount":1,"usageEventsDisplay":[{"timestamp":"1773154800000","tokenUsage":{"outputTokens":7}}]}"#), retryAfter: nil)
            }
            XCTAssertEqual(old.days, [days[1]])
        }
        for (status, answer, expected) in [(503, "{}", LimitsError.http(503)), (401, #"{"error":"not_authenticated"}"#, .expired), (429, "{}", .rateLimited(retryAfter: nil)), (200, #"{"items":[]}"#, .badResponse)] {
            do {
                _ = try await CursorAccount().read(since: start, now: now, in: .gmt) { _, body in
                    // The old list answers with a page for signing in.
                    body == nil ? .init(status: status, json: json(answer), retryAfter: nil) : .init(status: 200, json: nil, retryAfter: nil)
                }
                XCTFail("it has to say that something's missing")
            } catch { XCTAssertEqual(error as? LimitsError, expected) }
        }
        // Once the new list has answered, all of it is needed: the old one would say that there was nothing.
        let more = #"{"data":[\#(item)],"pagination":{"hasMore":true,"nextCursor":"more"}}"#
        for (first, status, expected) in [(more, 400, LimitsError.http(400)), (#"{"data":[],"pagination":{"hasMore":true}}"#, 200, .badResponse), (#"{"data":[]}"#, 404, .http(404))] {
            var count = 0
            do {
                _ = try await CursorAccount().read(since: start, now: now, in: .gmt) { _, body in
                    count += 1
                    return .init(status: body != nil || count == 1 ? 200 : status, json: json(count == 1 ? first : body == nil ? #"{"data":[]}"# : "{}"), retryAfter: nil)
                }
                XCTFail("it has to say that something's missing")
            } catch { XCTAssertEqual(error as? LimitsError, expected) }
        }
    }

    // MARK: Claude Projects

    private typealias Span = ClaudeProjectsAccount.Span

    func testWhatAProjectUsedBeforeTheFirstReading() {
        let usage = json(#"""
            {"totals":{"total_tokens":"1100"},"breakdown":{"sessions":[
             {"thread_root_id":"a","is_channel_session":false,"usage":{"total_tokens":"600"}},
             {"thread_root_id":"a","is_channel_session":false,"usage":{"total_tokens":"100"}},
             {"thread_root_id":"","is_channel_session":true,"usage":{"total_tokens":"50"}},
             {"thread_root_id":"deleted","is_channel_session":false,"usage":{"total_tokens":"40"}}]}}
            """#)
        let threads = json(#"""
            {"sections":[{"status":"working","data":[{"id":"a","created_at":"2026-03-08T10:00:00Z","last_reply_at":"2026-03-09T10:00:00Z","body":"Private words"}]},
                         {"status":"resolved","data":[{"id":"b","created_at":"2026-03-07T10:00:00Z","last_reply_at":"2026-03-07T11:00:00Z"},{"id":"c","created_at":"2026-03-09T09:00:00Z"},{"id":"d"}]}]}
            """#)
        let last = utc("2026-03-10T12:00:00Z")
        func whole(_ tokens: Int) -> Span { Span(tokens: tokens, from: utc("2026-03-07T10:00:00Z"), to: last) }
        func a(_ tokens: Int) -> Span { Span(tokens: tokens, from: utc("2026-03-08T10:00:00Z"), to: utc("2026-03-09T10:00:00Z")) }
        XCTAssertEqual(ClaudeProjectsAccount.history(1101, usage, threads: threads, until: last), [
            a(600), a(100), whole(50), whole(40),
            Span(tokens: 155, from: utc("2026-03-07T10:00:00Z"), to: utc("2026-03-07T11:00:00Z")),
            Span(tokens: 155, from: utc("2026-03-09T09:00:00Z"), to: utc("2026-03-09T09:00:00Z")),
            whole(1),
        ])
        XCTAssertEqual(ClaudeProjectsAccount.history(7, [:], threads: [:], until: last), [Span(tokens: 7, from: last, to: last)])
    }

    func testDaysOfASpan() {
        func days(_ from: String, _ to: String, _ tokens: Int) -> [Int: Int] {
            let days = ClaudeProjectsAccount.days(Span(tokens: tokens, from: utc(from), to: utc(to)), in: .utc)
            XCTAssertEqual(days.reduce(0) { $0 + $1.tokens }, tokens, "none is lost")
            return Dictionary(uniqueKeysWithValues: days.map { ($0.day.number - Day("2026-03-01")!.number + 1, $0.tokens) })
        }
        XCTAssertEqual(days("2026-03-08T18:00:00Z", "2026-03-10T06:00:00Z", 601), [8: 100, 9: 400, 10: 101])
        XCTAssertEqual(days("2026-03-10T01:00:00Z", "2026-03-10T02:00:00Z", 5), [10: 5])
        XCTAssertEqual(days("2026-03-10T03:00:00Z", "2026-03-09T02:00:00Z", 5), [9: 5], "a clock that's wrong")
        XCTAssertEqual(days("0001-01-01T00:00:00Z", "2026-03-10T00:00:00Z", 400).count, 401)
    }

    private final class Answers: @unchecked Sendable {
        var all: [String: PrivateRequest.Response] = [:]
        var asked: [String] = []
        func set(_ path: String, status: Int = 200, _ json: String) { all[path] = .init(status: status, json: JSONFile.object(json), retryAfter: 900) }
        func setTokens(_ project: String, _ tokens: Int) { set("/\(project)/usage", #"{"totals":{"total_tokens":"\#(tokens)"}}"#) }
        func answer(_ url: URL) -> PrivateRequest.Response {
            let path = String(url.absoluteString.dropFirst("https://api.anthropic.com/v1/code/channels".count))
            asked.append(path)
            return all[path] ?? .init(status: 404, json: nil, retryAfter: nil)
        }
    }

    func testClaudeProjectsCountsWhatCameOnTop() async throws {
        let answers = Answers()
        let account = ClaudeProjectsAccount(service: .init(login: { ClaudeLogin(token: "made-up", plan: nil, expires: nil) }, organization: { nil }, fetch: { url, _ in answers.answer(url) }))
        func set(_ activity: String...) {
            let rows = activity.enumerated().map { #"{"id":"p\#($0.offset)","name":"Garden \#($0.offset)","last_activity_at":"\#($0.element)","membership":{}}"# }
            answers.set("?scope=all", #"{"data":[\#(rows.joined(separator: ","))]}"#)
        }
        func read(_ state: UsageAccountStore.State, at now: Date) async -> UsageAccountStore.State {
            answers.asked = []
            let start = UsageAccountStore.start(after: state.updated, now: now), result: Result<AccountAnswer, Error>
            do { result = .success(try await account.fetch(since: start, state.counters, now: now)) } catch { result = .failure(error) }
            return UsageAccountStore.next(state, result, since: start, now: now)
        }
        func tokens(_ state: UsageAccountStore.State) -> [String: Int] { Dictionary(state.days.map { ($0.project ?? "", $0.tokens) }) { $0 + $1 } }

        // The third one was used last before the month.
        set("2026-03-10T14:00:00Z", "2026-03-09T12:00:00Z", "2026-01-10T12:00:00Z")
        answers.setTokens("p0", 1000)
        answers.set("/p1/usage", status: 500, "{}")
        for p in ["p0", "p1"] { answers.set("/\(p)/threads", #"{"sections":[]}"#) }
        var state = await read(.init(), at: now)
        XCTAssertEqual(answers.asked, ["?scope=all", "/p0/usage", "/p0/threads", "/p1/usage"])
        XCTAssertEqual(tokens(state), ["Garden 0": 1000])
        XCTAssertNil(state.trouble?.line)
        XCTAssertEqual(state.days.map(\.tool), [.claudeCode])
        XCTAssertNil(state.days.first?.model)

        // Two hours of work, and a project that's read now.
        answers.setTokens("p0", 1600)
        answers.setTokens("p1", 50)
        state = await read(state, at: now + 7200)
        XCTAssertEqual(tokens(state), ["Garden 0": 1600, "Garden 1": 50])
        XCTAssertEqual(state.counters["p0"], .init(tokens: 1600, at: now + 7200))
        XCTAssertNil(state.trouble)

        // A thread was deleted: what it used stays, and counting goes on from there.
        answers.setTokens("p0", 900)
        state = await read(state, at: now + 7500)
        answers.setTokens("p0", 910)
        state = await read(state, at: now + 7800)
        XCTAssertEqual(tokens(state)["Garden 0"], 1610)
        XCTAssertFalse(answers.asked.contains("/p0/threads"), "only the first time")

        // Without an answer everything stays.
        answers.set("?scope=all", status: 429, "{}")
        let paused = await read(state, at: now + 8100)
        XCTAssertEqual(paused.days, state.days)
        XCTAssertEqual(paused.counters, state.counters)
        XCTAssertEqual(paused.pausedUntil, now + 9000)
        // Two days later, the quiet ones aren't asked.
        set("2026-03-12T14:00:00Z", "2026-03-09T12:00:00Z", "2026-01-10T12:00:00Z")
        state = await read(state, at: now + 2 * 86400)
        XCTAssertEqual(answers.asked, ["?scope=all", "/p0/usage"])
    }

    // MARK: With the logs

    func testAWholeAccountOnlyAddsWhatNobodyElseCounts() {
        let logs = [entry("2026-03-07T10:00:00Z", 100, .codex, model: "gpt-6"), entry("2026-03-10T10:00:00Z", 100, .codex, model: "gpt-6"), entry("2026-03-10T10:00:00Z", 5000)]
        let multica = AccountReading(isWhole: false, days: [used("2026-03-10", 30, .codex, model: "gpt-6"), used("2026-03-10", 1000)])
        let codex = AccountReading(isWhole: true, days: [used("2026-03-07", 100, .codex, model: nil, project: nil), used("2026-03-09", 9, .codex, model: nil, project: nil), used("2026-03-10", 200, .codex, model: nil, project: nil)])
        XCTAssertEqual(AccountReading.beyond(logs, [multica]), multica.days)
        XCTAssertEqual(AccountReading.beyond(logs, [multica, codex]), [
            // On the 7th the logs have all of it.
            used("2026-03-09", 9, .codex, model: nil, project: nil),
            used("2026-03-10", 1000),
            used("2026-03-10", 70, .codex, model: nil, project: nil),
            used("2026-03-10", 30, .codex, model: "gpt-6"),
        ])
        // One that tells the models too: each gets its share.
        let cursor = AccountReading(isWhole: true, days: [used("2026-03-10", 300, .cursor, model: "a", project: nil), used("2026-03-10", 100, .cursor, model: "b", project: nil)])
        let some = AccountReading(isWhole: false, days: [used("2026-03-10", 200, .cursor, model: "a")])
        XCTAssertEqual(AccountReading.beyond([], [some, cursor]).map(\.tokens), [150, 200, 50])
    }

    func testDaysThatBeginAtAnotherTime() {
        // Monday evening in California is Tuesday in UTC.
        let multica = AccountReading(isWhole: false, days: [used("2026-03-09", 100, .codex, model: "gpt-6")])
        let codex = AccountReading(isWhole: true, days: [used("2026-03-10", 130, .codex, model: nil, project: nil)])
        XCTAssertEqual(AccountReading.beyond([], [multica, codex]).map(\.tokens), [100, 30], "not twice")
        func settled(_ days: Int...) -> [Int] {
            let all = AccountReading.settled(Dictionary(uniqueKeysWithValues: days.enumerated().map { (Day($0.offset), $0.element) }))
            return days.indices.map { all[Day($0)]! }
        }
        XCTAssertEqual(settled(5, -3, 7), [2, 0, 7])
        XCTAssertEqual(settled(5, -9, 7), [0, 0, 3])
        XCTAssertEqual(settled(-4, 3, -1, 6), [-1, 0, 0, 5])
        XCTAssertEqual(settled(5, 0, -3), [5, 0, -3], "only the days next to it")
    }

    func testOnlyWhatAnAccountCanKnowIsTakenOff() {
        let codex = AccountReading(isWhole: true, days: [used("2026-03-09", 80, .codex, model: nil, project: nil), used("2026-03-10", 10, .codex, model: nil, project: nil)],
                                   readAt: utc("2026-03-10T10:00:00Z"))
        let logs = [entry("2026-03-10T09:00:00Z", 10, .codex, model: "gpt-6"), entry("2026-03-10T10:01:00Z", 12, .codex, model: "gpt-6")]
        XCTAssertEqual(AccountReading.beyond(logs, [codex]).map(\.tokens), [80], "what came later doesn't shrink the day before")
        let multica = AccountReading(isWhole: false, days: [used("2026-03-12", 500, .codex, model: "gpt-6")])
        let ahead = AccountReading(isWhole: true, days: codex.days + [used("2026-03-11", 5, .codex, model: nil, project: nil)], readAt: codex.readAt)
        XCTAssertEqual(AccountReading.beyond([], [ahead, multica]).map(\.tokens), [80, 10, 5, 500], "nor does what another service told since")
        // As much every day, here and elsewhere, and older logs than the account's days: the first day that's shown has all of it too.
        let today = Day("2026-03-10")!, days = (0...30).map { DayUsage(day: today - $0, tool: .codex, tokens: 70) }
        let steady = (0..<35).map { i in UsageEntry(key: "\(i)", tool: .codex, timestamp: utc("2026-03-10T09:00:00Z") - Double(i) * 86400, model: "gpt-6", project: "atlas-web", input: 30) }
        let summary = UsageSummary(steady.reversed(), .init(accounts: [AccountReading(isWhole: true, days: days)]), now: now, in: .utc)
        XCTAssertEqual(summary.totals.month, 30 * 70)
        XCTAssertEqual(summary.totals.byProject, [Breakdown(name: "Codex", tokens: 1200), Breakdown(name: "atlas-web", tokens: 900)])
    }

    func testTotalsWithWhatIsElsewhere() {
        let logs = [entry("2026-03-10T10:00:00Z", 1)]
        let accounts = [AccountReading(isWhole: false, days: [
            used("2026-02-08", 7), used("2026-02-09", 10), used("2026-03-04", 100), used("2026-03-10", 1000), used("2026-03-11", 10_000), used("2026-03-10", 100_000, .gemini, model: "gemini-3-pro"),
        ])]
        let all = UsageSummary(logs, .init(accounts: accounts), now: now, in: .utc)
        XCTAssertEqual(all.totals.today, 111_001, "tomorrow has begun for the service")
        XCTAssertEqual(all.totals.week, 111_101)
        XCTAssertEqual(all.totals.month, 111_111)
        XCTAssertEqual(all.totals.byProject, [Breakdown(name: "Multica", tokens: 111_110), Breakdown(name: "atlas-web", tokens: 1)])
        XCTAssertEqual(all.totals.byTool, [Breakdown(name: "Gemini CLI", tokens: 100_000), Breakdown(name: "Claude Code", tokens: 11_111)])
        XCTAssertEqual(all.totals.byModel.map(\.name), ["Gemini 3 Pro", "Opus 5.5"])
        XCTAssertEqual(all.totals.daily.last, DayBucket(day: utc("2026-03-10T00:00:00Z"), model: "Opus 5.5", tokens: 11_001), "in one bar with the logs")
        XCTAssertEqual(all.tools.map(\.tool), [.claudeCode], "what's measured against a limit is from the logs")
        let some = UsageSummary(logs, .init(hidden: [AITool.gemini.id], accounts: accounts), now: now, in: .utc)
        XCTAssertEqual(some.totals.today, 11_001)
        XCTAssertEqual(some.toolsBeyond, [.claudeCode, .gemini], "so that it can be turned on again")
    }

    // MARK: What's kept

    func testOnlyTheLastDaysAreReadAgain() {
        let today = Day(of: now, in: .current)
        XCTAssertEqual(UsageAccountStore.start(after: nil, now: now), today - 30, "one more than is shown")
        XCTAssertEqual(UsageAccountStore.start(after: now - 60, now: now), today - 1)
        XCTAssertEqual(UsageAccountStore.start(after: now - 90 * 86400, now: now), today - 30)

        func day(_ ago: Int, _ tokens: Int) -> DayUsage { DayUsage(day: today - ago, tool: .codex, tokens: tokens) }
        var state = UsageAccountStore.next(.init(), .success(.init(days: [day(30, 1), day(2, 2), day(1, 3), day(0, 4)])), since: today - 30, now: now)
        XCTAssertEqual(state.days.map(\.tokens), [1, 2, 3, 4])
        XCTAssertTrue(state.isMoving)
        // Yesterday and today are replaced, and what's older stays, even if the service sends more than it was asked for.
        state = UsageAccountStore.next(state, .success(.init(days: [day(2, 99), day(1, 3), day(0, 5)])), since: today - 1, now: now + 300)
        XCTAssertEqual(state.days.map(\.tokens), [1, 2, 3, 5])
        state = UsageAccountStore.next(state, .success(.init(days: [day(1, 3), day(0, 5)])), since: today - 1, now: now + 600)
        XCTAssertFalse(state.isMoving)
        XCTAssertEqual(state.updated, now + 600)
        XCTAssertEqual(UsageAccountStore.next(state, .success(.init(days: [])), since: today, now: now + 86400).days.map(\.tokens), [2, 3], "the month moves on")
        XCTAssertEqual(UsageAccountStore.next(state, .failure(LimitsError.notSignedIn), since: today, now: now + 40 * 86400).days, [], "also of a tool that's gone")
    }

    func testAServiceThatFails() {
        let today = Day(of: now, in: .current), days = [DayUsage(day: today, tool: .codex, tokens: 4)]
        func fail(_ state: UsageAccountStore.State, _ error: Error, after wait: TimeInterval = 900) -> UsageAccountStore.State {
            UsageAccountStore.next(state, .failure(error), since: today, now: now + wait)
        }
        let known = UsageAccountStore.State(days: days, updated: now, lastTry: now)
        XCTAssertNil(fail(.init(), LimitsError.http(500)).trouble, "it never told anything")
        let first = fail(known, LimitsError.http(500))
        XCTAssertEqual(first.days, days)
        XCTAssertEqual(first.lastTry, now + 900)
        XCTAssertNil(first.trouble?.line)
        XCTAssertNotNil(fail(first, LimitsError.badResponse, after: 1800).trouble?.line, "it lasts")
        XCTAssertNil(fail(fail(first, LimitsError.badResponse, after: 1800), URLError(.notConnectedToInternet), after: 2700).trouble)
        XCTAssertEqual(fail(known, LimitsError.expired).days, days)
        XCTAssertEqual(fail(known, LimitsError.rateLimited(retryAfter: 5000)).pausedUntil, now + 5900)
        XCTAssertEqual(fail(known, LimitsError.notSignedIn).days, days, "what was used stays used")
    }

    func testClaudeProjectsAreOffWhileAgentsIs() {
        let defaults = UserDefaults.standard, keys = ["runtimes.claudeProjects", "app.disabledModules"], before = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, before) { defaults.set(value, forKey: key) } }
        ClaudeProjectsService.isAllowed = true
        defaults.set(["displays"], forKey: keys[1])
        XCTAssertTrue(ClaudeProjectsService.isOn)
        defaults.set(["displays", "runtimes"], forKey: keys[1])
        XCTAssertFalse(ClaudeProjectsService.isOn, "its switch is out of sight")
        XCTAssertTrue(ClaudeProjectsService.isAllowed, "the answer stays for when Agents is back")
        defaults.set([String](), forKey: keys[1])
        ClaudeProjectsService.isAllowed = false
        XCTAssertFalse(ClaudeProjectsService.isOn)
    }

    @MainActor
    func testTurningAnAccountOffStopsAndForgetsIt() async throws {
        final class Switch: @unchecked Sendable { var isOn = true, answers = 0 }
        struct Account: UsageAccount {
            let id = "test", name = "Test", tool: AITool? = .codex, isWhole = true, power: Switch, wait: Duration
            var isOn: Bool { power.isOn }
            func fetch(since start: Day, _: [String: AccountAnswer.Counter], now: Date) async throws -> AccountAnswer {
                try await Task.sleep(for: wait)
                power.answers += 1
                return AccountAnswer(days: [DayUsage(day: Day(of: now, in: .current), tool: .codex, tokens: 7)])
            }
        }
        let before = UserDefaults.standard.data(forKey: "usage.accounts")
        UserDefaults.standard.removeObject(forKey: "usage.accounts")
        defer { UserDefaults.standard.set(before, forKey: "usage.accounts") }

        let power = Switch(), store = UsageAccountStore(accounts: [Account(power: power, wait: .zero)])
        store.refresh(hidden: [AITool.codex.id])
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(power.answers, 0, "a tool that's turned off isn't asked")
        store.refresh(hidden: [])
        for _ in 0..<100 where store.states["test"] == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.readings(hidden: []).first?.days.map(\.tokens), [7])
        XCTAssertEqual(store.readings(hidden: []).first?.readAt, store.states["test"]?.answered)
        XCTAssertNotNil(store.states["test"]?.answered)
        XCTAssertEqual(store.readings(hidden: [AITool.codex.id]), [])
        XCTAssertEqual(UsageAccountStore(accounts: [Account(power: power, wait: .zero)]).states, store.states, "it's saved")
        power.isOn = false
        store.forgetWhatIsOff()
        XCTAssertEqual(store.states, [:])
        XCTAssertEqual(UsageAccountStore(accounts: [Account(power: power, wait: .zero)]).states, [:])

        // One that's turned off while it's being read.
        power.isOn = true
        let slow = UsageAccountStore(accounts: [Account(power: power, wait: .milliseconds(200))]), answers = power.answers
        slow.refresh(hidden: [])
        try await Task.sleep(for: .milliseconds(20))
        power.isOn = false
        slow.forgetWhatIsOff()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(power.answers, answers)
        XCTAssertEqual(slow.states, [:])
    }
}
