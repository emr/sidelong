import AppKit
import Combine
import OSLog

/// Moves the workspace: it feeds `WorkspaceRules` with what this Mac and the agents see, and does what they say. It also
/// finds the shared monitors and learns their inputs while the user sets the workspace up.
@MainActor
final class WorkspaceSwitcher: ObservableObject {
    let store: WorkspaceStore
    @Published private(set) var current: ComputerID?
    /// Devices that stayed on another computer, because software can't switch them.
    @Published private(set) var leftBehind: [LeftBehind] = []
    /// Devices that aren't connected to any computer now, by their id in the config.
    @Published private(set) var away: Set<UUID> = []
    var problem: String? { failed?.text }
    /// What each shared monitor last said it shows, by monitor id. Nil when it doesn't answer.
    @Published private(set) var shows: [String: Int] = [:]
    /// Shared monitors that this Mac shows, but can't talk to over their connection, such as a DisplayLink dock.
    @Published private(set) var unreachable: Set<String> = []
    /// Shared monitors that haven't answered this Mac's last three reads, nor anyone since. One may only answer the computer it shows.
    @Published private(set) var unanswered: Set<String> = []
    private var misses: [String: Int] = [:]
    /// macOS doesn't let Sidelong switch the Logitech devices.
    @Published private(set) var needsPermission = false
    /// Monitors that may be shared, but have no serial number to tell.
    @Published private(set) var maybes: [Maybe] = []

    struct LeftBehind: Equatable, Identifiable { let name: String, kind: InputDevice.Kind, place: ComputerID; var id: String { name } }
    /// `wasThere`: the computer was on. One that's off shows nothing, whatever the input.
    struct Failed: Equatable { let monitor: String, target: ComputerID, wasThere: Bool, text: String }
    struct Maybe: Equatable, Identifiable {
        let monitor: MonitorIdentity, computer: ComputerID, key: String
        var id: String { "\(monitor.maker)-\(monitor.name) \(computer.raw) \(key)" }
    }

    private var rules = WorkspaceRules()
    private let inputs = MacInputs()
    private var isRunning = false
    private var timer: Timer?
    private var subscriptions: [AnyCancellable] = []
    private var screens = MacScreens()
    /// A new input that a monitor shows during the setup, and since when.
    private var candidates: [String: (code: Int, since: Date)] = [:]
    /// What each computer last read from each monitor. An agent only tells when that changes.
    private var readings: [String: [ComputerID: (code: Int, at: Date)]] = [:]
    private var sentRules: [ComputerID: Data] = [:]
    /// What the other Macs show of the workspace.
    private var sentViews: [ComputerID: AgentMessage.Workspace] = [:]
    private var reading = false
    private var lastRead = Date.distantPast
    /// Since when a computer couldn't tell what the monitors show, or do anything about it. Until its first answer.
    private var awaySince: [ComputerID: Date] = [:]
    private var check: DispatchWorkItem?
    /// The last switch, if it didn't work.
    @Published private(set) var failed: Failed?
    /// Monitors that didn't get the switch or may need another code, by id, and the ways they were asked in so far. They may
    /// show anything meanwhile. None yet for one that showed the computer already.
    private var trying: [String: [WorkspaceConfig.Input]] = [:]
    /// When each monitor was last asked to switch. What it told before that is old.
    private var askedAt: [String: Date] = [:]
    /// Those that tell the code they were just given, until it's clear that they stay: some repeat any code, and go back by
    /// themselves when there's no picture.
    private var onTrial: Set<String> = []
    /// Those that were asked in the same way again, because nobody could tell what they show.
    private var silent: Set<String> = []
    /// The computer whose input Sidelong is looking for, by trying several.
    @Published private(set) var searching: ComputerID?
    /// Monitors that became part of the workspace again, by id, and the input they had then, once it's known. That moves nothing:
    /// only a change does.
    private var joining: [String: Int?] = [:]
    /// The computers that could ever tell what a monitor shows, by monitor id.
    private var readers: [String: Set<ComputerID>] = [:]
    private let readQueue = DispatchQueue(label: "workspace.read", qos: .utility)
    /// Why the workspace moved or didn't: `log show --predicate 'category == "workspace"' --last 1h`. No names, only computers' ids.
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Sidelong", category: "workspace")

