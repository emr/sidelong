import AppKit
import Combine
import Network

/// The workspace: which computers belong to it and what their agents tell. One store serves the modules that need it (made in
/// `ModuleCatalog`). It listens on the network only once the user has added a computer or is setting that up.
@MainActor
final class WorkspaceStore: ObservableObject {
    /// What an agent told since it connected.
    struct Agent: Equatable {
        var isConnected = false
        var version = ""
        var devices: [InputDevice] = []
        var monitors: [AgentMessage.Monitors.Monitor] = []
        var sessions: [AgentSession] = []
        var tools: [String] = []
        /// When it went away.
        var lastSeen: Date?
    }

    /// An agent that wants to join. Both screens show the code.
    struct Request: Identifiable, Equatable {
        let id: ObjectIdentifier
        let name: String, os: String, code: String
        /// The person at the other computer said that the codes match.
        var isConfirmed = false
    }

    enum Change {
        case connection(ComputerID, isConnected: Bool)
        case devices(ComputerID, [InputDevice], settling: Bool, visited: [InputDevice])
        case monitors(ComputerID)
        case key(ComputerID, device: String)
        case stayed(ComputerID, device: String)
        case removed(ComputerID)
        /// Someone pressed a computer's button on another Mac of the workspace, or on an agent's card.
        case asked(ComputerID)
    }

    @Published var config = WorkspaceConfig() { didSet { if config != oldValue { save() } } }
    @Published private(set) var agents: [ComputerID: Agent] = [:]
    @Published private(set) var requests: [Request] = []
    @Published private(set) var found: [FoundComputer] = []
    @Published private(set) var isScanning = false
    @Published private(set) var problem: String?
    /// The setup is on screen: new computers can join, and only then.
    @Published private(set) var isSettingUp = false

    /// What `WorkspaceSwitcher` acts on.
    var onChange: ((Change) -> Void)?

    /// This Mac's place in another Mac's workspace, when it joined one. Then it has none of its own.
    let member: WorkspaceMember

    private struct Joining { let hello: AgentMessage.Hello, nonce: Data, key: Data, handshake: Data }

    private let folder: URL
    private var file: URL { folder.appendingPathComponent("workspace.json") }
    private let port: UInt16
    private var users = 0
    private var listener: NWListener?
    private var portTries = 0
    private var announced: (listener: NWListener, text: [String: String])?
    private let browses: Bool
    private var browser: NWBrowser?
    /// Agents that this Mac has to connect to, and the connections it's making.
    private var waiting: [WaitingAgent] = []
    private var dialing: [ComputerID: ObjectIdentifier] = [:]
    private var redial: Timer?
    private var connections: [ComputerID: AgentConnection] = [:]
    /// Connections that haven't said which computer they are yet, or are joining.
    private var strangers: [ObjectIdentifier: AgentConnection] = [:]
    private var joining: [ObjectIdentifier: Joining] = [:]
    /// Pairings that left after they learned the code, in this setup.
    private var unrevealed = 0
    private static let tooManyTries = "Something on this network keeps asking to join. Try again on another network."
    private var scan: Task<Void, Never>?
    private var isLoaded = false
    private var isAsleep = false
    private var sleep: [AnyCancellable] = []
    /// The file is damaged. Nothing is written over it until the user starts over.
    @Published private(set) var isUnreadable = false

    init(folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/sidelong"), port: UInt16 = 24811,
         browses: Bool = true) {
        self.folder = folder
        self.port = port
        self.browses = browses
        member = WorkspaceMember(folder: folder, port: port + 1, browses: browses)
        member.onJoinOrLeave = { [weak self] in
            guard let self else { return }
            updateListener()
            if isSettingUp, member.main == nil { look() }
        }
    }

    var isActive: Bool { !config.computers.isEmpty }
    func computer(_ id: ComputerID) -> WorkspaceConfig.Computer? { config.computers.first { $0.id == id } }
    func name(of id: ComputerID) -> String { id == .mac ? "This Mac" : computer(id)?.name ?? "?" }
    func isConnected(_ id: ComputerID) -> Bool { id == .mac || agents[id]?.isConnected ?? false }

