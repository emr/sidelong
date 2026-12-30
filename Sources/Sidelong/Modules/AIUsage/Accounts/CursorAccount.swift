import Foundation

/// All tokens that Cursor used with its account, on every computer and in the cloud. From the endpoints of its website's list of
/// requests, with the login that `CursorLimits` uses. Cursor logs no tokens on the Mac.
struct CursorAccount: UsageAccount {
    let id = "cursor", name = "Cursor", tool: AITool? = .cursor, isWhole = true

    /// Sends the service an address, and a body where it wants one.
    typealias Ask = (URL, JSONObject?) async throws -> PrivateRequest.Response

    private static let requests = URL(string: "https://cursor.com/api/dashboard/get-filtered-usage-events")!
    private static let billed = "https://cursor.com/api/dashboard/v2/query-billing-items"
    /// The old list has at most 100 requests on a page, so this is enough for 600 a day in the month that's read first.
    private static let maxPages = 200

    func fetch(since start: Day, _: [String: AccountAnswer.Counter], now: Date) async throws -> AccountAnswer {
        // It only answers what seems to come from its website.
        let headers = ["Cookie": try await CursorLimits().login(), "Origin": "https://cursor.com"]
        return try await read(since: start.start(in: .current), now: now, in: .current) { url, body in
            if let body { return try await PrivateRequest.post(url, headers: headers, json: body) }
            return try await PrivateRequest.get(url, headers: headers)
        }
    }

    /// Cursor moved some accounts to a new billing. Its list then has all of their requests, also those from before, and the old list no
    /// longer gets any.
    func read(since start: Date, now: Date, in zone: TimeZone, _ ask: Ask) async throws -> AccountAnswer {
        let billed = try await billed(since: start, now: now, in: zone, ask)
        return AccountAnswer(days: DayUsage.summed(billed.isEmpty ? try await requests(since: start, now: now, in: zone, ask) : billed))
    }

    // MARK: The new list

    /// Empty for an account without the new billing.
    private func billed(since start: Date, now: Date, in zone: TimeZone, _ ask: Ask) async throws -> [DayUsage] {
        var usage: [DayUsage] = [], seen: Set<String> = [], from = start, next: String?
        for _ in 1...Self.maxPages {
            // It answers for at most 31 days at once.
            let to = min(from.addingTimeInterval(30 * 86400), now)
            var url = URLComponents(string: Self.billed)!
            url.queryItems = [("scope", "user"), ("product", "cursor"), ("startTime", Self.text(from)), ("endTime", Self.text(to)), ("pageSize", "500")]
                .map { URLQueryItem(name: $0, value: $1) } + (next.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [])
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")       // else it's read as a space
            let answer = try await ask(url.url!, nil)
            // Without the new billing there's no such list. A login that's over is told only here: the old one answers with the page for
            // signing in.
            if from == start, next == nil, (400..<500).contains(answer.status), ![401, 429].contains(answer.status) { return [] }
            let json = try answer.limitsJSON()
            guard json["data"] is [Any] else { throw LimitsError.badResponse }
            // One at the end of a month can be in the next one too.
            usage += json.objects("data").filter { $0.string("billingItemId").map { seen.insert($0).inserted } ?? true }.compactMap { Self.usage($0, in: zone) }
            let pages = json.object("pagination")
            if pages?.bool("hasMore") == true {
                next = pages?.string("nextCursor")
                guard next != nil else { throw LimitsError.badResponse }        // some are missing
                continue
            }
            next = nil
            if to >= now { return usage }
            from = to
        }
        throw LimitsError.badResponse
    }

    /// Nil for one that isn't about tokens, such as the plan's price.
    private static func usage(_ item: JSONObject, in zone: TimeZone) -> DayUsage? {
        guard item.string("product") ?? "cursor" == "cursor", let time = item.date("eventTime"), let tokens = item.object("usage") else { return nil }
        return DayUsage(day: Day(of: time, in: zone), tool: .cursor, model: item.object("displayExtras")?.string("model"),
                        tokens: ["prompt", "completion", "cached-prompt", "cache-write"].reduce(0) { $0 + tokens.count("\($1)-text-tokens") })
    }

    private static func text(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    // MARK: The old list

    private func requests(since start: Date, now: Date, in zone: TimeZone, _ ask: Ask) async throws -> [DayUsage] {
        func time(_ date: Date) -> String { String(Int(date.timeIntervalSince1970 * 1000)) }
        var usage: [DayUsage] = [], count = 0, total: Int?
        for page in 1...Self.maxPages {
            let part = try parse(await ask(Self.requests, ["startDate": time(start), "endDate": time(now), "page": page, "pageSize": 100]).limitsJSON(), in: zone)
            usage += part.usage
            count += part.count
            total = part.total ?? total
            if count >= total ?? (part.count == 0 ? 0 : .max) { return usage }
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
