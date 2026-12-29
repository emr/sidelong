import Foundation

/// The sessions whose window the user opened since they began to need something: they've seen it, so it's no longer news.
/// Several sources can tell of the same question, each with a date of its own, so each date is only compared with an earlier
/// one of the same source.
struct SeenSessions: Equatable, Codable {
    struct Source: Hashable, Codable { let kind: RuntimeSession.Source, id: String }
    typealias Question = [Source: Date]

    private var marks: Question = [:]

    mutating func insert(_ question: Question) { marks.merge(question) { _, new in new } }

    /// False again once any source tells of a later question.
    func contains(_ question: Question) -> Bool {
        let known = question.compactMap { source, date in marks[source].map { date <= $0 } }
        return !known.isEmpty && !known.contains(false)
    }

    /// Call it for every session whenever the rows are made.
    mutating func update(_ s: RuntimeSession, projects: ClaudeCloud.Waits) {
        guard s.state == .needsYou else { return marks.forget(s.ids) }
        let question = s.question(projects: projects)
        follow(question)
        // The tool itself has gone on, so whatever it asks from here on is new.
        if let local = s.local, local.status != .waiting, let since = local.since, contains(question) {
            insert([Source(kind: .local, id: local.id): since])
        }
    }

    /// A source that tells of a seen question later than the others gets its mark too. Marks that exist stay as they are:
    /// raising one could hide the next question.
    private mutating func follow(_ question: Question) {
        if contains(question) { marks.merge(question) { old, _ in old } }
    }

    /// For a session that went on: whatever it needs next is new.
    mutating func remove(_ ids: Set<String>) { marks.forget(ids) }

    func since(_ start: Date) -> SeenSessions {
        var latest = self
        latest.marks = marks.filter { $0.value > start }
        return latest
    }

    func without(_ kind: RuntimeSession.Source) -> SeenSessions {
        var others = self
        others.marks = marks.filter { $0.key.kind != kind }
        return others
    }
}

/// What's kept of sessions, for a week. That's many, and they're looked up for every session whenever the rows are made.
extension Dictionary where Key == SeenSessions.Source {
    private static func keys(_ ids: Set<String>) -> [Key] { ids.flatMap { id in RuntimeSession.Source.allCases.map { Key(kind: $0, id: id) } } }

    /// Whichever source told of them.
    func found(_ ids: Set<String>) -> [Value] { Self.keys(ids).compactMap { self[$0] } }

    mutating func forget(_ ids: Set<String>) { for key in Self.keys(ids) { removeValue(forKey: key) } }
}

extension RuntimeSession {
    /// What it needs the user for, as told by each source that knows of it.
    func question(projects: ClaudeCloud.Waits) -> SeenSessions.Question {
        var question: SeenSessions.Question = [:]
        let waiting = local.flatMap { $0.status == .waiting ? $0 : nil }
        if let waiting { question[.init(kind: .local, id: waiting.id)] = waiting.since ?? .distantPast }
        if source == .claudeProjects {
            question[.init(kind: source, id: id)] = projects.since[id]
        } else if waiting == nil || since != waiting?.since {
            question[.init(kind: source, id: id)] = since ?? .distantPast      // not a date it took over from the tool
        }
        return question
    }
}
