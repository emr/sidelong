import Foundation

/// A Claude Console organization's usage and cost, from the Usage and Cost Analytics API (beta):
/// `GET /v1/organizations/analytics/usage` (tokens, requests) and `/analytics/cost` (USD).
/// Data lands within ~4 hours (up to 24), so recent days can be incomplete; `data_refreshed_at` says where complete data
/// ends. Docs: https://platform.claude.com/docs/en/manage-claude/usage-cost-analytics-api
struct AnthropicCost: CostService {
    let id = "anthropic", name = "Anthropic", keyName = "Admin API key", keyPrefix = "sk-ant-admin", host = "api.anthropic.com"
    let keyPage = URL(string: "https://platform.claude.com/settings/admin-keys")!
    let usagePage = URL(string: "https://platform.claude.com/usage")!

    func daily(key: String, start: Date, end: Date) async throws -> (rows: [CostRow], refreshedAt: Date?) {
        let common = [
            URLQueryItem(name: "starting_at", value: start.formatted(.iso8601)),
            URLQueryItem(name: "ending_at", value: end.formatted(.iso8601)),
            URLQueryItem(name: "time_bucket_width", value: "1d"),
            URLQueryItem(name: "group_by[]", value: "model"),
            URLQueryItem(name: "order_by", value: "time"),
            URLQueryItem(name: "order", value: "asc"),
            URLQueryItem(name: "limit", value: "1000"),
        ]
        async let usage = fetchAll("usage", common, key: key)
        async let cost = fetchAll("cost", common, key: key)
        let (u, c) = try await (usage, cost)
        return (Self.rows(usage: u.rows, cost: c.rows), [u.refreshedAt, c.refreshedAt].compactMap { $0 }.min())
    }

    static func rows(usage: [JSONObject], cost: [JSONObject]) -> [CostRow] {
        var rows = CostRows()
        for r in usage {
            guard let day = r.date("starting_at"), let u = r.object("usage") else { continue }
            rows.update(day, r.object("group")?.string("model")) {
                $0.tokens += u.count("total_tokens")
                $0.cacheRead += u.count("cache_read_input_tokens")
                $0.output += u.count("output_tokens")
                $0.requests += u.count("requests")
            }
        }
        for r in cost {
            guard let day = r.date("starting_at"), let amount = r.object("cost")?.double("amount") else { continue }
            // Decimal strings in cents: "41280.000000" is $412.80.
            rows.update(day, r.object("group")?.string("model")) { $0.usd += amount / 100 }
        }
        return rows.sorted
    }

    /// All pages of one endpoint. A 410 means the cursor expired because the data refreshed: start over once.
    private func fetchAll(_ endpoint: String, _ query: [URLQueryItem], key: String,
                          restarted: Bool = false) async throws -> (rows: [JSONObject], refreshedAt: Date?) {
        var rows: [JSONObject] = []
        var refreshed: Date?
        var page: String?
        repeat {
            var url = URLComponents(string: "https://\(host)/v1/organizations/analytics/\(endpoint)")!
            url.queryItems = query + (page.map { [URLQueryItem(name: "page", value: $0)] } ?? [])
            let response = try await PrivateRequest.get(url.url!, headers: [
                "x-api-key": key, "anthropic-version": "2026-10-21", "anthropic-beta": "analytics-usage-cost-2026-08-24",
            ])
            if response.status == 410, !restarted { return try await fetchAll(endpoint, query, key: key, restarted: true) }
            let json = try response.costJSON()
            guard json["data"] is [Any] else { throw CostError.badResponse }
            rows += json.objects("data")
            refreshed = json.date("data_refreshed_at") ?? refreshed
            page = json.bool("has_more") == true ? json.string("next_page") : nil
        } while page != nil
        return (rows, refreshed)
    }
}
