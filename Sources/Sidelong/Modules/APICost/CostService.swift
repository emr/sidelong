import Foundation

/// A pay-per-use API whose spending can be read with a key the user pastes in. The key is kept in the login Keychain and
/// sent only to `host`. Never log it. Add one per service, and list it in `CostServices.all`.
protocol CostService: Sendable {
    /// Stable: part of the settings and Keychain names.
    var id: String { get }
    var name: String { get }
    /// What the key is called where it's made, e.g. "Admin API key".
    var keyName: String { get }
    /// How it starts, to catch an ordinary key that can't read spending.
    var keyPrefix: String { get }
    var keyPage: URL { get }
    var usagePage: URL { get }
    var host: String { get }
    /// Whether it tells about the day that's going on, and not only about complete ones.
    var knowsToday: Bool { get }
    /// Daily usage and cost by model for the UTC days in `[start, end)` (at most 31).
    func daily(key: String, start: Date, end: Date) async throws -> CostReading
}

/// The rows, and where complete data ends, if the service says.
typealias CostReading = (rows: [CostRow], refreshedAt: Date?)

extension CostService {
    var knowsToday: Bool { true }

    private var keychainName: String { "Sidelong \(name) \(keyName)" }
    // These run a short process: call them off the main actor.
    func readKey() -> String? { Keychain.read(service: keychainName, account: "admin") }
    func saveKey(_ key: String) throws { try Keychain.save(key, service: keychainName, account: "admin") }
    func deleteKey() { Keychain.delete(service: keychainName, account: "admin") }
}

enum CostServices {
    static let all: [any CostService] = [AnthropicCost(), OpenAICost(), OpenRouterCost()]
}

/// One model's use of one service on one UTC day.
struct CostRow: Sendable, Equatable {
    /// UTC midnight starting the day.
    let day: Date
    /// As shown: the same model bought from two services is one model.
    let model: String
    var usd = 0.0
    var tokens = 0
}

/// Adds up a service's rows by day and model.
struct CostRows {
    private struct Key: Hashable { let day: Date; let model: String }
    private var rows: [Key: CostRow] = [:]

    mutating func update(_ day: Date, _ model: String?, _ change: (inout CostRow) -> Void) {
        let model = model.map(ModelName.display) ?? "Other"
        change(&rows[Key(day: day, model: model), default: CostRow(day: day, model: model)])
    }

    /// Adds a row whose model already has its shown name.
    mutating func add(_ r: CostRow) {
        let key = Key(day: r.day, model: r.model)
        rows[key, default: CostRow(day: r.day, model: r.model)].usd += r.usd
        rows[key]!.tokens += r.tokens
    }

    var sorted: [CostRow] { rows.values.sorted { ($0.day, $0.model) < ($1.day, $1.model) } }
}

enum CostError: LocalizedError, Equatable {
    case unauthorized, forbidden, notAvailable, rateLimited, http(Int, String?), badResponse

    var errorDescription: String? {
        switch self {
        case .unauthorized: "The key was rejected. Check it, or create a new one."
        case .forbidden: "This key can't read spending."
        case .notAvailable: "Spending isn't available for this account."
        case .rateLimited: "Asked too often. Trying again later."
        case .http(let code, let message): "HTTP \(code)\(message.map { ": \($0)" } ?? "")."
        case .badResponse: "Unexpected answer."
        }
    }
}

extension PrivateRequest.Response {
    func costJSON() throws -> JSONObject {
        switch status {
        case 200..<300: break
        case 401: throw CostError.unauthorized
        case 403: throw CostError.forbidden
        case 404: throw CostError.notAvailable
        case 429: throw CostError.rateLimited
        default: throw CostError.http(status, json?.object("error")?.string("message"))
        }
        guard let json else { throw CostError.badResponse }
        return json
    }
}
