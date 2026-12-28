import XCTest
@testable import Sidelong

/// How a monitor's input is selected, with made-up monitors.
final class MonitorPortTests: XCTestCase {
    private func monitor(_ maker: String, _ inputs: [ComputerID: WorkspaceConfig.Input]) -> WorkspaceConfig.Monitor {
        .init(identity: .init(maker: maker, product: 1, serial: 7, name: "M"), inputs: inputs)
    }

    func testAMonitorsOtherCodes() {
        let pc = ComputerID("pc")
        // It tells 17 for one computer, and 17 selects the other.
        let m = monitor("ACM", [.mac: .init(write: 17, read: 3), pc: .init(write: 15, read: 17)])
        XCTAssertEqual(m.computers(showing: 17), [pc])
        XCTAssertEqual(m.computers(showing: 15), [pc])
        XCTAssertEqual(m.computers(showing: 3), [.mac])
    }

    /// The first ways that a monitor is asked in.
    private func ways(_ m: WorkspaceConfig.Monitor, _ computer: ComputerID, _ count: Int) -> [WorkspaceConfig.Input] {
        Array(([m.inputs[computer]!] + m.otherWays(to: computer, isOn: true) + [m.inputs[computer]!]).prefix(count))
    }

    /// Switches to a computer as the switcher does, on a monitor that shows what `obeys` returns for a command, if anything.
    /// On an input in `dark` it answers nobody.
    private func attempts(_ m: inout WorkspaceConfig.Monitor, to computer: ComputerID, from code: Int, dark: Set<Int> = [],
                          obeys: (WorkspaceConfig.Input) -> Int?) -> (WorkspaceConfig.Monitor.Outcome, tries: Int) {
        var shown = code, sent = [m.inputs[computer]!]
        for _ in 0..<10 {
            shown = obeys(sent.last!) ?? shown
            let code = dark.contains(shown) ? nil : shown
            switch m.outcome(after: sent, to: computer, codes: code.map { [$0] } ?? [], isOn: true, tells: true) {
            case .tryNext(let next): sent.append(next)
            case .arrived(let how):
                m.use(how, for: computer)
                return (.arrived(how), sent.count)
            case let end: return (end, sent.count)
            }
        }
        return (.unknown, 10)
    }

    func testAnLGThatOnlyTakesItsOwnCommand() {
        let pc = ComputerID("pc"), linux = ComputerID("linux")
        var m = monitor("GSM", [.mac: .init(write: 27), pc: .init(write: 15), linux: .init(write: 15)])
        let obeys: (WorkspaceConfig.Input) -> Int? = { [0xD0: 15, 0xD1: 16, 0xD2: 27][$0.lg ?? 0] }
        var (how, tries) = attempts(&m, to: pc, from: 27, obeys: obeys)
        XCTAssertEqual(how, .arrived(.init(write: 15, lg: 0xD0)))
        XCTAssertEqual(tries, 2)
        XCTAssertEqual(m.inputs[linux], m.inputs[pc], "it's the same input")
        XCTAssertEqual(m.inputs[.mac]?.lg, 0xD1, "LG's command from now on")
        // USB-C has another number here. On the way it showed the empty DisplayPort 2.
        let guessed = m
        (how, tries) = attempts(&m, to: .mac, from: 15, obeys: obeys)
        XCTAssertEqual(how, .arrived(.init(write: 27, lg: 0xD2)))
        XCTAssertEqual(tries, 2)
        XCTAssertEqual(m.inputs[pc]?.lg, 0xD0)
        // It's known now.
        XCTAssertEqual(attempts(&m, to: .mac, from: 15, obeys: obeys).tries, 1)
        XCTAssertEqual(attempts(&m, to: pc, from: 27, obeys: obeys).tries, 1)
        // The first time already, and the empty input answers nobody.
        var other = monitor("GSM", [.mac: .init(write: 27), pc: .init(write: 15)])
        (how, tries) = attempts(&other, to: .mac, from: 15, dark: [16], obeys: obeys)
        XCTAssertEqual(how, .arrived(.init(write: 27, lg: 0xD2)))
        XCTAssertEqual(tries, 3)
        // The guess leads there.
        other = monitor("GSM", [.mac: .init(write: 27, lg: 0xD1), pc: .init(write: 15, lg: 0xD0)])
        (how, tries) = attempts(&other, to: .mac, from: 15, dark: [16], obeys: obeys)
        XCTAssertEqual(how, .arrived(.init(write: 27, lg: 0xD2)))
        XCTAssertEqual(tries, 2)
        XCTAssertEqual(guessed.outcome(after: ways(guessed, pc, 1), to: pc, codes: [18], isOn: true, tells: true), .unknown, "a game console")
    }

