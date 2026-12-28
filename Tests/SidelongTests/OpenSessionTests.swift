import XCTest
@testable import Sidelong

/// Which transcripts are open sessions, and of which process.
final class OpenSessionTests: XCTestCase {
    private let now = utc("2026-01-02T10:00:00Z")

    private func transcript(_ id: String, _ cwd: String, _ secondsAgo: TimeInterval, over: Bool?) -> Transcript {
        var t = Transcript(id: id)
        t.prompt("Go", at: now.addingTimeInterval(-secondsAgo))
        t.cwd = cwd; t.turnOver = over
        return t
    }

    private func sessions(_ transcripts: [Transcript], _ running: [ToolProcess]) -> [AgentSession] {
        TranscriptSource.sessions(.codex, transcripts, running, now: now, home: "/Users/me")
    }

    func testAProcessHasTheLatestSessionOfItsFolder() {
        let started = now.addingTimeInterval(-3600)
        let found = sessions([transcript("new", "/Users/me/a", 5, over: false), transcript("old", "/Users/me/a", 900, over: true),
                              transcript("other", "/Users/me/b", 5, over: false)],
                             [ToolProcess(pid: 7, cwd: "/Users/me/a", started: started)])
        XCTAssertEqual(found.map(\.id), ["codex:new"])
        XCTAssertEqual(found.first?.pid, 7)
        XCTAssertEqual(found.first?.status, .busy)
    }

    func testAnOldTranscriptIsNotANewProcess() {
        XCTAssertTrue(sessions([transcript("old", "/Users/me/a", 900, over: true)],
                               [ToolProcess(pid: 7, cwd: "/Users/me/a", started: now.addingTimeInterval(-60))]).isEmpty)
    }

    func testAnAppRunsSessionsAnywhere() {
        let found = sessions([transcript("a", "/Users/me/a", 60, over: true), transcript("b", "/Users/me/b", 7200, over: true)],
                             [ToolProcess(pid: 7, cwd: "/", started: now.addingTimeInterval(-90000))])
        XCTAssertEqual(found.map(\.id), ["codex:a"])
        XCTAssertNil(found.first?.pid)
    }

    func testOneStartedAtTheTopHasItsSession() {
        let all = [transcript("a", "/", 7200, over: true), transcript("closed", "/Users/me/a", 60, over: true)]
        XCTAssertEqual(sessions(all, [ToolProcess(pid: 7, cwd: "/", started: now.addingTimeInterval(-90000))]).map(\.pid), [7])
    }

    private func ran(_ t: Transcript, _ pid: Int32, _ secondsAgo: TimeInterval) -> Transcript {
        var t = t
        t.runner = .init(pid: pid, since: now.addingTimeInterval(-secondsAgo))
        return t
    }

    func testASessionClosedWithItsProcessIsGone() {
        var asking = transcript("a", "/Users/me/a", 60, over: false)
        asking.ask("q", .answer, "Which map?", at: now.addingTimeInterval(-60))
        let started = now.addingTimeInterval(-90000), other = ToolProcess(pid: 9, cwd: "/", started: started)
        XCTAssertEqual(sessions([ran(asking, 7, 60)], [other]).count, 0)
        // Another one has its number now.
        XCTAssertEqual(sessions([ran(asking, 7, 60)], [other, ToolProcess(pid: 7, cwd: "/Users/me/a", started: now.addingTimeInterval(-20))]).count, 0)
        // A launcher counts as the program it started.
        let launcher = ToolProcess(pid: 6, cwd: "/Users/me/a", started: started, programs: [7])
        XCTAssertEqual(sessions([ran(asking, 7, 60)], [other, launcher]).map(\.pid), [6])
        XCTAssertEqual(sessions([ran(asking, 7, 60)], [other, launcher]).first?.status, .waiting)
        // It was opened again since, and the question isn't there any more.
        let again = sessions([ran(asking, 7, 5)], [ToolProcess(pid: 7, cwd: "/Users/me/a", started: now.addingTimeInterval(-20))])
        XCTAssertEqual(again.map(\.status), [.idle])
    }

