import XCTest
@testable import Sidelong

final class AlertTests: XCTestCase {
    private let started = utc("2026-01-02T10:00:00Z")
    private let pause = AlertLog.shortPause, patience = AlertLog.patience

    private func at(_ seconds: TimeInterval) -> Date { started + seconds }

    private func alert(_ ids: Set<String>, at seconds: TimeInterval?, _ kind: ModuleAlert.Kind = .question,
                       until: TimeInterval? = nil) -> (module: String, alert: ModuleAlert) {
        ("runtimes", ModuleAlert(ids: ids, kind: kind, title: "Agent", body: "Approve", since: seconds.map(at), until: until.map(at)))
    }

    /// Updates until the alerts are announced, or not, when nobody else tells.
    private func announce(_ log: inout AlertLog, _ alerts: [(module: String, alert: ModuleAlert)], at seconds: TimeInterval) -> AlertLog.Update {
        var all = AlertLog.Update()
        for later in [0, pause, AlertLog.longPause] {
            let update = log.update(alerts, now: at(seconds + later))
            for entry in update.ask { log.answer(entry, .no, now: at(seconds + later)) }
            let then = log.update(alerts, now: at(seconds + later))
            all.new += update.new + then.new
            all.gone += update.gone + then.gone
        }
        return all
    }

    // MARK: Once each

    func testAnnouncesOnce() {
        var log = AlertLog(started: started)
        let first = announce(&log, [alert(["claude:1"], at: 5)], at: 5)
        XCTAssertEqual(first.new.count, 1)
        // The same session, once Orca's line for it is read, and then under Orca's id only.
        XCTAssertTrue(announce(&log, [alert(["orca-1", "claude:1"], at: 5)], at: 100).new.isEmpty)
        let renamed = announce(&log, [alert(["orca-1"], at: 5)], at: 200)
        XCTAssertTrue(renamed.new.isEmpty && renamed.gone.isEmpty)
        XCTAssertEqual(log.update([], now: at(300)).gone, first.new.compactMap(\.notification))
        // It needs the user again.
        XCTAssertEqual(announce(&log, [alert(["orca-1"], at: 400)], at: 400).new.count, 1)
    }

    func testSecondQuestion() {
        var log = AlertLog(started: started)
        let first = announce(&log, [alert(["claude:1"], at: 5)], at: 5).new
        // Another source dates the same question a little later.
        XCTAssertTrue(announce(&log, [alert(["claude:1"], at: 8)], at: 100).new.isEmpty)
        let second = announce(&log, [alert(["claude:1"], at: 200)], at: 200)
        XCTAssertEqual(second.new.count, 1)
        XCTAssertEqual(second.gone, first.compactMap(\.notification), "takes the place of the first")
        XCTAssertTrue(announce(&log, [alert(["claude:1"], at: 200)], at: 300).new.isEmpty)
    }

    func testOldQuestionThenANewOne() {
        var log = AlertLog(started: started)
        XCTAssertTrue(announce(&log, [alert(["claude:1"], at: -60)], at: 0).new.isEmpty)
        XCTAssertEqual(announce(&log, [alert(["claude:1"], at: 200)], at: 200).new.count, 1)
    }

    func testWhatIsntNews() {
        var log = AlertLog(started: started)
        XCTAssertTrue(announce(&log, [alert(["old"], at: -5)], at: 0).new.isEmpty)
        XCTAssertEqual(announce(&log, [alert(["old"], at: -5), alert(["undated"], at: nil)], at: 100).new.count, 1)
        // A machine that drops out for a moment.
        XCTAssertEqual(announce(&log, [alert(["remote"], at: 200)], at: 200).new.count, 1)
        _ = log.update([], now: at(300))
        XCTAssertTrue(announce(&log, [alert(["remote"], at: 200)], at: 310).new.isEmpty)
    }

