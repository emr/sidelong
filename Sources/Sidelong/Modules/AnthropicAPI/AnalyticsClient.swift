import Foundation

/// The organization's Claude API usage and cost, from the Usage and Cost Analytics API (beta):
/// `GET /v1/organizations/analytics/usage` (tokens, requests) and `/analytics/cost` (USD).
/// Needs an Admin API key. Data lands within ~4 hours (up to 24), so recent days can be incomplete;
/// `data_refreshed_at` says where complete data ends. Buckets are UTC days.
/// Docs: https://platform.claude.com/docs/en/manage-claude/usage-cost-analytics-api
enum AnalyticsClient {
    private static let base = URL(string: "https://api.anthropic.com/v1/organizations/analytics/")!

    struct DayRow {
        let day: Date          // UTC midnight starting the bucket
        let model: String
        var usd = 0.0
        var listUSD = 0.0
        var tokens = 0
        var uncachedInput = 0
        var cacheWrite = 0
        var cacheRead = 0
        var output = 0
        var requests = 0
    }

    enum Failure: LocalizedError {
        case unauthorized, forbidden, notAvailable, rateLimited, http(Int, String?), badResponse
        var errorDescription: String? {
            switch self {
            case .unauthorized: "The Admin API key was rejected. Check it, or create a new one in the Claude Console."
            case .forbidden: "This key can't read usage. It needs to be an Admin API key (sk-ant-admin…)."
            case .notAvailable: "Usage analytics isn't available to this organization."
            case .rateLimited: "Rate limited by the usage API. Trying again later."
            case .http(let c, let m): "Usage API returned HTTP \(c)\(m.map { ": \($0)" } ?? "")."
            case .badResponse: "Unexpected response from the usage API."
            }
        }
    }

    /// Daily usage and cost by model for `[start, end)` (at most 31 days), plus where complete data ends.
    static func daily(key: String, start: Date, end: Date) async throws -> (rows: [DayRow], refreshedAt: Date?) {
        let common = [
            URLQueryItem(name: "starting_at", value: iso(start)),
            URLQueryItem(name: "ending_at", value: iso(end)),
            URLQueryItem(name: "time_bucket_width", value: "1d"),
            URLQueryItem(name: "group_by[]", value: "model"),
            URLQueryItem(name: "order_by", value: "time"),
            URLQueryItem(name: "order", value: "asc"),
            URLQueryItem(name: "limit", value: "1000"),
        ]
        async let usage = fetchAll("usage", common, key: key)
        async let cost = fetchAll("cost", common, key: key)
        let (u, c) = try await (usage, cost)

        struct K: Hashable { let day: Date; let model: String }
        var rows: [K: DayRow] = [:]
        func row(_ r: [String: Any]) -> K? {
            guard let day = date(r["starting_at"]) else { return nil }
            let model = (r["group"] as? [String: Any])?["model"] as? String ?? "other"
            let k = K(day: day, model: model)
            if rows[k] == nil { rows[k] = DayRow(day: day, model: model) }
            return k
        }
        for r in u.rows {
            guard let k = row(r), let us = r["usage"] as? [String: Any] else { continue }
            let cw = us["cache_creation"] as? [String: Any]
            rows[k]!.tokens += int(us["total_tokens"])
            rows[k]!.uncachedInput += int(us["uncached_input_tokens"])
            rows[k]!.cacheWrite += int(cw?["ephemeral_5m_input_tokens"]) + int(cw?["ephemeral_1h_input_tokens"])
            rows[k]!.cacheRead += int(us["cache_read_input_tokens"])
            rows[k]!.output += int(us["output_tokens"])
            rows[k]!.requests += int(us["requests"])
        }
        for r in c.rows {
            guard let k = row(r), let co = r["cost"] as? [String: Any] else { continue }
            // Decimal strings in cents: "41280.000000" is $412.80.
            rows[k]!.usd += (Double(co["amount"] as? String ?? "") ?? 0) / 100
            rows[k]!.listUSD += (Double(co["list_amount"] as? String ?? "") ?? 0) / 100
        }
        let refreshed = [u.refreshedAt, c.refreshedAt].compactMap { $0 }.min()
        return (rows.values.sorted { ($0.day, $0.model) < ($1.day, $1.model) }, refreshed)
    }

    /// All pages of one endpoint. A 410 means the cursor expired because the data refreshed: start over once.
    private static func fetchAll(_ endpoint: String, _ query: [URLQueryItem], key: String,
                                 restarted: Bool = false) async throws -> (rows: [[String: Any]], refreshedAt: Date?) {
        var rows: [[String: Any]] = []
        var refreshed: Date?
        var page: String?
        repeat {
            var comps = URLComponents(url: base.appendingPathComponent(endpoint), resolvingAgainstBaseURL: false)!
            comps.queryItems = query + (page.map { [URLQueryItem(name: "page", value: $0)] } ?? [])
            var req = URLRequest(url: comps.url!, timeoutInterval: 30)
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            req.setValue("analytics-usage-cost-2026-08-24", forHTTPHeaderField: "anthropic-beta")
            req.setValue("sidelong/1.0", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            switch code {
            case 200: break
            case 401: throw Failure.unauthorized
            case 403: throw Failure.forbidden
            case 404: throw Failure.notAvailable
            case 410 where !restarted: return try await fetchAll(endpoint, query, key: key, restarted: true)
            case 429: throw Failure.rateLimited
            default: throw Failure.http(code, (json?["error"] as? [String: Any])?["message"] as? String)
            }
            guard let json, let data = json["data"] as? [[String: Any]] else { throw Failure.badResponse }
            rows += data
            refreshed = date(json["data_refreshed_at"]) ?? refreshed
            page = (json["has_more"] as? Bool) == true ? json["next_page"] as? String : nil
        } while page != nil
        return (rows, refreshed)
    }

    private static func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }

    static func iso(_ d: Date) -> String { d.formatted(.iso8601) }

    private static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(s))
            ?? (try? Date.ISO8601FormatStyle().parse(s))
    }
}