    init(store: WorkspaceStore) { self.store = store }

    /// There's another computer, so this replaces the setup file's shared monitor.
    var isActive: Bool { store.isActive }
    /// Those that move with the workspace.
    var monitors: [WorkspaceConfig.Monitor] { store.config.monitors.filter { $0.staysPut != true } }

    private func edit(_ monitor: WorkspaceConfig.Monitor, _ change: (inout WorkspaceConfig.Monitor) -> Void) {
        guard let i = store.config.monitors.firstIndex(where: { $0.id == monitor.id }) else { return }
        change(&store.config.monitors[i])
    }

    /// The computers to show a button for. Of two systems on one PC, only the one that runs.
    var computers: [ComputerID] {
        let all = store.config.computers.map(\.id)
        return [.mac] + all.filter { id in
            store.isConnected(id) || !all.contains { other in
                other != id && store.isConnected(other) && store.config.monitors.contains { $0.inputs[id] != nil && $0.inputs[id] == $0.inputs[other] }
            }
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        store.onChange = { [weak self] in self?.changed($0) }
        store.start()
        rules = WorkspaceRules(known: store.config.devices)
        (readings, sentRules, sentViews) = ([:], [:], [:])
        // Those that connected while only another module used the store.
        for (id, agent) in store.agents where agent.isConnected {
            changed(.connection(id, isConnected: true))
            changed(.devices(id, agent.devices, settling: true, visited: []))
            changed(.monitors(id))
        }
        inputs.onChange = { [weak self] in self?.devices($0, on: .mac, settling: $1) }
        inputs.onKey = { [weak self] in self?.key($0, on: .mac) }
        let center = NSWorkspace.shared.notificationCenter
        center.publisher(for: NSWorkspace.didWakeNotification).sink { [weak self] _ in
            guard let self else { return }
            // The first answers after this tell where the workspace is.
            rules.wokeUp()
            readings = [:]
            awaySince[.mac] = Date()
            lastRead = .distantPast
            inputs.wokeUp()
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.findMonitors() }.store(in: &subscriptions)
        store.$isSettingUp.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.sendRules() }.store(in: &subscriptions)
        // In another Mac's workspace, `MemberDevices` does this Mac's part.
        store.$isSettingUp.combineLatest(store.$config.map { !$0.computers.isEmpty }, store.member.$main.map { $0 == nil })
            .map { ($0 || $1) && $2 }.removeDuplicates()
            .receive(on: DispatchQueue.main)        // after the change, not during it
            .sink { [weak self] in self?.watch($0) }.store(in: &subscriptions)
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        store.onChange = nil
        subscriptions = []
        watch(false)
        store.stop()
    }

    /// Follows the devices while there's a workspace, or one is being made.
    private func watch(_ on: Bool) {
        guard on != (timer != nil) else { return }
        guard on else {
            timer?.invalidate()
            timer = nil
            check?.cancel()
            check = nil
            stopTrying()
            inputs.stop()
            return
        }
        inputs.watched = keyboards(on: .mac)
        inputs.start()
        findMonitors()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        // The agents read the monitors every second, and another Mac every few seconds. This Mac takes over while they get no
        // answer.
        let answered = monitors.allSatisfy { m in shows[m.id] == 0 || readings[m.id]?.contains { $0.key != .mac } ?? false }
        let someoneIsThere = store.config.computers.contains { store.isConnected($0.id) }
        let pause: TimeInterval = check != nil || store.isSettingUp ? 1 : answered || !someoneIsThere ? 10 : 2
        if Date().timeIntervalSince(lastRead) >= pause - 0.1 { readInputs() }
        if store.isSettingUp { learn() }
        inputs.noticePermission()
        if needsPermission != inputs.isBlocked { needsPermission = inputs.isBlocked }
        showWhereDevicesAre()
    }