    func testATerminalHasItsLatestSession() {
        let found = sessions([ran(transcript("new", "/Users/me/a", 5, over: true), 7, 5), ran(transcript("old", "/Users/me/b", 60, over: true), 7, 60)],
                             [ToolProcess(pid: 7, cwd: "/Users/me/a", started: now.addingTimeInterval(-90000))])
        XCTAssertEqual(found.map(\.id), ["codex:new"])
    }

    func testAServerHasManySessions() {
        let server = ToolProcess(pid: 7, cwd: "/Users/me/a", started: now.addingTimeInterval(-90000), kind: .server)
        var asking = transcript("asking", "/Users/me/b", 7200, over: false)
        asking.ask("q", .answer, "Which map?", at: now.addingTimeInterval(-7200))
        let all = [ran(transcript("a", "/Users/me/a", 60, over: true), 7, 60), ran(asking, 7, 60), ran(transcript("old", "/Users/me/a", 7200, over: true), 7, 60),
                   transcript("closed", "/Users/me/a", 30, over: true)]
        let found = sessions(all, [server])
        XCTAssertEqual(found.map(\.id), ["codex:a", "codex:asking"])
        XCTAssertEqual(found.map(\.pid), [7, 7])
    }

    func testADaemonsSessionIsTheTerminalsThatShowsIt() {
        let started = now.addingTimeInterval(-90000), daemon = ToolProcess(pid: 7, cwd: "/Users/me/b", started: started, kind: .daemon)
        let all = [ran(transcript("a", "/Users/me/a", 60, over: true), 7, 60), ran(transcript("b", "/Users/me/b", 60, over: true), 7, 60)]
        let found = sessions(all, [daemon, ToolProcess(pid: 8, cwd: "/Users/me/a", started: started)])
        XCTAssertEqual(found.map(\.id), ["codex:a", "codex:b"])
        XCTAssertEqual(found.map(\.pid), [8, nil])
    }

    func testAToolThatTellsItsProcessesHasNoOthers() {
        let atHome = [ToolProcess(pid: 7, cwd: "/Users/me", started: now.addingTimeInterval(-90000))], closed = [transcript("a", "/Users/me/a", 60, over: true)]
        XCTAssertEqual(sessions(closed, atHome).count, 1)
        XCTAssertEqual(TranscriptSource.sessions(.copilot, closed, atHome, tellsProcess: true, now: now, home: "/Users/me").count, 0)
    }

    func testAnAppsSessionsComeBackWithIt() {
        var asking = transcript("a", "/Users/me/a", 7200, over: false), new = transcript("b", "/Users/me/b", 5, over: true)
        asking.ask("q", .answer, "Which map?", at: now.addingTimeInterval(-7200))
        asking.app = "chatgpt"; new.app = "chatgpt"
        let app = ToolProcess(pid: 9, cwd: "/Applications", started: now.addingTimeInterval(-60), kind: .server)
        let found = sessions([ran(new, 9, 5), ran(asking, 7, 7200)], [app])
        XCTAssertEqual(found.map(\.id), ["codex:b", "codex:a"])
        XCTAssertEqual(found.map(\.status), [.idle, .idle])
        XCTAssertEqual(sessions([ran(asking, 7, 7200)], [app]).count, 0)
    }

    func testAnAppsSessionsStayForADay() {
        var idle = transcript("a", "/Users/me/a", 7200, over: true)
        idle.app = "chatgpt"; idle.group = "Atlas"
        func found(_ kind: ToolProcess.Kind) -> [AgentSession] {
            sessions([idle, transcript("b", "/Users/me/b", 7200, over: true)], [ToolProcess(pid: 7, cwd: "/", started: now.addingTimeInterval(-90000), kind: kind)])
        }
        XCTAssertEqual(found(.server).map(\.id), ["codex:a"])
        XCTAssertEqual(found(.server).first?.entrypoint, "chatgpt")
        XCTAssertEqual(found(.server).first?.group, "Atlas")
        XCTAssertEqual(found(.one).count, 0, "a terminal isn't the app")
        let inItsFolder = ToolProcess(pid: 9, cwd: "/Users/me/a", started: now.addingTimeInterval(-90000))
        XCTAssertEqual(sessions([ran(idle, 7, 7200)], [inItsFolder]).count, 0, "nor is one in the thread's folder")
    }

