import Foundation

enum ModelName {
    /// "claude-opus-5-5-20260101" -> "Opus 5.5", "gpt-5.2-codex" -> "GPT-5.2 Codex", "google/gemini-3-pro" -> "Gemini 3 Pro".
    static func display(_ model: String) -> String {
        var name = model.split(separator: "/").last.map(String.init) ?? model
        name = name.replacingOccurrences(of: #"^claude-|-(\d{4}-\d{2}-\d{2}|\d{8})(?=$|:)"#, with: "", options: .regularExpression)
        var words: [String] = []
        for part in name.split(whereSeparator: { "-_ :".contains($0) }).map(String.init) {
            let isNumber = part.allSatisfy(\.isNumber)
            // "5-5" is version 5.5.
            if isNumber, part.count <= 2, let last = words.last, last.count <= 2, last.allSatisfy(\.isNumber) {
                words[words.count - 1] = "\(last).\(part)"
            } else if part.lowercased() == "gpt" {
                words.append("GPT")
            } else {
                words.append(part.prefix(1).uppercased() + part.dropFirst())
            }
        }
        guard !words.isEmpty else { return model }
        if words[0] == "GPT", words.count > 1 { words.replaceSubrange(0...1, with: ["GPT-" + words[1]]) }
        return words.joined(separator: " ")
    }
}
