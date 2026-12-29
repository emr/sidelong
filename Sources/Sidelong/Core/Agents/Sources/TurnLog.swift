import Foundation

/// The end of a tool's logs, and what the current turn began with, however long ago. That is looked for once; then only what's new is
/// read, because logs grow at their end.
final class TurnLog: @unchecked Sendable {
    /// `before` has the lines that say where a turn began or ended, from the start of the current one up to `tail`.
    struct End { let before: [JSONObject], tail: Data, isWhole: Bool }

    private struct Known { var size = 0, read = 0, lines: [JSONObject] = [], used = Date() }

    private let markers: [String], begins: @Sendable (JSONObject) -> Bool, ends: @Sendable (JSONObject) -> Bool
    private let lock = NSLock()
    private var known: [URL: Known] = [:]

    /// `markers` are in every line that begins or ends a turn.
    init(_ markers: [String], begins: @escaping @Sendable (JSONObject) -> Bool, ends: @escaping @Sendable (JSONObject) -> Bool = { _ in false }) {
        (self.markers, self.begins, self.ends) = (markers, begins, ends)
    }

    func end(of url: URL, tail length: Int = 256 << 10) -> End? {
        guard let end = JSONFile.ends(url, head: 0, tail: length) else { return nil }
        lock.lock(); defer { lock.unlock() }
        let size = end.from + end.tail.count
        var log = known[url].flatMap { $0.size <= size ? $0 : nil } ?? Known(read: end.from, lines: search(url, before: end.from))
        if log.read < end.from, let new = JSONFile.part(url, log.read..<end.from) { (log.read, log.lines) = (end.from, current(log.lines + turns(in: new))) }
        (log.size, log.used) = (size, Date())
        known[url] = log
        if known.count > 100 { known = known.filter { $0.value.used.timeIntervalSinceNow > -600 } }
        return End(before: log.lines, tail: end.tail, isWhole: end.from == 0)
    }

    /// From the end back, in ever larger pieces.
    private func search(_ url: URL, before end: Int) -> [JSONObject] {
        var end = end, piece = 1 << 20, lines: [JSONObject] = []
        while end > 0, piece <= 64 << 20, !lines.contains(where: begins) {
            let from = max(0, end - piece)
            guard let data = JSONFile.part(url, from..<end) else { break }
            // A line that's cut belongs to the next piece.
            let start = from == 0 ? 0 : data.firstIndex(of: 0x0A).map { $0 + 1 } ?? data.count
            lines = current(turns(in: data[start...]) + lines)
            end = from + start
            piece *= 4
        }
        return lines
    }

    private func turns(in data: Data) -> [JSONObject] {
        var found: [JSONObject] = []
        JSONFile.lines(data, containing: markers) { if begins($0) || ends($0) { found.append($0) } }
        return found
    }

    private func current(_ lines: [JSONObject]) -> [JSONObject] { lines.lastIndex(where: begins).map { Array(lines[$0...]) } ?? lines }
}
