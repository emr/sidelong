import Foundation

/// The tokens that Multica's agents used on other computers and in other accounts, which its server counts. Of those on this account's
/// own daemon, only what's in no log that Sidelong reads.
struct MulticaAccount: UsageAccount {
    let id = "multica", name = "Multica", tool: AITool? = nil, isWhole = false
    var isOn: Bool { MulticaCLI.toolPath != nil }

    private struct Workspace: Decodable, Sendable { let id: String }
    struct Runtime: Decodable, Sendable {
        let id: String
        let status: String?, daemonId: String?, ownerId: String?, lastSeenAt: String?, provider: String?
    }
    /// A day's tokens of one model. The counts don't overlap.
    struct Row: Decodable, Sendable {
        let date: String, provider: String
        let model: String?
        let inputTokens: Int?, outputTokens: Int?, cacheReadTokens: Int?, cacheWriteTokens: Int?
    }

    func fetch(since start: Day, _: [String: AccountAnswer.Counter], now: Date) async throws -> AccountAnswer {
        let here = MulticaCLI.localDaemonId, user = MulticaCLI.userId
        // One more, because Multica's day may be the next one already.
        let days = String(Day(of: now, in: .current).number - start.number + 2)
        var runtimes: [Runtime] = [], workspaceOf: [String: String] = [:]
        for workspace in try await MulticaCLI.list(["workspace", "list"]) as [Workspace] {
            let all: [Runtime] = try await MulticaCLI.list(["runtime", "list"], workspace: workspace.id)
            runtimes += all
            for r in all { workspaceOf[r.id] = workspace.id }
        }
        guard let counted = Self.elsewhere(runtimes, here: here, user: user, since: start) else { throw LimitsError.badResponse }
        let rows = try await withThrowingTaskGroup(of: [Row].self) { group in
            for r in counted {
                let workspace = workspaceOf[r.id]
                group.addTask { try await MulticaCLI.list(["runtime", "usage", r.id, "--days", days], workspace: workspace) }
            }
            return try await group.reduce(into: [Row]()) { $0 += $1 }
        }
        return AccountAnswer(days: try Self.usage(rows))
    }

    /// The user's own runtimes that were there since `start` and whose work isn't in the logs here. A workspace also has those of
    /// others, who pay for them. Who the user is, the daemon here tells too; nil when nobody does.
    static func elsewhere(_ all: [Runtime], here: String?, user: String?, since start: Day) -> [Runtime]? {
        guard let own = all.first(where: { $0.daemonId != nil && $0.daemonId == here })?.ownerId ?? user else { return all.isEmpty ? [] : nil }
        let logged = Set(UsageLogs.all.map { $0.tool.id })
        return all.filter { r in
            let isHere = r.daemonId != nil && r.daemonId == here
            guard r.ownerId == own, !isHere || r.provider.map({ !logged.contains(tool($0).id) }) ?? false else { return false }
            return r.status == "online" || Timestamp.parse(r.lastSeenAt).map { Day(of: $0, in: .gmt) >= start - 1 } ?? true
        }
    }

    static func usage(_ rows: [Row]) throws -> [DayUsage] {
        DayUsage.summed(try rows.map { r in
            // Without a day it can't be counted, and too little without a word would be worse than an error.
            guard let day = Day(r.date) else { throw LimitsError.badResponse }
            let tokens = [r.inputTokens, r.outputTokens, r.cacheReadTokens, r.cacheWriteTokens].reduce(0) { $0 + min(max($1 ?? 0, 0), 1 << 50) }
            return DayUsage(day: day, tool: tool(r.provider), model: r.model.flatMap { $0.isEmpty ? nil : $0 }, project: "Multica", tokens: tokens)
        })
    }

    /// Multica calls them "claude", "codex" or "opencode". One that Sidelong doesn't know counts too.
    static func tool(_ provider: String) -> AITool {
        let name = provider.lowercased()
        return AITool.all.first { $0.id == name || $0.shortName.lowercased() == name }
            ?? AITool(id: "multica-" + name.filter { $0.isLetter || $0.isNumber }, name: name.prefix(1).uppercased() + name.dropFirst())
    }
}