    /// Computers whose agent is older than Sidelong here, so it may not tell all that this version uses. It doesn't update itself.
    var outdated: [WorkspaceConfig.Computer] {
        let own = Bundle.main.version
        return config.computers.filter { $0.os != "mac" && isConnected($0.id) && Self.isOlder(agents[$0.id]?.version ?? "", than: own) }
    }

    /// One that somebody built themselves calls itself "dev" and counts as new.
    nonisolated static func isOlder(_ version: String, than own: String) -> Bool {
        guard version.first?.isNumber ?? false, own.first?.isNumber ?? false else { return false }
        return version.compare(own, options: .numeric) == .orderedAscending
    }

    /// Another part of Sidelong wants the desk to go to a computer. Not while the module that does it is off, nor where nothing
    /// can go.
    func canAsk(for id: ComputerID) -> Bool {
        onChange != nil && (config.monitors.contains { $0.staysPut != true && $0.inputs[id] != nil }
            || config.devices.contains { $0.device.canMove && $0.channel(on: id) != nil })
    }
    func ask(for id: ComputerID) { onChange?(.asked(id)) }

    /// Call `stop()` once for every `start()`.
    func start() {
        users += 1
        guard users == 1 else { return }
        if !isLoaded {
            member.load()
            do {
                config = try WorkspaceConfig.load(file) ?? config
                isLoaded = true
                // One that never came back most likely never will.
                let old = config.leaving.filter { $0.value < Date().addingTimeInterval(-30 * 86400) }
                for id in old.keys { config.leaving[id] = nil }
            } catch {
                problem = "Can't read \((file.path as NSString).abbreviatingWithTildeInPath)."
                isUnreadable = true
            }
        }
        // A Mac that falls asleep doesn't close its connections by itself, and the agents have to know at once: they bring the
        // monitors to their computer by themselves then.
        let center = NSWorkspace.shared.notificationCenter
        sleep = [center.publisher(for: NSWorkspace.willSleepNotification).map { _ in true },
                 center.publisher(for: NSWorkspace.didWakeNotification).map { _ in false }].map { changes in
            changes.sink { [weak self] asleep in
                MainActor.assumeIsolated {
                    self?.isAsleep = asleep
                    self?.updateListener()
                }
            }
        }
        updateListener()
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        sleep = []
        isAsleep = false
        endSetup()
        updateListener()
    }

    /// Puts a file that can't be read aside, and begins without one.
    func startOver() {
        guard isUnreadable else { return }
        let old = file.appendingPathExtension("old")
        do {
            if FileManager.default.fileExists(atPath: old.path) { try FileManager.default.removeItem(at: old) }
            try FileManager.default.moveItem(at: file, to: old)
        } catch { return problem = error.localizedDescription }
        (isUnreadable, isLoaded, problem) = (false, true, nil)
    }

    private func save() {
        guard isLoaded else { return }
        do { try config.save(file) } catch { problem = "Can't save the workspace: \(error.localizedDescription)" }
    }

    // MARK: Setup

    func beginSetup(looks: Bool = true) {
        guard !isSettingUp, isLoaded else { return }
        isSettingUp = true
        unrevealed = 0
        if problem == Self.tooManyTries { problem = nil }
        member.forgetProblem()
        updateListener()
        if looks, member.main == nil { look() }
    }

    func endSetup() {
        guard isSettingUp else { return }
        isSettingUp = false
        member.forgetProblem()
        scan?.cancel()
        scan = nil
        isScanning = false
        found = []
        for r in requests { answer(r, false) }
        updateListener()
    }

    /// Looks for computers again.
    private func look() {
        scan?.cancel()
        isScanning = true
        scan = Task { [weak self] in
            await NetworkScan.run { computer in
                Task { @MainActor in self?.add(computer) }
            }
            guard !Task.isCancelled else { return }
            self?.isScanning = false
        }
    }

    private func add(_ computer: FoundComputer) {
        guard isSettingUp else { return }
        if let i = found.firstIndex(where: { $0.id == computer.id }) { found[i] = computer } else { found.append(computer) }
        found.sort { ($0.name == nil ? 1 : 0, $0.name ?? $0.address) < ($1.name == nil ? 1 : 0, $1.name ?? $1.address) }
    }

