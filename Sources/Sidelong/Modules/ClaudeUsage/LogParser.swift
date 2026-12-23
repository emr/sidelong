import Foundation

/// Parses Claude Code JSONL transcripts. Caches per file by (mtime, size) so refreshes only re-read changed files.
final class LogParser: @unchecked Sendable {
    struct ScanResult { let entries: [UsageEntry]; let weeklyResets: [Date] }
    private struct Parsed { var entries: [UsageEntry] = []; var weeklyResets: [Date] = [] }
    private struct Cached { let mtime: Date; let size: Int; let parsed: Parsed }
    private var cache: [String: Cached] = [:]
    private let lock = NSLock()
    private let usageMarker = Data("\"usage\"".utf8)
    private let rateLimitMarker = Data("\"rate_limit_info\"".utf8)
    private let rateLimitRegex = try! NSRegularExpression(
        pattern: #""rate_limit_info"\s*:\s*\{[^}]*?"resetsAt"\s*:\s*(\d+)[^}]*?"rateLimitType"\s*:\s*"([^"]+)""#)

    func scan(root: URL) -> Result<ScanResult, Error> {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else {
            return .failure(NSError(domain: "Sidelong", code: 1,
                                    userInfo: [NSLocalizedDescriptionKey: "Can't read \(root.path)"]))
        }
        var files: [(URL, Date, Int)] = []
        for case let url as URL in en where url.pathExtension == "jsonl" {
            let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            files.append((url, v?.contentModificationDate ?? .distantPast, v?.fileSize ?? 0))
        }

        var results = [Parsed](repeating: Parsed(), count: files.count)
        results.withUnsafeMutableBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: files.count) { i in
                let (url, mtime, size) = files[i]
                lock.lock(); let hit = cache[url.path]; lock.unlock()
                if let hit, hit.mtime == mtime, hit.size == size {
                    buf[i] = hit.parsed
                    return
                }
                let parsed = parse(url, projectDir: url.pathComponents.dropFirst(root.pathComponents.count).first ?? "")
                lock.lock(); cache[url.path] = Cached(mtime: mtime, size: size, parsed: parsed); lock.unlock()
                buf[i] = parsed
            }
        }

        // The same API response can be logged several times (streaming chunks, resumed sessions):
        // dedupe on message id + request id, keeping the record with the most output.
        var unique: [String: UsageEntry] = [:]
        for e in results.lazy.flatMap(\.entries) {
            if let prev = unique[e.key], prev.output >= e.output { continue }
            unique[e.key] = e
        }
        return .success(ScanResult(entries: unique.values.sorted { $0.timestamp < $1.timestamp },
                                   weeklyResets: results.flatMap(\.weeklyResets)))
    }

    private func parse(_ url: URL, projectDir: String) -> Parsed {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return Parsed() }
        var weekly: [Date] = []
        let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let isoPlain = Date.ISO8601FormatStyle()
        var out: [UsageEntry] = []
        var lineStart = data.startIndex
        while lineStart < data.endIndex {
            let lineEnd = data[lineStart...].firstIndex(of: 0x0A) ?? data.endIndex
            let line = data[lineStart..<lineEnd]
            lineStart = lineEnd + 1
            if line.range(of: rateLimitMarker) != nil, let str = String(data: line, encoding: .utf8) {
                let ns = str as NSString
                for m in rateLimitRegex.matches(in: str, range: NSRange(location: 0, length: ns.length)) {
                    let type = ns.substring(with: m.range(at: 2)).lowercased()
                    if type.contains("seven_day") || type.contains("week"),
                       let secs = TimeInterval(ns.substring(with: m.range(at: 1))) {
                        weekly.append(Date(timeIntervalSince1970: secs))
                    }
                }
            }
            guard line.range(of: usageMarker) != nil,
                  let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  obj["type"] as? String == "assistant",
                  let msg = obj["message"] as? [String: Any],
                  let usage = msg["usage"] as? [String: Any],
                  let model = msg["model"] as? String, model.hasPrefix("claude-"),
                  let ts = obj["timestamp"] as? String,
                  let date = (try? iso.parse(ts)) ?? (try? isoPlain.parse(ts))
            else { continue }

            func int(_ d: [String: Any]?, _ k: String) -> Int { (d?[k] as? NSNumber)?.intValue ?? 0 }
            let cc = usage["cache_creation"] as? [String: Any]
            var w5 = int(cc, "ephemeral_5m_input_tokens"), w1 = int(cc, "ephemeral_1h_input_tokens")
            if cc == nil { w5 = int(usage, "cache_creation_input_tokens"); w1 = 0 }
            let stu = usage["server_tool_use"] as? [String: Any]

            let msgId = msg["id"] as? String ?? UUID().uuidString
            let reqId = obj["requestId"] as? String ?? ""
            let cwd = obj["cwd"] as? String
            // Subagent usage (own transcripts under <session>/subagents/) counts toward the project it ran in,
            // which is its parent's. Subagents in isolated worktrees run in <project>/.claude/worktrees/agent-…;
            // count them under <project>.
            let project = cwd.map(ProjectName.from(cwd:)) ?? projectDir

            out.append(UsageEntry(
                key: msgId + ":" + reqId,
                timestamp: date,
                model: model,
                project: project,
                input: int(usage, "input_tokens"),
                cacheWrite5m: w5,
                cacheWrite1h: w1,
                cacheRead: int(usage, "cache_read_input_tokens"),
                output: int(usage, "output_tokens"),
                webSearches: int(stu, "web_search_requests"),
                fast: (usage["speed"] as? String) == "fast",
                usOnly: (usage["inference_geo"] as? String) == "us"
            ))
        }
        return Parsed(entries: out, weeklyResets: weekly)
    }
}
