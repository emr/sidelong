import Foundation

/// The tools whose sessions are read, and those this account has.
enum AgentSources {
    /// Every tool whose sessions can be read, for `AgentStore`.
    static func all() -> [any AgentSessionSource] {
        let readers: [any TranscriptReader] = [
            CodexTranscripts(), GeminiTranscripts(), CopilotTranscripts(), OpenCodeTranscripts(), OpenCodeTranscripts.kilo, GrokTranscripts(),
            QwenTranscripts(), AmpTranscripts(), DroidTranscripts(), GooseTranscripts(), KimiTranscripts(), ClineTranscripts(),
            PiTranscripts.pi, PiTranscripts.ohMyPi, PiTranscripts.auggie, DevinTranscripts(), VibeTranscripts(),
            CursorTranscripts(), AntigravityTranscripts(),
        ]
        return [ClaudeCodeSource()] + readers.map(TranscriptSource.init)
    }

    /// The names of the AI tools this account has, for the workspace's main Mac. The agent has the same list for the other
    /// systems (agent/internal/sessions/processes.go).
    static func installed() -> [String] {
        let home = AgentFiles.home, apps = home.appendingPathComponent("Library/Application Support")
        let known: [(AITool, URL)] = [
            (.claudeCode, AgentFiles.folder("CLAUDE_CONFIG_DIR", ".claude").appendingPathComponent("projects")),
            (.codex, CodexTranscripts().root), (.gemini, GeminiTranscripts().root), (.copilot, CopilotTranscripts().root),
            (.cursor, apps.appendingPathComponent("Cursor")), (.openCode, OpenCodeTranscripts().root), (.grok, GrokTranscripts().root),
            (.qwen, QwenTranscripts().root), (.amp, AmpTranscripts().root), (.droid, DroidTranscripts().root), (.goose, GooseTranscripts().root),
            (.kimi, KimiTranscripts().root), (.kilo, OpenCodeTranscripts.kilo.root), (.cline, ClineTranscripts().root),
            (.pi, PiTranscripts.pi.root), (.ohMyPi, PiTranscripts.ohMyPi.root), (.auggie, PiTranscripts.auggie.root),
            (.devin, DevinTranscripts().root), (.vibe, VibeTranscripts().root), (.antigravity, AntigravityTranscripts().root),
        ]
        let others = [("Claude Desktop", apps.appendingPathComponent("Claude")), ("Multica", home.appendingPathComponent(".multica")),
                      ("Orca", apps.appendingPathComponent("orca"))]
        return (known.map { ($0.0.name, $0.1) } + others).filter { AgentFiles.exists($0.1) }.map(\.0)
    }
}
