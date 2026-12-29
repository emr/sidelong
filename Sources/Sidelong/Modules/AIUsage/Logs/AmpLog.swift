import Foundation

/// Amp: ~/.local/share/amp/threads/*.json.
struct AmpLog: UsageLog {
    let tool = AITool.amp
    var root = AmpTranscripts().root

    func files() -> [URL] { AmpTranscripts(root: root).files() }

    func parse(_ file: URL) -> [UsageEntry]? {
        guard let thread = JSONFile.object(file) else { return nil }     // it's being written
        let id = thread.string("id") ?? file.lastPathComponent
        let cwd = AmpTranscripts.cwd(thread)
        let answers = thread.objects("messages").filter { $0.string("role") == "assistant" && $0.object("usage") != nil }
        // The ledger has every request, but only the messages know about the cache.
        let events = thread.object("usageLedger")?.objects("events") ?? []
        let usages = Dictionary(answers.compactMap { m in m.object("usage").map { (m.count("messageId"), $0) } }) { a, _ in a }
        let ledger = events.enumerated().compactMap { i, e -> UsageEntry? in
            let tokens = e.object("tokens") ?? [:]
            let usage = e["toMessageId"] == nil ? nil : usages[e.count("toMessageId")]
            return entry("\(id):\(e.string("id") ?? "\(i)")", at: e.date("timestamp"), model: e.string("model"), cwd: cwd,
                         input: tokens.count("input"), cacheWrite: usage?.count("cacheCreationInputTokens") ?? 0,
                         cacheRead: usage?.count("cacheReadInputTokens") ?? 0, output: tokens.count("output"))
        }
        if !ledger.isEmpty { return ledger }
        return answers.enumerated().compactMap { i, m in
            let usage = m.object("usage") ?? [:]
            return entry("\(id):message:\(i)", at: usage.date("timestamp") ?? m.date("timestamp"),
                         model: usage.string("model") ?? m.string("model"), cwd: cwd, input: usage.count("inputTokens"),
                         cacheWrite: usage.count("cacheCreationInputTokens"), cacheRead: usage.count("cacheReadInputTokens"),
                         output: usage.count("outputTokens"))
        }
    }
}
