import Foundation

/// Kimi Code: ~/.kimi-code/sessions/<folder>/<session>/agents/<agent>/wire.jsonl.
struct KimiLog: UsageLog {
    let tool = AITool.kimi
    var root = AgentFiles.folder("KIMI_CODE_HOME", ".kimi-code")

    func files() -> [URL] { AgentFiles.list(root.appendingPathComponent("sessions")) { $0.lastPathComponent == "wire.jsonl" } }

    func parse(_ file: URL) -> [UsageEntry]? {
        let agent = file.deletingLastPathComponent()
        let session = agent.deletingLastPathComponent().deletingLastPathComponent()
        let state = JSONFile.object(session.appendingPathComponent("state.json")) ?? [:]
        let cwd = state.string("workDir") ?? state.string("cwd")
        var models: [String: String] = [:]   // by the alias that usage is logged under
        var model: String?
        var out: [UsageEntry] = []
        JSONFile.lines(file, containing: ["\"llm.request\"", "\"usage.record\""]) { o in
            if o.string("type") == "llm.request" {
                model = o.string("model") ?? model
                if let alias = o.string("modelAlias") { models[alias] = model }
            } else if o.string("type") == "usage.record", let usage = o.object("usage") {
                // A fork copies the log so far, so the same request can be in several sessions.
                let tokens = ["inputOther", "inputCacheCreation", "inputCacheRead", "output"].map { String(usage.count($0)) }
                let key = ([agent.lastPathComponent, o.string("model") ?? ""] + tokens).joined(separator: ":")
                if let e = entry("\(Int((o.date("time")?.timeIntervalSince1970 ?? 0) * 1000)):\(key)", at: o.date("time"),
                                 model: o.string("model").flatMap { models[$0] } ?? model, cwd: cwd, input: usage.count("inputOther"),
                                 cacheWrite: usage.count("inputCacheCreation"), cacheRead: usage.count("inputCacheRead"),
                                 output: usage.count("output")) { out.append(e) }
            }
        }
        return out
    }
}
