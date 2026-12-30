import AppKit
import Combine

/// This Mac's monitors, keyboards, mice and AI sessions, for the workspace of another Mac that it joined (`WorkspaceMember`):
/// it tells about them and switches them when the main Mac asks. The agent does the same on Linux and Windows (agent/agent.go).
@MainActor
final class MemberDevices: ObservableObject {
    let member: WorkspaceMember
    /// macOS doesn't let Sidelong switch the Logitech devices, or see the key presses that count.
    @Published private(set) var needsPermission = false

    private let agents: AgentStore
    private let inputs = MacInputs()
    private var screens = MacScreens()
    private var subscriptions: [AnyCancellable] = []
    private var sessionUpdates: AnyCancellable?
    private var timer: Timer?

    private var readings = MonitorReadings()
    private var told: [AgentMessage.Monitors.Monitor] = []
    private var isReading = false
    private var displaysSleep = false
    private let readQueue = DispatchQueue(label: "workspace.read", qos: .utility)

    private var devices: [InputDevice] = []
    /// Came here while the main Mac couldn't be reached.
    private var visited: [InputDevice] = []
    private var lastKey: [String: Date] = [:]
    private var tools: [String] = []
    private var toolsReadAt = Date.distantPast

    init(member: WorkspaceMember, agents: AgentStore) {
        self.member = member
        self.agents = agents
    }

    func start() {
        guard subscriptions.isEmpty else { return }
        member.onEvent = { [weak self] in self?.happened($0) }
        inputs.onChange = { [weak self] in self?.devicesChanged($0, settling: $1) }
        inputs.onKey = { [weak self] in self?.keyPressed($0) }
        member.$main.map { $0 != nil }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.watch($0) }.store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification).sink { [weak self] _ in
            guard let self, timer != nil else { return }
            readings.forget(now: Date())
            inputs.wokeUp()
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).sink { [weak self] _ in
            guard let self, timer != nil else { return }
            // A monitor may be back.
            screens.update()
            readings.changed(Set(screens.connected.map(key)), now: Date())
            tellMonitors()
        }.store(in: &subscriptions)
    }

    func stop() {
        guard !subscriptions.isEmpty else { return }
        subscriptions = []
        member.onEvent = nil
        watch(false)
    }

    /// A computer's button while this Mac is in another one's workspace.
    func switchTo(_ computer: ComputerID) {
        guard canSwitch(to: computer) else { return }
        if member.isConnected { member.move(to: computer) } else { take() }
    }

    /// Without the main Mac, this one can only bring the monitors here: it doesn't know the others' inputs.
    func canSwitch(to computer: ComputerID) -> Bool { member.isConnected || member.isThisMac(computer) }

    /// `sidelong://displays/switch/<mac|pc|name>`.
    func handle(_ name: String) -> Bool {
        let name = name.lowercased()
        let all = member.computers
        guard let c = name == "mac" ? all.first(where: { member.isThisMac($0.id) }) : all.first(where: { $0.name.lowercased() == name })
            ?? (name == "pc" ? all.first { $0.os != "mac" && $0.isOn } ?? all.first { $0.os != "mac" } : nil) else { return false }
        switchTo(c.id)
        return true
    }

    private func watch(_ on: Bool) {
        guard on != (timer != nil) else { return }
        guard on else {
            timer?.invalidate()
            timer = nil
            sessionUpdates = nil
            agents.stop()
            inputs.stop()
            (readings, told, devices, visited) = (MonitorReadings(), [], [], [])
            needsPermission = false
            return
        }
        inputs.watched = Set(member.main?.rules.keys ?? [])
        inputs.start()
        screens.update()
        agents.start()
        sessionUpdates = agents.$sessions.combineLatest(agents.$hasScanned).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.tellSessions() }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        if member.isConnected { happened(.connected) }
    }

    private func tick() {
        readInputs()
        inputs.noticePermission()
        if needsPermission != inputs.isBlocked { needsPermission = inputs.isBlocked }
    }

    private func happened(_ event: WorkspaceMember.Event) {
        guard timer != nil else { return }
        switch event {
        case .connected:
            // What's here already didn't just arrive.
            let gone = visited.filter { v in !devices.contains { $0.id == v.id } }
            member.send("devices", encoding: AgentMessage.Devices(devices, settling: true, visited: gone))
            visited = []
            // The main Mac may have switched the monitors meanwhile, and would take an old answer for a new switch.
            readings.forget(now: Date())
            told = []
            tellMonitors()
            tellSessions()
        case .disconnected: break
        case .rules: inputs.watched = Set(member.main?.rules.keys ?? [])
        case .select(let monitor, let input): select(monitor, input)
        case .send(let device, let host):
            inputs.send(device, to: host) { [weak self] _ in _ = self?.member.send("stayed", encoding: AgentMessage.DeviceName(device: device)) }
        }
    }

    // MARK: Keyboards and mice

    private func devicesChanged(_ list: [InputDevice], settling: Bool) {
        let new = list.filter { d in !devices.contains { $0.id == d.id } }
        devices = list
        guard !member.send("devices", encoding: AgentMessage.Devices(list, settling: settling)), !settling, !new.isEmpty else { return }
        visited += new.filter { d in !visited.contains { $0.id == d.id } }
        let moving = member.main?.rules.receivers ?? []
        if new.contains(where: { d in d.isReceiver != true || moving.contains(where: d.isReceiver) }) { take() }
    }

    private func keyPressed(_ device: String) {
        guard Date().timeIntervalSince(lastKey[device] ?? .distantPast) > 0.5 else { return }
        lastKey[device] = Date()
        if !member.send("key", encoding: AgentMessage.DeviceName(device: device)) { take(unlessHere: true) }
    }

    // MARK: Monitors

    /// Whether a shared monitor shows another computer now. Not every monitor tells.
    func isAway(_ m: MonitorIdentity) -> Bool {
        guard let here = member.main?.rules.inputs[key(m)]?.read, let code = readings.shows[key(m)], code != 0 else { return false }
        return code != here
    }

    private func key(_ m: MonitorIdentity) -> String { "\(m.maker)-\(m.product)-\(m.serial)-\(m.name)" }

    /// Brings the shared monitors here without the main Mac, which is asleep or gone. With it, that one decides.
    private func take(unlessHere: Bool = false) {
        for (key, input) in member.main?.rules.inputs ?? [:] where !unlessHere || readings.isElsewhere(key, here: input.read, now: Date()) {
            select(key, input)
        }
    }

    private func select(_ key: String, _ input: WorkspaceConfig.Input) {
        guard let monitor = screens.all.first(where: { self.key($0) == key }), screens.select(input, on: monitor) else { return }
        readings.asked(key, now: Date())
    }

    /// Only the shared monitors are read, and none while the displays sleep.
    private func readInputs() {
        let areAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        if areAsleep, !displaysSleep {
            // The main Mac would go on believing the last answer.
            readings.forget(now: Date())
            tellMonitors()
        }
        displaysSleep = areAsleep
        guard !areAsleep, !isReading, let rules = member.main?.rules else { return }
        let now = Date(), isSettingUp = member.workspace?.isSettingUp ?? false
        let due = screens.connected.filter { m in
            (isSettingUp || rules.inputs[key(m)] != nil) && readings.isDue(key(m), isConnected: member.isConnected, isSettingUp: isSettingUp, now: now)
        }
        let names = due.compactMap { m in screens.ddcName(m).map { (key(m), $0) } }
        guard !names.isEmpty else { return }
        isReading = true
        for (key, _) in names { readings.triedAt[key] = now }
        readQueue.async {
            let found = names.map { ($0.0, try? DDC.readInput($0.1)) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.isReading = false
                    guard self.timer != nil else { return }
                    for (key, code) in found { self.readings.read(key, code, since: now) }
                    self.tellMonitors()
                }
            }
        }
    }

    private func tellMonitors() {
        let now = screens.connected.map { m in
            AgentMessage.Monitors.Monitor(key: key(m), maker: m.maker, product: m.product, serial: m.serial, name: m.name, input: readings.shows[key(m)])
        }
        if now != told, member.send("monitors", encoding: AgentMessage.Monitors(list: now)) { told = now }
    }

    // MARK: AI sessions

    private func tellSessions() {
        guard agents.hasScanned, member.isConnected else { return }
        if Date().timeIntervalSince(toolsReadAt) > 300 { (tools, toolsReadAt) = (AgentSources.installed(), Date()) }
        member.send("sessions", encoding: AgentMessage.SessionList(list: agents.sessions.map(AgentMessage.Session.init), tools: tools))
    }
}