    /// A plan's limit stops all agents, one after the other.
    func testTheSameForSeveral() {
        func stopped(_ id: String, at seconds: TimeInterval, _ body: String, isShared: Bool = true) -> (module: String, alert: ModuleAlert) {
            ("runtimes", ModuleAlert(ids: [id], kind: .problem, title: id, body: body, since: at(seconds), isShared: isShared))
        }
        var log = AlertLog(started: started)
        let first = [stopped("1", at: 0, "Limit"), stopped("2", at: 0, "Limit")]
        XCTAssertEqual(announce(&log, first, at: 0).new.map(\.alert.title), ["1"])
        XCTAssertTrue(announce(&log, first + [stopped("3", at: 200, "Limit")], at: 200).new.isEmpty)
        XCTAssertEqual(announce(&log, first + [stopped("4", at: 400, "Another limit")], at: 400).new.map(\.alert.title), ["4"])
        XCTAssertEqual(announce(&log, [stopped("1", at: 450, "Limit")], at: 450).new.count, 1, "the same one again")
        // Also when the user has seen to the first ones.
        XCTAssertTrue(announce(&log, [stopped("7", at: 500, "Limit")], at: 500).new.isEmpty)
        XCTAssertEqual(announce(&log, [stopped("8", at: 20000, "Limit")], at: 20000).new.map(\.alert.title), ["8"])
        let others = [stopped("5", at: 30000, "Error", isShared: false), stopped("6", at: 30000, "Error", isShared: false)]
        XCTAssertEqual(announce(&log, others, at: 30000).new.map(\.alert.title), ["5", "6"])
    }

    // MARK: When

    func testWaitsAMoment() {
        var log = AlertLog(started: started)
        let first = log.update([alert(["1"], at: 5)], now: at(6))
        XCTAssertEqual(first, AlertLog.Update(next: at(5 + pause)))
        // Answered before that: nobody hears of it.
        XCTAssertEqual(log.update([], now: at(8)), AlertLog.Update())
        // It was only out of sight.
        XCTAssertEqual(log.update([alert(["1"], at: 5)], now: at(9)).next, at(5 + pause))
        XCTAssertEqual(log.update([alert(["1"], at: 5)], now: at(5 + pause)).ask.count, 1)
        // It isn't asked twice, and nothing happens until there's an answer.
        XCTAssertEqual(log.update([alert(["1"], at: 5)], now: at(60)), AlertLog.Update())
        // The clock of another computer is an hour ahead.
        XCTAssertEqual(log.update([alert(["2"], at: 3700)], now: at(100)).next, at(100 + pause))
        XCTAssertEqual(log.update([alert(["2"], at: 3700)], now: at(100 + pause)).ask.count, 1)
    }

    func testToldElsewhere() {
        let cases: [(AlertLog.Told, TimeInterval?)] = [(.yes, nil), (.maybe, patience), (.no, 0)]
        for (told, later) in cases {
            var log = AlertLog(started: started)
            let alerts = [alert(["1"], at: 0)]
            for entry in log.update(alerts, now: at(pause)).ask { log.answer(entry, told, now: at(pause)) }
            let update = log.update(alerts, now: at(pause))
            XCTAssertEqual(update.new.count, later == 0 ? 1 : 0, "\(told)")
            XCTAssertEqual(update.next, later == patience ? at(pause + patience) : nil, "\(told)")
            XCTAssertEqual(log.update(alerts, now: at(pause + patience)).new.count, later == patience ? 1 : 0, "\(told)")
            XCTAssertEqual(log.update(alerts, now: at(3600)), AlertLog.Update(), "\(told)")
        }
    }

    func testAnswerToAnEarlierQuestion() {
        var log = AlertLog(started: started)
        let asked = log.update([alert(["1"], at: 0)], now: at(pause)).ask
        XCTAssertEqual(asked.count, 1)
        // The next question is up when the answer comes.
        _ = log.update([alert(["1"], at: 60)], now: at(61))
        log.answer(asked[0], .yes, now: at(61))
        XCTAssertEqual(log.update([alert(["1"], at: 60)], now: at(60 + pause)).ask.count, 1)
    }

