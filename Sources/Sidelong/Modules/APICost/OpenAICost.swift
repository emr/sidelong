import Foundation

/// An OpenAI API organization's usage and cost, from `GET /v1/organization/usage/completions` and `/organization/costs`.
/// Docs: https://developers.openai.com/api/reference/resources/organization/subresources/usage
struct OpenAICost: CostService {
    let id = "openai", name = "OpenAI", keyName = "Admin API key", keyPrefix = "sk-admin", host = "api.openai.com"
    let keyPage = URL(string: "https://platform.openai.com/settings/organization/admin-keys")!
    let usagePage = URL(string: "https://platform.openai.com/usage")!

    func daily(key: String, start: Date, end: Date) async throws -> (rows: [CostRow], refreshedAt: Date?) {
        async let usage = fetchAll("usage/completions", groupBy: "model", start, end, key: key)
        async let cost = fetchAll("costs", groupBy: "line_item", start, end, key: key)
        return try await (Self.rows(usage: usage, cost: cost), nil)
    }

    static func rows(usage: [JSONObject], cost: [JSONObject]) -> [CostRow] {
        var rows = CostRows()
        for bucket in usage {
            guard let day = bucket.date("start_time") else { continue }
            for r in bucket.objects("results") {
                rows.update(day, r.string("model")) {
                    $0.tokens += r.count("input_tokens") + r.count("output_tokens")
                    $0.cacheRead += r.count("input_cached_tokens")
                    $0.output += r.count("output_tokens")
                    $0.requests += r.count("num_model_requests")
                }
            }
        }
        for bucket in cost {
            guard let day = bucket.date("start_time") else { continue }
            for r in bucket.objects("results") {
                guard let amount = r.object("amount")?.double("value") else { continue }
                // Line items read "<model>, input_tokens"; others name a service, such as web search.
                let model = r.string("model") ?? r.string("line_item")?.components(separatedBy: ", ").first
                rows.update(day, model) { $0.usd += amount }
            }
        }
        return rows.sorted
    }

    private func fetchAll(_ endpoint: String, groupBy: String, _ start: Date, _ end: Date, key: String) async throws -> [JSONObject] {
        var buckets: [JSONObject] = []
        var page: String?
        repeat {
            var url = URLComponents(string: "https://\(host)/v1/organization/\(endpoint)")!
            url.queryItems = [
                URLQueryItem(name: "start_time", value: "\(Int(start.timeIntervalSince1970))"),
                URLQueryItem(name: "end_time", value: "\(Int(end.timeIntervalSince1970))"),
                URLQueryItem(name: "bucket_width", value: "1d"),
                URLQueryItem(name: "group_by[]", value: groupBy),
                URLQueryItem(name: "limit", value: "31"),
            ] + (page.map { [URLQueryItem(name: "page", value: $0)] } ?? [])
            let json = try await PrivateRequest.get(url.url!, headers: ["Authorization": "Bearer \(key)"]).costJSON()
            guard json["data"] is [Any] else { throw CostError.badResponse }
            buckets += json.objects("data")
            page = json.bool("has_more") == true ? json.string("next_page") : nil
        } while page != nil
        return buckets
    }
}
