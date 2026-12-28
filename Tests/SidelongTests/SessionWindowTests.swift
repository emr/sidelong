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
        XCTAssertTrue(SessionWindow.isKnown(for: session(.local, pid: 1)))
        XCTAssertFalse(SessionWindow.isKnown(for: session(.local)))
        XCTAssertTrue(SessionWindow.isKnown(for: session(.orca)))
        var inCursor = session(.local)
        inCursor.local?.entrypoint = CursorTranscripts.app
        XCTAssertTrue(SessionWindow.isKnown(for: inCursor))
        inCursor.local?.isElsewhere = true
        XCTAssertFalse(SessionWindow.isKnown(for: inCursor), "it's in the Cursor of another computer")
        XCTAssertFalse(SessionWindow.isKnown(for: session(.claudeProjects)))
        XCTAssertTrue(SessionWindow.isKnown(for: session(.claudeProjects, url: URL(string: "https://claude.ai/code"))))
    }
}