    func testAppInFront() {
        var log = AlertLog(started: started)
        let question = [alert(["1"], at: 0)]
        for entry in log.update(question, now: at(pause)).ask { log.answer(entry, .no, now: at(pause)) }
        XCTAssertEqual(log.update(question, now: at(pause)) { _ in true }, AlertLog.Update(next: at(pause + patience)))
        // They go to another app.
        XCTAssertEqual(log.update(question, now: at(pause + 5)).new.count, 1)

        // They stay, but may see something else of it.
        for entry in log.update([alert(["2"], at: 100)], now: at(100 + pause)).ask { log.answer(entry, .no, now: at(100 + pause)) }
        XCTAssertEqual(log.update([alert(["2"], at: 100)], now: at(100 + pause + patience)) { _ in true }.new.count, 1)

        _ = log.update([], now: at(400))

        // They saw that this was done, also when they go to another app before it would be announced.
        let news = [alert(["3"], at: 500, .news)], due = at(500 + AlertLog.longPause)
        XCTAssertEqual(log.update(news, now: at(501)) { _ in true }, AlertLog.Update())
        XCTAssertEqual(log.update(news, now: due), AlertLog.Update())
        // Or while someone finds out whether another app told them.
        let next = [alert(["4"], at: 500, .news)], asked = log.update(next, now: due).ask
        XCTAssertEqual(asked.count, 1)
        _ = log.update(next, now: due) { _ in true }
        log.answer(asked[0], .no, now: due)
        XCTAssertEqual(log.update(next, now: due), AlertLog.Update())
    }

    /// The module lists finished work only for a while. Who was away still finds it in Notification Center, also when it failed.
    func testWhatStays() {
        for kind in [ModuleAlert.Kind.news, .problem] {
            var log = AlertLog(started: started)
            let early = announce(&log, [alert(["1"], at: 0, kind, until: 1800)], at: 0).new.compactMap(\.notification)
            XCTAssertEqual(early.count, 1)
            XCTAssertEqual(log.update([], now: at(1700)).gone, early, "the user has seen it")
            XCTAssertEqual(announce(&log, [alert(["2"], at: 1900, kind, until: 3700)], at: 1900).new.count, 1)
            XCTAssertEqual(log.update([], now: at(3700)).gone, [])
        }
    }

    // MARK: About agents

    private func session(_ state: RuntimeSession.State, _ source: RuntimeSession.Source = .local, isFailed: Bool = false,
                         apps: [String] = ["/Applications/Terminal.app"], tool: AITool = .claudeCode, last: AgentSession.LastEvent = .text) -> RuntimeSession {
        var local = AgentSession(id: "claude-code:1", tool: tool, cwd: "/tmp/shop", project: "shop", status: state == .done ? .idle : .waiting)
        local.ancestors = apps.map { $0 + "/Contents/MacOS/app" }
        local.lastReply = "All tests pass."
        local.lastEvent = last
        return RuntimeSession(id: "1", source: source, agent: "shop", title: "Fix the cart", state: state, since: started, activity: "Approve", folder: nil,
                              local: source == .local ? local : nil, isFailed: isFailed || local.hasFailed)
    }

    private let terminal = SessionWindow.App(path: "/Applications/Terminal.app", id: "com.example.terminal")
    private let claude = SessionWindow.App(path: "/Applications/Claude.app", id: SessionWindow.claudeApp)

    private func made(_ s: RuntimeSession, worked: TimeInterval? = nil, isHere: Bool = true) -> ModuleAlert? {
        s.alert(since: started, worked: worked, isHere: isHere, windowed: [terminal, claude])
    }

