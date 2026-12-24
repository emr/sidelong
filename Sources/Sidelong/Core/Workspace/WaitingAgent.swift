import Foundation
import Network

/// An agent that can't reach this Mac, because a firewall lets nothing in, and waits for the Mac to connect to it.
struct WaitingAgent: Equatable, Sendable {
    let id: ComputerID
    let address: String
    /// Where every agent listens (agent/internal/link).
    var port: UInt16 = 24812
    /// It wants to join a workspace.
    let isJoining: Bool

    /// What it tells the network (agent/internal/link/announce.go). Anyone could say so: its key proves it later.
    init?(id: String?, address: String?, joins: String?) {
        guard let id, !id.isEmpty, let address, IPv4Address(address) != nil else { return nil }
        (self.id, self.address, isJoining) = (ComputerID(id), address, joins == "1")
    }

    /// Those on this network, each time that changes.
    static func browse(_ found: @escaping @MainActor ([WaitingAgent]) -> Void, failed: @escaping @MainActor () -> Void) -> NWBrowser {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_sidelong-agent._tcp", domain: "local."), using: NWParameters())
        browser.browseResultsChangedHandler = { results, _ in
            let agents = results.compactMap { r -> WaitingAgent? in
                guard case .bonjour(let text) = r.metadata else { return nil }
                return WaitingAgent(id: text["id"], address: text["address"], joins: text["join"])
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
