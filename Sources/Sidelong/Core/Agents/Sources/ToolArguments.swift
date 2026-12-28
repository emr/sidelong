import Foundation

/// What a message says, and what the arguments of a tool call do. The tools name them differently.
extension Transcript {
    /// The words of a message: plain text, or the text blocks in a list of blocks.
    static func text(_ content: Any?) -> String? {
        let words = content as? String ?? (content as? [Any])?.compactMap { block -> String? in
            guard let block = block as? JSONObject, block["type"] == nil || ["text", "Text", "input_text", "output_text"].contains(block.string("type") ?? "")
            else { return nil }
            return block.string("text")
        }.joined(separator: "\n\n")
        return words.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The question in the arguments of the tool that asks the user.
    static func question(_ input: JSONObject) -> String? {
        input.objects("questions").first.flatMap { $0.string("question") ?? $0.string("prompt") } ?? input.string("question") ?? input.string("message")
    }

    /// The answers to choose from, of the first question.
    static func choices(_ input: JSONObject) -> AgentAsk? {
        let questions = input.objects("questions"), first = questions.first ?? input
        let choices = (first["options"] as? [Any] ?? first["choices"] as? [Any] ?? field(input)).compactMap { c -> String? in
            c as? String ?? (c as? JSONObject).flatMap { $0.string("label") ?? $0.string("title") ?? $0.string("text") }
        }
        return choices.isEmpty ? nil : AgentAsk(choices: choices.prefix(6).map { AgentText.clean($0, max: 80) }, more: max(questions.count - 1, 0))
    }

    /// The answers of a form with one field, which is how Copilot asks. The order of several isn't known here.
    private static func field(_ input: JSONObject) -> [Any] {
        guard let fields = input.object("requestedSchema")?.object("properties"), fields.count == 1, let field = fields.first?.value as? JSONObject else { return [] }
        let one = field.object("items") ?? field
        return ["enumNames", "enum", "oneOf", "anyOf"].lazy.compactMap { one[$0] as? [Any] }.first ?? []
    }

    /// "Bash: npm test", "read_file: main.swift".
    static func summary(_ name: String, _ input: JSONObject) -> String {
        if let line = command(input) { return AgentText.toolSummary("Bash", ["command": line]) }
        if let path = path(input) { return "\(name): \(URL(fileURLWithPath: path).lastPathComponent)" }
        return AgentText.toolSummary(name, input)
    }

    /// All of the command or the path that `summary` shortens.
    static func whole(_ input: JSONObject) -> AgentAsk? {
        if let line = command(input) { return AgentText.ask("Bash", ["command": line]) }
        return path(input).flatMap { AgentText.ask("Edit", ["file_path": $0]) }
    }

    // Tools name their commands and arguments differently.
    private static func command(_ input: JSONObject) -> String? {
        for key in ["command", "cmd", "CommandLine"] {
            if let line = input.string(key) { return line }
            if let words = input[key] as? [String], !words.isEmpty {   // ["bash", "-lc", "npm test"]
                let program = words[0].lowercased().split { $0 == "/" || $0 == "\\" }.last.map { $0.hasSuffix(".exe") ? String($0.dropLast(4)) : String($0) } ?? ""
                return words.count == 3 && shells.contains(program) && (words[1].hasPrefix("-") || program == "cmd") ? words[2] : words.joined(separator: " ")
            }
        }
        return (input["commands"] as? [String]).flatMap { $0.isEmpty ? nil : $0.joined(separator: "; ") }
    }

    private static let shells = ["bash", "sh", "zsh", "fish", "dash", "powershell", "pwsh", "cmd"]

    private static func path(_ input: JSONObject) -> String? {
        ["file_path", "path", "absolute_path", "filePath", "target_file", "AbsolutePath", "TargetFile", "relativeWorkspacePath", "targetFile"]
            .lazy.compactMap { input.string($0) }.first
    }
}