    func testWhatIsTold() {
        XCTAssertEqual(made(session(.needsYou)).map { [$0.title, $0.subtitle, $0.body] }, ["shop", "Fix the cart", "Approve"])
        XCTAssertEqual(made(session(.needsYou))?.kind, .question)
        XCTAssertEqual(made(session(.done, .multica, isFailed: true)).map { [$0.body] }, ["Stopped with an error"])
        XCTAssertEqual(made(session(.done, .multica, isFailed: true))?.kind, .problem)
        var late = session(.done, .copilotCloud, isFailed: true)
        late.activity = "Took too long"
        XCTAssertEqual(made(late).map { [$0.body] }, ["Took too long"])
        // The tool says what it was. Later its time only changes because of a dialog.
        XCTAssertEqual(made(session(.done, last: .failed), worked: 10).map { [$0.body] }, ["All tests pass."])
        XCTAssertEqual(made(session(.done, last: .failed), worked: 10)?.kind, .problem)
        var stopped = session(.done, tool: .codex, last: .failed)
        stopped.local?.failure = "Out of credits"
        XCTAssertEqual(made(stopped, worked: 10).map { [$0.body] }, ["Out of credits"])
        XCTAssertNil(made(session(.done, last: .failed)))
        XCTAssertEqual(made(session(.done), worked: 24 * 60).map { [$0.body] }, ["Done after 24m: All tests pass."])
        XCTAssertEqual(made(session(.done), worked: 24 * 60)?.kind, .news)
        XCTAssertEqual(made(session(.done), worked: 24 * 60)?.until, started + Inbox.waits)
        XCTAssertNil(made(session(.needsYou))?.until)
        XCTAssertNil(made(session(.done, last: .interrupted), worked: 24 * 60), "the user stopped it")
        // A tool whose log doesn't say that it's done may only be at a long build.
        XCTAssertNil(made(session(.done, tool: .codex), worked: 24 * 60))
        XCTAssertNotNil(made(session(.done, tool: .codex, last: .turnEnd), worked: 24 * 60))
        XCTAssertNil(made(session(.done), worked: 60))
        XCTAssertNil(made(session(.done)))
        // It left a server running, or waits for a build.
        XCTAssertEqual(made(session(.background), worked: 24 * 60).map { [$0.body] }, ["Turn finished after 24m: All tests pass."])
        // It may be in front of the user, e.g. in tmux.
        XCTAssertNil(made(session(.done, apps: []), worked: 24 * 60))
        XCTAssertNotNil(made(session(.done, apps: []), worked: 24 * 60, isHere: false))
        var inTmux = session(.done, apps: [])
        inTmux.local?.viewers = [terminal.path + "/Contents/MacOS/app"]
        XCTAssertEqual(made(inTmux, worked: 24 * 60)?.app, terminal.id, "that tmux shows in a terminal")
        for state in [RuntimeSession.State.running, .queued] { XCTAssertNil(made(session(state), worked: 3600)) }
        // The plan's limit stops the others too.
        XCTAssertEqual([AgentSession.LastEvent.limited, .failed].map { made(session(.done, last: $0), worked: 10)?.isShared }, [true, false])
    }

    /// Claude Code has a terminal tell only after a minute that it stopped, whatever for.
    func testHowLongItWaits() {
        func pause(_ s: RuntimeSession, isHere: Bool = true) -> TimeInterval? { made(s, worked: 24 * 60, isHere: isHere).map(AlertLog.pause) }
        XCTAssertEqual(pause(session(.needsYou)), 10)
        XCTAssertEqual(pause(session(.done)), 75)
        XCTAssertEqual(pause(session(.done, last: .failed)), 75)
        XCTAssertEqual(pause(session(.done, last: .failed), isHere: false), 10)
        XCTAssertEqual(pause(session(.done, .multica, isFailed: true)), 10)
    }

