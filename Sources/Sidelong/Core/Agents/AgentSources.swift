import Foundation

/// The tools whose sessions are read, and those this account has.
enum AgentSources {
    /// Every tool whose sessions can be read, for `AgentStore`.
    static func all() -> [any AgentSessionSource] { [ClaudeCodeSource()] + readers().map(TranscriptSource.init) }

    /// Those of all tools but Claude Code.
    private static func readers() -> [any TranscriptReader] {
        [
            CodexTranscripts(), GeminiTranscripts(), CopilotTranscripts(), OpenCodeTranscripts(), OpenCodeTranscripts.kilo, GrokTranscripts(),
            QwenTranscripts(), AmpTranscripts(), DroidTranscripts(), GooseTranscripts(), KimiTranscripts(), ClineTranscripts(),
            PiTranscripts.pi, PiTranscripts.ohMyPi, PiTranscripts.auggie, DevinTranscripts(), VibeTranscripts(),
            CursorTranscripts(), AntigravityTranscripts(),
        ]
    }

    /// The names of the AI tools this account has, for the workspace's main Mac. The agent has the same list for the other
    /// systems (agent/internal/sessions/processes.go).
    static func installed() -> [String] {
        let home = AgentFiles.home, apps = home.appendingPathComponent("Library/Application Support")
        var roots = Dictionary(readers().map { ($0.tool, $0.root) }) { a, _ in a }
        roots[.claudeCode] = AgentFiles.folder("CLAUDE_CONFIG_DIR", ".claude").appendingPathComponent("projects")
        let known = AITool.all.compactMap { tool in roots[tool].map { (tool.name, $0) } }
        let others = [("Claude Desktop", apps.appendingPathComponent("Claude")), ("Multica", home.appendingPathComponent(".multica")),
                      ("Orca", apps.appendingPathComponent("orca"))]
        return (known + others).filter { AgentFiles.exists($0.1) }.map(\.0)
    }
}
