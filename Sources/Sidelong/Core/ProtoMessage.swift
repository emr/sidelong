import Foundation

/// A protocol buffer, read without its schema: some tools keep their sessions in these. What can't be read counts as missing.
struct ProtoMessage: Sendable {
    private var numbers: [Int: UInt64] = [:]
    private var texts: [Int: [[UInt8]]] = [:]

    /// From SQLite's `hex()`.
    init(hex: String?) { self.init(Self.bytes(hex ?? "")) }

    init(_ bytes: [UInt8]) {
        var at = 0
        func number() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: 0, to: 64, by: 7) {
                guard at < bytes.count else { return nil }
                value |= UInt64(bytes[at] & 0x7F) << shift
                at += 1
                if bytes[at - 1] < 0x80 { return value }
            }
            return nil
        }
        while at < bytes.count {
            guard let key = number(), let field = Int(exactly: key >> 3), field > 0 else { return }
            switch key & 7 {
            case 0:
                guard let value = number() else { return }
                numbers[field] = value
            case 2:
                guard let length = number(), length <= UInt64(bytes.count - at) else { return }
                texts[field, default: []].append(Array(bytes[at..<(at + Int(length))]))
                at += Int(length)
            case 1: at += 8
            case 5: at += 4
            default: return
            }
        }
    }

    func has(_ field: Int) -> Bool { numbers[field] != nil || texts[field] != nil }
    func int(_ field: Int) -> Int? { numbers[field].flatMap(Int.init(exactly:)) }
    /// Non-empty text.
    func string(_ field: Int) -> String? {
        texts[field]?.last.flatMap { $0.isEmpty ? nil : String(decoding: $0, as: UTF8.self) }
    }
    func strings(_ field: Int) -> [String] { (texts[field] ?? []).map { String(decoding: $0, as: UTF8.self) } }
    /// Empty when it's missing.
    subscript(_ field: Int) -> ProtoMessage { ProtoMessage(texts[field]?.last ?? []) }
    func hex(_ field: Int) -> [String] { (texts[field] ?? []).map(Self.hex) }
    func json(_ field: Int) -> [JSONObject] { (texts[field] ?? []).compactMap { JSONFile.object(Data($0)) } }
    func milliseconds(_ field: Int) -> Date? { int(field).flatMap { Timestamp.parse($0) } }
    /// google.protobuf.Timestamp.
    func timestamp(_ field: Int) -> Date? { self[field].int(1).flatMap { Timestamp.parse(Double($0) + Double(self[field].int(2) ?? 0) / 1e9) } }

    static func bytes(_ hex: String) -> [UInt8] {
        var out: [UInt8] = [], half: UInt8?
        out.reserveCapacity(hex.utf8.count / 2)
        for c in hex.utf8 {
            let digit: UInt8
            switch c {
            case 48...57: digit = c - 48
            case 65...70: digit = c - 55
            case 97...102: digit = c - 87
            default: return out
            }
            if let high = half { out.append(high << 4 | digit); half = nil } else { half = digit }
        }
        return out
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
}
