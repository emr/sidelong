/// Reads one tool's sessions in this account. Add one per tool, and list it in `ModuleCatalog.make()`.
///
/// `scan` runs off the main actor every few seconds, never twice at a time: keep it cheap, and re-read files only when
/// they change. The process table is shared by all sources of a scan. Return an empty list when the tool isn't installed.
protocol AgentSessionSource: Sendable {
    var tool: AITool { get }
    func scan(_ processes: ProcessTable) -> [AgentSession]
}
