import Foundation
import Network

/// An agent that can't reach this Mac, because a firewall lets nothing in, and waits for the Mac to connect to it.
struct WaitingAgent: Equatable, Sendable {
    let id: ComputerID
    /// Nil for another Mac: macOS finds it by itself.
    let address: String?
    /// Where every agent listens (agent/internal/link).
    var port: UInt16 = 24812
    /// It wants to join a workspace.
    let isJoining: Bool

    /// What it tells the network (agent/internal/link/announce.go). Anyone could say so: its key proves it later.
    init?(id: String?, address: String?, joins: String?, service: NWEndpoint? = nil) {
        guard let id, !id.isEmpty, address.map({ IPv4Address($0) != nil }) ?? (service != nil) else { return nil }
        (self.id, self.address, self.service, isJoining) = (ComputerID(id), address, service, joins == "1")
    }

    private let service: NWEndpoint?
    var endpoint: NWEndpoint? {
        address.map { .hostPort(host: NWEndpoint.Host($0), port: NWEndpoint.Port(rawValue: port)!) } ?? service
    }

    /// Those on this network, each time that changes.
    static func browse(_ found: @escaping @MainActor ([WaitingAgent]) -> Void, failed: @escaping @MainActor () -> Void) -> NWBrowser {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_sidelong-agent._tcp", domain: "local."), using: NWParameters())
        browser.browseResultsChangedHandler = { results, _ in
            let agents = results.compactMap { r -> WaitingAgent? in
                guard case .bonjour(let text) = r.metadata else { return nil }
                return WaitingAgent(id: text["id"], address: text["address"], joins: text["join"], service: r.endpoint)
            }
            MainActor.assumeIsolated { found(agents) }
        }
        browser.stateUpdateHandler = { state in
            if case .failed = state { MainActor.assumeIsolated { failed() } }
        }
        browser.start(queue: .main)
        return browser
    }
}