    /// The user pressed a computer's button.
    func switchTo(_ computer: ComputerID) {
        // It's still finding out how. Starting over would take longer.
        guard computer != rules.current || !monitors.contains(where: { trying[$0.id] != nil && $0.inputs[computer]?.isGuess ?? false })
        else { return }
        // Again, when the last try didn't get everything there, or a monitor shows something that isn't in the workspace.
        let isElsewhere = monitors.contains { m in
            guard m.inputs[computer] != nil, let code = shows[m.id] else { return false }
            return !m.computers(showing: code).contains(computer)       // nor does 0, which tells nothing
        }
        perform(rules.move(to: computer, now: Date(), again: isElsewhere || problem != nil || !leftBehind.isEmpty))
    }

    /// `sidelong://displays/switch/<mac|pc|name>`.
    func handle(_ name: String) -> Bool {
        guard let id = Self.computer(named: name, among: store.config.computers, isConnected: { store.isConnected($0) }) else { return false }
        switchTo(id)
        return true
    }

    /// "mac" is this one and "pc" the first that's on and no Mac, unless one is called that.
    nonisolated static func computer(named name: String, among others: [WorkspaceConfig.Computer], isConnected: (ComputerID) -> Bool) -> ComputerID? {
        let name = name.lowercased()
        if name == "mac" { return .mac }
        if let called = others.first(where: { $0.name.lowercased() == name }) { return called.id }
        guard name == "pc" else { return nil }
        let pcs = others.filter { $0.os != "mac" }
        return (pcs.first { isConnected($0.id) } ?? pcs.first)?.id
    }

    // MARK: What the computers see

    private func changed(_ change: WorkspaceStore.Change) {
        switch change {
        case .connection(let id, let isConnected):
            Self.log.notice("\(id.raw, privacy: .public) \(isConnected ? "connected" : "is gone", privacy: .public)")
            (sentRules[id], sentViews[id]) = (nil, nil)
            if isConnected { rules.online.insert(id) } else {
                awaySince[id] = Date()
                rules.offline(id, now: Date())
                for m in readings.keys { readings[m]?[id] = nil }
            }
            // The welcome goes out first.
            DispatchQueue.main.async { [weak self] in self?.sendRules() }
        case .devices(let id, let list, let settling, let visited): devices(list, on: id, settling: settling, visited: visited)
        case .monitors(let id):
            findMonitors()
            let answers = monitors.compactMap { m in
                m.keys[id].map { key in (m.id, store.agents[id]?.monitors.first { $0.key == key }?.input) }
            }
            let away = answers.contains { $0.1 != nil } ? awaySince.removeValue(forKey: id) : nil
            for (monitor, code) in answers { heard(monitor, code, from: id, awaySince: away) }
        case .key(let id, let device): key(device, on: id)
        case .stayed(let id, let device): rules.stayed(device, on: id)      // `leftBehind` tells the user
        case .asked(let id): switchTo(id)
        case .removed(let id):
            rules.offline(id, now: Date())
            rules.known = store.config.devices
            if let failed, failed.target == id || !monitors.contains(where: { $0.id == failed.monitor }) { self.failed = nil }
        }
        update()
    }

    private func devices(_ list: [InputDevice], on computer: ComputerID, settling: Bool, visited: [InputDevice] = []) {
        let before = rules.known.count
        Self.log.notice("\(computer.raw, privacy: .public) has \(list.count) devices\(settling ? ", settling" : "", privacy: .public)")
        perform(rules.devices(list, on: computer, settling: settling, visited: visited, now: Date()))
        // The keyboard whose key presses counted in the older setup file keeps doing so.
        if computer == .mac, rules.known.count > before, let name = DisplaysSetup.current?.macKeyboard {
            for i in before..<rules.known.count where rules.known[i].device.name.contains(name) { rules.known[i].keysCount = true }
        }
        update()
    }

    private func key(_ device: String, on computer: ComputerID) { perform(rules.key(on: computer, device: device, now: Date())) }

