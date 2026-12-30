import Foundation

/// All tokens that Cursor used with its account, on every computer and in the cloud. From the endpoint of its website's list of
/// requests, with the login that `CursorLimits` uses. Cursor logs no tokens on the Mac.
struct CursorAccount: UsageAccount {
    let id = "cursor", name = "Cursor", tool: AITool? = .cursor, isWhole = true
    private static let endpoint = URL(string: "https://cursor.com/api/dashboard/get-filtered-usage-events")!
    /// The service sends at most 100 requests at once, so this is enough for 600 a day in the month that's read first.
    private static let maxPages = 200

    func fetch(since start: Day, _: [String: AccountAnswer.Counter], now: Date) async throws -> AccountAnswer {
        // It only answers what seems to come from its website.
        let headers = ["Cookie": try await CursorLimits().login(), "Origin": "https://cursor.com"]
        func time(_ date: Date) -> String { String(Int(date.timeIntervalSince1970 * 1000)) }
        var usage: [DayUsage] = [], count = 0, total: Int?
        for page in 1...Self.maxPages {
            let body: JSONObject = ["startDate": time(start.start(in: .current)), "endDate": time(now), "page": page, "pageSize": 100]
            let part = try parse(await PrivateRequest.post(Self.endpoint, headers: headers, json: body).limitsJSON(), in: .current)
            usage += part.usage
            count += part.count
            total = part.total ?? total
            if count >= total ?? (part.count == 0 ? 0 : .max) { return AccountAnswer(days: DayUsage.summed(usage)) }
            if part.count == 0 { break }        // some are missing
        }
        throw LimitsError.badResponse
    }

    /// One page: its tokens, how many requests are on it and how many there are in all, if that's told.
    func parse(_ json: JSONObject, in zone: TimeZone) throws -> (usage: [DayUsage], count: Int, total: Int?) {
        // Without any requests, the answer is empty.
        guard json.isEmpty || json["usageEventsDisplay"] is [Any] || json.double("totalUsageEventsCount") == 0 else { throw LimitsError.badResponse }
        let requests = json.objects("usageEventsDisplay")
        let usage = requests.compactMap { r -> DayUsage? in
            // Some are billed by request, and tell no tokens.
            guard let time = r.date("timestamp"), let tokens = r.object("tokenUsage") else { return nil }
            return DayUsage(day: Day(of: time, in: zone), tool: .cursor, model: r.string("model"),
                            tokens: ["inputTokens", "outputTokens", "cacheReadTokens", "cacheWriteTokens"].reduce(0) { $0 + tokens.count($1) })
        }
        return (usage, requests.count, json.double("totalUsageEventsCount").map { Int(min(max($0, 0), 1e9)) })
    }
}