    /// What asks isn't gone because the server also has a chat in its own folder.
    func testAServerThatDoesntSayWhatItRuns() {
        var asking = transcript("asking", "/Users/me/a", 7200, over: false)
        asking.ask("q", .answer, "Which map?", at: now.addingTimeInterval(-7200))
        let started = now.addingTimeInterval(-90000)
        for kind in [ToolProcess.Kind.server, .daemon] {
            let found = sessions([transcript("home", "/Users/me", 5, over: true), transcript("b", "/Users/me/b", 60, over: true), asking],
                                 [ToolProcess(pid: 7, cwd: "/Users/me", started: started, kind: kind)])
            XCTAssertEqual(found.map(\.id), ["codex:home", "codex:b", "codex:asking"])
            XCTAssertEqual(found.map(\.pid), [7, nil, nil])
        }
        // One in a project has only the sessions there.
        let found = sessions([transcript("new", "/Users/me/a", 5, over: true), transcript("b", "/Users/me/b", 60, over: true), asking],
                             [ToolProcess(pid: 7, cwd: "/Users/me/a", started: started, kind: .server)])
        XCTAssertEqual(found.map(\.id), ["codex:new", "codex:asking"])
    }

    func testAnOpenSessionComesBeforeAClosedOne() {
        let started = now.addingTimeInterval(-90000), terminal = ToolProcess(pid: 8, cwd: "/Users/me/a", started: now.addingTimeInterval(-7210))
        var closed = transcript("closed", "/Users/me/a", 5, over: true), open = transcript("open", "/Users/me/a", 7200, over: true)
        (closed.isOpen, open.isOpen) = (false, true)
        XCTAssertEqual(sessions([closed, open], [terminal]).map(\.id), ["codex:open"])
        // Older versions of the tool don't tell.
        XCTAssertEqual(sessions([closed], [terminal]).map(\.id), ["codex:closed"])
        // A daemon doesn't keep what's closed either.
        let daemon = ToolProcess(pid: 7, cwd: "/", started: started, kind: .daemon)
        closed = ran(closed, 7, 5); open = ran(open, 7, 7200)
        XCTAssertEqual(sessions([closed], [daemon, terminal]).count, 0, "it was the daemon's")
        let found = sessions([closed, open], [daemon, terminal])
        XCTAssertEqual(found.map(\.id), ["codex:open"])
        XCTAssertEqual(found.map(\.pid), [8])
        let editor = ToolProcess(pid: 7, cwd: "/", started: started, kind: .server)
        XCTAssertEqual(sessions([closed], [editor]).map(\.id), ["codex:closed"])
        closed.turnOver = false
        XCTAssertEqual(sessions([closed, open], [daemon, terminal]).map(\.id), ["codex:open", "codex:closed"])
        // Neither does a server that has said nothing yet.
        closed = transcript("closed", "/Users/me/a", 5, over: true); closed.isOpen = false
        for kind in [ToolProcess.Kind.server, .daemon] {
            XCTAssertEqual(sessions([closed], [ToolProcess(pid: 7, cwd: "/Users/me/a", started: started, kind: kind)]).count, 0)
        }
    }

