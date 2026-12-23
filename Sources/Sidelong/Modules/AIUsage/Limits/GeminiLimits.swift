import Foundation

/// Gemini CLI's daily limits per model, from the endpoint its `/stats` uses, with the Google login in ~/.gemini. That
/// login lasts an hour, so the limits are only read while the tool is in use.
struct GeminiLimits: LimitsClient {
    let tool = AITool.gemini
    var root = AgentFiles.home.appendingPathComponent(".gemini")
    private static let endpoint = "https://cloudcode-pa.googleapis.com/v1internal:"

    func fetch() async throws -> LimitsReading {
        guard let login = JSONFile.object(root.appendingPathComponent("oauth_creds.json")), let token = login.string("access_token")
        else { throw LimitsError.notSignedIn }
        if let expires = login.date("expiry_date"), expires < Date() { throw LimitsError.expiredBefore }
        let headers = ["Authorization": "Bearer \(token)"]
        let account = try await PrivateRequest.post(URL(string: Self.endpoint + "loadCodeAssist")!, headers: headers,
                                                    json: ["metadata": ["ideType": "GEMINI_CLI", "pluginType": "GEMINI"]]).limitsJSON()
        let project = account.string("cloudaicompanionProject").map { ["project": $0] } ?? [:]
        let quota = try await PrivateRequest.post(URL(string: Self.endpoint + "retrieveUserQuota")!, headers: headers, json: project).limitsJSON()
        let tier = account.object("paidTier") ?? account.object("currentTier")
        return LimitsReading(limits: parse(quota), plan: tier?.string("name"))
    }

    func parse(_ json: JSONObject) -> [UsageLimit] {
        // Models that share a limit report the same numbers: show each limit once, under its first model.
        var seen = Set<String>()
        return json.objects("buckets").sorted { ($0.string("modelId") ?? "") < ($1.string("modelId") ?? "") }.compactMap { b in
            guard let model = b.string("modelId"), let left = b.double("remainingFraction") else { return nil }
            let resets = b.date("resetTime")
            guard seen.insert("\(left) \(resets?.timeIntervalSince1970 ?? 0)").inserted else { return nil }
            return UsageLimit(id: model, tool: tool, label: ModelName.display(model).replacingOccurrences(of: "Gemini ", with: ""),
                              usedPercent: (1 - left) * 100, windowStart: resets?.addingTimeInterval(-86400), resetsAt: resets)
        }
    }
}
