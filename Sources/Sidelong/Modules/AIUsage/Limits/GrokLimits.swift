import Foundation

/// Grok Build's credits, from the endpoint its CLI uses, with the login in ~/.grok/auth.json.
struct GrokLimits: LimitsClient {
    let tool = AITool.grok
    var root = AgentFiles.folder("GROK_HOME", ".grok")
    private static let endpoint = URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits")!

    func fetch() async throws -> LimitsReading {
        let logins = (JSONFile.object(root.appendingPathComponent("auth.json")) ?? [:]).compactMapValues { $0 as? JSONObject }
            .filter { $0.value.string("key") != nil }
        // The current kind of login first, then older ones.
        guard let scope = logins.keys.min(by: { a, b in
            let new = "https://auth.x.ai::"
            return a.hasPrefix(new) != b.hasPrefix(new) ? a.hasPrefix(new) : a < b
        }), let login = logins[scope], let token = login.string("key") else { throw LimitsError.notSignedIn }
        if let expires = login.date("expires_at"), expires < Date() { throw LimitsError.expiredBefore }
        return try parse(await PrivateRequest.get(Self.endpoint, headers: [
            "Authorization": "Bearer \(token)", "x-xai-token-auth": "xai-grok-cli",
        ]).limitsJSON())
    }

    func parse(_ json: JSONObject) throws -> LimitsReading {
        guard let config = json.object("config") else { throw LimitsError.badResponse }
        func value(_ key: String) -> Double? { config.object(key)?.double("val") }
        let onDemand = value("onDemandCap").flatMap { cap in cap > 0 ? value("onDemandUsed").map { $0 / cap * 100 } : nil }
        guard let percent = config.double("creditUsagePercent") ?? onDemand else { throw LimitsError.badResponse }
        let period = config.object("currentPeriod")
        let start = period?.date("start") ?? config.date("billingPeriodStart")
        let end = period?.date("end") ?? config.date("billingPeriodEnd")
        let label = start.flatMap { s in end.map { UsageLimit.label($0.timeIntervalSince(s)) } } ?? "Credits"
        return LimitsReading(limits: [UsageLimit(id: "credits", tool: tool, label: label, usedPercent: percent, windowStart: start, resetsAt: end)],
                             plan: planName(config.string("subscriptionTier") ?? json.string("subscriptionTier")))
    }
}