    /// Codex writes its logs late, and `codex exec` none.
    func testASessionThatIsNewerThanItsLogs() {
        let started = now.addingTimeInterval(-90000), exec = ToolProcess(pid: 8, cwd: "/Users/me/a", started: now.addingTimeInterval(-30))
        let t = ran(transcript("a", "/Users/me/a", 12, over: false), 7, 60)
        for kind in [ToolProcess.Kind.one, .server] {
            let found = sessions([t], [ToolProcess(pid: 7, cwd: "/", started: started, kind: kind)])
            XCTAssertEqual(found.map(\.pid), [7])
            XCTAssertEqual(found.map(\.status), [.busy])
        }
        XCTAssertEqual(sessions([t], [ToolProcess(pid: 7, cwd: "/", started: started, kind: .daemon), exec]).map(\.pid), [8])
        // Its terminal is closed, or has another one now.
        XCTAssertEqual(sessions([t], [exec]).map(\.pid), [8])
        let next = ran(transcript("next", "/Users/me/a", 5, over: true), 7, 5)
        XCTAssertEqual(sessions([next, t], [ToolProcess(pid: 7, cwd: "/Users/me/a", started: started), exec]).map(\.pid), [7, 8])
        XCTAssertEqual(sessions([ran(t, 7, 12)], [exec]).count, 0, "it was closed")
        var closed = t
        closed.isOpen = false
        XCTAssertEqual(sessions([closed], [exec]).count, 0)
        // `codex exec resume`, a moment after its terminal was closed.
        var resumed = ran(transcript("a", "/Users/me/a", 40, over: false), 7, 42)
        let run = ToolProcess(pid: 8, cwd: "/Users/me/a", started: now.addingTimeInterval(-41), isRun: true)
        XCTAssertEqual(sessions([resumed], [run]).count, 0, "it doesn't say that it's open")
        resumed.isOpen = true
        XCTAssertEqual(sessions([resumed], [run]).map(\.pid), [8])
        XCTAssertEqual(sessions([resumed], [ToolProcess(pid: 8, cwd: "/Users/me/a", started: started)]).count, 0, "that can't have it")
    }

    func testNoTerminalHasTheSessionOfARunThatIsOver() {
        let terminal = ToolProcess(pid: 8, cwd: "/Users/me/a", started: now.addingTimeInterval(-600))
        var t = transcript("a", "/Users/me/a", 60, over: true)
        t.isOpen = false
        XCTAssertEqual(sessions([t], [terminal]).map(\.pid), [8], "an older version's")
        t.isRun = true
        XCTAssertEqual(sessions([t], [terminal]).count, 0)
        XCTAssertEqual(sessions([ran(t, 8, 60)], [terminal]).map(\.pid), [8], "it went on there")
        t.isOpen = nil
        XCTAssertEqual(sessions([t], [terminal]).map(\.pid), [8], "it may have")
    }

    /// After that time the logs would say so. The lock of a killed one stays until the next Codex starts.
    func testASessionWhoseRunWasKilled() {
        let started = now.addingTimeInterval(-90000), daemon = ToolProcess(pid: 7, cwd: "/", started: started, kind: .daemon)
        let terminal = ToolProcess(pid: 8, cwd: "/Users/me/a", started: started), exec = ToolProcess(pid: 9, cwd: "/Users/me/a", started: now.addingTimeInterval(-600), isRun: true)
        var t = ran(transcript("a", "/Users/me/a", 60, over: false), 7, 300)
        t.toolStarted("c", "shell", ["command": "sleep 100"], at: now.addingTimeInterval(-50))
        for isOpen in [true, false] {
            t.isOpen = isOpen
            XCTAssertEqual(sessions([t], [daemon]).count, 0)
            XCTAssertEqual(sessions([t], [daemon, terminal]).count, 0, "it waits for its first prompt")
        }
        t.isOpen = true
        XCTAssertEqual(sessions([t], [daemon, exec]).map(\.pid), [9], "it wasn't")
        XCTAssertEqual(sessions([t], [daemon, ToolProcess(pid: 9, cwd: "/Users/me/a", started: now.addingTimeInterval(-20), isRun: true)]).count, 0, "the next run has another one")
        // Nor does one without logs belong to any terminal, if others have some.
        t.runner = nil
        let logged = ran(transcript("logged", "/Users/me/b", 80000, over: true), 7, 80000)
        XCTAssertEqual(sessions([t, logged], [daemon, terminal]).count, 0)
        XCTAssertEqual(sessions([t, logged], [daemon, exec]).map(\.pid), [9])
        XCTAssertEqual(sessions([t], [daemon, terminal]).map(\.pid), [8], "the logs can't be read")
        // The prompt can be too long ago to know when it was.
        t.turnStarted = nil
        XCTAssertEqual(sessions([t, logged], [daemon, terminal]).count, 0)
        XCTAssertEqual(sessions([t, logged], [daemon, exec]).map(\.pid), [9])
        t.turnStarted = now.addingTimeInterval(-60)
        // The app still lists a thread that went on in a terminal.
        t = ran(t, 7, 300); t.app = "chatgpt"; t.isOpen = false
        let app = ToolProcess(pid: 7, cwd: "/", started: started, kind: .server)
        XCTAssertEqual(sessions([t], [app]).map(\.entrypoint), ["chatgpt"])
        XCTAssertEqual(sessions([t], [app]).map(\.status), [.idle])
    }

