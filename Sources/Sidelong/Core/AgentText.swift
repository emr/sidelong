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

    /// What `toolSummary` leaves out and the user has to know before they say yes. Nil when that says it all.
    static func ask(_ name: String, _ input: [String: Any]) -> AgentAsk? {
        func s(_ k: String) -> String? {
            guard let text = (input[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            // How it ends matters as much as how it starts.
            let lines = text.components(separatedBy: "\n")
            let short = lines.count > 12 ? (lines.prefix(7) + ["…"] + lines.suffix(4)).joined(separator: "\n") : text
            return short.count > 420 ? "\(short.prefix(280)) … \(short.suffix(140))" : short
        }
        switch name {
        case "AskUserQuestion":
            let questions = input["questions"] as? [[String: Any]] ?? []
            let choices = (questions.first?["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
            return AgentAsk(choices: choices, questions: questions.count)
        case "Read", "Edit", "Write", "NotebookEdit":
            return (s("file_path") ?? s("notebook_path")).map { AgentAsk(what: ($0 as NSString).abbreviatingWithTildeInPath) }
        default:
            // Without a description, a short command is in the summary already.
            guard let command = s("command"), s("description") != nil || clean(command) != command else { return nil }
            return AgentAsk(what: command)
        }
    }

    /// The last paragraph of a reply: where a question or the outcome usually is. Nil when it has no words.
    static func lastWords(_ reply: String?) -> String? {
        reply?.components(separatedBy: "\n\n").last { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { plain($0, max: 300) }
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
