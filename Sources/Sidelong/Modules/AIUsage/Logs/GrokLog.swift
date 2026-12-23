import Foundation

/// Grok Build: one line per request in ~/.grok/logs/unified.jsonl, and for sessions that aren't in it the totals per turn
/// in ~/.grok/sessions/<escaped folder>/<session>/updates.jsonl.
struct GrokLog: UsageLog {
    let tool = AITool.grok
    var root = AgentFiles.folder("GROK_HOME", ".grok")

    private var unified: URL { root.appendingPathComponent("logs/unified.jsonl") }

    func files() -> [URL] {
        [unified].filter(AgentFiles.exists)
            + AgentFiles.list(root.appendingPathComponent("sessions")) { $0.lastPathComponent == "updates.jsonl" }
    }

    func parse(_ file: URL) -> [UsageEntry] { file.lastPathComponent == "updates.jsonl" ? parseSession(file) : parseUnified(file) }

    private func parseUnified(_ file: URL) -> [UsageEntry] {
        var models: [String: String] = [:], folders: [String: String] = [:]
        var out: [UsageEntry] = []
        JSONFile.lines(file, containing: ["inference_done", "model changed", "session created"]) { o in
            guard let id = o.string("sid"), let ctx = o.object("ctx") else { return }
            switch o.string("msg") {
            case "model changed": models[id] = ctx.string("model") ?? models[id]
            case "session created": folders[id] = ctx.string("cwd") ?? folders[id]
            case "shell.turn.inference_done":
                let prompt = ctx.count("prompt_tokens"), read = min(ctx.count("cached_prompt_tokens"), prompt)
                if let e = entry("request:\(id):\(o.string("ts") ?? ""):\(ctx.count("loop_index"))", at: o.date("ts"),
                                 model: models[id] ?? "grok-build", cwd: folders[id], input: prompt - read, cacheRead: read,
                                 output: ctx.count("completion_tokens")) { out.append(e) }
            default: break
            }
        }
        return out
    }

    private func parseSession(_ file: URL) -> [UsageEntry] {
        let folder = file.deletingLastPathComponent()
        guard let summary = JSONFile.object(folder.appendingPathComponent("summary.json")) else { return [] }
        let info = summary.object("info") ?? [:]
        let id = info.string("id") ?? folder.lastPathComponent
        let cwd = info.string("cwd") ?? folder.deletingLastPathComponent().lastPathComponent.removingPercentEncoding
        let updated = summary.date("updated_at") ?? summary.date("last_active_at") ?? summary.date("created_at")
        var out: [UsageEntry] = []
        JSONFile.lines(file, containing: ["turn_completed"]) { o in
            guard let update = o.object("params")?.object("update"), update.string("sessionUpdate") == "turn_completed",
                  let usage = update.object("usage") else { return }
            let input = usage.count("inputTokens"), read = min(usage.count("cachedReadTokens"), input)
            let write = min(usage.count("cacheCreationTokens"), input - read)
            let model = usage.object("modelUsage")?.keys.sorted().first ?? summary.string("current_model_id") ?? "grok-build"
            if let e = entry("turn:\(id):\(update.string("prompt_id") ?? "\(out.count)")", at: o.date("timestamp") ?? updated,
                             model: model, cwd: cwd, input: input - read - write, cacheWrite: write, cacheRead: read,
                             output: usage.count("outputTokens")) { out.append(e) }
        }
        return out
    }

    /// Drops the turns of sessions whose requests are logged one by one.
    func combine(_ entries: [UsageEntry]) -> [UsageEntry] {
        func session(_ e: UsageEntry, _ kind: String) -> Substring? {
            let parts = e.key.split(separator: ":", maxSplits: 3)
            return parts.count > 2 && parts[1] == kind ? parts[2] : nil
        }
        let logged = Set(entries.compactMap { session($0, "request") })
        return entries.filter { e in session(e, "turn").map { !logged.contains($0) } ?? true }
    }
}