    func testASessionIsClosedWithItsProcess() {
        var t = transcript("a", "/Users/me/a", 60, over: false)
        t.process = .init(pid: 7, since: now.addingTimeInterval(-7200))
        XCTAssertEqual(t.ran(since: now.addingTimeInterval(-7200)), t)
        XCTAssertEqual(t.ran(since: now)?.lastEvent, .interrupted)
        XCTAssertNil(t.ran(since: nil))
        t.isOpen = true
        XCTAssertEqual(t.ran(since: nil)?.turnOver, false)
        XCTAssertNil(t.ran(since: nil)?.process)
    }

    func testAnOpenSessionOfAnotherFolder() {
        func terminal(_ pid: Int32, _ cwd: String, _ secondsAgo: TimeInterval = 100) -> ToolProcess {
            ToolProcess(pid: pid, cwd: cwd, started: now.addingTimeInterval(-secondsAgo))
        }
        var open = transcript("open", "/Users/me/a", 60, over: true)
        XCTAssertEqual(sessions([open], [terminal(8, "/Users/me/b")]).count, 0)
        open.isOpen = true
        XCTAssertEqual(sessions([open], [terminal(8, "/Users/me/b")]).map(\.pid), [8])
        XCTAssertEqual(sessions([open], [terminal(8, "/Users/me/b"), terminal(9, "/Users/me/c")]).map(\.pid), [nil], "either has it")
        let daemon = ToolProcess(pid: 7, cwd: "/", started: now.addingTimeInterval(-90000), kind: .daemon)
        XCTAssertEqual(sessions([ran(open, 7, 60)], [daemon, terminal(8, "/Users/me/b")]).map(\.pid), [8])
        XCTAssertEqual(sessions([ran(open, 7, 60)], [daemon]).map(\.pid), [nil])
        XCTAssertEqual(sessions([open], [terminal(8, "/Users/me/b", 20)]).count, 0, "nothing has it: it crashed")
        XCTAssertEqual(sessions([open, ran(transcript("logged", "/x", 80000, over: true), 7, 80000)], [terminal(8, "/Users/me/b", 90000)]).count, 0, "nor here, the logs would say so")
        XCTAssertEqual(sessions([ran(open, 7, 60)], [daemon, terminal(8, "/Users/me/b", 90000)]).map(\.pid), [8], "unless another process runs it")
        let here = transcript("here", "/Users/me/b", 5, over: true)
        XCTAssertEqual(sessions([here, open], [terminal(8, "/Users/me/b")]).map(\.id), ["codex:here"])
        XCTAssertEqual(sessions([here, open], [terminal(8, "/Users/me/b"), terminal(9, "/Users/me/b")]).map(\.pid), [nil, nil])
    }