    /// Copies what the rules learned to the config and the screen. Cheap: it only assigns what changed.
    private func update() {
        if rules.known != store.config.devices { store.config.devices = rules.known }
        if current != rules.current { current = rules.current }
        showWhereDevicesAre()
        sendRules()
    }

    private func showWhereDevicesAre() {
        let left = rules.leftBehind(now: Date()).map { LeftBehind(name: $0.device.title, kind: $0.device.kind, place: $0.place) }
        if left != leftBehind { leftBehind = left }
        if away != rules.away { away = rules.away }
    }

    // MARK: Moving

    private func perform(_ move: WorkspaceRules.Move?) {
        guard let move else { return }
        Self.log.notice("moves to \(move.to.raw, privacy: .public), sending \(move.send.count) devices")
        failed = nil
        stopTrying()
        joining = [:]
        for m in monitors {
            guard let input = m.inputs[move.to], input.isGuess else { continue }
            // The wrong code would take away one that shows the computer already.
            let since = (askedAt[m.id] ?? .distantPast).addingTimeInterval(WorkspaceRules.settling)
            let isTold = readings[m.id]?.values.contains { $0.at > since && m.computers(showing: $0.code).contains(move.to) } ?? false
            // The Mac's last answer can be from before the user pressed the monitor's own buttons.
            let isLatest = shows[m.id].map { m.computers(showing: $0).contains(move.to) } ?? false
            trying[m.id] = isTold && isLatest ? [] : [input]
        }
        showMonitors(move.to)
        for s in move.send {
            if s.computer == .mac {
                inputs.send(s.device, to: s.host) { [weak self] _ in self?.rules.stayed(s.device, on: .mac) }
            } else {
                store.send("send", encoding: AgentMessage.Send(device: s.device, host: s.host), to: s.computer)
            }
        }
        confirmLater(move.to, since: Date())
        update()
    }

    /// `ways`: only these monitors, by id, and how to select the input on each.
    private func showMonitors(_ computer: ComputerID, ways: [String: WorkspaceConfig.Input] = [:]) {
        for m in monitors {
            guard let input = ways.isEmpty ? m.inputs[computer] : ways[m.id] else { continue }
            if ways.isEmpty, trying[m.id]?.isEmpty ?? false { continue }
            askedAt[m.id] = Date()
            // Some monitors only listen to the computer they show, so every computer that has it asks for the same input.
            for (id, key) in m.keys { store.send("switch", encoding: AgentMessage.Switch(monitor: key, code: input.write, lg: input.lg), to: id) }
            screens.select(input, on: m.identity)
        }
    }

