import Foundation

/// All tokens that Codex used with the ChatGPT account, on every computer and in the cloud, by day. From the endpoint of Codex's own
/// profile page, which tells neither models nor projects.
struct CodexAccount: UsageAccount {
    let id = "codex", name = "Codex", tool: AITool? = .codex, isWhole = true
    private static let endpoint = URL(string: "https://chatgpt.com/backend-api/wham/profiles/me")!

    func fetch(since start: Day, _: [String: AccountAnswer.Counter], now: Date) async throws -> AccountAnswer {
        AccountAnswer(days: try parse(await PrivateRequest.get(Self.endpoint, headers: CodexLimits().headers()).limitsJSON(), since: start))
    }

    func parse(_ json: JSONObject, since start: Day) throws -> [DayUsage] {
        guard let stats = json.object("stats"), stats["daily_usage_buckets"] is [Any] else { throw LimitsError.badResponse }
        return DayUsage.summed(try stats.objects("daily_usage_buckets").compactMap { bucket in
            guard let day = Day(bucket.string("start_date")) else { throw LimitsError.badResponse }
            return day < start ? nil : DayUsage(day: day, tool: .codex, tokens: bucket.count("tokens"))
        })
    }
}