    /// Cline says who started a session, which can be its background server.
    func testASessionStartedByAServerIsTheTerminalsThatShowsIt() {
        let started = now.addingTimeInterval(-90000), hub = ToolProcess(pid: 7, cwd: "/", started: started, kind: .daemon)
        var t = transcript("a", "/Users/me/a", 60, over: true)
        t.process = .init(pid: 7, since: now.addingTimeInterval(-7200))
        func pids(_ running: [ToolProcess]) -> [Int32?] {
            TranscriptSource.sessions(.cline, [t], running, tellsProcess: true, now: now, home: "/Users/me").map(\.pid)
        }
        XCTAssertEqual(pids([hub, ToolProcess(pid: 8, cwd: "/Users/me/a", started: started)]), [8])
        XCTAssertEqual(pids([hub]), [nil])
        XCTAssertEqual(pids([hub, ToolProcess(pid: 8, cwd: "/Users/me/b", started: started)]), [nil], "its window may be closed")
        t.process = nil; t.isOpen = true    // its process is gone, and another one opened it again
        XCTAssertEqual(pids([hub, ToolProcess(pid: 8, cwd: "/Users/me/a", started: started)]), [8])
        XCTAssertEqual(pids([hub, ToolProcess(pid: 8, cwd: "/Users/me/b", started: started)]), [8], "from another folder")
        XCTAssertEqual(pids([hub]), [])
        for folder in ["/Users/me/a", "/Users/me/b"] {
            XCTAssertEqual(pids([ToolProcess(pid: 8, cwd: folder, started: now.addingTimeInterval(-20))]), [], "it crashed")
        }
    }

    /// Grok has a list of its terminals. What runs without one isn't in it.
    func testATerminalThatTheToolListsHasNoOtherSession() {
        let started = now.addingTimeInterval(-600), launcher = ToolProcess(pid: 7, cwd: "/x", started: started, programs: [8])
        let run = ToolProcess(pid: 9, cwd: "/x", started: started), server = ToolProcess(pid: 10, cwd: "/x", started: started, kind: .server)
        XCTAssertEqual(TranscriptSource.unlisted([launcher, run, server], [8, 10]).map(\.pid), [9, 10])
        XCTAssertEqual(TranscriptSource.unlisted([launcher, run], []).map(\.pid), [7, 9])
    }

    func testATranscriptThatNamesItsProcessIsOpen() {
        var a = transcript("a", "/Users/me/a", 90000, over: true)
        a.process = .init(pid: 9, since: now.addingTimeInterval(-90000))
        XCTAssertEqual(sessions([a], []).map(\.pid), [9])
        // The tool's process is that one, and has no other session.
        let old = transcript("old", "/Users/me/a", 5, over: true), here = ToolProcess(pid: 9, cwd: "/Users/me/a", started: now.addingTimeInterval(-90000))
        XCTAssertEqual(sessions([old, a], [here]).map(\.id), ["codex:a"])
        XCTAssertEqual(sessions([old, a], [here, ToolProcess(pid: 10, cwd: "/Users/me/a", started: here.started)]).map(\.pid), [9, 10])
    }

    func testASessionOfAnAppContinuedInATerminalIsTheTerminals() {
        var t = transcript("a", "/Users/me/a", 5, over: false)
        t.app = "chatgpt"; t.link = URL(string: "codex://threads/a")
        let found = sessions([t], [ToolProcess(pid: 7, cwd: "/Users/me/a", started: now.addingTimeInterval(-60))])
        XCTAssertEqual(found.first?.pid, 7)
        XCTAssertNil(found.first?.entrypoint)
        XCTAssertNil(found.first?.link)
    }

    /// Its process is known some seconds later.
    func testANewSessionOfAnAppIsntATerminals() {
        let started = now.addingTimeInterval(-90000), daemon = ToolProcess(pid: 7, cwd: "/", started: started, kind: .daemon)
        let app = ToolProcess(pid: 9, cwd: "/", started: started, kind: .server)
        var new = transcript("new", "/Users/me/a", 2, over: false), mine = ran(transcript("mine", "/Users/me/a", 60, over: true), 7, 60)
        new.app = "chatgpt"
        (new.isOpen, mine.isOpen) = (true, true)
        func terminal(_ cwd: String) -> ToolProcess { ToolProcess(pid: 8, cwd: cwd, started: started) }
        let found = sessions([new, mine], [daemon, app, terminal("/Users/me/a")])
        XCTAssertEqual(found.map(\.id), ["codex:mine", "codex:new"])
        XCTAssertEqual(found.map(\.pid), [8, nil])
        XCTAssertEqual(found.map(\.entrypoint), [nil, "chatgpt"])
        for folder in ["/Users/me/a", "/Users/me/b"] {
            XCTAssertEqual(sessions([new], [app, terminal(folder)]).map(\.entrypoint), ["chatgpt"])
        }
        XCTAssertEqual(sessions([new], [terminal("/Users/me/a")]).map(\.entrypoint), [nil], "the app isn't open")
    }

