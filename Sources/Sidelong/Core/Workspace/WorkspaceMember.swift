import Combine
import Foundation
import Network

/// This Mac in the workspace of another Mac. Sidelong runs on both, and this one does what Sidelong's agent does on Linux and
/// Windows: it finds the other Mac, agrees on a code with it, stays connected, and tells and does what it's asked. Here is the
/// connection; `MemberDevices` has the monitors, keyboards and mice. `WorkspaceStore` starts and stops it.
@MainActor
final class WorkspaceMember: ObservableObject {
    /// The Mac whose workspace this is, kept in `~/.config/sidelong/joined.json`.
    struct MainMac: Codable, Equatable {
        let key: Data
        var name: String
        /// Its last ones, for when it's asleep.
        var rules = AgentMessage.Rules()
        var id: ComputerID { ComputerID(key: key) }
    }

    /// Sidelong on another Mac of this network.
    struct FoundMac: Identifiable, Equatable {
        let id: ComputerID, name: String
        let endpoint: NWEndpoint
        /// It has other computers already.
        var hasWorkspace = false
    }

    struct Joining: Equatable {
        enum Step: Equatable {
            case connecting
            /// Both screens show it.
            case code(String)
            /// The user said here that the codes match. The other Mac asks too.
            case agreed
            case failed(String)
        }
        let mac: FoundMac
        var step = Step.connecting
    }

    enum Event {
        case connected, disconnected
        /// Other rules, or none any more.
        case rules
        case select(monitor: String, WorkspaceConfig.Input)
        case send(device: String, host: Int)
    }

    @Published private(set) var main: MainMac?
    @Published private(set) var isConnected = false
    /// What the main Mac last told while it's connected.
    @Published private(set) var workspace: AgentMessage.Workspace?
    @Published private(set) var joining: Joining?
    @Published private(set) var macs: [FoundMac] = []
    @Published private(set) var problem: String?

    var onEvent: ((Event) -> Void)?
    var onJoinOrLeave: (() -> Void)?

    private let folder: URL
    private var file: URL { folder.appendingPathComponent("joined.json") }
    /// Where this Mac waits for the main one, if that can't be reached.
    private let port: UInt16
    private let browses: Bool
    private var isOn = false
    private var browser: NWBrowser?
    private var listener: NWListener?
    /// The connection in use.
    private var link: AgentConnection?
    /// Connections whose handshake isn't done, and which of them this Mac made.
    private var strangers: [ObjectIdentifier: AgentConnection] = [:]
    private var dialing: ObjectIdentifier?
    /// The main Mac had to connect to this one last time.
    private var letsNothingIn = false
    private var retry: Timer?
    private var wait: TimeInterval = 1
    private var joinLimit: Timer?
    private var pairing: Pairing?
    /// The main Mac still knew this one from before, so it was told to forget it. Only once.
    private var hasStartedOver = false

    private struct Pairing { let nonce: Data, handshake: Data; var isAsked = false, isStartingOver = false }

    init(folder: URL, port: UInt16, browses: Bool) {
        self.folder = folder
        self.port = port
        self.browses = browses
    }

    private(set) lazy var ownID: ComputerID? = (try? AgentConnection.ownKey(in: folder)).map { ComputerID(key: $0.publicKey.rawRepresentation) }

