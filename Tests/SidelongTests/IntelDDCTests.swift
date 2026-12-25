import XCTest
@testable import Sidelong

final class IntelDDCTests: XCTestCase {
    /// The same bytes as the agent's (agent/internal/monitor/monitor_test.go).
    func testMessages() {
        XCTAssertEqual(IntelDDC.request(0x60), [0x51, 0x82, 0x01, 0x60, 0xDC])
        XCTAssertEqual(IntelDDC.change(0x60, to: 0x0F), [0x51, 0x84, 0x03, 0x60, 0x00, 0x0F, 0xD7])
        XCTAssertEqual(IntelDDC.change(0xF4, to: 0xD0), [0x50, 0x84, 0x03, 0xF4, 0x00, 0xD0, 0x9D])
    }

    func testReply() {
        func reply(result: UInt8 = 0, code: UInt8 = 0x60) -> [UInt8] {
            let r: [UInt8] = [0x6E, 0x88, 0x02, result, code, 0x00, 0x00, 0x12, 0x01, 0x0F]
            return r + [r.reduce(0x50, ^)]
        }
        XCTAssertEqual(IntelDDC.value(in: reply(), of: 0x60), 0x010F)
        XCTAssertNil(IntelDDC.value(in: reply(result: 1), of: 0x60), "the monitor doesn't have this control")
        XCTAssertNil(IntelDDC.value(in: reply(code: 0x10), of: 0x60), "an answer to another question")
        var lg = reply()
        lg[1] = 0x51
        XCTAssertEqual(IntelDDC.value(in: lg, of: 0x60), 0x010F, "an LG monitor that tells the sender instead of the length")
        var garbled = reply()
        garbled[9] = 0x11
        XCTAssertNil(IntelDDC.value(in: garbled, of: 0x60))
        XCTAssertNil(IntelDDC.value(in: [UInt8](repeating: 0, count: 11), of: 0x60))
        XCTAssertNil(IntelDDC.value(in: [], of: 0x60))
    }

    func testFindsTheMonitor() {
        let screens: [(id: CGDirectDisplayID, name: String, uuid: String?)] = [
            (1, "DELL U2723QE (1)", "AAAA0000-0000-0000-0000-000000000001"),
            (2, "DELL U2723QE (2)", "AAAA0000-0000-0000-0000-000000000002"),
            (3, "DELL U27", nil),
        ]
        XCTAssertEqual(IntelDDC.find("DELL U2723QE (2)", in: screens), 2)
        XCTAssertEqual(IntelDDC.find("aaaa0000-0000-0000-0000-000000000002", in: screens), 2)
        XCTAssertEqual(IntelDDC.find("DELL U2723QE", in: screens), 1)
        XCTAssertEqual(IntelDDC.find("DELL U27", in: screens), 3)
        XCTAssertNil(IntelDDC.find("LG HDR 4K", in: screens))
    }

    /// Only ways the graphics driver knows: another one can freeze the Mac.
    func testReplyType() {
        XCTAssertEqual(IntelDDC.replyType(supported: 0b0111), 2)
        XCTAssertEqual(IntelDDC.replyType(supported: 0b0011), 1)
        XCTAssertNil(IntelDDC.replyType(supported: 0b0001))
        XCTAssertNil(IntelDDC.replyType(supported: 0))
    }
}