    /// Found computers that aren't in the workspace yet.
    var newComputers: [FoundComputer] {
        // macOS writes a Mac's name as a-b-c on the network.
        func plain(_ name: String) -> String { name.lowercased().filter { $0.isLetter || $0.isNumber } }
        let known = Set((config.computers.map(\.name) + member.macs.map(\.name)).map(plain))
        return found.filter { !known.contains(plain($0.name ?? "")) }
    }

    /// Macs whose Sidelong is on this network, and that aren't in this workspace yet. One with a workspace of its own can't be
    /// added to another.
    var newMacs: [WorkspaceMember.FoundMac] {
        member.macs.filter { m in computer(m.id) == nil && !(isActive && m.hasWorkspace) }
    }

    func answer(_ request: Request, _ yes: Bool) {
        requests.removeAll { $0.id == request.id }
        guard let connection = strangers.removeValue(forKey: request.id), let j = joining.removeValue(forKey: request.id) else { return }
        guard yes else {
            connection.send("refuse")
            return connection.close()
        }
        let id = ComputerID(key: j.key)
        config.computers.removeAll { $0.id == id }
        config.leaving[id] = nil
        config.computers.append(.init(id: id, name: j.hello.name, os: j.hello.os, user: j.hello.user, home: j.hello.home, key: j.key))
        connection.send("welcome")
        // It connects again from its background service.
        connection.close()
        agents[id] = Agent()
        member.cancelJoin()     // it's this Mac's workspace now
        updateListener()
    }

    func remove(_ id: ComputerID) {
        if let connection = connections.removeValue(forKey: id) {
            connection.send("closed")
            connection.close()
        } else {
            config.leaving[id] = Date()
        }
        agents[id] = nil
        config.computers.removeAll { $0.id == id }
        for i in config.monitors.indices {
            config.monitors[i].keys[id] = nil
            config.monitors[i].inputs[id] = nil
        }
        config.monitors.removeAll { $0.keys.isEmpty }
        for i in config.devices.indices { config.devices[i].channels[id] = nil }
        config.devices.removeAll { $0.place == id }
        onChange?(.removed(id))
        updateListener()
    }

    func send(_ type: String, _ body: [String: Any] = [:], to id: ComputerID) { connections[id]?.send(type, body) }
    func send(_ type: String, encoding body: some Encodable, to id: ComputerID) { connections[id]?.send(type, encoding: body) }

    // MARK: Network

    static let macName = Host.current().localizedName ?? "your Mac"

    private func ownKey() throws -> AgentConnection.Key { try AgentConnection.ownKey(in: folder) }

    private func updateListener() {
        member.update(isOn: users > 0 && !isAsleep, isLooking: isSettingUp)
        let wanted = users > 0 && !isAsleep && member.main == nil && (isActive || isSettingUp || !config.leaving.isEmpty)
        if wanted, listener == nil { listen() }
        announce()
        if wanted, browser == nil, browses { browse() }
        guard !wanted, listener != nil || browser != nil else { return dial() }
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        browser?.stateUpdateHandler = nil
        browser?.browseResultsChangedHandler = nil
        browser?.cancel()
        browser = nil
        updateWaiting([])
        dialing = [:]
        for c in Array(connections.values) + Array(strangers.values) { c.close() }
        let gone = connections.keys
        connections = [:]; strangers = [:]; joining = [:]; requests = []
        for id in gone { lost(id) }
    }

