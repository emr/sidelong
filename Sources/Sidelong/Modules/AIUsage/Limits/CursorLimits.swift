import Foundation

/// Cursor's monthly usage, from the endpoint its website's dashboard uses, with the login the Cursor app keeps in its
/// state database. Versions that encrypt that login are left alone: unlocking it would need another app's Keychain item.
struct CursorLimits: LimitsClient {
    let tool = AITool.cursor
    var database = CursorTranscripts().database
    private static let endpoint = URL(string: "https://cursor.com/api/usage-summary")!

    func fetch() async throws -> LimitsReading {
        try parse(await PrivateRequest.get(Self.endpoint, headers: ["Cookie": try await login()]).limitsJSON())
    }

    /// The website's session cookie, for its service only.
    func login() async throws -> String {
        let token = await Task.detached {
            SQLiteFile(database)?.query("SELECT value FROM ItemTable WHERE key = 'cursorAuth/accessToken'")?.first?.string("value")
        }.value
        guard let token, let cookie = try Self.cookie(token) else { throw LimitsError.notSignedIn }
        return cookie
    }

    /// It's made of the user id inside the token, then the token. Nil when it isn't a readable token.
    static func cookie(_ token: String, now: Date = Date()) throws -> String? {
        let parts = token.split(separator: ".")
        guard parts.count == 3, token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let claims: JSONObject = Data(base64Encoded: payload).flatMap(JSONFile.object),
              let user = claims.string("sub")?.split(separator: "|").last,
              user.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else { return nil }
        if let expires = claims.date("exp"), expires < now { throw LimitsError.expiredBefore }
        return "WorkosCursorSessionToken=\(user)%3A%3A\(token)"
    }

    func parse(_ json: JSONObject) throws -> LimitsReading {
        let start = json.date("billingCycleStart"), end = json.date("billingCycleEnd")
        func limit(_ id: String, _ label: String, _ percent: Double?) -> UsageLimit? {
            percent.map { UsageLimit(id: id, tool: tool, label: label, usedPercent: $0, windowStart: start, resetsAt: end) }
        }
        func ratio(_ o: JSONObject?) -> Double? {
            guard let o, o.bool("enabled") != false, let used = o.double("used"), let limit = o.double("limit"), limit > 0 else { return nil }
            return used / limit * 100
        }
        let user = json.object("individualUsage"), team = json.object("teamUsage")
        let plan = user?.object("plan")
        let auto = plan?.double("autoPercentUsed"), api = plan?.double("apiPercentUsed")
        let month = plan?.double("totalPercentUsed") ?? [auto, api].compactMap { $0 }.max() ?? ratio(plan)
            ?? ratio(user?.object("overall")) ?? ratio(team?.object("pooled"))
        let limits = [
            limit("month", "Month", month), limit("auto", "Auto", auto), limit("api", "API", api),
            limit("onDemand", "On-demand", ratio(user?.object("onDemand")) ?? ratio(team?.object("onDemand"))),
        ].compactMap { $0 }
        guard !limits.isEmpty else { throw LimitsError.badResponse }
        return LimitsReading(limits: limits, plan: planName(json.string("membershipType")))
    }
}