/// What this Mac's monitors last told, by what it calls them, and when to ask again.
struct MonitorReadings: Equatable {
    /// The input a monitor shows. Nil when it doesn't answer.
    private(set) var shows: [String: Int] = [:]
    var triedAt: [String: Date] = [:]
    /// Reads in a row without an answer: through a MacBook's HDMI port, that's half of them.
    private var misses: [String: Int] = [:]
    private var askedAt: [String: Date] = [:]
    private var freshSince = Date.distantPast

    /// What the monitors told before this may not be true any more.
    mutating func forget(now: Date) {
        changed([], now: now)
    }

    /// Other monitors are connected now. One that comes back may show something else than before, so it's asked at once.
    mutating func changed(_ connected: Set<String>, now: Date) {
        shows = shows.filter { connected.contains($0.key) }
        (misses, triedAt, freshSince) = ([:], [:], now)
    }

    /// A monitor was just asked to switch.
    mutating func asked(_ key: String, now: Date) { (askedAt[key], misses[key]) = (now, 0) }

    /// It shows another computer, as far as this Mac knows, and wasn't just asked to come.
    func isElsewhere(_ key: String, here: Int, now: Date) -> Bool { shows[key] != here && sinceAsked(key, now) > 6 }

    private func sinceAsked(_ key: String, _ now: Date) -> TimeInterval { now.timeIntervalSince(askedAt[key] ?? .distantPast) }

    /// Often during a switch, once the monitor had time for it, and during the setup.
    func isDue(_ key: String, isConnected: Bool, isSettingUp: Bool, now: Date) -> Bool {
        let asked = sinceAsked(key, now)
        guard asked > 1.5 else { return false }
        let pause: TimeInterval = asked < 10 || isSettingUp ? 1 : !isConnected ? 10 : misses[key, default: 0] >= 4 ? 5 : 3
        return now.timeIntervalSince(triedAt[key] ?? .distantPast) >= pause - 0.1
    }

    /// The answer to a read that began at `start`.
    mutating func read(_ key: String, _ code: Int?, since start: Date) {
        guard start >= freshSince, start >= askedAt[key] ?? .distantPast else { return }
        guard code == nil else { return (shows[key], misses[key]) = (code, 0) }
        misses[key, default: 0] += 1
        // One lost answer is normal. More, and the last one may not be true any more, least of all after a switch.
        if misses[key, default: 0] >= (sinceAsked(key, start) < 10 ? 2 : 4) { shows[key] = nil }
    }
}