    func testAMonitorThatTellsCodesOfItsOwn() {
        let pc = ComputerID("pc")
        // It tells 5 and 6. 5 selects the Mac's input, but 15 the PC's.
        var m = monitor("SAM", [.mac: .init(write: 5), pc: .init(write: 6)])
        let obeys: (WorkspaceConfig.Input) -> Int? = { [5: 5, 15: 6][$0.write] }
        var (how, tries) = attempts(&m, to: pc, from: 5, obeys: obeys)
        XCTAssertEqual(how, .arrived(.init(write: 15, read: 6, works: true)))
        XCTAssertEqual(tries, 2)
        (how, tries) = attempts(&m, to: .mac, from: 6, obeys: obeys)
        XCTAssertEqual(how, .arrived(.init(write: 5)))
        XCTAssertEqual(tries, 1)
        XCTAssertEqual(attempts(&m, to: pc, from: 5, obeys: obeys).tries, 1, "it's known now")
        // Never the input of another computer.
        XCTAssertEqual(m.outcome(after: ways(m, .mac, 2), to: .mac, codes: [6], isOn: true, tells: true), .tryNext(.init(write: 16, read: 5, works: true)))
        // A code that worked before only got lost, and a computer that's off can't tell which is right.
        m.inputs[.mac]?.works = true
        XCTAssertEqual(m.outcome(after: ways(m, .mac, 1), to: .mac, codes: [6], isOn: true, tells: true), .tryNext(.init(write: 5, works: true)))
        m.inputs[pc] = .init(write: 6)
        XCTAssertEqual(m.outcome(after: ways(m, pc, 1), to: pc, codes: [5], isOn: false, tells: false), .tryNext(.init(write: 6)))
        // The Mac often gets no answer. The PC does, unless the monitor shows an empty input.
        m.inputs[.mac] = .init(write: 5)
        XCTAssertEqual(m.outcome(after: ways(m, .mac, 1), to: .mac, codes: [], isOn: true, tells: false), .unknown)
        XCTAssertEqual(m.outcome(after: ways(m, pc, 1), to: pc, codes: [], isOn: true, tells: true), .tryNext(.init(write: 15, read: 6, works: true)))
        let end = attempts(&m, to: pc, from: 5) { _ in nil }
        XCTAssertEqual(end.0, .stuck)
        XCTAssertEqual(end.tries, 7)
        // It connected after the usual way was tried twice.
        let six = WorkspaceConfig.Input(write: 6)
        XCTAssertEqual(m.outcome(after: [six, six], to: pc, codes: [5], isOn: true, tells: false), .tryNext(.init(write: 15, read: 6, works: true)))
        // It went away while the right one was on its way.
        let right = WorkspaceConfig.Input(write: 15, read: 6, works: true)
        XCTAssertEqual(m.outcome(after: [six, right], to: pc, codes: [6], isOn: false, tells: true), .arrived(right))
    }

