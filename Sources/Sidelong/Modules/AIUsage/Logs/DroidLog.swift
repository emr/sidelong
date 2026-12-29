import Foundation

/// Factory's Droid: ~/.factory/sessions/<escaped folder>/<session>.jsonl, with the whole session's tokens in
/// <session>.settings.json. They're spread evenly over its answers, so each day gets its share.
struct DroidLog: UsageLog {
    let tool = AITool.droid
    var root = DroidTranscripts().root

    func files() -> [URL] { DroidTranscripts(root: root).files() }
    func companions(of file: URL) -> [URL] { [file.deletingPathExtension().appendingPathExtension("settings.json")] }

    func parse(_ file: URL) -> [UsageEntry]? {
        guard let settings = JSONFile.object(companions(of: file)[0]) else { return AgentFiles.exists(companions(of: file)[0]) ? nil : [] }
        guard let usage = settings.object("tokenUsage") else { return [] }
        var cwd: String?
        var answers: [Date] = []
        JSONFile.lines(file, containing: ["\"session_start\"", "\"assistant\""]) { o in
            if o.string("type") == "session_start" { cwd = o.string("cwd") }
            else if o.object("message")?.string("role") == "assistant", let date = o.date("timestamp") { answers.append(date) }
        }
        let session = file.deletingPathExtension().lastPathComponent
        // "custom:Some-Model-[Provider]-0"
        let model = settings.string("model")?.replacingOccurrences(of: #"^custom:|-?\[[^\]]*\](-\d+)?"#, with: "", options: .regularExpression)
        func share(_ total: Int, _ i: Int) -> Int { total * (i + 1) / answers.count - total * i / answers.count }
        return answers.enumerated().compactMap { i, date in
            entry("\(session):\(i)", at: date, model: model, cwd: cwd, input: share(usage.count("inputTokens"), i),
                  cacheWrite: share(usage.count("cacheCreationTokens"), i), cacheRead: share(usage.count("cacheReadTokens"), i),
                  output: share(usage.count("outputTokens") + usage.count("thinkingTokens"), i))
        }
    }
}
