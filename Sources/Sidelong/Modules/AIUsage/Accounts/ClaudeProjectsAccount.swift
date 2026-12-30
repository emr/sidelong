import Foundation

/// The tokens of the user's Claude Projects, whose threads run in Claude's cloud. The service tells how much each project has used so
/// far, not when and with which models, so a day's usage is what came on top between two readings. Of its answers, only numbers, times
/// and the projects' names are kept. What a thread has done on this Mac, through Remote Control, the service doesn't count, as far as
/// seen: that's in the logs here. Whether it counts a thread that as a whole runs on a Mac isn't known.
struct ClaudeProjectsAccount: UsageAccount {
    let id = "claude-projects", name = "Claude Projects", tool: AITool? = .claudeCode, isWhole = false
    var isOn: Bool { ClaudeProjectsService.isOn }
    var service = ClaudeProjectsService()

    typealias Project = ClaudeProjectsService.Project
    typealias Failure = ClaudeProjectsService.Failure

    /// Tokens used at some time between two.
    struct Span: Equatable { let tokens: Int, from: Date, to: Date }

    private static let maxProjects = 50
    /// A thread can work without the project's own date telling so, but hardly for longer than this.
    private static let quiet: TimeInterval = 24 * 3600

    func fetch(since _: Day, _ counters: [String: AccountAnswer.Counter], now: Date) async throws -> AccountAnswer {
        let headers: [String: String], projects: [Project]
        do {
            headers = try service.headers(now: now)
            projects = try await service.projects(headers)
        } catch let failure as Failure { throw Self.error(failure) }

        var days: [DayUsage] = [], new = counters, failure: Error?
        reading: for p in projects.prefix(Self.maxProjects) {
            let before = counters[p.id], last = p.lastActivity ?? now
            guard before.map({ last > $0.at - Self.quiet }) ?? (Day(of: last, in: .current) >= UsageAccountStore.first(now)) else { continue }
            do {
                let usage = try await service.get("/usage", of: p, headers)
                guard let total = usage.object("totals"), total["total_tokens"] != nil else { throw Failure.badResponse }
                let tokens = total.count("total_tokens"), spans: [Span]
                if let before {
                    // It's less after a thread was deleted.
                    spans = [Span(tokens: max(tokens - before.tokens, 0), from: before.at, to: last > before.at ? last : now)]
                } else {
                    spans = Self.history(tokens, usage, threads: try await service.get("/threads", of: p, headers), until: last)
                }
                days += spans.flatMap { Self.days($0, in: .current) }.map { DayUsage(day: $0.day, tool: .claudeCode, project: p.name, tokens: $0.tokens) }
                new[p.id] = .init(tokens: tokens, at: now)
            } catch let f as Failure {
                failure = Self.error(f)
                switch f {
                case .http, .refused, .badResponse: continue      // the others may still answer
                default: break reading
                }
            } catch {
                failure = error
                break reading
            }
        }
        if let failure, new == counters { throw failure }
        return AccountAnswer(days: DayUsage.summed(days), counters: new, failure: failure)
    }

    /// When a project's tokens were used that were there before the first reading. The service tells how many went to its largest
    /// threads, so those are spread evenly from the thread's beginning to its last message. The other threads share the rest.
    static func history(_ total: Int, _ usage: JSONObject, threads: JSONObject, until last: Date) -> [Span] {
        var times: [String: (from: Date, to: Date)] = [:]
        for t in threads.objects("sections").flatMap({ $0.objects("data") }) {
            guard let id = t.string("id"), let from = t.date("created_at") else { continue }
            times[id] = (from, t.date("last_reply_at") ?? from)
        }
        let whole = (from: times.values.map(\.from).min() ?? last, to: last)
        var rest = total, spans: [Span] = [], known: Set<String> = []
        func add(_ tokens: Int, _ time: (from: Date, to: Date)) {
            guard tokens > 0 else { return }
            rest -= tokens
            spans.append(Span(tokens: tokens, from: time.from, to: time.to))
        }
        for s in usage.object("breakdown")?.objects("sessions") ?? [] {
            let thread = s.bool("is_channel_session") == true ? nil : s.string("thread_root_id")
            if let thread { known.insert(thread) }
            add(min(s.object("usage")?.count("total_tokens") ?? 0, rest), thread.flatMap { times[$0] } ?? whole)
        }
        let others = times.filter { !known.contains($0.key) }.sorted { $0.key < $1.key }, share = others.isEmpty ? 0 : rest / others.count
        for (_, time) in others { add(share, time) }
        add(rest, whole)
        return spans
    }

    /// The days of a span, each with a share as large as its part of the time.
    static func days(_ span: Span, in calendar: Calendar) -> [(day: Day, tokens: Int)] {
        // Nothing is counted from longer ago than a month, so a date that's absurdly old needs no days of its own.
        let start = max(span.from, span.to.addingTimeInterval(-400 * 86400)), length = span.to.timeIntervalSince(start)
        let last = Day(of: span.to, in: calendar.timeZone)
        var days: [(day: Day, tokens: Int)] = [], rest = span.tokens, day = length > 0 ? Day(of: start, in: calendar.timeZone) : last
        while day < last {
            let part = (day + 1).start(in: calendar).timeIntervalSince(max(start, day.start(in: calendar)))
            let tokens = Int(Double(span.tokens) * part / length)
            days.append((day, tokens))
            rest -= tokens
            day = day + 1
        }
        return days + [(last, rest)]
    }

    private static func error(_ failure: Failure) -> LimitsError {
        switch failure {
        case .notSignedIn: .notSignedIn
        case .expiredBefore: .expiredBefore
        case .expired: .expired
        case .refused: .http(403)
        case .rateLimited(let retryAfter): .rateLimited(retryAfter: retryAfter)
        case .http(let code): .http(code)
        case .badResponse, .noAnswer: .badResponse
        }
    }
}
