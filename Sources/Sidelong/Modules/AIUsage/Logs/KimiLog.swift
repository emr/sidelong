import Foundation

/// Kimi Code: ~/.kimi-code/sessions/<folder>/<session>/agents/<agent>/wire.jsonl.
struct KimiLog: UsageLog {
    let tool = AITool.kimi
    var root = AgentFiles.folder("KIMI_CODE_HOME", ".kimi-code")

    func files() -> [URL] { AgentFiles.list(root.appendingPathComponent("sessions")) { $0.lastPathComponent == "wire.jsonl" } }

    func parse(_ file: URL) -> [UsageEntry] {
        let agent = file.deletingLastPathComponent()
        let session = agent.deletingLastPathComponent().deletingLastPathComponent()
        let state = JSONFile.object(session.appendingPathComponent("state.json")) ?? [:]
        let cwd = state.string("workDir") ?? state.string("cwd")
        var models: [String: String] = [:]   // by the alias that usage is logged under
        var model: String?
        var out: [UsageEntry] = []
        var n = 0
        JSONFile.lines(file, containing: ["\"llm.request\"", "\"usage.record\""]) { o in
            if o.string("type") == "llm.request" {
                model = o.string("model") ?? model
                if let alias = o.string("modelAlias") { models[alias] = model }
            } else if o.string("type") == "usage.record", let usage = o.object("usage") {
                n += 1
                if let e = entry("\(session.lastPathComponent):\(agent.lastPathComponent):\(n)", at: o.date("time"),
                                 model: o.string("model").flatMap { models[$0] } ?? model, cwd: cwd, input: usage.count("inputOther"),
                                 cacheWrite: usage.count("inputCacheCreation"), cacheRead: usage.count("inputCacheRead"),
                                 output: usage.count("output")) { out.append(e) }
            }
        }
        return out
    }
}