    private func listen() {
        do {
            let key = try ownKey()
            let parameters = AgentConnection.parameters
            parameters.allowLocalEndpointReuse = true
            let new = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
            new.newConnectionHandler = { [weak self] c in
                MainActor.assumeIsolated { _ = self?.accept(c, key) }
            }
            new.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    if case .ready = state { self?.portTries = 0 }
                    guard case .failed(let error) = state else { return }
                    self?.listener?.cancel()
                    self?.listener = nil
                    // The one that was just closed needs a moment to let go of the port.
                    if error == .posix(.EADDRINUSE), let tries = self?.portTries, tries < 10 {
                        self?.portTries = tries + 1
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.updateListener() }
                        return
                    }
                    self?.problem = Self.cantListen(error)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self?.updateListener() }
                }
            }
            new.start(queue: .main)
            listener = new
            announce()
            problem = nil
        } catch {
            problem = Self.cantListen(error)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.updateListener() }
        }
    }

    private static func cantListen(_ error: Error) -> String {
        if case .posix(.EADDRINUSE)? = error as? NWError { return "Another app on this Mac uses the port for the other computers." }
        return "Can't listen for other computers: \(error.localizedDescription)"
    }

    /// Tells the network that this Mac is here, and whether it has a workspace already: then it can't join another one.
    private func announce() {
        guard let listener, let id = member.ownID?.raw else { return }
        var text = ["id": id, "name": Self.macName]
        if isActive { text["active"] = "1" }
        guard announced?.listener !== listener || announced?.text != text else { return }
        announced = (listener, text)
        listener.service = NWListener.Service(name: "Sidelong \(id)", type: "_sidelong._tcp", domain: "local.", txtRecord: NWTXTRecord(text))
    }

    private func browse() {
        browser = WaitingAgent.browse { [weak self] in self?.updateWaiting($0) } failed: { [weak self] in
            self?.browser?.cancel()
            self?.browser = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self?.updateListener() }
        }
    }

    /// Agents that this Mac's own firewall keeps out. Connecting to them is the same in every other way.
    func updateWaiting(_ agents: [WaitingAgent]) {
        waiting = agents
        redial?.invalidate()
        redial = agents.isEmpty ? nil : Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.dial() }
        }
        dial()
    }

    private func dial() {
        guard listener != nil || browser != nil else { return }
        // Not this Mac itself, while it tries to join another one.
        for agent in waiting where connections[agent.id] == nil && dialing[agent.id] == nil && agent.id != member.ownID {
            // Nobody else gets a connection from this Mac.
            guard computer(agent.id) != nil || config.leaving[agent.id] != nil || isSettingUp && agent.isJoining,
                  let key = try? ownKey(), let endpoint = agent.endpoint else { continue }
            dialing[agent.id] = accept(NWConnection(to: endpoint, using: AgentConnection.parameters), key)
        }
    }

    private func accept(_ c: NWConnection, _ key: AgentConnection.Key) -> ObjectIdentifier? {
        // More than this at once isn't a desk.
        guard strangers.count < 8 else {
            c.cancel()
            return nil
        }
        let connection = AgentConnection(c, key: key)
        let id = ObjectIdentifier(connection)
        strangers[id] = connection
        connection.onReady = { [weak self, weak connection] key, handshake in
            guard let self, let connection else { return }
            if let known = config.computers.first(where: { $0.key == key }) { serve(connection, known.id) } else {
                meet(connection, key, handshake)
                // It's told in there.
                let its = ComputerID(key: key)
                guard config.leaving[its] != nil else { return }
                connection.onClose = { [weak self] in
                    self?.forget(id)
                    self?.config.leaving[its] = nil
                    self?.updateListener()
                }
            }
        }
        connection.onClose = { [weak self] in self?.forget(id) }
        connection.start()
        return id
    }

    private func forget(_ id: ObjectIdentifier) {
        // It knew the code, and left before it said its own part: someone can try codes that way until both screens show the same one.
        if joining[id] != nil, !requests.contains(where: { $0.id == id }) { unrevealed += 1 }
        strangers[id] = nil
        dialing = dialing.filter { $0.value != id }
        joining[id] = nil
        requests.removeAll { $0.id == id }
    }

    /// An agent that isn't known: agree on a code with it, then the user decides.
    private func meet(_ connection: AgentConnection, _ key: Data, _ handshake: Data) {
        let id = ObjectIdentifier(connection)
        guard isSettingUp else {
            connection.send("closed")
            connection.close()
            return
        }
        connection.onMessage = { [weak self, weak connection] type, data in
            guard let self, let connection else { return }
            switch type {
            case "hello":
                guard joining[id] == nil, let hello = AgentMessage.body(data, AgentMessage.Hello.self) else { return connection.close() }
                // One that was removed and doesn't know it yet.
                guard hello.commit != nil else {
                    connection.send("closed")
                    return connection.close()
                }
                // An honest agent says its part at once.
                guard unrevealed < 5 else {
                    problem = Self.tooManyTries
                    connection.send("closed")
                    return connection.close()
                }
                let nonce = Noise.Pairing.nonce()
                joining[id] = Joining(hello: hello, nonce: nonce, key: key, handshake: handshake)
                connection.send("pair", encoding: AgentMessage.Pair(name: Self.macName, nonce: nonce))
            case "reveal":
                guard let j = joining[id], !requests.contains(where: { $0.id == id }),
                      let theirs = AgentMessage.body(data, AgentMessage.Reveal.self)?.nonce, theirs.count == Noise.Pairing.nonceSize,
                      Noise.Pairing.commitment(theirs, handshake: handshake) == j.hello.commit else { return connection.close() }
                let code = Noise.Pairing.code(agent: theirs, mac: j.nonce, handshake: handshake)
                requests.append(Request(id: id, name: String(j.hello.name.prefix(40)), os: j.hello.os, code: code))
            case "confirm":
                if let i = requests.firstIndex(where: { $0.id == id }) { requests[i].isConfirmed = true }
            default:
                connection.close()
            }
        }
    }

    /// A computer of the workspace. It has a connection already if both sides connected at once, or if the old one is dead. The
    /// new one only counts once it's used: the other side closes the one it doesn't want.
    private func serve(_ connection: AgentConnection, _ id: ComputerID) {
        connection.onMessage = { [weak self, weak connection] type, data in
            guard let self, let connection else { return }
            guard type == "hello", computer(id) != nil else { return connection.close() }
            use(connection, id)
            received(type, data, id)
        }
    }

    private func use(_ connection: AgentConnection, _ id: ComputerID) {
        strangers[ObjectIdentifier(connection)] = nil
        dialing = dialing.filter { $0.value != ObjectIdentifier(connection) }
        let old = connections[id]
        connections[id] = connection
        old?.close()
        connection.onClose = { [weak self, weak connection] in
            guard let self, connections[id] === connection else { return }
            connections[id] = nil
            lost(id)
        }
        connection.onMessage = { [weak self, weak connection] type, data in
            guard let self, connections[id] === connection else { return }
            received(type, data, id)
        }
    }

    private func lost(_ id: ComputerID) {
        agents[id]?.isConnected = false
        agents[id]?.lastSeen = Date()
        agents[id]?.devices = []
        agents[id]?.monitors = []
        agents[id]?.sessions = []
        onChange?(.connection(id, isConnected: false))
    }

    private func received(_ type: String, _ data: Data, _ id: ComputerID) {
        func body<T: Decodable>(_ kind: T.Type) -> T? { AgentMessage.body(data, kind) }
        switch type {
        case "hello":
            guard let hello = body(AgentMessage.Hello.self) else { return }
            var agent = agents[id] ?? Agent()
            agent.isConnected = true
            agent.version = hello.version
            agent.lastSeen = nil
            agents[id] = agent
            if let i = config.computers.firstIndex(where: { $0.id == id }) {
                config.computers[i].name = hello.name
                config.computers[i].user = hello.user
                config.computers[i].home = hello.home
            }
            onChange?(.connection(id, isConnected: true))
            send("welcome", to: id)
        case "devices":
            guard let new = body(AgentMessage.Devices.self) else { return }
            agents[id]?.devices = new.all
            onChange?(.devices(id, new.all, settling: new.settling, visited: (new.visited ?? []).compactMap(\.sorted)))
        case "monitors":
            guard let new = body(AgentMessage.Monitors.self)?.list else { return }
            agents[id]?.monitors = new
            onChange?(.monitors(id))
        case "sessions":
            guard let new = body(AgentMessage.Sessions.self) else { return }
            agents[id]?.sessions = (new.list ?? []).compactMap { $0.value?.session(on: id) }
            agents[id]?.tools = new.tools ?? []
        case "key":
            if let d = body(AgentMessage.DeviceName.self) { onChange?(.key(id, device: d.device)) }
        case "stayed":
            if let d = body(AgentMessage.DeviceName.self) { onChange?(.stayed(id, device: d.device)) }
        case "move":
            if let to = body(AgentMessage.Move.self)?.to, to == .mac || computer(to) != nil { onChange?(.asked(to)) }
        case "leave": remove(id)
        default: break      // from a newer agent
        }
    }
}
