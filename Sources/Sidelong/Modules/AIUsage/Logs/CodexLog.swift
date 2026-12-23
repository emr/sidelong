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

    func parse(_ file: URL) -> [UsageEntry]? {
        var out: [UsageEntry] = []
        var thread = file.deletingPathExtension().lastPathComponent
        var metas = Set<String>(), isCopy = false
        var cwd: String?, model: String?
        var hasRecords = false, events: [UsageEntry] = []
        var previous: JSONObject = [:]   // the running totals last seen

        func made(_ key: String, _ o: JSONObject, _ usage: JSONObject) -> UsageEntry? {
            let all = usage.count("input_tokens")
            let read = min(usage.count("cached_input_tokens"), all)
            let write = min(usage.count("cache_write_input_tokens"), all - read)
            return entry(key, at: o.date("timestamp"), model: model, cwd: cwd, input: all - read - write,
                         cacheWrite: write, cacheRead: read, output: usage.count("output_tokens"))
        }

        JSONFile.lines(file, containing: ["\"session_meta\"", "\"turn_context\"", "\"token_count\"", "\"token_usage_record\""]) { o in
            guard let payload = o.object("payload") else { return }
            switch o.string("type") {
            case "session_meta":
                // A fork, and a subagent that knows its parent's history, starts with a copy of the parent's log, which can
                // itself start with a copy. Counting under the first ancestor's id drops them all.
                guard let id = payload.string("id"), metas.insert(id).inserted else { return }
                let spawn = payload.object("source")?.object("subagent")?.object("thread_spawn")
                let parent = payload.string("forked_from_id") ?? payload.string("parent_thread_id") ?? spawn?.string("parent_thread_id")
                thread = parent ?? id
                if metas.count == 1 { cwd = payload.string("cwd"); isCopy = parent != nil }
            case "turn_context":
                model = payload.string("model") ?? model
                cwd = payload.string("cwd") ?? cwd
            case "token_usage_record":
                guard let usage = payload.object("usage") else { return }
                hasRecords = true   // newer versions; the token_count events beside them repeat it
                model = payload.string("model") ?? model
                guard let e = made(payload.string("response_id") ?? "\(thread):record:\(out.count)", o, usage) else { return }
                // Its own token_count event may have come first.
                if let last = events.last, (last.input, last.cacheRead, last.output) == (e.input, e.cacheRead, e.output) { events.removeLast() }
                out.append(e)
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
                let key = running.map { $0.map(String.init).joined(separator: "-") } ?? "event:\(events.count)"
                if let e = made("\(thread):\(key)", o, last) { events.append(e) }
            default: break
            }
        }
        // What a copy has from before the first record is counted in its parent, maybe from a record.
        return isCopy && hasRecords ? out : events + out
    }
}
