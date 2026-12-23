import Foundation

/// Grok Build: the totals of each turn in ~/.grok/sessions/<escaped folder>/<session>/updates.jsonl. Its log of single
/// requests (~/.grok/logs/unified.jsonl) isn't used, because Grok throws the oldest half away when it's full.
struct GrokLog: UsageLog {
    let tool = AITool.grok
    var root = AgentFiles.folder("GROK_HOME", ".grok")

    func files() -> [URL] {
        AgentFiles.list(root.appendingPathComponent("sessions")) { $0.lastPathComponent == "updates.jsonl" }
    }

    func parse(_ file: URL) -> [UsageEntry]? {
        let folder = file.deletingLastPathComponent()
        guard let summary = JSONFile.object(folder.appendingPathComponent("summary.json")) else { return nil }
        // A turn's totals include those of the subagents it started.
        if summary.string("session_kind")?.hasPrefix("subagent") == true { return [] }
        let info = summary.object("info") ?? [:]
        let cwd = info.string("cwd") ?? folder.deletingLastPathComponent().lastPathComponent.removingPercentEncoding
        let updated = summary.date("updated_at") ?? summary.date("last_active_at") ?? summary.date("created_at")
        var out: [UsageEntry] = []
        JSONFile.lines(file, containing: ["turn_completed"]) { o in
            guard let params = o.object("params"), let update = params.object("update"),
                  update.string("sessionUpdate") == "turn_completed", let usage = update.object("usage") else { return }
            let input = usage.count("inputTokens"), read = min(usage.count("cachedReadTokens"), input)
            let write = min(usage.count("cacheCreationTokens"), input - read)
            let model = usage.object("modelUsage")?.keys.sorted().first ?? summary.string("current_model_id") ?? "grok-build"
            // A fork copies the turns before it under its own id and the time of the copy; these two stay the same.
            let date = params.object("_meta")?.date("agentTimestampMs") ?? o.date("timestamp") ?? updated
            let key = update.string("prompt_id") ?? "\(folder.lastPathComponent):\(out.count)"
            if let e = entry(key, at: date, model: model, cwd: cwd, input: input - read - write, cacheWrite: write, cacheRead: read,
                             output: usage.count("outputTokens")) { out.append(e) }
        }
        return out
    }
}
