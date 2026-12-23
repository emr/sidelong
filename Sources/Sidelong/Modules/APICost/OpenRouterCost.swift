import Foundation

/// An OpenRouter account's usage and cost, from `GET /api/v1/activity`: the last 30 complete UTC days, so today is missing.
/// Docs: https://openrouter.ai/docs/api/api-reference/analytics/get-user-activity
struct OpenRouterCost: CostService {
    let id = "openrouter", name = "OpenRouter", keyName = "management key", keyPrefix = "sk-or-", host = "openrouter.ai"
    let keyPage = URL(string: "https://openrouter.ai/settings/management-keys")!
    let usagePage = URL(string: "https://openrouter.ai/activity")!

    func daily(key: String, start: Date, end: Date) async throws -> (rows: [CostRow], refreshedAt: Date?) {
        let json = try await PrivateRequest.get(URL(string: "https://\(host)/api/v1/activity")!, headers: ["Authorization": "Bearer \(key)"]).costJSON()
        guard json["data"] is [Any] else { throw CostError.badResponse }
        return (Self.rows(json.objects("data")).filter { $0.day >= start && $0.day < end }, nil)
    }

    static func rows(_ activity: [JSONObject]) -> [CostRow] {
        var rows = CostRows()
        for r in activity {
            guard let day = r.string("date").flatMap({ Timestamp.parse(String($0.prefix(10)) + "T00:00:00Z") }) else { continue }
            rows.update(day, r.string("model")) {
                $0.usd += r.double("usage") ?? 0
                $0.tokens += r.count("prompt_tokens") + r.count("completion_tokens")
                $0.cacheRead += r.count("cached_tokens")
                $0.output += r.count("completion_tokens")
                $0.requests += r.count("requests")
            }
        }
        return rows.sorted
    }
}
