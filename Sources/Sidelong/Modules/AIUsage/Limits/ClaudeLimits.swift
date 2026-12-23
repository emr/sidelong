import Foundation

/// Claude plan limits, from the endpoint Claude Code's `/usage` uses, with Claude Code's OAuth token from the Keychain.
struct ClaudeLimits: LimitsClient {
    let tool = AITool.claudeCode
    private static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    func fetch() async throws -> LimitsReading {
        let (token, plan) = try await Task.detached { try Self.readLogin() }.value
        let json = try await PrivateRequest.get(Self.endpoint, headers: [
            "Authorization": "Bearer \(token)", "anthropic-beta": "oauth-2025-04-20",
        ]).limitsJSON()
        return LimitsReading(limits: parse(json), plan: planName(plan))
    }

    private static func readLogin() throws -> (token: String, plan: String?) {
        guard let text = Keychain.read(service: "Claude Code-credentials"),
              let oauth = JSONFile.object(text)?.object("claudeAiOauth"), let token = oauth.string("accessToken")
        else { throw LimitsError.notSignedIn }
        if let expires = oauth.date("expiresAt"), expires < Date() { throw LimitsError.expiredBefore }
        return (token, oauth.string("subscriptionType"))
    }

    func parse(_ json: JSONObject) -> [UsageLimit] {
        func limit(_ kind: String, _ model: String?, _ percent: Double, _ severity: String?, _ resetsAt: Date?) -> UsageLimit {
            let length: TimeInterval? = kind == "session" ? 5 * 3600 : kind.hasPrefix("weekly") ? 7 * 86400 : nil
            return UsageLimit(id: kind + (model.map { ":\($0)" } ?? ""), tool: tool,
                              label: model ?? length.map(UsageLimit.label) ?? kind.capitalized,
                              usedPercent: percent, windowStart: length.flatMap { resetsAt?.addingTimeInterval(-$0) },
                              resetsAt: resetsAt, severity: severity.flatMap(UsageLimit.Severity.init))
        }
        let limits = json.objects("limits").compactMap { l -> UsageLimit? in
            guard let kind = l.string("kind"), let percent = l.double("percent") else { return nil }
            return limit(kind, l.object("scope")?.object("model")?.string("display_name"), percent, l.string("severity"),
                         l.date("resets_at"))
        }
        if !limits.isEmpty { return limits }
        // Older response shape.
        return [("five_hour", "session", nil), ("seven_day", "weekly_all", nil), ("seven_day_opus", "weekly_opus", "Opus"),
                ("seven_day_sonnet", "weekly_sonnet", "Sonnet")].compactMap { key, kind, model in
            guard let o = json.object(key), let percent = o.double("utilization") else { return nil }
            return limit(kind, model, percent, nil, o.date("resets_at"))
        }
    }
}
