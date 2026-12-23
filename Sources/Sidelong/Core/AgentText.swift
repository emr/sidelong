import Foundation

/// One-line descriptions of what a coding agent is doing, shared by the modules that show agents.
enum AgentText {
    /// "Bash: Build the app", "Edit: UsageStore.swift", "AskUserQuestion: Which option…?"
    static func toolSummary(_ name: String, _ input: [String: Any]) -> String {
        func s(_ k: String) -> String? { (input[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let short = switch name {
        case "AskUserQuestion": "Question"
        case "Agent", "Task": "Subagent"
        default: name.hasPrefix("mcp__") ? name.components(separatedBy: "__").last ?? name : name
        }
        let detail: String?
        switch name {
        case "Bash": detail = s("description") ?? s("command")
        case "AskUserQuestion":
            detail = (input["questions"] as? [[String: Any]])?.first?["question"] as? String
        case "Read", "Edit", "Write", "NotebookEdit":
            detail = s("file_path").map { URL(fileURLWithPath: $0).lastPathComponent }
        default:
            detail = s("description") ?? s("command") ?? s("file_path") ?? s("pattern") ?? s("url") ?? s("query")
                ?? s("prompt") ?? s("to")
        }
        return detail.map { "\(short): \(clean($0))" } ?? short
    }

    /// A reply's text on one line, without Markdown's marks.
    static func plain(_ s: String, max: Int = 200) -> String {
        clean(s.replacingOccurrences(of: #"\*\*|`|(?m)^#{1,6} "#, with: "", options: .regularExpression), max: max)
    }

    /// One line, at most `max` characters.
    static func clean(_ s: String, max: Int = 200) -> String {
        let one = s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return one.count > max ? String(one.prefix(max - 1)) + "…" : one
    }
}
