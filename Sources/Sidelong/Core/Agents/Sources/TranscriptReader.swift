import Foundation

/// Reads one tool's session files. Add one per tool, and list it in `AgentSources.readers`.
protocol TranscriptReader: Sendable {
    var tool: AITool { get }
    /// What its command-line program is called.
    var commands: Set<String> { get }
    /// The folder that's there when the tool is installed.
    var root: URL { get }
    /// The words in its arguments that make it a server, which runs the sessions of any folder.
    var servers: Set<String> { get }
    /// The words that make it a single run, which works on one prompt from start to end.
    var runs: Set<String> { get }
    /// The commands are of an app that runs its sessions, which say so (`Transcript.app`).
    var isApp: Bool { get }
    /// It tells which process has a session open (`Transcript.process`, set by `complete`), whatever that is called.
    var tellsProcess: Bool { get }
    /// Of a tool that tells: the processes of its terminals, also before their first prompt.
    func terminals() -> Set<Int32>
    func files() -> [URL]
    func companions(of file: URL) -> [URL]
    /// The sessions in a file: one, or for a database the latest few. Nil when it can't be read right now.
    func read(_ file: URL) -> [Transcript]?
    /// Adds what the tool keeps apart from the transcripts (newest first), such as titles. At every look, so it must be quick.
    func complete(_ transcripts: [Transcript]) -> [Transcript]
}

extension TranscriptReader {
    var servers: Set<String> { [] }
    var runs: Set<String> { [] }
    var isApp: Bool { false }
    var tellsProcess: Bool { false }
    func terminals() -> Set<Int32> { [] }
    func companions(of file: URL) -> [URL] { [] }
    /// What a file next to a transcript says: nothing when there's none, nil while it's being written.
    static func about(_ file: URL) -> JSONObject? { JSONFile.object(file) ?? (AgentFiles.exists(file) ? nil : [:]) }
    func complete(_ transcripts: [Transcript]) -> [Transcript] { transcripts }
}