    func testAQuestionWaitsUntilItsAnswered() {
        var t = transcript("a", "/Users/me/a", 7200, over: false)
        t.ask("q", .approval, "Bash: git push", at: now.addingTimeInterval(-7000))
        let open = [ToolProcess(pid: 7, cwd: "/", started: now.addingTimeInterval(-90000))]
        XCTAssertEqual(sessions([t], open).first?.status, .waiting)
        XCTAssertEqual(sessions([t], open).first?.headline, "Approve — Bash: git push")
        XCTAssertNil(sessions([t], open).first?.ask)
        XCTAssertEqual(sessions([t], open).first?.since, now.addingTimeInterval(-7000))
        // What asked was restarted since.
        XCTAssertTrue(sessions([t], [ToolProcess(pid: 7, cwd: "/", started: now.addingTimeInterval(-60))]).isEmpty)
        t.answered("q", at: now.addingTimeInterval(-5))
        XCTAssertEqual(sessions([t], open).first?.status, .busy)
        t.endTurn(at: now.addingTimeInterval(-5), failure: "No connection")
        XCTAssertEqual(sessions([t], open).first?.status, .busy)     // it may try again
        t.touch(now.addingTimeInterval(-20))
        XCTAssertEqual(sessions([t], open).first?.failure, "No connection")
        XCTAssertEqual(sessions([t], open).first?.headline, "No connection")
    }

    func testAnErrorIsOverWhenItGoesOn() {
        var t = transcript("a", "/Users/me/a", 60, over: false)
        t.endTurn(at: nil, failure: "Overloaded")
        t.toolStarted("c", "shell", ["command": "make"], at: now)
        XCTAssertNil(t.failure)
        XCTAssertNil(Transcript.question(["questions": []]))
    }

    func testALongTitleIsCut() {
        var t = transcript("a", "/Users/me/a", 60, over: true)
        t.title = String(repeating: "map\n", count: 1000)
        let title = sessions([t], [ToolProcess(pid: 7, cwd: "/Users/me/a", started: now.addingTimeInterval(-90000))]).first?.title
        XCTAssertLessThan(title?.count ?? 1000, 130)
        XCTAssertEqual(title?.contains("\n"), false)
    }

    func testASilentTurnWasStopped() {
        let process = [ToolProcess(pid: 7, cwd: "/Users/me/a", started: now.addingTimeInterval(-90000))]
        XCTAssertEqual(sessions([transcript("a", "/Users/me/a", 1200, over: false)], process).first?.status, .idle)
        XCTAssertEqual(sessions([transcript("a", "/Users/me/a", 30, over: nil)], process).first?.status, .busy)
    }

    /// An app has its sessions wherever they are, and only its own.
    func testAppSessions() {
        let now = utc("2026-01-02T10:00:00Z")
        func chat(_ id: String, app: String?, ago: TimeInterval) -> Transcript {
            var t = Transcript(id: id)
            t.cwd = "/Users/me/\(id)"; t.app = app
            t.endTurn(at: now.addingTimeInterval(-ago))
            return t
        }
        let all = [chat("a", app: "cursor", ago: 60), chat("b", app: "cursor", ago: 7200), chat("c", app: "cursor", ago: 90000), chat("d", app: nil, ago: 60)]
        let app = ToolProcess(pid: 7, cwd: "/", started: now.addingTimeInterval(-3600), kind: .app)
        XCTAssertEqual(TranscriptSource.sessions(.cursor, all, [app], now: now, home: "/Users/me").map(\.sessionId), ["a", "b"])
        XCTAssertEqual(TranscriptSource.sessions(.cursor, all, [], now: now, home: "/Users/me"), [])
    }
}
