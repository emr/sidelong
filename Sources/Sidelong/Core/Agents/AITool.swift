/// An AI coding tool whose sessions the app can show.
struct AITool: Hashable, Sendable, Identifiable {
    let id: String
    let name: String
    /// SF Symbol that marks its sessions.
    var symbol = "chevron.left.forwardslash.chevron.right"

    static let claudeCode = AITool(id: "claude-code", name: "Claude Code", symbol: "sparkle")
}
