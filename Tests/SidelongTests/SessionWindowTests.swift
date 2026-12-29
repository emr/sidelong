import XCTest
@testable import Sidelong

final class SessionWindowTests: XCTestCase {
    func testAppOfAnExecutable() {
        for (path, app) in [
            ("/Applications/Claude.app/Contents/Helpers/disclaimer", "/Applications/Claude.app"),
            ("/Applications/Editor.app/Contents/Frameworks/Editor Helper.app/Contents/MacOS/Editor Helper", "/Applications/Editor.app"),
            ("/opt/homebrew/bin/fish", nil), ("/Users/me/my.apps/tool", nil),
        ] { XCTAssertEqual(SessionWindow.app(in: path), app, path) }
    }

    func testClaudeLink() {
        XCTAssertEqual(SessionWindow.claudeLink("local_1a2b-3c")?.absoluteString, "claude://code/continue?session=local_1a2b-3c")
        for id in ["", "local_", "1a2b", "local_a&q=b", "local_a\n"] { XCTAssertNil(SessionWindow.claudeLink(id), id) }
    }

    func testClaudeAppLink() {
        XCTAssertEqual(SessionWindow.claudeAppLink(URL(string: "https://claude.ai/code/project/chan_1?thread=cmsg_2")!)?.absoluteString,
                       "claude://claude.ai/code/project/chan_1?thread=cmsg_2")
        for url in ["https://example.com/code/project/chan_1", "http://claude.ai/code", "https://www.claude.ai/code", "https://claude.ai.example.com/code"] {
            XCTAssertNil(SessionWindow.claudeAppLink(URL(string: url)!), url)
        }
    }

    func testWarpLink() {
        let id = "0123456789abcdef0123456789abcdef"
        for link in ["warp://session/\(id)", "warppreview://session/\(id)"] {
            XCTAssertEqual(SessionWindow.warpLink(link)?.absoluteString, link)
        }
        for link in ["file:///etc/hosts", "warp://action/new_tab?path=/", "warp://session/\(id)/x", "warp://session/\(id)?a=b", "https://session/\(id)"] {
            XCTAssertNil(SessionWindow.warpLink(link), link)
        }
    }

    func testWhatIsOpened() {
        let warp = SessionWindow.App(path: "/Applications/Warp.app", id: "dev.warp.Warp-Stable")
        let editor = SessionWindow.App(path: "/Applications/Editor.app", id: "com.example.editor")
        let link = URL(string: "warp://session/0123456789abcdef0123456789abcdef")!
        func target(_ apps: [String], source: RuntimeSession.Source = .local, entrypoint: String? = "cli",
                    link: URL? = link) -> SessionWindow.Target? {
            SessionWindow.target(source: source, entrypoint: entrypoint, origin: .init(apps: apps, warpLink: link), windowed: [editor, warp])
        }
        XCTAssertEqual(target([warp.path, warp.path]), .link(link))
        XCTAssertEqual(target([warp.path], link: nil), .app(path: warp.path))
        // An editor started from a Warp tab inherits the tab's link.
        XCTAssertEqual(target([editor.path, warp.path]), .app(path: editor.path))
        // So does tmux, whose server has no app above it, and a helper without windows doesn't count.
        XCTAssertNil(target([]))
        XCTAssertNil(target(["/Applications/Helper.app"]))
        XCTAssertEqual(target(["/Users/me/Library/Application Support/orca/Orca Agents.app"]), .appWithId("com.stablyai.orca"))
        XCTAssertEqual(target([], entrypoint: "orca"), .appWithId("com.stablyai.orca"))
        XCTAssertEqual(target([], entrypoint: CursorTranscripts.app), .appWithId("com.todesktop.230313mzl4w4u92"))
        XCTAssertEqual(target([warp.path], source: .orca, entrypoint: nil), .appWithId("com.stablyai.orca"))
        XCTAssertEqual(target([], source: .multica), .appWithId("ai.multica.desktop"))
        XCTAssertEqual(target([editor.path], source: .multica), .app(path: editor.path))
    }

    /// The layout of KERN_PROCARGS2: argc, exec path, padding, argv, environment.
    func testVariableOfAProcess() {
        let info = withUnsafeBytes(of: Int32(3)) { Array($0) }
            + Array("/bin/tool\0\0\0\0tool\0\0LINK=argument\0OTHER=1\0LINK=a=b\0LINKS=2\0\0".utf8)
        XCTAssertEqual(ProcessTable.variable("LINK", in: info), "a=b")
        XCTAssertEqual(ProcessTable.variable("OTHER", in: info), "1")
        XCTAssertNil(ProcessTable.variable("MISSING", in: info))
        XCTAssertNil(ProcessTable.variable("LINK", in: Array(info.prefix(6))))
    }