    func testWhoElseTells() {
        let inTerminal = made(session(.needsYou, apps: ["/Applications/Helper.app", terminal.path]))
        XCTAssertEqual(inTerminal?.app, terminal.id)
        XCTAssertEqual(inTerminal?.tellers?.apps.contains(terminal.id), true)
        XCTAssertEqual(inTerminal?.tellers?.isUsual, false)
        let inClaude = made(session(.needsYou, apps: [claude.path]))
        XCTAssertEqual(inClaude?.app, claude.id)
        XCTAssertEqual(inClaude?.tellers?.isUsual, true)
        var inChatGPT = session(.needsYou, apps: [], tool: .codex)
        inChatGPT.local?.entrypoint = CodexTranscripts.chatGPT
        XCTAssertEqual(made(inChatGPT)?.app, SessionWindow.chatGPTApp)
        XCTAssertEqual(made(inChatGPT)?.tellers?.apps.contains(SessionWindow.chatGPTApp), true)
        XCTAssertEqual(made(inChatGPT)?.tellers?.isUsual, true)
        XCTAssertEqual(made(inChatGPT, isHere: false)?.tellers, .init(apps: []))
        var inCursor = session(.needsYou, apps: [], tool: .cursor)
        inCursor.local?.entrypoint = CursorTranscripts.app
        XCTAssertEqual(made(inCursor)?.app, "com.todesktop.230313mzl4w4u92")
        XCTAssertEqual(made(inCursor)?.tellers?.isUsual, false)
        XCTAssertNil(made(inCursor, isHere: false)?.app)
        // What an app on another computer shows, nobody sees here.
        let elsewhere = made(session(.needsYou, apps: [terminal.path]), isHere: false)
        XCTAssertNil(elsewhere?.app)
        XCTAssertEqual(elsewhere?.tellers?.apps, [])
        // Orca's app also tells about the agents on its servers.
        XCTAssertEqual(made(session(.needsYou, .orca), isHere: false)?.tellers, .init(apps: [SessionWindow.orcaApp], isUsual: true))
        var thread = session(.needsYou, .claudeProjects)
        XCTAssertEqual(made(thread, isHere: false)?.app, SessionWindow.claudeApp)
        XCTAssertEqual(made(thread, isHere: false)?.tellers, .init(apps: [SessionWindow.claudeApp], isUsual: true, headStart: 90))
        // It wasn't read for a while.
        XCTAssertEqual(thread.alert(since: started, delay: 300, worked: nil, isHere: false, windowed: [])?.tellers?.headStart, 330)
        // It goes on in a terminal of this Mac.
        thread.local = session(.needsYou, apps: [terminal.path]).local
        XCTAssertEqual(made(thread, isHere: false)?.app, terminal.id)
        XCTAssertEqual(made(thread, isHere: false)?.tellers?.apps.isSuperset(of: [terminal.id, SessionWindow.claudeApp, "com.apple.ScriptEditor2"]), true)
        // Of what's done, the Claude app shows no banner.
        let done = made(session(.done, apps: [claude.path]), worked: 24 * 60)
        XCTAssertEqual(done?.app, claude.id)
        XCTAssertEqual(done?.tellers?.apps.contains(claude.id), false)
        XCTAssertEqual(done?.tellers?.isUsual, false)
    }

    /// "Done after 24m" is only said of the work that took that long.
    func testHowLongItWorked() {
        var history = AgentHistory(), host = RuntimeHost(id: "mac", name: "Mac", isOnline: true)
        func worked(_ state: RuntimeSession.State, since: TimeInterval, now: TimeInterval) -> TimeInterval? {
            let s = RuntimeSession(id: "a", source: .local, agent: "shop", title: nil, state: state, since: at(since), folder: nil)
            host.sessions = [s]
            history.update([host], now: at(now))
            return history.worked(s, on: host)
        }
        XCTAssertNil(worked(.running, since: 0, now: 10))
        XCTAssertEqual(worked(.done, since: 1440, now: 1441), 1440)
        XCTAssertEqual(worked(.done, since: 1440, now: 1500), 1440)
        // An answer that took seconds, or a dialog that was opened and closed.
        XCTAssertNil(worked(.done, since: 1800, now: 1801))
        XCTAssertNil(worked(.running, since: 2000, now: 2001))
        _ = worked(.needsYou, since: 3000, now: 3001)
        // The user refused what it asked.
        XCTAssertNil(worked(.done, since: 3010, now: 3011))
        XCTAssertNil(worked(.running, since: 4000, now: 4001))
        XCTAssertEqual(worked(.done, since: 5000, now: 5001), 1000)
    }

    func testHowClaudeCodeStopped() {
        func last(_ lines: String...) -> AgentSession.LastEvent? { ClaudeCodeSource.parse(Data(lines.joined(separator: "\n").utf8)).lastEvent }
        let prompt = #"{"type":"user","message":{"content":"Fix the cart"}}"#, end = #"{"type":"system","subtype":"turn_duration"}"#
        let error = #"{"type":"assistant","isApiErrorMessage":true,"message":{"content":[{"type":"text","text":"API Error: Overloaded"}]}}"#
        let limit = #"{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","message":{"content":[{"type":"text","text":"You've hit your limit"}]}}"#
        let busy = #"{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","message":{"content":[{"type":"text","text":"API Error: Too many requests"}]}}"#
        let compacted = #"{"type":"system","subtype":"compact_boundary"}"#
        let stopped = #"{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#
        let reply = #"{"type":"assistant","message":{"content":[{"type":"text","text":"All tests pass."}]}}"#
        XCTAssertEqual(last(prompt, error), .failed)
        XCTAssertEqual(last(prompt, error, end), .failed)
        XCTAssertEqual(last(prompt, limit, end), .limited)
        XCTAssertEqual(last(prompt, busy, end), .failed)
        XCTAssertEqual(last(prompt, error, end, compacted), .turnEnd)
        XCTAssertEqual(last(prompt, stopped), .interrupted)
        XCTAssertEqual(last(prompt, error, prompt), .prompt)
        XCTAssertEqual(last(prompt, error, prompt, reply, end), .turnEnd)
    }

