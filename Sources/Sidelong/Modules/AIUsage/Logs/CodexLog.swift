import Foundation

/// Codex (terminal, IDE and desktop app): ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl, moved to archived_sessions later.
/// Old rollouts that Codex compressed (.jsonl.zst) aren't read.
struct CodexLog: UsageLog {
    let tool = AITool.codex
    var root = AgentFiles.folder("CODEX_HOME", ".codex")

    func files() -> [URL] {
        ["sessions", "archived_sessions"].flatMap { folder in
            AgentFiles.list(root.appendingPathComponent(folder)) { $0.pathExtension == "jsonl" && $0.lastPathComponent.hasPrefix("rollout-") }
        }
    }

    func parse(_ file: URL) -> [UsageEntry] {
        var out: [UsageEntry] = []
        var thread = file.deletingPathExtension().lastPathComponent
        var sawMeta = false
        var cwd: String?, model: String?
        var hasRecords = false
        var previous: JSONObject = [:]   // the running totals last seen

        func add(_ key: String, _ o: JSONObject, _ usage: JSONObject) {
            let all = usage.count("input_tokens")
            let read = min(usage.count("cached_input_tokens"), all)
            let write = min(usage.count("cache_write_input_tokens"), all - read)
            if let e = entry("\(thread):\(key)", at: o.date("timestamp"), model: model, cwd: cwd, input: all - read - write,
                             cacheWrite: write, cacheRead: read, output: usage.count("output_tokens")) { out.append(e) }
        }

        JSONFile.lines(file, containing: ["\"session_meta\"", "\"turn_context\"", "\"token_count\"", "\"token_usage_record\""]) { o in
            guard let payload = o.object("payload") else { return }
            switch o.string("type") {
            case "session_meta" where !sawMeta:
                sawMeta = true
                // A forked session starts with a copy of its parent's log: counting under the parent's id drops the copy.
                thread = payload.string("forked_from_id") ?? payload.string("id") ?? thread
                cwd = payload.string("cwd")
            case "turn_context":
                model = payload.string("model") ?? model
                cwd = payload.string("cwd") ?? cwd
            case "token_usage_record":
                guard let usage = payload.object("usage") else { return }
                hasRecords = true   // newer versions; the token_count events beside them repeat it
                add(payload.string("response_id") ?? "record:\(out.count)", o, usage)
            case "event_msg" where payload.string("type") == "token_count":
                guard !hasRecords, let info = payload.object("info") else { return }
                let total = info.object("total_token_usage")
                let fields = ["total_tokens", "input_tokens", "cached_input_tokens", "output_tokens"]
                let running = total.map { t in fields.map { t.count($0) } }
                // The event is repeated when only the rate limits changed: the running total stays the same.
                if let running, running[0] > 0, running == fields.map({ previous.count($0) }) { return }
                let last = info.object("last_token_usage") ?? total.map { t in
                    Dictionary(uniqueKeysWithValues: (fields + ["cache_write_input_tokens"]).map { ($0, max(0, t.count($0) - previous.count($0)) as Any) })
                }
                previous = total ?? previous
                guard let last else { return }
                add(running.map { $0.map(String.init).joined(separator: "-") } ?? "event:\(out.count)", o, last)
            default: break
            }
        }
        return out
    }
}
