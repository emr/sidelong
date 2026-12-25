/// An AI coding tool the app knows: its sessions, token usage or plan limits.
struct AITool: Hashable, Sendable, Identifiable, Codable {
    let id: String
    let name: String
    /// SF Symbol that marks its sessions.
    var symbol = "chevron.left.forwardslash.chevron.right"

    static let claudeCode = AITool(id: "claude-code", name: "Claude Code", symbol: "sparkle")
    static let codex = AITool(id: "codex", name: "Codex", symbol: "hexagon")
    static let gemini = AITool(id: "gemini-cli", name: "Gemini CLI", symbol: "sparkles")
    static let copilot = AITool(id: "copilot-cli", name: "Copilot CLI", symbol: "airplane")
    static let cursor = AITool(id: "cursor", name: "Cursor", symbol: "cursorarrow")
    static let openCode = AITool(id: "opencode", name: "OpenCode", symbol: "square.dashed")
    static let grok = AITool(id: "grok", name: "Grok Build", symbol: "bolt")
    static let qwen = AITool(id: "qwen-code", name: "Qwen Code", symbol: "cloud")
    static let amp = AITool(id: "amp", name: "Amp", symbol: "waveform")
    static let droid = AITool(id: "droid", name: "Droid", symbol: "gearshape.2")
    static let goose = AITool(id: "goose", name: "Goose", symbol: "bird")
    static let kimi = AITool(id: "kimi-code", name: "Kimi Code", symbol: "moon")

    /// "Claude", "Gemini": without what most of them are called.
    var shortName: String {
        for ending in [" Code", " CLI", " Build"] where name.hasSuffix(ending) { return String(name.dropLast(ending.count)) }
        return name
    }

    static let all = [claudeCode, codex, gemini, copilot, cursor, openCode, grok, qwen, amp, droid, goose, kimi]
}