    private func confirmLater(_ target: ComputerID, since: Date) {
        check?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.confirm(target, since: since) } }
        check = work
        DispatchQueue.main.asyncAfter(deadline: .now() + WorkspaceRules.settling + 1, execute: work)
    }

    /// A monitor that still shows another computer didn't get the switch: it's asked again, in other ways if there are any.
    /// The one that works is kept. If none does, the workspace is where the monitor is.
    private func confirm(_ target: ComputerID, since: Date) {
        check = nil
        guard rules.current == target else { return stopTrying() }
        var waits = false
        var again: [String: WorkspaceConfig.Input] = [:], stuck: [(monitor: WorkspaceConfig.Monitor, shows: ComputerID?)] = []
        let isRepeat = !silent.isEmpty
        for m in monitors {
            // It got there, and only another one was asked again. The user may have gone on with its own buttons since.
            if isRepeat, trying[m.id] == nil, !rules.isOnItsWay(m.id, now: Date()) { continue }
            let sent = trying[m.id] ?? m.inputs[target].map { [$0] } ?? []
            // The Mac's answer may be from before the switch. An agent's holds until it says otherwise.
            let codes = (readings[m.id] ?? [:]).filter { $0.key != .mac || $0.value.at > since }.map(\.value.code)
            let tells = readers[m.id]?.contains(target) ?? false
            let outcome = m.outcome(after: sent, to: target, codes: codes, isOn: store.isConnected(target), tells: tells, isMac: store.computer(target)?.os == "mac",
                                    wasSilent: silent.contains(m.id))
            Self.log.notice("monitor tells \(codes, privacy: .public) after \(sent.count) tries: \(String(describing: outcome), privacy: .public)")
            switch outcome {
            case .arrived(var way):
                if way.isGuess, !sent.isEmpty, onTrial.insert(m.id).inserted {
                    (trying[m.id], waits) = (sent, true)
                    continue
                }
                trying[m.id] = nil
                rules.saw(target, on: m.id)
                guard !sent.isEmpty else { continue }
                if way.isGuess { way.works = true }
                if way != m.inputs[target] { edit(m) { $0.use(way, for: target) } }
            case .tryNext(let way) where codes.isEmpty && sent == [way] && !rules.isOnItsWay(m.id, now: Date()):
                trying[m.id] = nil      // it was there, and the user went on to something else, such as a game console
            case .tryNext(let way):
                if codes.isEmpty, sent == [way] { silent.insert(m.id) } else { silent.remove(m.id) }
                (again[m.id], trying[m.id]) = (way, sent + [way])
                onTrial.remove(m.id)
                if m.inputs[target]?.isGuess ?? false, store.isConnected(target) { searching = target }
            case .stuck:
                // The user may have switched the monitor while Sidelong was finding out. It looks again next time.
                if !silent.contains(m.id), let i = m.inputs[target], i.works == true, store.isConnected(target) { edit(m) { $0.use(.init(write: i.read), for: target) } }
                stuck.append((m, codes.lazy.compactMap { self.computer(on: m, showing: $0) }.first))
            case .unknown:
                // One that was asked twice isn't asked again while another monitor still is.
                if sent.count < 2 { trying[m.id] = nil }
            }
        }
        update()        // the agents need to know the way that works
        if !again.isEmpty { showMonitors(target, ways: again) }
        guard again.isEmpty, !waits else { return confirmLater(target, since: Date()) }
        stopTrying()
        guard let (m, actual) = stuck.first else { return failed = nil }
        let wasThere = store.isConnected(target)
        // Some monitors only listen to the computer they show. If that one is away, it's asked once it's back.
        if let actual, store.isConnected(actual) {
            perform(rules.monitorShows(actual, on: m.id, now: Date()))
            check?.cancel()
            (check, trying) = (nil, [:])
        }
        failed = .init(monitor: m.id, target: target, wasThere: wasThere, text: "\(m.identity.name) didn't switch to \(store.name(of: target)). Try again.")
    }

    /// Ends the search for a way to switch the monitors.
    private func stopTrying() { (trying, onTrial, silent, searching) = ([:], [], [], nil) }

    private func sendRules() {
        let receivers = rules.known.filter(\.isSwitchedReceiver).map(\.device.receiverUnit).sorted()
        for c in store.config.computers where store.isConnected(c.id) {
            var codes: [String: [String: Int]] = [:]
            for m in monitors { if let key = m.keys[c.id], let i = m.inputs[c.id] { codes[key] = ["write": i.write, "read": i.read, "lg": i.lg ?? 0] } }
            let body: [String: Any] = ["inputs": codes, "keys": keyboards(on: c.id).sorted(), "receivers": receivers]
            guard let data = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys), sentRules[c.id] != data else { continue }
            sentRules[c.id] = data
            store.send("rules", body, to: c.id)
        }
        for c in store.config.computers where c.os == "mac" && store.isConnected(c.id) {
            let all = computers.map { id in
                AgentMessage.Workspace.Computer(id: id, name: id == .mac ? WorkspaceStore.macName : store.name(of: id),
                                                os: store.computer(id)?.os ?? "mac", isOn: store.isConnected(id))
            }
            let view = AgentMessage.Workspace(computers: all, current: current, you: c.id, isSettingUp: store.isSettingUp)
            guard sentViews[c.id] != view else { continue }
            sentViews[c.id] = view
            store.send("workspace", encoding: view, to: c.id)
        }
        let mine = keyboards(on: .mac)
        if inputs.watched != mine { inputs.watched = mine }
    }

    /// The keyboards on a computer whose key presses count.
    private func keyboards(on computer: ComputerID) -> Set<String> {
        Set(rules.known.filter { $0.keysCount && $0.place == computer }.map(\.device.id))
    }

    // MARK: Monitors

    /// Finds which of this Mac's monitors the agents have too.
    private func findMonitors() {
        screens.update()
        var config = store.config, maybes: [Maybe] = []
        for (id, agent) in store.agents.sorted(by: { $0.key.raw < $1.key.raw }) {
            for theirs in agent.monitors {
                guard !config.monitors.contains(where: { $0.keys[id] == theirs.key }) else { continue }
                let mine = config.monitors.map(\.identity) + screens.all.filter { s in !config.monitors.contains { $0.identity == s } }
                if let same = mine.first(where: { $0.match(theirs.identity) == .same }) {
                    share(same, with: id, theirs.key, &config)
                } else if let like = mine.first(where: { $0.match(theirs.identity) == .maybe }) {
                    let maybe = Maybe(monitor: like, computer: id, key: theirs.key)
                    if !config.notShared.contains(maybe.id) { maybes.append(maybe) }
                }
            }
        }
        if config != store.config { store.config = config }
        if maybes != self.maybes { self.maybes = maybes }
    }

    private func share(_ monitor: MonitorIdentity, with id: ComputerID, _ key: String, _ config: inout WorkspaceConfig) {
        if let i = config.monitors.firstIndex(where: { $0.identity == monitor }) { config.monitors[i].keys[id] = key; return }
        var new = WorkspaceConfig.Monitor(identity: monitor, keys: [id: key])
        // The older setup file knows its inputs, for a PC.
        if store.computer(id)?.os != "mac", let old = DisplaysSetup.current, monitor.name.contains(old.monitor) || old.monitor.contains(monitor.name) {
            new.inputs = [.mac: .init(write: old.macInput, read: old.macInputReads), id: .init(write: old.pcInput, read: old.pcInputReads)]
        }
        config.monitors.append(new)
    }

    /// The user's answer about a monitor without a serial number.
    func answer(_ maybe: Maybe, isSame: Bool) {
        if isSame { share(maybe.monitor, with: maybe.computer, maybe.key, &store.config) } else { store.config.notShared.append(maybe.id) }
        findMonitors()
    }

    private func readInputs() {
        guard !reading, !monitors.isEmpty else { return }
        reading = true
        lastRead = Date()
        let names = monitors.compactMap { m in screens.ddcName(m.identity).map { (m.id, $0) } }
        readQueue.async {
            let found = names.map { id, name in (id, Result { try DDC.readInput(name) }) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.reading = false
                    guard self.timer != nil else { return }
                    // A read without an answer says nothing: through a MacBook's HDMI port that's half of them.
                    let answers = found.compactMap { id, code in (try? code.get()).map { (id, $0) } }
                    let noLink = Set(found.filter { id, code in
                        if case .failure = code { self.monitors.contains { $0.id == id && self.screens.connected.contains($0.identity) } } else { false }
                    }.map(\.0))
                    if noLink != self.unreachable { self.unreachable = noLink }
                    for (id, code) in found { self.misses[id] = (try? code.get()) != nil ? 0 : (self.misses[id] ?? 0) + 1 }
                    let silent = Set(self.misses.filter { $0.value >= 3 }.map(\.key))
                    if silent != self.unanswered { self.unanswered = silent }
                    guard !answers.isEmpty else { return }
                    let away = self.awaySince.removeValue(forKey: .mac)
                    for (id, code) in answers { self.heard(id, code, from: .mac, awaySince: away) }
                    self.update()
                }
            }
        }
    }

    /// What a computer read from a shared monitor; nil when its agent gets no answer any more.
    private func heard(_ monitor: String, _ code: Int?, from computer: ComputerID, awaySince: Date? = nil) {
        // The user may have left it out while it was read.
        guard let m = monitors.first(where: { $0.id == monitor }) else { return }
        // An older agent tells more than the byte that counts.
        let code = code.map { $0 & 0xFF }
        if let code, shows[monitor] != code { shows[monitor] = code }
        misses[monitor] = code == nil ? (misses[monitor] ?? 0) + 1 : 0
        if ((misses[monitor] ?? 0) >= 3) != unanswered.contains(monitor) { unanswered.formSymmetricDifference([monitor]) }
        // No input has the code 0: some LG monitors answer it whatever they show.
        guard let code, code != 0 else {
            if readings[monitor]?.removeValue(forKey: computer) != nil { Self.log.notice("\(computer.raw, privacy: .public) gets no answer") }
            // Many only answer the computer they show, so it may be on this Mac now.
            if computer != .mac { lastRead = .distantPast }
            return
        }
        let before = readings[monitor]?[computer]?.code
        if before != code { Self.log.notice("\(computer.raw, privacy: .public) reads input \(code)") }
        readings[monitor, default: [:]][computer] = (code, Date())
        readers[monitor, default: []].insert(computer)
        let isJoining = joining[monitor].map { $0 == nil || $0 == code } ?? false
        joining[monitor] = isJoining ? .some(code) : nil
        guard let shown = self.computer(on: m, showing: code) else { return }
        rules.saw(shown, on: monitor)
        if isJoining, rules.current != nil { return }
        if let failed, failed.monitor == monitor, failed.target == shown { self.failed = nil }
        if let awaySince, let current = rules.current, m.inputs[current] != m.inputs[shown], trying[monitor]?.allSatisfy({ $0 == m.inputs[current] }) ?? true,
           rules.missedMove(shown, on: monitor, awaySince: awaySince, now: Date()) {
            // The others that didn't get there can be switched now too, but not one that's being asked in another way.
            var ways: [String: WorkspaceConfig.Input] = [:]
            for m in monitors where rules.isOnItsWay(m.id, now: Date()) && (trying[m.id].map { $0.last == m.inputs[current] } ?? true) {
                (ways[m.id], trying[m.id]) = (m.inputs[current], nil)
            }
            if !ways.isEmpty { showMonitors(current, ways: ways) }
            return confirmLater(current, since: Date())
        }
        if trying[monitor] != nil, shown != rules.current { return }
        // One computer's old answer can come after another's new one: only a change counts. Except on a monitor that only
        // answers the computer it shows. Then the Mac's answer is the only one, and tells that the monitor is back. Unless it
        // never left, because it has no input for the computer that the workspace is on.
        let hasLeft = rules.current.flatMap { m.inputs[$0] }.map { $0 != m.inputs[.mac] } ?? false
        let isBack = computer == .mac && shown == .mac && check == nil && readings[monitor]?.count == 1 && hasLeft
        guard before != code || rules.current == nil || isBack else { return }
        perform(rules.monitorShows(shown, on: monitor, now: Date()))
    }

    private func computer(on m: WorkspaceConfig.Monitor, showing code: Int) -> ComputerID? {
        let all = m.computers(showing: code)
        return all.first { $0 == rules.current && store.isConnected($0) } ?? all.first(where: store.isConnected)
            ?? all.first { $0 == rules.current } ?? all.first
    }

    // MARK: Learning the inputs

    /// Computers whose input on a monitor isn't known yet.
    func missing(_ m: WorkspaceConfig.Monitor) -> [ComputerID] {
        store.config.computers(sharing: m).filter { m.inputs[$0] == nil }
    }

    /// Whether the user has to tell which computer the monitor shows now: nobody else can.
    func asks(_ m: WorkspaceConfig.Monitor) -> Bool {
        guard let code = shows[m.id], code != 0, !missing(m).isEmpty else { return false }
        return !m.computers(showing: code).contains(where: store.isConnected)
    }

    /// The user's answer.
    func shows(_ computer: ComputerID, on m: WorkspaceConfig.Monitor) {
        guard let code = shows[m.id] else { return }
        edit(m) { $0.inputs[computer] = input(m, code) }
        if rules.current == nil { _ = rules.monitorShows(computer, now: Date()) }
        update()
    }

    /// Once the others are known, a new input can only be the last one's. It has to stay for a moment: the monitor's own
    /// buttons can pass others on the way.
    private func learn() {
        for m in monitors {
            let missing = missing(m)
            // Not during a switch: Sidelong's own attempts can pass others too.
            guard check == nil, !m.inputs.isEmpty, missing.count == 1, store.isConnected(missing[0]), let code = shows[m.id], code != 0,
                  !m.computers(showing: code).contains(where: store.isConnected) else {
                candidates[m.id] = nil
                continue
            }
            if candidates[m.id]?.code != code { candidates[m.id] = (code, Date()) }
            guard let since = candidates[m.id]?.since, Date().timeIntervalSince(since) >= 4 else { continue }
            candidates[m.id] = nil
            edit(m) { $0.inputs[missing[0]] = input(m, code) }
            perform(rules.monitorShows(missing[0], on: m.id, now: Date()))
        }
    }

    /// The other system of a PC has the same input, whose code to select it may be known to differ.
    private func input(_ m: WorkspaceConfig.Monitor, _ code: Int) -> WorkspaceConfig.Input {
        m.computers(showing: code).first.flatMap { m.inputs[$0] } ?? .init(write: code)
    }

    /// The computers whose input the user has to choose: the monitor doesn't tell what it shows, or needs another code to
    /// switch than the one it tells.
    func toChoose(_ m: WorkspaceConfig.Monitor) -> [ComputerID] {
        if let failed, failed.wasThere, failed.monitor == m.id { return [failed.target] }
        return shows[m.id] == 0 ? missing(m) : []
    }

    func choices(_ m: WorkspaceConfig.Monitor, for computer: ComputerID) -> [WorkspaceConfig.Monitor.Choice] {
        m.choices(for: computer, tellsNothing: shows[m.id] == 0)
    }

    /// The user's answer.
    func choose(_ choice: WorkspaceConfig.Monitor.Choice, for computer: ComputerID, on m: WorkspaceConfig.Monitor) {
        edit(m) { $0.use(choice.input, for: computer) }
        if failed?.monitor == m.id { failed = nil }
        update()
    }

    /// Learns a monitor's inputs again.
    func forgetInputs(_ id: String) {
        guard let m = monitors.first(where: { $0.id == id }) else { return }
        edit(m) { $0.inputs = [:] }
        if failed?.monitor == id { failed = nil }
    }

    /// Whether a shared monitor shows another computer now. Some then don't answer this Mac.
    func isAway(_ identity: MonitorIdentity) -> Bool {
        monitors.contains { m in
            guard m.identity.match(identity) != .different, let code = shows[m.id], code != 0 else { return false }
            return !m.computers(showing: code).contains(.mac)
        }
    }

    /// Whether a monitor stays as it is when the workspace moves.
    func setStaysPut(_ id: String, _ on: Bool) {
        guard let m = store.config.monitors.first(where: { $0.id == id }) else { return }
        edit(m) { $0.staysPut = on ? true : nil }
        (shows[id], readings[id], trying[id], candidates[id]) = (nil, nil, nil, nil)
        joining[id] = on ? nil : .some(nil)
        if failed?.monitor == id { failed = nil }
        if !on {
            // An agent only tells what's new.
            for (computer, key) in m.keys { heard(id, store.agents[computer]?.monitors.first { $0.key == key }?.input, from: computer) }
        }
        update()
    }

    // MARK: Devices

    /// Easy-Switch devices that have never been on one of the computers, so they can't be sent there yet.
    var toLearn: [(device: InputDevice, missing: ComputerID)] {
        rules.toLearn([.mac] + store.config.computers.map(\.id).filter(store.isConnected))
    }

    func setKeysCount(_ id: UUID, _ on: Bool) {
        guard let i = rules.known.firstIndex(where: { $0.id == id }) else { return }
        rules.known[i].keysCount = on
        if on, rules.known[i].place == .mac, !InputMonitoring.isAllowed { InputMonitoring.request() }
        update()
    }

    func forget(_ id: UUID) {
        rules.known.removeAll { $0.id == id }
        update()
    }
}