    /// A file that can't be read is like none: joining again writes a new one.
    func load() { main = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(MainMac.self, from: $0) } }

    private func save() {
        do {
            if let main { try JSONEncoder().encode(main).write(to: file, options: .atomic) } else if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        } catch { problem = "Can't save the workspace: \(error.localizedDescription)" }
    }

    /// `isLooking`: the setup is on screen.
    func update(isOn: Bool, isLooking: Bool) {
        self.isOn = isOn
        if !isOn || !isLooking { cancelJoin() }
        if isOn, main != nil || isLooking {
            if browser == nil, browses { browse() }
        } else {
            stopBrowsing()
            macs = []
        }
        if isOn { connect() } else { disconnect() }
    }

    /// Ends every connection, without waiting for what they'd still tell.
    private func disconnect() {
        for c in Array(strangers.values) + [link].compactMap({ $0 }) {
            (c.onReady, c.onMessage, c.onClose) = (nil, nil, nil)
            c.close()
        }
        (strangers, dialing, link) = ([:], nil, nil)
        ended()
        stopListening()
        retry?.invalidate()
        retry = nil
    }

    // MARK: Joining

    func join(_ mac: FoundMac) {
        guard main == nil else { return }
        cancelJoin()
        forgetProblem()
        joining = Joining(mac: mac)
        (wait, hasStartedOver) = (1, false)
        joinLimit = Timer.scheduledTimer(withTimeInterval: 45, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.joining?.step == .connecting else { return }
                self.fail("Can't connect to \(mac.name). Open the workspace setup there. If it's open, a firewall may block Sidelong on both Macs.")
            }
        }
        connect()
    }

    /// The user has seen it.
    func forgetProblem() { if problem != nil { problem = nil } }

    /// The user's answer to whether both screens show the same code.
    func answer(_ yes: Bool) {
        guard case .code = joining?.step else { return }
        link?.send(yes ? "confirm" : "refuse")
        if yes { joining?.step = .agreed } else { cancelJoin() }
    }

    func cancelJoin() {
        guard joining != nil else { return }
        endJoin()
        joining = nil
    }

    private func fail(_ text: String) {
        endJoin()
        joining?.step = .failed(text)
    }

    private func endJoin() {
        joinLimit?.invalidate()
        joinLimit = nil
        pairing = nil
        disconnect()
    }

    /// Leaves the workspace.
    func leave() {
        link?.send("leave")
        forget()
    }

    private func forget() {
        main = nil
        save()
        disconnect()
        onEvent?(.rules)
        onJoinOrLeave?()
    }

    // MARK: Network

    /// The Mac to be connected to.
    private var target: ComputerID? {
        if case .failed = joining?.step { return nil }
        return main?.id ?? joining?.mac.id
    }

    private func browse() {
        let new = NWBrowser(for: .bonjourWithTXTRecord(type: "_sidelong._tcp", domain: "local."), using: NWParameters())
        new.browseResultsChangedHandler = { [weak self] results, _ in
            let macs = results.compactMap { r -> FoundMac? in
                guard case .bonjour(let text) = r.metadata, let id = text["id"], !id.isEmpty else { return nil }
                return FoundMac(id: ComputerID(id), name: String((text["name"] ?? "Mac").prefix(40)), endpoint: r.endpoint, hasWorkspace: text["active"] == "1")
            }
            MainActor.assumeIsolated { self?.found(macs) }
        }
        new.stateUpdateHandler = { [weak self] state in
            guard case .failed = state else { return }
            MainActor.assumeIsolated {
                self?.stopBrowsing()
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self?.browseAgain() }
            }
        }
        new.start(queue: .main)
        browser = new
    }

    private func browseAgain() { if isOn, browser == nil, browses, main != nil || joining != nil { browse() } }

    private func stopBrowsing() {
        browser?.stateUpdateHandler = nil
        browser?.browseResultsChangedHandler = nil
        browser?.cancel()
        browser = nil
    }

    /// The Macs on this network now.
    func found(_ all: [FoundMac]) {
        var seen: Set<ComputerID> = []      // one comes once for each network that both are on
        let new = all.filter { $0.id != ownID && seen.insert($0.id).inserted }.sorted { ($0.name, $0.id.raw) < ($1.name, $1.id.raw) }
        guard new != macs else { return }
        macs = new
        connect()
    }

    private func connect() {
        guard isOn, link == nil, dialing == nil, let target, let key = try? AgentConnection.ownKey(in: folder),
              let mac = macs.first(where: { $0.id == target }) ?? (main == nil ? joining?.mac : nil) else { return }
        retry?.invalidate()
        retry = nil
        dialing = meet(AgentConnection(NWConnection(to: mac.endpoint, using: AgentConnection.parameters), key: key, isAgent: true))
    }

    private func connectLater() {
        guard isOn, link == nil, target != nil, retry == nil else { return }
        retry = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.retry = nil
                self?.connect()
            }
        }
        wait = min(wait * 2, 15)
    }

    /// The main Mac's firewall may let nothing in. Then it connects to this one, like to an agent that waits.
    private func listen() {
        guard isOn, listener == nil, target != nil, let key = try? AgentConnection.ownKey(in: folder), let ownID,
              let port = NWEndpoint.Port(rawValue: port) else { return }
        let parameters = AgentConnection.parameters
        parameters.allowLocalEndpointReuse = true
        guard let new = try? NWListener(using: parameters, on: port) else { return }
        var text = ["id": ownID.raw]
        if main == nil { text["join"] = "1" }
        new.service = NWListener.Service(name: ownID.raw, type: "_sidelong-agent._tcp", domain: "local.", txtRecord: NWTXTRecord(text))
        new.newConnectionHandler = { [weak self] c in
            MainActor.assumeIsolated {
                guard let self, self.link == nil, self.strangers.count < 4 else { return c.cancel() }
                _ = self.meet(AgentConnection(c, key: key, isAgent: true))
            }
        }
        new.stateUpdateHandler = { [weak self] state in
            guard case .failed = state else { return }
            MainActor.assumeIsolated { self?.stopListening() }
        }
        new.start(queue: .main)
        listener = new
    }

    private func stopListening() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
    }

    /// Does the handshake. Only the Mac that this one looks for gets further.
    private func meet(_ c: AgentConnection) -> ObjectIdentifier {
        let id = ObjectIdentifier(c)
        strangers[id] = c
        c.onReady = { [weak self, weak c] key, handshake in
            guard let self, let c else { return }
            guard link == nil, ComputerID(key: key) == target, main.map({ $0.key == key }) ?? true else { return c.close() }
            strangers[id] = nil
            letsNothingIn = dialing != id
            if dialing == id { dialing = nil }
            begin(c, key, handshake)
        }
        c.onClose = { [weak self] in
            guard let self else { return }
            strangers[id] = nil
            guard dialing == id else { return }
            dialing = nil
            guard link == nil else { return }       // the other Mac was faster
            listen()
            connectLater()
        }
        c.start()
        return id
    }

    private func begin(_ c: AgentConnection, _ key: Data, _ handshake: Data) {
        link = c
        retry?.invalidate()
        retry = nil
        wait = 1
        stopListening()     // so the main Mac doesn't go on trying to connect
        c.onClose = { [weak self, weak c] in
            guard let self, let c else { return }
            lost(c)
        }
        c.onMessage = { [weak self, weak c] type, data in
            guard let self, let c, link === c else { return }
            if main == nil { answered(type, data, key) } else { received(type, data) }
        }
        var commit: Data?
        if main == nil {
            let nonce = Noise.Pairing.nonce()
            commit = Noise.Pairing.commitment(nonce, handshake: handshake)
            pairing = Pairing(nonce: nonce, handshake: handshake)
        }
        c.send("hello", encoding: AgentMessage.Hello(name: WorkspaceStore.macName, os: "mac", user: NSUserName(), home: NSHomeDirectory(), version: Bundle.main.version, commit: commit))
    }

    private func lost(_ c: AgentConnection) {
        guard link === c else { return }
        link = nil
        ended()
        if main == nil, let mac = joining?.mac, target != nil, !(pairing?.isStartingOver ?? false) {
            return fail("The connection to \(mac.name) ended. Try again.")
        }
        if letsNothingIn { listen() }
        connectLater()
    }

    private func ended() {
        workspace = nil
        guard isConnected else { return }
        isConnected = false
        onEvent?(.disconnected)
    }

    /// Before this Mac has joined: agree on a code. Each side's number is fixed before it learns the other's.
    private func answered(_ type: String, _ data: Data, _ key: Data) {
        guard let p = pairing, let name = joining?.mac.name else { return }
        switch type {
        case "pair":
            // Once is enough: after the first, the other side knows this side's number.
            guard !p.isAsked, let theirs: AgentMessage.Pair = AgentMessage.body(data), theirs.nonce.count == Noise.Pairing.nonceSize else { return fail("Couldn't join \(name). Try again, and if it stays so, update Sidelong on both Macs.") }
            pairing?.isAsked = true
            link?.send("reveal", encoding: AgentMessage.Reveal(nonce: p.nonce))
            joining?.step = .code(Noise.Pairing.code(agent: p.nonce, mac: theirs.nonce, handshake: p.handshake))
        case "welcome":
            // Only a Mac whose code the user has seen may become the main one.
            guard joining?.step == .agreed else {
                guard !p.isAsked, !hasStartedOver else { return fail("Couldn't join \(name). Try again, and if it stays so, update Sidelong on both Macs.") }
                hasStartedOver = true
                pairing?.isStartingOver = true
                link?.send("leave")
                return
            }
            joinLimit?.invalidate()
            joinLimit = nil
            main = MainMac(key: key, name: name)
            (joining, pairing) = (nil, nil)
            save()
            onJoinOrLeave?()
        case "closed" where p.isStartingOver: break
        case "closed": fail("Open the workspace setup on \(name), then try again.")
        case "refuse": fail("\(name) didn't add this Mac.")
        default: break
        }
    }

    private func received(_ type: String, _ data: Data) {
        switch type {
        case "welcome":
            isConnected = true
            onEvent?(.connected)
        case "closed", "refuse":
            guard let name = main?.name else { return }
            forget()
            problem = "\(name) removed this Mac from its workspace."
        case "rules":
            guard var new: AgentMessage.Rules = AgentMessage.body(data) else { return }
            // 0 is none.
            for key in new.inputs.keys where new.inputs[key]?.lg == 0 { new.inputs[key]?.lg = nil }
            guard new != main?.rules else { return }
            main?.rules = new
            save()
            onEvent?(.rules)
        case "workspace":
            guard let new: AgentMessage.Workspace = AgentMessage.body(data) else { return }
            workspace = new
            if let name = new.computers.first(where: { $0.id == .mac })?.name, name != main?.name {
                main?.name = name
                save()
            }
        case "switch":
            guard let s: AgentMessage.Switch = AgentMessage.body(data) else { return }
            onEvent?(.select(monitor: s.monitor, .init(write: s.code, lg: s.lg == 0 ? nil : s.lg)))
        case "send":
            if let s: AgentMessage.Send = AgentMessage.body(data) { onEvent?(.send(device: s.device, host: s.host)) }
        default: break      // from a newer Sidelong
        }
    }

    // MARK: What this Mac tells

    /// False while the main Mac can't be reached.
    @discardableResult
    func send(_ type: String, encoding body: some Encodable) -> Bool {
        guard isConnected, let link else { return false }
        link.send(type, encoding: body)
        return true
    }

    /// Asks the main Mac to move the workspace.
    func move(to computer: ComputerID) { send("move", encoding: AgentMessage.Move(to: computer)) }

    /// The computers to show a button for.
    var computers: [AgentMessage.Workspace.Computer] {
        guard let main else { return [] }
        return workspace?.computers ?? [.init(id: main.id, name: main.name, os: "mac", isOn: false), .init(id: Self.unknownSelf, name: "", os: "mac", isOn: true)]
    }
    private static let unknownSelf = ComputerID("self")
    func isThisMac(_ id: ComputerID) -> Bool { id == workspace?.you ?? Self.unknownSelf }

    /// What to call a computer of the workspace that this Mac joined.
    func name(of c: AgentMessage.Workspace.Computer) -> String { isThisMac(c.id) ? "This Mac" : c.name }
}
