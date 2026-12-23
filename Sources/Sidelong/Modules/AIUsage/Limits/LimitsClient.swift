import Foundation

/// Reads the limits of the plan a tool is signed in to, with the login the tool itself keeps on this Mac.
///
/// The rules for that login: read it, send it only to the service it belongs to (`PrivateRequest`), and never refresh,
/// change or log it. Refreshing would sign the tool out, so an expired one waits until the tool is used again.
/// None of these endpoints is documented; when one changes, only its tool's limits disappear.
protocol LimitsClient: Sendable {
    var tool: AITool { get }
    func fetch() async throws -> LimitsReading
}

struct LimitsReading: Equatable, Sendable {
    var limits: [UsageLimit]
    var plan: String?
}

enum LimitsError: LocalizedError, Equatable {
    /// The tool isn't installed, isn't signed in, or uses an API key: plan limits don't apply.
    case notSignedIn
    /// The service refused the login.
    case expired
    /// The login says itself that it's over, so nothing was sent.
    case expiredBefore
    case rateLimited(retryAfter: TimeInterval?)
    case http(Int)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "Not signed in."
        case .expired, .expiredBefore: "Login expired. Use the tool once to renew it."
        case .rateLimited: "Asked too often."
        case .http(let code): "Couldn't read the limits (HTTP \(code))."
        case .badResponse: "Couldn't read the limits: unexpected answer."
        }
    }
}

extension PrivateRequest.Response {
    /// The answer's JSON, or the error its status means.
    func limitsJSON() throws -> JSONObject {
        switch status {
        case 200..<300: break
        case 401, 403: throw LimitsError.expired
        case 429: throw LimitsError.rateLimited(retryAfter: retryAfter)
        default: throw LimitsError.http(status)
        }
        guard let json else { throw LimitsError.badResponse }
        return json
    }
}

enum LimitsClients {
    static let all: [any LimitsClient] = [
        ClaudeLimits(), CodexLimits(), CursorLimits(), CopilotLimits(), GeminiLimits(), GrokLimits(), KimiLimits(),
    ]
}

/// "SELF_SERVE_pro-lite" -> "Self Serve Pro Lite".
func planName(_ raw: String?) -> String? {
    raw.map { $0.split(whereSeparator: { "_- ".contains($0) }).map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined(separator: " ") }
}
