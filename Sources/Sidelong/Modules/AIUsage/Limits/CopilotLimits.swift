import Foundation

/// GitHub Copilot's monthly limits (requests or credits, depending on the plan), from the endpoint its editor extensions use, with the login they share in
/// ~/.config/github-copilot. The Copilot CLI alone keeps its login in the Keychain, which isn't read.
struct CopilotLimits: LimitsClient {
    let tool = AITool.copilot
    var root = AgentFiles.folder("XDG_CONFIG_HOME", ".config").appendingPathComponent("github-copilot")
    private static let endpoint = URL(string: "https://api.github.com/copilot_internal/user")!

    func fetch() async throws -> LimitsReading {
        guard let token = token() else { throw LimitsError.notSignedIn }
        return try parse(await PrivateRequest.get(Self.endpoint, headers: ["Authorization": "token \(token)"]).limitsJSON())
    }

    /// Only logins of github.com: a company's own server must not leak its token there.
    func token() -> String? {
        for file in ["apps.json", "hosts.json"] {
            let logins = JSONFile.object(root.appendingPathComponent(file)) ?? [:]
            for key in logins.keys.sorted() where key == "github.com" || key.hasPrefix("github.com:") {
                if let token = logins.object(key)?.string("oauth_token") { return token }
            }
        }
        return nil
    }

    func parse(_ json: JSONObject) throws -> LimitsReading {
        guard let quotas = json.object("quota_snapshots") else { throw LimitsError.badResponse }
        let resets = Self.resetDate(json)
        let limits = [("premium_interactions", "Premium"), ("chat", "Chat"), ("completions", "Completions")].compactMap { key, label -> UsageLimit? in
            guard let q = quotas.object(key), q.bool("unlimited") != true, let left = q.double("percent_remaining"),
                  let entitlement = q.double("entitlement"), entitlement > 0 else { return nil }
            return UsageLimit(id: key, tool: tool, label: label, usedPercent: 100 - left, used: entitlement * (1 - left / 100),
                              limit: entitlement,
                              windowStart: resets.flatMap { Self.utc.date(byAdding: .month, value: -1, to: $0) }, resetsAt: resets)
        }
        return LimitsReading(limits: limits, plan: planName(json.string("copilot_plan")))
    }

    private static func resetDate(_ json: JSONObject) -> Date? {
        json.date("quota_reset_date_utc") ?? json.string("quota_reset_date").flatMap { Timestamp.parse($0 + "T00:00:00Z") ?? Timestamp.parse($0) }
    }

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
}
