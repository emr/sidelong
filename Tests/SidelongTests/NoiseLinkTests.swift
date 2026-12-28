import CryptoKit
import XCTest
@testable import Sidelong

final class NoiseLinkTests: XCTestCase {
    private func connect() throws -> (Noise.Handshake, Noise.Handshake) {
        var a = Noise.Handshake(isInitiator: true, key: .init()), b = Noise.Handshake(isInitiator: false, key: .init())
        try b.read(a.write())
        try a.read(b.write())
        try b.read(a.write())
        XCTAssertTrue(a.isDone && b.isDone)
        XCTAssertEqual(a.hash, b.hash)
        return (a, b)
    }

    private func frames(_ data: Data) -> [Data] {
        var out: [Data] = [], left = data
        while !left.isEmpty {
            let n = Int(left[left.startIndex]) << 8 | Int(left[left.startIndex + 1])
            out.append(Data(left.dropFirst(2).prefix(n)))
            left = left.dropFirst(2 + n)
        }
        return out
    }

    func testMessagesOfAnySize() throws {
        let (a, b) = try connect()
        var mac = MessageStream(a), agent = MessageStream(b)
        for size in [1, 65_518, 65_519, 200_000] {
            let message = Data(repeating: 7, count: size)
            var got: Data?
            for f in frames(try mac.frames(for: message)) { got = try agent.message(from: f) }
            XCTAssertEqual(got, message)
        }
        let first = frames(try agent.frames(for: Data("a".utf8)))[0]
        XCTAssertEqual(try mac.message(from: first), Data("a".utf8))
        XCTAssertThrowsError(try mac.message(from: first), "the same message twice")
    }

    func testSomeoneInBetweenShowsAnotherCode() throws {
        let (a, b) = try connect(), (c, _) = try connect()
        let mine = Data(repeating: 1, count: 16), theirs = Data(repeating: 2, count: 16)
        func code(_ h: Noise.Handshake) -> String { Noise.Pairing.code(agent: theirs, mac: mine, handshake: h.hash) }
        XCTAssertEqual(code(a), code(b))
        XCTAssertNotEqual(code(a), code(c))
        XCTAssertNotEqual(Noise.Pairing.commitment(mine, handshake: a.hash), Noise.Pairing.commitment(mine, handshake: c.hash))
    }
}
