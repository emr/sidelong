import Foundation

/// Kimi Code's limits, from the endpoint its `/usage` uses, with the login in ~/.kimi-code/credentials.
struct KimiLimits: LimitsClient {
    let tool = AITool.kimi
    var root = AgentFiles.folder("KIMI_CODE_HOME", ".kimi-code")
    private static let endpoint = URL(string: "https://api.kimi.com/coding/v1/usages")!

    func fetch() async throws -> LimitsReading {
        // Logins for other servers are in files of their own.
        guard let login = JSONFile.object(root.appendingPathComponent("credentials/kimi-code.json")), let token = login.string("access_token")
        else { throw LimitsError.notSignedIn }
        if let expires = login.date("expires_at"), expires < Date() { throw LimitsError.expiredBefore }
        return try parse(await PrivateRequest.get(Self.endpoint, headers: ["Authorization": "Bearer \(token)"]).limitsJSON())
    }

    func parse(_ json: JSONObject) throws -> LimitsReading {
        func limit(_ id: String, _ o: JSONObject?, _ length: TimeInterval?) -> UsageLimit? {
            guard let o, let limit = o.double("limit"), limit > 0 else { return nil }
            let used = o.double("used") ?? max(0, limit - (o.double("remaining") ?? limit))
            let resets = ["resetTime", "resetAt", "reset_time", "reset_at"].lazy.compactMap { o.date($0) }.first
            return UsageLimit(id: id, tool: tool, label: length.map(UsageLimit.label) ?? "Limit", usedPercent: used / limit * 100,
                              windowStart: length.flatMap { resets?.addingTimeInterval(-$0) }, resetsAt: resets)
        }
        let windows = json.objects("limits").enumerated().compactMap { i, l -> UsageLimit? in
            let window = l.object("window")
            let unit = window?.string("timeUnit")?.lowercased() ?? ""
            let seconds = [("minute", 60.0), ("hour", 3600), ("day", 86400), ("week", 604_800), ("month", 2_592_000)]
                .first { unit.contains($0.0) }?.1
            return limit("window\(i)", l.object("detail"), seconds.flatMap { s in window?.double("duration").map { $0 * s } })
        }
        let limits = windows + [limit("week", json.object("usage"), 7 * 86400)].compactMap { $0 }
        guard !limits.isEmpty else { throw LimitsError.badResponse }
        let level = json.object("user")?.object("membership")?.string("level")
        return LimitsReading(limits: limits, plan: planName(level?.replacingOccurrences(of: "LEVEL_", with: "")))
    }
}