    func testOrcaCommands() {
        XCTAssertEqual(OrcaClient.showCommand(bot: "Gardener", session: "s1", path: "/Users/me/garden", kind: "folder-workspace"),
                       ["bot", "chats", "open", "chat:orca_session_id:s1", "--bot", "Gardener", "--focus"])
        XCTAssertEqual(OrcaClient.showCommand(bot: nil, session: "s1", path: "/Users/me/garden", kind: "git"),
                       ["worktree", "activate", "--worktree", "path:/Users/me/garden"])
        XCTAssertNil(OrcaClient.showCommand(bot: nil, session: "s1", path: "/Users/me/garden", kind: "folder-workspace"))
    }

    func testWhatCanBeOpened() {
        func session(_ source: RuntimeSession.Source, pid: Int32? = nil, url: URL? = nil) -> RuntimeSession {
            let local = AgentSession(id: "a", tool: .claudeCode, pid: pid, cwd: "/tmp", project: "tmp", status: .waiting)
            return RuntimeSession(id: "a", source: source, agent: "tmp", title: nil, state: .needsYou, folder: nil,
                                  local: source == .local ? local : nil, url: url)
        }
        let terminal = SessionWindow.App(path: "/System/Applications/Utilities/Terminal.app", id: "com.apple.Terminal")
        let inTerminal = ["/bin/zsh", terminal.path + "/Contents/MacOS/Terminal"]
        func isKnown(_ s: RuntimeSession, windowed: [SessionWindow.App]? = nil) -> Bool { SessionWindow.isKnown(for: s, windowed: windowed ?? [terminal]) }
        XCTAssertFalse(isKnown(session(.local)))
        var mine = session(.local, pid: 1)
        XCTAssertFalse(isKnown(mine), "detached, or over ssh")
        mine.local?.ancestors = inTerminal
        XCTAssertTrue(isKnown(mine))
        XCTAssertFalse(isKnown(mine, windowed: []), "the terminal has quit")
        mine.local?.ancestors = ["/bin/zsh", "/opt/homebrew/bin/tmux"]
        XCTAssertFalse(isKnown(mine), "nobody looks at that tmux")
        mine.local?.viewers = inTerminal
        XCTAssertTrue(isKnown(mine))
        mine.local?.viewers = []
        mine.local?.isNested = true
        XCTAssertTrue(isKnown(mine), "another session started it")
        XCTAssertTrue(isKnown(session(.orca)))
        var inCursor = session(.local)
        inCursor.local?.entrypoint = CursorTranscripts.app
        XCTAssertTrue(isKnown(inCursor))
        inCursor.local?.isElsewhere = true
        XCTAssertFalse(isKnown(inCursor), "it's in the Cursor of another computer")
        XCTAssertFalse(isKnown(session(.claudeProjects)))
        XCTAssertTrue(isKnown(session(.claudeProjects, url: URL(string: "https://claude.ai/code"))))
    }

    /// The server of tmux has no app above it, but the terminal in which someone looks at it is known.
    func testWhereTmuxShows() {
        func process(_ id: Int32, in parent: Int32? = nil, _ name: String, _ start: Double = 0) -> ProcessTable.Process {
            .init(pid: 2_000_000 + id, ppid: parent.map { 2_000_000 + $0 } ?? 1, start: Date(timeIntervalSince1970: start), comm: name)
        }
        let table = ProcessTable([process(1, "tmux"), process(2, in: 1, "zsh"), process(3, in: 2, "claude"),
                                  process(4, "/Applications/Old.app/Contents/MacOS/Old"), process(5, in: 4, "tmux", 10),
                                  process(6, "/Applications/Warp.app/Contents/MacOS/Warp"), process(7, in: 6, "fish", 10), process(8, in: 7, "tmux", 20)])
        let above = table.ancestors(of: 2_000_003).found
        XCTAssertEqual(above.map(\.path), ["zsh", "tmux"])
        XCTAssertEqual(table.viewers(of: above).count, 0, "two clients: which one shows it isn't known")
        let one = ProcessTable([process(1, "tmux"), process(2, in: 1, "zsh"), process(3, in: 2, "claude"),
                                process(6, "/Applications/Warp.app/Contents/MacOS/Warp"), process(7, in: 6, "fish", 10), process(8, in: 7, "tmux", 20)])
        XCTAssertEqual(one.viewers(of: above).map(\.path), ["fish", "/Applications/Warp.app/Contents/MacOS/Warp"], "in its client")
        XCTAssertEqual(table.viewers(of: table.ancestors(of: 2_000_007).found).count, 0, "it isn't in tmux")
        XCTAssertEqual(ProcessTable([process(1, "tmux"), process(2, in: 1, "zsh")]).viewers(of: above).count, 0, "nobody is connected")
        XCTAssertFalse(table.isKnown, "this test itself isn't among them")
        XCTAssertTrue(ProcessTable().isKnown)
    }
}
