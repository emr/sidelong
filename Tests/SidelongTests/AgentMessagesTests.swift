import XCTest
@testable import Sidelong

/// What the computers of a workspace tell each other, with made-up devices and sessions.
final class AgentMessagesTests: XCTestCase {
    private var bolt: InputDevice { d("USB Receiver", 0x46D, 0xC548, id: "r").sorted! }

    private func d(_ name: String, bus: String = "usb", _ vendor: Int = 1, _ product: Int = 2, id: String? = nil, unit: String? = nil) -> InputDevice {
        .init(id: id ?? name, kind: .init(named: name) ?? .keyboard, name: name, bus: bus, vendor: vendor, product: product, unit: unit)
    }

    func testAnAgentsSessions() throws {
        let json = #"{"tools":["Codex"],"list":[{"id":"codex:a","tool":"codex","cwd":"C:\\Work\\atlas-web","status":"busy","since":1767348000000,"pendingTool":"Bash: npm test","lastEvent":"tool"},{"id":1}]}"#
        let found = try JSONDecoder().decode(AgentMessage.Sessions.self, from: Data(json.utf8))
        let sessions = found.list!.compactMap { $0.value?.session(on: ComputerID("pc")) }
        XCTAssertEqual(sessions.map(\.id), ["pc/codex:a"])
        XCTAssertEqual(sessions[0].tool, .codex)
        XCTAssertEqual(sessions[0].project, "atlas-web")
        XCTAssertEqual(sessions[0].headline, "Bash: npm test")
        XCTAssertEqual(sessions[0].since, utc("2026-01-02T10:00:00Z"))
    }

    func testTellsItsSessions() throws {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let session = AgentSession(id: "codex:1", tool: .codex, pid: 7, sessionId: "1", cwd: "/Users/sam/tide-tables", project: "tide-tables", group: "Tides",
                                   title: "Fix the tides", entrypoint: "chatgpt", status: .busy, since: at, failure: "Out of credits", lastEvent: .toolResult, lastReply: "Done",
                                   commands: [.init(pid: 8, command: "make", started: at)])
        let data = try JSONEncoder().encode(AgentMessage.SessionList(list: [.init(session)], tools: ["Codex"]))
        let list = try JSONDecoder().decode(AgentMessage.Sessions.self, from: data)
        let there = try XCTUnwrap(list.list?.first?.value?.session(on: ComputerID("air")))
        XCTAssertEqual(there, AgentSession(id: "air/codex:1", tool: .codex, sessionId: "1", cwd: session.cwd, project: session.project, group: "Tides", title: session.title,
                                           entrypoint: "chatgpt", isElsewhere: true, status: .busy, since: at, failure: "Out of credits", lastEvent: .toolResult, lastReply: "Done", commands: session.commands))
        XCTAssertEqual(list.tools, ["Codex"])
    }

    /// A Mac with an older version reads the same message, and would show receivers as keyboards.
    func testWhatAComputerTells() throws {
        let sent = AgentMessage.Devices([d("Keychron K2"), bolt], settling: false)
        XCTAssertEqual(sent.list?.map(\.name), ["Keychron K2"])
        let got = try JSONDecoder().decode(AgentMessage.Devices.self, from: JSONEncoder().encode(sent))
        XCTAssertEqual(got.all, [d("Keychron K2"), bolt])
        // An older agent takes some for keyboards itself.
        let old = #"{"settling": false, "list": [{"id": "a", "kind": "keyboard", "name": "Keychron Link", "bus": "usb", "vendor": 13364, "product": 53296}]}"#
        XCTAssertEqual(try JSONDecoder().decode(AgentMessage.Devices.self, from: Data(old.utf8)).all.map(\.isReceiver), [true])
    }

    /// A newer agent may know more kinds of devices, or leave out what this version needs.
    func testWhatANewerComputerTells() throws {
        let devices = #"{"settling": true, "list": [{"id": "t", "kind": "touchpad", "name": "Pad", "bus": "usb", "vendor": 1, "product": 2},"#
            + #"{"id": "Keychron K2", "kind": "keyboard", "name": "Keychron K2", "bus": "usb", "vendor": 1, "product": 2}], "colors": [1]}"#
        let got = try JSONDecoder().decode(AgentMessage.Devices.self, from: Data(devices.utf8))
        XCTAssertEqual(got.all, [d("Keychron K2")])
        XCTAssertTrue(got.settling)
        let monitors = #"{"list": [{"key": "a", "maker": "DEL", "product": 1, "name": "U2723QE"}, {"key": "b", "maker": "DEL", "product": 1, "serial": 7, "name": "U2723QE", "input": 15}]}"#
        XCTAssertEqual(try JSONDecoder().decode(AgentMessage.Monitors.self, from: Data(monitors.utf8)).list?.map(\.key), ["b"])
    }
}