    // MARK: Other apps' notifications

    func testShownNotification() {
        func line(_ message: String, at time: String = "2026-01-02 12:00:10.250000+0200", user: Int = 501) -> String {
            let o: JSONObject = ["eventMessage": message, "timestamp": time, "userID": user, "messageType": "Default"]
            return String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self)
        }
        func shown(_ app: String, _ rest: String = "> as banner ([\"sound\", \"alert\"])") -> String {
            "Presenting <NotificationRecord app:\"\(app)\" ident:\"0A1B-2C3D\" req:\"0A1B-2C3D\" uuid:\"1\" source:\"2\"" + rest
        }
        func all(_ lines: [String]) -> [ShownNotification] { ShownNotification.all(in: Data(lines.joined(separator: "\n").utf8), user: 501) }
        XCTAssertEqual(all([line(shown("com.example.two"), at: "2026-01-02 13:00:00.000000+0200"), line(shown("com.example.one"))]),
                       [.init(app: "com.example.one", time: at(10.25)), .init(app: "com.example.two", time: at(3600))])
        XCTAssertEqual(all([line(shown("com.example.one"), user: 502)]), [], "another account")
        XCTAssertEqual(all([line("Presenting deferred" + shown("com.example.one").dropFirst(10))]), [], "not yet")
        XCTAssertEqual(all([line(shown("com.example.one", " alertStyle:\"none\">"))]), [], "not on the screen")
        XCTAssertEqual(all(["{\"count\":1,\"finished\":1}", "", "log: nothing"]), [])
    }

    // MARK: About limits

    func testLimits() {
        let start = started, end = started + 5 * 3600
        func limit(_ percent: Double, resets: Date? = nil) -> UsageLimit {
            UsageLimit(id: "session", tool: .claudeCode, label: "5h", usedPercent: percent, windowStart: (resets ?? end) - 5 * 3600, resetsAt: resets ?? end)
        }
        var alerts = LimitAlerts()
        alerts.update([], now: start)
        alerts.update([limit(20)], now: start + 3600)
        XCTAssertTrue(alerts.warnings.isEmpty)
        // It would run out within the hour, but most of it is left.
        alerts.update([limit(60)], now: start + 3600)
        XCTAssertTrue(LimitPace(limit(60), now: start + 3600).isUrgent(now: start + 3600))
        XCTAssertFalse(alerts.isWarned(limit(60)), "so the card stays where it is")
        let now = start + 2 * 3600
        alerts.update([limit(85)], now: now)
        XCTAssertEqual(alerts.warnings["claude-code:session"]?.since, now)
        // Now it would last, then not again, then it's used up: it was said.
        XCTAssertFalse(LimitAlerts.isNews(limit(85), now: now + 9000))
        for (percent, later) in [(85.0, 9000.0), (95, 9600), (100, 10000)] {
            alerts.update([limit(percent)], now: now + later)
            XCTAssertEqual(alerts.warnings["claude-code:session"]?.since, now)
            XCTAssertTrue(alerts.isWarned(limit(percent)))
        }
        // A bigger plan, which runs out too.
        alerts.update([limit(10)], now: now + 10100)
        XCTAssertTrue(alerts.warnings.isEmpty)
        alerts.update([limit(100)], now: now + 10200)
        XCTAssertEqual(alerts.warnings["claude-code:session"]?.since, now + 10200)
        // The next window.
        alerts.update([limit(1, resets: end + 5 * 3600)], now: end + 60)
        XCTAssertTrue(alerts.warnings.isEmpty)
        alerts.update([limit(100, resets: end + 5 * 3600)], now: end + 7200)
        XCTAssertEqual(alerts.warnings["claude-code:session"]?.since, end + 7200)
        // What was used up when Sidelong started isn't news.
        var later = LimitAlerts()
        later.update([limit(100)], now: now)
        XCTAssertEqual(later.warnings["claude-code:session"]?.since, .distantPast)
    }
}
