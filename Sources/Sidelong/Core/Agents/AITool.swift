/// An AI coding tool the app knows: its sessions, token usage or plan limits.
struct AITool: Hashable, Sendable, Identifiable, Codable {
    let id: String
    let name: String
    /// SF Symbol that marks its sessions.
    var symbol = "chevron.left.forwardslash.chevron.right"

    static let claudeCode = AITool(id: "claude-code", name: "Claude Code", symbol: "sparkle")
    static let codex = AITool(id: "codex", name: "Codex", symbol: "hexagon")
    static let gemini = AITool(id: "gemini-cli", name: "Gemini CLI", symbol: "sparkles")
    static let copilot = AITool(id: "copilot-cli", name: "Copilot", symbol: "airplane")
    static let cursor = AITool(id: "cursor", name: "Cursor", symbol: "cursorarrow")
    static let openCode = AITool(id: "opencode", name: "OpenCode", symbol: "square.dashed")
    static let grok = AITool(id: "grok", name: "Grok Build", symbol: "bolt")
    static let qwen = AITool(id: "qwen-code", name: "Qwen Code", symbol: "cloud")
    static let amp = AITool(id: "amp", name: "Amp", symbol: "waveform")
    static let droid = AITool(id: "droid", name: "Droid", symbol: "gearshape.2")
    static let goose = AITool(id: "goose", name: "Goose", symbol: "bird")
    static let kimi = AITool(id: "kimi-code", name: "Kimi Code", symbol: "moon")
    static let kilo = AITool(id: "kilo-code", name: "Kilo Code", symbol: "scalemass")
    static let cline = AITool(id: "cline", name: "Cline", symbol: "person.crop.square")
    static let pi = AITool(id: "pi", name: "Pi", symbol: "circle.circle")
    static let ohMyPi = AITool(id: "oh-my-pi", name: "Oh My Pi", symbol: "circle.circle.fill")
    static let auggie = AITool(id: "auggie", name: "Auggie", symbol: "a.circle")
    static let devin = AITool(id: "devin", name: "Devin", symbol: "d.circle")
    static let vibe = AITool(id: "mistral-vibe", name: "Mistral Vibe", symbol: "wind")
    static let antigravity = AITool(id: "antigravity", name: "Antigravity", symbol: "arrow.up.circle")

    /// "Claude", "Gemini": without what most of them are called.
    var shortName: String {
        for ending in [" Code", " CLI", " Build", " Vibe"] where name.hasSuffix(ending) { return String(name.dropLast(ending.count)) }
        return name
    }

    static let all = [claudeCode, codex, gemini, copilot, cursor, openCode, grok, qwen, amp, droid, goose, kimi,
                      kilo, cline, pi, ohMyPi, auggie, devin, vibe, antigravity]
}
