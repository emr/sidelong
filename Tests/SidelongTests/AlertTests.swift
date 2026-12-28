import XCTest
@testable import Sidelong

final class AlertTests: XCTestCase {
    private let started = utc("2026-01-02T10:00:00Z")
    private let pause = AlertLog.pause(.question), patience = AlertLog.patience

    private func at(_ seconds: TimeInterval) -> Date { started + seconds }

    private func alert(_ ids: Set<String>, at seconds: TimeInterval?, _ kind: ModuleAlert.Kind = .question) -> (module: String, alert: ModuleAlert) {
        ("runtimes", ModuleAlert(ids: ids, kind: kind, title: "Agent", body: "Approve", since: seconds.map(at)))
    }

    /// Updates until the alerts are announced, or not, when nobody else tells.
    private func announce(_ log: inout AlertLog, _ alerts: [(module: String, alert: ModuleAlert)], at seconds: TimeInterval) -> AlertLog.Update {
        var all = AlertLog.Update()
        for later in [0, pause, AlertLog.pause(.news)] {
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

        // What's done needs nothing.
        let news = [alert(["3"], at: 500, .news)], due = at(500 + AlertLog.pause(.news))
        for entry in log.update(news, now: due).ask { log.answer(entry, .no, now: due) }
        XCTAssertEqual(log.update(news, now: due) { _ in true }, AlertLog.Update())
        XCTAssertEqual(log.update(news, now: due + 60), AlertLog.Update())
    }

    /// The module lists finished work only for a while. Who was away still finds it in Notification Center.
    func testNewsStays() {
        var log = AlertLog(started: started)
        let early = announce(&log, [alert(["1"], at: 0, .news)], at: 0).new.compactMap(\.notification)
        XCTAssertEqual(log.update([], now: at(120)).gone, early)
        XCTAssertEqual(announce(&log, [alert(["2"], at: 200, .news)], at: 200).new.count, 1)
        XCTAssertEqual(log.update([], now: at(200 + 1800)).gone, [])
    }

    // MARK: About agents

    private func session(_ state: RuntimeSession.State, _ source: RuntimeSession.Source = .local, isFailed: Bool = false,
                         apps: [String] = []) -> RuntimeSession {
        var local = AgentSession(id: "claude-code:1", tool: .claudeCode, cwd: "/tmp/shop", project: "shop", status: .waiting)
        local.ancestors = apps.map { $0 + "/Contents/MacOS/app" }
        local.lastReply = "All tests pass."
        return RuntimeSession(id: "1", source: source, agent: "shop", title: "Fix the cart", state: state, activity: "Approve", folder: nil,
                              local: source == .local ? local : nil, isFailed: isFailed)
    }

    private let terminal = SessionWindow.App(path: "/Applications/Terminal.app", id: "com.example.terminal")
    private let claude = SessionWindow.App(path: "/Applications/Claude.app", id: SessionWindow.claudeApp)

    private func made(_ s: RuntimeSession, worked: TimeInterval? = nil, isHere: Bool = true) -> ModuleAlert? {
        s.alert(since: started, worked: worked, isHere: isHere, windowed: [terminal, claude])
    }

    func testWhatIsTold() {
        XCTAssertEqual(made(session(.needsYou)).map { [$0.title, $0.subtitle, $0.body] }, ["shop", "Fix the cart", "Approve"])
        XCTAssertEqual(made(session(.needsYou))?.kind, .question)
        XCTAssertEqual(made(session(.needsYou, isFailed: true))?.kind, .problem)
        XCTAssertEqual(made(session(.done, isFailed: true), worked: 10)?.kind, .problem)
        XCTAssertEqual(made(session(.done), worked: 24 * 60).map { [$0.body] }, ["Done after 24m: All tests pass."])
        XCTAssertEqual(made(session(.done), worked: 24 * 60)?.kind, .news)
        XCTAssertNil(made(session(.done), worked: 60))
        XCTAssertNil(made(session(.done)))
        for state in [RuntimeSession.State.running, .background, .queued] { XCTAssertNil(made(session(state), worked: 3600)) }
    }

    func testWhoElseTells() {
        let inTerminal = made(session(.needsYou, apps: ["/Applications/Helper.app", terminal.path]))
        XCTAssertEqual(inTerminal?.app, terminal.id)
        XCTAssertEqual(inTerminal?.tellers?.apps.contains(terminal.id), true)
        XCTAssertEqual(inTerminal?.tellers?.isUsual, false)
        let inClaude = made(session(.needsYou, apps: [claude.path]))
        XCTAssertEqual(inClaude?.app, claude.id)
        XCTAssertEqual(inClaude?.tellers?.isUsual, true)
        // What an app on another computer shows, nobody sees here.
        let elsewhere = made(session(.needsYou, apps: [terminal.path]), isHere: false)
        XCTAssertNil(elsewhere?.app)
        XCTAssertEqual(elsewhere?.tellers?.apps, ["com.anthropic.claude"])
        // Orca's app also tells about the agents on its servers.
        XCTAssertEqual(made(session(.needsYou, .orca), isHere: false)?.tellers, .init(apps: [SessionWindow.orcaApp], isUsual: true))
        XCTAssertEqual(made(session(.needsYou, .claudeProjects), isHere: false)?.app, SessionWindow.claudeApp)
    }

    // MARK: Other apps' notifications

    func testShownNotifications() {
        func line(_ message: String, at time: String = "2026-01-02 12:00:10.250000+0200", user: Int = 501) -> String {
            let o: JSONObject = ["eventMessage": message, "timestamp": time, "userID": user, "messageType": "Default"]
            return String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self)
        }
        func shown(_ app: String, _ rest: String = "> as banner ([\"sound\", \"alert\"])") -> String {
            "Presenting <NotificationRecord app:\"\(app)\" ident:\"0A1B-2C3D\" req:\"0A1B-2C3D\" uuid:\"1\" source:\"2\"" + rest
        }
        func times(_ lines: [String]) -> [TimeInterval] {
            ShownNotifications.times(of: ["com.example.one", "com.example.two"], since: started, in: Data(lines.joined(separator: "\n").utf8), user: 501)
                .map { $0.timeIntervalSince(started) }
        }
        XCTAssertEqual(times([line(shown("com.example.two"), at: "2026-01-02 13:00:00.000000+0200"), line(shown("com.example.one"))]), [10.25, 3600])
        XCTAssertEqual(times([line(shown("com.example.other")), line(shown("com.example.one.helper"))]), [], "other apps")
        XCTAssertEqual(times([line(shown("com.example.one"), user: 502)]), [], "another account")
        XCTAssertEqual(times([line(shown("com.example.one"), at: "2026-01-02 11:59:59.000000+0200")]), [], "earlier")
        XCTAssertEqual(times([line("Presenting deferred" + shown("com.example.one").dropFirst(10))]), [], "not yet")
        XCTAssertEqual(times([line(shown("com.example.one", " alertStyle:\"none\">"))]), [], "not on the screen")
        XCTAssertEqual(times(["{\"count\":1,\"finished\":1}", "", "log: nothing"]), [])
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
        XCTAssertTrue(alerts.warnings.isEmpty)
        let now = start + 2 * 3600
        alerts.update([limit(85)], now: now)
        XCTAssertEqual(alerts.warnings["claude-code:session"]?.since, now)
        // Slower, then faster again, then used up: it was said.
        for (i, percent) in [80.0, 86, 100].enumerated() { alerts.update([limit(percent)], now: now + Double(i + 1) * 1800) }
        XCTAssertEqual(alerts.warnings["claude-code:session"]?.since, now)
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