    func testAMonitorThatDoesNotSwitch() {
        let pc = ComputerID("pc")
        for (maker, tries) in [("GSM", 3), ("DEL", 2)] {
            var m = monitor(maker, [.mac: .init(write: 17), pc: .init(write: 15)])
            let end = attempts(&m, to: pc, from: 17) { _ in nil }
            XCTAssertEqual(end.0, .stuck)
            XCTAssertEqual(end.tries, tries)
        }
        // One that shows a game console, or tells nothing, is left alone.
        let m = monitor("GSM", [.mac: .init(write: 17), pc: .init(write: 15)])
        XCTAssertEqual(m.outcome(after: ways(m, pc, 1), to: pc, codes: [18], isOn: true, tells: true), .unknown)
        XCTAssertEqual(m.outcome(after: ways(m, pc, 1), to: pc, codes: [], isOn: true, tells: false), .unknown)
        // The computer would tell if the monitor showed it, so the command got lost. Without an answer to the next one either, it stays.
        let usual = m.inputs[pc]!
        XCTAssertEqual(m.outcome(after: [usual], to: pc, codes: [], isOn: true, tells: true), .tryNext(usual))
        XCTAssertEqual(m.outcome(after: [usual, usual], to: pc, codes: [], isOn: true, tells: true), .unknown)
        XCTAssertEqual(m.outcome(after: [usual, usual], to: pc, codes: [17], isOn: true, tells: true, wasSilent: true), .stuck, "the user went back")
        XCTAssertEqual(m.outcome(after: [usual], to: pc, codes: [], isOn: false, tells: true), .unknown, "it's off")
        XCTAssertEqual(m.outcome(after: [], to: pc, codes: [], isOn: true, tells: true), .unknown, "it showed the computer already")
        // Nobody answers after the last attempt: the message only comes if the computer usually would.
        XCTAssertEqual(m.outcome(after: ways(m, pc, 3), to: pc, codes: [], isOn: true, tells: true), .stuck)
        XCTAssertEqual(m.outcome(after: ways(m, pc, 2), to: pc, codes: [], isOn: true, tells: false), .unknown, "it may be there")
        let usbC = monitor("GSM", [.mac: .init(write: 17), pc: .init(write: 27)])
        XCTAssertEqual(usbC.outcome(after: ways(usbC, pc, 2), to: pc, codes: [], isOn: true, tells: false), .tryNext(.init(write: 27, lg: 0xD2)))
        XCTAssertEqual(usbC.outcome(after: ways(usbC, pc, 3), to: pc, codes: [], isOn: true, tells: false), .unknown)
        // One that worked before got lost, and the others led to an empty input.
        let known = monitor("GSM", [.mac: .init(write: 17, lg: 0x90), pc: .init(write: 27, lg: 0xD2)])
        XCTAssertEqual(known.outcome(after: ways(known, pc, 3), to: pc, codes: [], isOn: true, tells: false), .tryNext(.init(write: 27, lg: 0xD2)))
        XCTAssertEqual(known.outcome(after: ways(known, pc, 4), to: pc, codes: [], isOn: true, tells: false), .unknown)
    }

    /// It tells 17 and 18, the usual codes, but only takes Samsung's.
    func testASamsungThatOnlyTakesItsOwnCodes() {
        let pc = ComputerID("pc")
        var m = monitor("SAM", [.mac: .init(write: 17), pc: .init(write: 18)])
        let obeys: (WorkspaceConfig.Input) -> Int? = { [5: 17, 6: 18][$0.write] }
        // The PC was off, so only the usual way could be tried, twice. Now it's on.
        let usual = m.inputs[pc]!
        XCTAssertEqual(m.outcome(after: [usual, usual], to: pc, codes: [17], isOn: true, tells: true), .tryNext(.init(write: 6, read: 18, works: true)))
        var (how, tries) = attempts(&m, to: pc, from: 17, obeys: obeys)
        XCTAssertEqual(how, .arrived(.init(write: 6, read: 18, works: true)))
        XCTAssertEqual(tries, 2)
        (how, tries) = attempts(&m, to: .mac, from: 18, obeys: obeys)
        XCTAssertEqual(how, .arrived(.init(write: 5, read: 17, works: true)))
        XCTAssertEqual(attempts(&m, to: pc, from: 17, obeys: obeys).tries, 1, "it's known now")
        XCTAssertEqual(MonitorPort.title(of: 6, "SAM"), "HDMI 2", "for the picture")
        // One that's off can't tell whether it worked.
        XCTAssertEqual(monitor("SAM", [.mac: .init(write: 17)]).otherWays(to: .mac, isOn: false), [])
    }

    func testSocketsToChooseFrom() {
        XCTAssertEqual(MonitorPort.choices("ACM").map(\.code), [15, 16, 17, 18, 27])
        XCTAssertEqual(MonitorPort.choices("DEL").last?.title, "USB-C, other code")
        for maker in ["SAM", "BNQ", "LHC"] {
            let titles = MonitorPort.choices(maker).map(\.title)
            XCTAssertEqual(Set(titles).count, titles.count)
        }
        XCTAssertEqual(MonitorPort.title(of: 19, "BNQ"), "USB-C")
        XCTAssertEqual(MonitorPort.title(of: 19, "HWP"), "DisplayPort 2")
        XCTAssertNil(MonitorPort.title(of: 19, "ACM"))
        XCTAssertNil(MonitorPort.title(of: 16, "MSI"), "DisplayPort 2 or USB-C")
    }
}
