import Foundation

/// Lenient reads of JSON whose shape other programs decide.
typealias JSONObject = [String: Any]

extension Dictionary where Key == String, Value == Any {
    /// A non-empty string.
    func string(_ key: String) -> String? { (self[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    func object(_ key: String) -> JSONObject? { self[key] as? JSONObject }
    func objects(_ key: String) -> [JSONObject] { (self[key] as? [Any])?.compactMap { $0 as? JSONObject } ?? [] }
    func bool(_ key: String) -> Bool? { self[key] as? Bool }
    /// A number, or a string holding one.
    func double(_ key: String) -> Double? {
        let d = (self[key] as? NSNumber)?.doubleValue ?? (self[key] as? String).flatMap(Double.init)
        return d.flatMap { $0.isFinite ? $0 : nil }
    }
    /// A count: zero when missing or negative.
    func count(_ key: String) -> Int { double(key).map { Int(Swift.min(Swift.max($0, 0), 1e15)) } ?? 0 }
    /// A whole number, such as an id; nil when it's none or too large.
    func whole<T: FixedWidthInteger>(_ key: String) -> T? { double(key).flatMap { T(exactly: $0) } }
    func date(_ key: String) -> Date? { Timestamp.parse(self[key]) }
}

enum JSONFile {
    static func object(_ url: URL) -> JSONObject? { (try? Data(contentsOf: url)).flatMap(object) }
    static func object(_ data: Data) -> JSONObject? { (try? JSONSerialization.jsonObject(with: data)) as? JSONObject }
    static func object(_ text: String) -> JSONObject? { object(Data(text.utf8)) }

    /// Calls `body` for every object line of a JSON Lines file. With `markers`, only lines containing one of them are
    /// decoded: transcripts are mostly long lines nobody needs. Lines still being written are skipped.
    static func lines(_ url: URL, containing markers: [String] = [], _ body: (JSONObject) -> Void) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return }
        lines(data, containing: markers, body)
    }

    static func lines(_ data: Data, containing markers: [String] = [], _ body: (JSONObject) -> Void) {
        let markers = markers.map { Data($0.utf8) }
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
            let line = data[start..<end]
            start = end + 1
            guard !line.isEmpty, markers.isEmpty || markers.contains(where: { line.range(of: $0) != nil }) else { continue }
            autoreleasing { if let o = object(line) { body(o) } }
        }
    }

    /// The first `head` and last `tail` bytes of a file, cut to whole lines; all of it when it's small.
    static func ends(_ url: URL, head: Int, tail: Int) -> (head: Data, tail: Data)? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd() else { return nil }
        guard size > UInt64(head + tail) else {
            guard (try? file.seek(toOffset: 0)) != nil, let all = try? file.readToEnd() else { return nil }
            return (all, all)
        }
        // Reading no bytes returns nil, as the end of a file does.
        guard (try? file.seek(toOffset: 0)) != nil, var first = head == 0 ? Data() : try? file.read(upToCount: head),
              (try? file.seek(toOffset: size - UInt64(tail))) != nil, var last = try? file.readToEnd() else { return nil }
        first = first.lastIndex(of: 0x0A).map { first[..<$0] } ?? Data()
        last = last.firstIndex(of: 0x0A).map { last[($0 + 1)...] } ?? Data()
        // The last line can be longer than that, for example with a picture in it.
        if last.isEmpty, tail < 16 << 20 { return ends(url, head: head, tail: tail * 4) }
        return (first, last)
    }

    /// The last `tail` bytes of a log, cut to whole lines, and if no turn begins in them, the last line before in which one does.
    static func turn(_ url: URL, tail: Int, from markers: [String], _ begins: (JSONObject) -> Bool) -> (start: JSONObject?, tail: Data)? {
        guard let end = ends(url, head: 0, tail: tail)?.tail else { return nil }
        func start(in data: Data) -> JSONObject? {
            var last: JSONObject?
            lines(data, containing: markers) { if begins($0) { last = $0 } }
            return last
        }
        guard start(in: end) == nil else { return (nil, end) }
        for more in [1 << 20, 4 << 20, 16 << 20] where more > tail {
            if let data = ends(url, head: 0, tail: more)?.tail, let start = start(in: data) { return (start, end) }
        }
        return (nil, end)
    }

    private static func autoreleasing(_ body: () -> Void) {
        #if canImport(ObjectiveC)
        autoreleasepool(invoking: body)
        #else
        body()
        #endif
    }
}

enum Timestamp {
    /// ISO 8601 text (without a zone it's UTC, as SQLite writes it), or seconds or milliseconds since 1970.
    static func parse(_ value: Any?) -> Date? {
        if let s = value as? String { return iso(s) ?? Double(s).flatMap(number) }
        return (value as? NSNumber).flatMap { number($0.doubleValue) }
    }

    private static func number(_ n: Double) -> Date? {
        guard n.isFinite, n > 0 else { return nil }
        return Date(timeIntervalSince1970: n > 100_000_000_000 ? n / 1000 : n)
    }

    /// "2026-01-31T09:30:00.123456+02:00". Written out because logs hold many thousands of these, with any number of
    /// fractional digits, and the system's formatters are slow and strict.
    private static func iso(_ text: String) -> Date? {
        let b = Array(text.utf8)
        func digits(_ from: Int, _ count: Int) -> Int? {
            guard from + count <= b.count else { return nil }
            var n = 0
            for c in b[from..<from + count] {
                guard c >= 48, c <= 57 else { return nil }
                n = n * 10 + Int(c - 48)
            }
            return n
        }
        guard b.count >= 19, b[4] == 45, b[7] == 45, b[10] == 84 || b[10] == 32, b[13] == 58, b[16] == 58,
              let year = digits(0, 4), let month = digits(5, 2), let day = digits(8, 2),
              let hour = digits(11, 2), let minute = digits(14, 2), let second = digits(17, 2),
              (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second <= 60 else { return nil }
        var i = 19, fraction = 0.0, scale = 0.1
        if i < b.count, b[i] == 46 {
            i += 1
            while i < b.count, b[i] >= 48, b[i] <= 57 { fraction += Double(b[i] - 48) * scale; scale /= 10; i += 1 }
        }
        var offset = 0
        if i < b.count, b[i] == 43 || b[i] == 45 {
            guard let h = digits(i + 1, 2) else { return nil }
            let m = digits(i + 1 + 2 + (i + 3 < b.count && b[i + 3] == 58 ? 1 : 0), 2) ?? 0
            offset = (h * 3600 + m * 60) * (b[i] == 45 ? -1 : 1)
        }
        // Days since 1970, counting years from March so a leap day comes last.
        let y = month <= 2 ? year - 1 : year
        let days = 365 * y + y / 4 - y / 100 + y / 400 + (153 * ((month + 9) % 12) + 2) / 5 + day - 1 - 719_468
        return Date(timeIntervalSince1970: Double(days * 86400 + hour * 3600 + minute * 60 + second - offset) + fraction)
    }
}
