import SwiftUI
import AppKit
import Combine

/// The screen setup: brightness and contrast of the connected displays and, when the user has set up a shared monitor
/// (DisplaysSetup), which computer it's showing, with buttons to switch it either way.
@MainActor
final class DisplaysModule: MonitorModule, ObservableObject {
    let id = "displays"
    let title = "Displays & Workspace"
    let symbol = "display.2"

    /// The computers of this desk, when the user has set them up. It then takes the place of a shared monitor from the
    /// older setup file.
    let workspace: WorkspaceSwitcher
    let shared: SharedMonitorSwitcher
    var store: WorkspaceStore { workspace.store }
    /// This Mac's part in another Mac's workspace, when it joined one.
    let devices: MemberDevices
    /// This Mac's AI sessions, for the marks on the computers' buttons.
    let agents: AgentStore
    private var watchesAgents = false
    var member: WorkspaceMember { store.member }
    var isMember: Bool { member.main != nil }
    /// The user hasn't said yet whether there are other computers.
    @Published private(set) var asksForComputers = !UserDefaults.standard.bool(forKey: "displays.askedForComputers")
    private var workspaceChanges: [AnyCancellable] = []

    @Published private(set) var screens: [ScreenInfo] = []
    /// Brightness/contrast (0–100) by screen (`ScreenInfo.key`) as last set or read; a missing value isn't known yet.
    @Published private(set) var levels: [String: [LevelControl: Int]] = [:]
    /// Night Shift as last checked; nil if it can't be read (then it's always day).
    @Published private(set) var nightShift: Bool?
    /// Night levels apply while Night Shift is on, day levels otherwise.
    var isNight: Bool { nightShift ?? false }
    enum LevelProblem {
        /// Its connection doesn't let Sidelong talk to it, as on a DisplayLink dock or AirPlay.
        case noLink
        /// It never answers. In most monitors that's a setting of their own.
        case silent
    }
    /// Why a screen's levels can't be changed, by screen.
    @Published private(set) var levelProblems: [String: LevelProblem] = [:]
    /// Controls that a monitor says it doesn't have.
    @Published private var missingControls: Set<LevelKey> = []
    /// Rounds in a row in which a screen gave no answer, and when the last one was.
    private var silentRounds: [String: (count: Int, last: Date)] = [:]
    /// Screens that answered since Sidelong runs, so one that goes silent is just asleep or shows another computer.
    private var haveAnswered: Set<String> = []
    /// What a screen may not have got, because it didn't answer.
    private var missedLevels: Set<LevelKey> = []
    private var timer: Timer?
    private var screenChanges: AnyCancellable?
    /// Level reads and writes, one at a time. While a slider is dragged only the latest value waits to be written.
    private let levelQueue = DispatchQueue(label: "displays.levels", qos: .userInitiated)
    private struct LevelKey: Hashable { let screen: String; let control: LevelControl }
    private var pendingLevels: [LevelKey: (LevelBackend, Int)] = [:]
    private var writingLevels: Set<LevelKey> = []
    private var lastLevelWrite: [LevelKey: Date] = [:]
    private var lastLevelRead = Date.distantPast
    private var readingLevels = false
    /// The screens changed while they were being read.
    private var readsAgain = false
    /// Monitors whose brightness was set since they were last read.
    private var unsettled: Set<String> = []
    /// What to do once the monitors have told how bright they are.
    private var waiting: [@MainActor () -> Void]?
    private var profiles = LevelProfiles(.standard)
    /// Reads the Mac's own screen often, because macOS doesn't tell when its brightness changes.
    private var macTimer: Timer?
    private var macFollower = MacFollower(at: nil)
    private var isReadingMac = false
    private let macQueue = DispatchQueue(label: "displays.mac", qos: .utility)
    /// The other screens get brighter and darker with the Mac's own.
    @Published var followsMac = UserDefaults.standard.object(forKey: "displays.followsMac") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(followsMac, forKey: "displays.followsMac")
            // The Mac's screen went its own way until now, so nothing should jump.
            if followsMac { profiles.forgetMac() }
            watchMac()
        }
    }
    let keys = LevelKeys()

    init(workspace store: WorkspaceStore, agents: AgentStore) {
        self.agents = agents
        workspace = WorkspaceSwitcher(store: store)
        shared = SharedMonitorSwitcher(workspace: workspace)
        devices = MemberDevices(member: store.member, agents: agents)
        for change in [workspace.objectWillChange.eraseToAnyPublisher(), store.member.objectWillChange.eraseToAnyPublisher(),
                       devices.objectWillChange.eraseToAnyPublisher(), shared.objectWillChange.eraseToAnyPublisher(), store.$config.removeDuplicates().map { _ in }.eraseToAnyPublisher(),
                       store.$isUnreadable.removeDuplicates().map { _ in }.eraseToAnyPublisher(),
                       store.$isSettingUp.removeDuplicates().map { _ in }.eraseToAnyPublisher(),
                       store.$requests.map(\.isEmpty).removeDuplicates().map { _ in }.eraseToAnyPublisher()] {
            change.sink { [weak self] in self?.objectWillChange.send() }.store(in: &workspaceChanges)
        }
        keys.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &workspaceChanges)
        store.$config.map { !$0.computers.isEmpty }.combineLatest(store.member.$main.map { $0 != nil }).map { $0 || $1 }
            .removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.workspaceTurned() }.store(in: &workspaceChanges)
    }

    /// What to call a computer of the workspace that this Mac joined.
    func name(_ c: AgentMessage.Workspace.Computer) -> String { member.isThisMac(c.id) ? "This Mac" : c.name }

    /// The setup lies in front while the user is at it.
    var cards: [BoardCard] {
        if store.isSettingUp {
            let end: @MainActor () -> Undo? = { [store] in
                store.endSetup()
                return { store.beginSetup() }
            }
            return [BoardCard(id: "\(id).setup", rank: .setup, swipe: isAddingComputer ? nil : .clear("Done", end)) { isOpen, _ in
                !isOpen ? AnyView(SetupCard { SetupTitle() })
                    : self.isMember ? AnyView(MemberSetup(member: self.member, devices: self.devices, store: self.store))
                    : AnyView(WorkspaceSetup(workspace: self.workspace, store: self.store, member: self.member))
            }]
        }
        guard asksForComputers, !workspace.isActive, !isMember, !store.isUnreadable else { return [] }
        return [BoardCard(id: "\(id).offer", rank: .facts, swipe: .clear("Not Now", declineWorkspace)) { isOpen, _ in AnyView(WorkspaceOffer(module: self, isOpen: isOpen)) }]
    }

    /// Then the setup only closes with Done, because nobody could take that back.
    var isAddingComputer: Bool {
        !store.requests.isEmpty || member.joining.map { if case .failed = $0.step { false } else { true } } ?? false
    }

    func declineWorkspace() -> Undo? {
        setUpWorkspace(false)
        return {
            UserDefaults.standard.set(false, forKey: "displays.askedForComputers")
            self.asksForComputers = true
        }
    }

    /// The answer to whether there are other computers at this desk.
    func setUpWorkspace(_ yes: Bool) {
        UserDefaults.standard.set(true, forKey: "displays.askedForComputers")
        asksForComputers = false
        if yes { store.beginSetup() }
    }

    /// The first computer was added, or the last one removed. Or this Mac joined another one's workspace, or left it.
    private func workspaceTurned() {
        guard timer != nil else { return }
        watchAgents(workspace.isActive)
        shared.workspaceTurned()
    }

    /// For the mark on this Mac's button, also while the modules that show the agents are off.
    private func watchAgents(_ isOn: Bool) {
        guard isOn != watchesAgents else { return }
        watchesAgents = isOn
        if isOn { agents.start() } else { agents.stop() }
    }

    func makeDock() -> AnyView? { AnyView(DisplaysView(module: self, shared: shared)) }
    func makeSettings() -> AnyView? { AnyView(DisplaysSettings(module: self, shared: shared, keys: keys)) }
    func makeMenuItems() -> AnyView? { AnyView(DisplaysMenuItems(module: self, shared: shared)) }

    func start() {
        DDC.screensChanged()        // nobody noticed while this was off
        devices.start()
        workspace.start()
        watchAgents(workspace.isActive)
        nightShift = NightShift.isOn()
        refresh(.windowActivated)
        macFollower = MacFollower(at: profiles.desk(night: isNight))
        noteMac()
        // Brings every monitor to the current period's levels.
        readApple { read in
            self.catchUp(read)
            self.applyProfile()
            self.watchMac()
        }
        keys.start { [weak self] in self?.changeBrightness(up: $0, ofAll: $1) }
        // Notice switches made with the monitor's buttons or from the PC.
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkNightShift(); self?.shared.readInput(); self?.readLevels(all: false) }
        }
        screenChanges = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.screensChanged() }
        shared.start()
    }

    func stop() {
        timer?.invalidate(); timer = nil
        macTimer?.invalidate(); macTimer = nil
        keys.stop()
        // Its card is gone, and nobody would see who asks to join.
        store.endSetup()
        workspace.stop()
        devices.stop()
        watchAgents(false)
        screenChanges = nil
        shared.stop()
    }

    func refresh(_ reason: RefreshReason) {
        shared.refresh(reason)
        screens = ScreenInfo.all()
        readLevels(all: reason == .user || Date().timeIntervalSince(lastLevelRead) >= 60)
        checkNightShift()
        keys.listen()
        watchMac()
    }

    /// A newly connected screen gets the current period's levels.
    private func screensChanged() {
        DDC.screensChanged()
        // By their names too, because one that was asleep had another.
        let old = Set(screens.map { "\($0.key) \($0.name)" })
        screens = ScreenInfo.all()
        // One that comes back, or has another cable now, gets another chance.
        silentRounds = [:]
        levelProblems = levelProblems.filter { problem in problem.value == .silent && screens.contains { $0.key == problem.key } }
        noteMac()
        readLevels(all: true)
        let new = Set(screens.filter { !old.contains("\($0.key) \($0.name)") }.map(\.key)), wasAlone = macTimer == nil
        readApple { read in
            if wasAlone { self.catchUp(read) }
            self.applyProfile(only: new)
            self.watchMac()
        }
    }

    /// Without a screen of the Mac's own, as with the lid closed, the others go their own way.
    private func noteMac() {
        if macScreen == nil, !dimmable.isEmpty { profiles.forgetMac() }
    }

    /// While nothing goes along with the Mac's own screen, nobody looks at how bright it is.
    private func catchUp(_ read: [String: Int]) {
        guard followsMac, let mac = macScreen?.key, let v = read[mac], v > 0, profiles.mac(night: isNight) == mac else { return }
        macFollower.set(v)
    }

    // MARK: Brightness / contrast

    /// What the user can change on a screen. A monitor that takes changes without ever answering keeps its sliders if they've
    /// been used.
    func controls(_ s: ScreenInfo) -> [LevelControl] {
        switch levelProblems[s.key] {
        case _ where s.isAirPlay, .noLink: []
        case .silent where !profiles.know(s): []
        default: LevelBackend(s).controls.filter { !missingControls.contains(LevelKey(screen: s.key, control: $0)) }
        }
    }

    /// Sets one screen: saves the value to the current period (day or night) and sends it. From then on it goes along with
    /// the others from there.
    func setLevel(_ s: ScreenInfo, _ c: LevelControl, _ value: Int) {
        let v = min(max(value, 0), 100)
        guard levels[s.key]?[c] != v else { return }
        if c == .contrast {
            profiles.set(c, v, on: s, night: isNight)
        } else if s.key == macScreen?.key {
            // The others stay as they are, and go along from where it comes to rest (`macRead`).
            if dimmable.count > 1 { profiles.setMac(nil, night: isNight) }
        } else if s.key == lone?.key {
            // The desk is as bright as it would have to be with others there, so they fit once they're back.
            let point = profiles.point(of: s, night: isNight), at = point.flatMap { DeskLight.desk($0, for: v) } ?? v
            profiles.setDesk(at, night: isNight)
            macFollower.set(at, mac: false)
            if point.map({ DeskLight.value($0, at: at) }) != v { profiles.set(.init(desk: at, value: v), on: s, night: isNight) }
        } else {
            let at = anchor ?? v
            profiles.setDesk(at, night: isNight)
            profiles.set(.init(desk: at, value: v), on: s, night: isNight)
        }
        profiles.save(.standard)
        sendLevel(s, c, v)
    }

    // MARK: All screens at once

    /// Those whose brightness can be set.
    var dimmable: [ScreenInfo] { screens.filter { controls($0).contains(.brightness) } }

    /// The one whose brightness macOS changes too: the built-in one, or else Apple's monitor.
    var macScreen: ScreenInfo? {
        let own = dimmable.filter { LevelBackend($0).isApple }
        return own.first(where: \.isBuiltIn) ?? own.first
    }

    /// The only one there is, and not the Mac's own.
    private var lone: ScreenInfo? {
        let all = dimmable
        return all.count == 1 && !LevelBackend(all[0]).isApple ? all[0] : nil
    }

    /// Those that go along with it.
    private var followers: [LevelProfiles.Follower] {
        let mac = macScreen?.key
        return dimmable.filter { $0.key != mac }.map { .init(screen: $0, now: levels[$0.key]?[.brightness], isApple: LevelBackend($0).isApple) }
    }

    /// The Mac's own screen is dark while the others aren't. It then stays dark until the user makes it brighter itself.
    private var isMacOff: Bool { macScreen.map { levels[$0.key]?[.brightness] == 0 } ?? false && macFollower.at ?? 0 > 0 }

    /// How bright the desk is for the screens that go along.
    private var anchor: Int? { (macScreen == nil ? nil : macFollower.at) ?? profiles.desk(night: isNight) ?? desk }

    /// How bright all of them are (`DeskLight`).
    var desk: Int? {
        if let s = lone, let v = levels[s.key]?[.brightness] { return v }
        if isMacOff { return macFollower.at }
        if let mac = macScreen, let v = levels[mac.key]?[.brightness] { return v }
        if let v = profiles.desk(night: isNight) { return v }
        let known = dimmable.compactMap { levels[$0.key]?[.brightness] }
        return known.isEmpty ? nil : known.reduce(0, +) / known.count
    }

    /// How bright a screen is, or all of them. The brightness keys or a monitor's own buttons may have changed it since it was
    /// read, so they're asked first.
    func ask(_ s: ScreenInfo?, _ c: LevelControl, _ then: @escaping @MainActor (Int) -> Void) {
        readApple { _ in
            self.readFirst(c == .contrast ? [] : s.map { [$0] } ?? self.followers.map(\.screen), at: self.anchor) {
                then((s.map { self.levels[$0.key]?[c] } ?? self.desk) ?? 50)
            }
        }
    }

    func setDesk(_ value: Int) {
        if let s = lone { return setLevel(s, .brightness, value) }
        let old = desk ?? 50, new = min(max(value, 0), 100), mac = isMacOff ? nil : macScreen
        guard new != desk else { return }
        // The Mac's screen went its own way, so the others go on from where they are.
        if let mac, !followsMac || profiles.mac(night: isNight) != mac.key, let at = macFollower.at, abs(old - at) >= 4 {
            profiles.anchor(followers, at: old, night: isNight)
        }
        if let mac { sendLevel(mac, .brightness, new) }
        goAlong(from: old, to: new, byMac: false)
        macFollower.set(new, mac: mac != nil)
        profiles.setMac(macScreen?.key, night: isNight)
        profiles.save(.standard)
    }

    /// All but the Mac's own screen go from where they are to where they should be when the desk is that bright.
    private func goAlong(from old: Int, to new: Int, byMac: Bool) {
        for (s, v) in profiles.go(from: old, to: new, followers, night: isNight, byMac: byMac) { sendLevel(s, .brightness, v) }
        profiles.save(.standard)
    }

    /// From a key or a link. For one screen it's the one the pointer is on, unless that one can't be set.
    private func changeBrightness(up: Bool, ofAll: Bool) {
        changeBrightness(ofAll: ofAll) { DeskLight.step($0, up: up) }
    }

    @discardableResult
    private func changeBrightness(ofAll: Bool, _ new: @escaping (Int) -> Int?) -> Bool {
        guard !dimmable.isEmpty, new(50) != nil else { return false }
        let number = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }?.displayId, one = ofAll ? nil : dimmable.first { $0.id == number }
        ask(one, .brightness) { now in
            guard let v = new(now) else { return }
            if let one { self.setLevel(one, .brightness, v) } else { self.setDesk(v) }
            LevelDisplay.shared.show(v, on: one.map { [$0.id] } ?? self.dimmable.map(\.id))
        }
        return true
    }

    /// Only with a screen that macOS dims, and others that go along.
    private func watchMac() {
        // Without such a screen, the brightness keys do nothing in macOS.
        keys.areFree = macScreen == nil && !dimmable.isEmpty
        let isNeeded = timer != nil && followsMac && canFollowMac
        if !isNeeded { macTimer?.invalidate(); macTimer = nil }
        guard isNeeded, macTimer == nil else { return }
        macTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.readMac() }
        }
        macTimer?.tolerance = 0.1
    }

    var canFollowMac: Bool { macScreen != nil && dimmable.count > 1 }

    private func readMac() {
        guard !isReadingMac, let mac = macScreen, CGDisplayIsAsleep(mac.id) == 0 else { return }
        isReadingMac = true
        readApple { read in
            self.isReadingMac = false
            guard self.followsMac, self.macScreen?.key == mac.key, let v = read[mac.key] else { return }
            self.macRead(v, mac.key)
        }
    }

    /// Reads the screens whose brightness macOS changes too, which takes no time.
    private func readApple(_ then: @escaping @MainActor ([String: Int]) -> Void) {
        let own = dimmable.filter { LevelBackend($0).isApple && CGDisplayIsAsleep($0.id) == 0 }, started = Date()
        guard !own.isEmpty else { return then([:]) }
        macQueue.async {
            let found = own.map { ($0.key, AppleBrightness.get($0.id)) }
            DispatchQueue.main.async {
                var read: [String: Int] = [:]
                for (screen, value) in found {
                    let key = LevelKey(screen: screen, control: .brightness)
                    // What Sidelong set itself takes a moment to arrive.
                    guard let value, self.pendingLevels[key] == nil, !self.writingLevels.contains(key), self.lastLevelWrite[key].map({ started.timeIntervalSince($0) > 1 }) ?? true else { continue }
                    let v = Int((value * 100).rounded())
                    read[screen] = v
                    if self.levels[screen]?[.brightness] != v { self.levels[screen, default: [:]][.brightness] = v }
                }
                then(read)
            }
        }
    }

    /// How bright the Mac's own screen is now.
    private func macRead(_ v: Int, _ screen: String) {
        if profiles.mac(night: isNight) != screen {
            // Another one than before, or the user set only this one: the others stay as they are, and go along from where it
            // comes to rest.
            guard v > 0, macFollower.isAtRest(v) else { return }
            let night = isNight
            isReadingMac = true
            return readFirst(followers.map(\.screen), at: anchor) {
                self.isReadingMac = false
                // Meanwhile the evening may have begun, or the user has set all of them.
                guard self.isNight == night, self.profiles.mac(night: night) != screen, self.macScreen?.key == screen else { return }
                self.profiles.setMac(screen, night: night)
                self.profiles.anchor(self.followers, at: v, night: night)
                self.macFollower.set(v)
                self.profiles.save(.standard)
            }
        }
        guard let step = macFollower.read(v) else { return }
        isReadingMac = true
        readFirst(followers.map(\.screen), at: step.from) {
            self.isReadingMac = false
            // Meanwhile the user may have set all of them.
            guard self.macFollower.at == step.to else { return }
            self.goAlong(from: step.from, to: step.to, byMac: true)
            self.macFollower.arrived()
        }
    }

    /// The user may have set a monitor with its own buttons, when the desk was as bright as `desk`. So it's asked before it's
    /// changed, unless Sidelong has just set it, or it wouldn't answer.
    private func readFirst(_ screens: [ScreenInfo], at desk: Int?, _ then: @escaping @MainActor () -> Void) {
        let now = Date(), asked = readingLevels || shared.switching != nil ? [] : screens.map { ($0, LevelBackend($0)) }.filter { s, backend in
            !backend.isApple && haveAnswered.contains(s.key) && silentRounds[s.key] == nil && now.timeIntervalSince(lastWrite(s)) > 5
        }
        guard waiting == nil else { waiting?.append(then); return }
        guard !asked.isEmpty || readingLevels else { return then() }
        waiting = [then]
        // One that's under way is over by then.
        levelQueue.async {
            let found = asked.map { ($0, try? $1.read(.brightness)) }
            DispatchQueue.main.async {
                for case (let s, .percent(let v)?) in found where self.lastWrite(s) < now { self.heard(v, from: s, at: desk) }
                let all = self.waiting ?? []
                self.waiting = nil
                for next in all { next() }
            }
        }
    }

    private func lastWrite(_ s: ScreenInfo) -> Date { lastLevelWrite[LevelKey(screen: s.key, control: .brightness)] ?? .distantPast }

    /// A monitor's answer about its brightness. The first one after a change can be its own idea of it, if it doesn't have every
    /// step. A later one is the user's, with its buttons.
    private func heard(_ v: Int, from s: ScreenInfo, at desk: Int?) {
        let old = levels[s.key]?[.brightness]
        // Some take a moment, and still tell what they had before.
        if let old, abs(v - old) > 3, Date().timeIntervalSince(lastWrite(s)) < 3 { return }
        let isSettled = unsettled.remove(s.key) == nil
        if old != v { levels[s.key, default: [:]][.brightness] = v }
        guard isSettled, let old, abs(v - old) > 3, let desk else { return }
        profiles.setDesk(desk, night: isNight)
        profiles.set(.init(desk: desk, value: v), on: s, night: isNight)
        profiles.save(.standard)
    }

    /// Re-reads Night Shift; when it turned on or off, sends the now-current period's levels.
    private func checkNightShift() {
        let wasNight = isNight
        let isOn = NightShift.isOn()
        if isOn != nightShift { nightShift = isOn }
        if isNight != wasNight { applyProfile() }
    }

    /// Sends the current period's saved levels. Settings never set for this period are left as they are.
    private func applyProfile(only keys: Set<String>? = nil) {
        let before = profiles
        for s in screens where !s.isAirPlay { profiles.meet(s) }
        if let mac = macScreen?.key, profiles.mac(night: isNight) == mac, let at = macFollower.at {
            profiles.setDesk(at, night: isNight)
        } else if let at = profiles.desk(night: isNight) {
            macFollower.set(at, mac: false)
        }
        if profiles != before { profiles.save(.standard) }
        for s in screens where !s.isAirPlay && keys.map({ $0.contains(s.key) }) ?? true {
            if silentRounds[s.key] != nil { missedAll(s) }
            if levelProblems[s.key] == .noLink { continue }
            let backend = LevelBackend(s)
            // macOS looks after its own.
            guard !backend.isApple else { continue }
            for (c, v) in profiles.wanted(of: s, night: isNight) where backend.controls.contains(c) { sendLevel(s, c, v) }
        }
    }

    /// Shows the value at once; the write follows in the background, coalesced while a slider is dragged.
    private func sendLevel(_ s: ScreenInfo, _ c: LevelControl, _ v: Int) {
        levels[s.key, default: [:]][c] = v
        let key = LevelKey(screen: s.key, control: c)
        lastLevelWrite[key] = Date()
        if c == .brightness { unsettled.insert(s.key) }
        pendingLevels[key] = (LevelBackend(s), v)
        flushLevel(key)
    }

    private func flushLevel(_ key: LevelKey) {
        guard !writingLevels.contains(key), let (backend, v) = pendingLevels.removeValue(forKey: key) else { return }
        writingLevels.insert(key)
        // Apple's don't wait for a monitor that takes its time.
        (backend.isApple ? macQueue : levelQueue).async {
            let hasLink = (try? backend.write(key.control, v)) != nil
            DispatchQueue.main.async {
                self.writingLevels.remove(key)
                if !hasLink {
                    self.levelProblems[key.screen] = .noLink
                    self.missed(key)
                } else if self.pendingLevels[key] == nil { self.checkLevel(key, backend, v) }
                self.flushLevel(key)
            }
        }
    }

    /// Some monitors miss a change now and then, so the last one of a drag is sent again if it didn't arrive.
    private func checkLevel(_ key: LevelKey, _ backend: LevelBackend, _ v: Int) {
        guard !backend.isApple, levelProblems[key.screen] == nil, let written = lastLevelWrite[key] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard self.lastLevelWrite[key] == written, self.shared.switching == nil else { return }
            self.levelQueue.async {
                func read() -> DDC.Level? { try? backend.read(key.control) }
                func again() -> DDC.Level? {
                    try? backend.write(key.control, v)
                    usleep(200_000)
                    return read()
                }
                let first = read(), answer = if case .percent(let now) = first, now != v { again() } else { first }
                DispatchQueue.main.async {
                    if answer == nil { self.missed(key) }
                    self.checked(key, answer, written)
                    if self.unsettled.contains(key.screen) { self.checkAgain(key, backend, written) }
                }
            }
        }
    }

    /// It told something else. Three seconds later, what it tells is how bright it is.
    private func checkAgain(_ key: LevelKey, _ backend: LevelBackend, _ written: Date) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard self.lastLevelWrite[key] == written, self.shared.switching == nil else { return }
            self.levelQueue.async {
                let answer = try? backend.read(key.control)
                DispatchQueue.main.async {
                    if answer == nil { self.missed(key) }
                    self.checked(key, answer, written)
                }
            }
        }
    }

    private func checked(_ key: LevelKey, _ answer: DDC.Level?, _ written: Date) {
        guard key.control == .brightness, lastLevelWrite[key] == written, case .percent(let now) = answer,
              let s = screens.first(where: { $0.key == key.screen }) else { return }
        heard(now, from: s, at: nil)
    }

    /// Nobody knows whether the monitor got this. Once it answers, it gets it again.
    private func missed(_ key: LevelKey) {
        missedLevels.insert(key)
        if silentRounds[key.screen] == nil { silentRounds[key.screen] = (1, Date()) }
    }

    private func missedAll(_ s: ScreenInfo) {
        for c in profiles.levels(of: s, night: isNight).keys { missedLevels.insert(LevelKey(screen: s.key, control: c)) }
    }

    /// Reads the screens' levels. Not `all`: those where it costs nothing, e.g. after the brightness keys, and now and then a
    /// monitor that didn't answer.
    private func readLevels(all: Bool) {
        guard !readingLevels, shared.switching == nil else {
            if all { readsAgain = true }
            return
        }
        let started = Date()
        let targets = screens.filter { !$0.isAirPlay }.map { ($0.key, LevelBackend($0), CGDisplayIsAsleep($0.id) != 0) }.filter { key, backend, isAsleep in
            backend.isApple || !isAsleep && (all || silentRounds[key].map { started.timeIntervalSince($0.last) > ($0.count < 3 ? 5 : 60) } ?? false)
        }
        guard !targets.isEmpty else { return }
        readingLevels = true
        if all { lastLevelRead = started }
        let desk = anchor, night = isNight
        levelQueue.async {
            let found = targets.map { key, backend, _ in
                (key, Result { try backend.controls.compactMap { c in try backend.read(c).map { (c, $0) } } })
            }
            DispatchQueue.main.async {
                self.readingLevels = false
                for (key, result) in found { self.levelsRead(key, result, since: started, at: self.isNight == night ? desk : self.anchor) }
                self.watchMac()
                if self.readsAgain {
                    self.readsAgain = false
                    self.readLevels(all: true)
                }
            }
        }
    }

    private func levelsRead(_ screen: String, _ result: Result<[(LevelControl, DDC.Level)], Error>, since started: Date, at desk: Int?) {
        guard let s = screens.first(where: { $0.key == screen }) else { return }
        for (c, level) in (try? result.get()) ?? [] {
            let key = LevelKey(screen: screen, control: c)
            switch level {
            case .unsupported: if !missingControls.contains(key) { missingControls.insert(key) }
            case .percent(let v):
                if missingControls.contains(key) { missingControls.remove(key) }
                // A slider moved since the read began: its value wins.
                if let w = lastLevelWrite[key], w >= started { continue }
                if c == .brightness, !LevelBackend(s).isApple {
                    heard(v, from: s, at: desk)
                } else if levels[screen]?[c] != v { levels[screen, default: [:]][c] = v }
            }
        }
        let before = levelProblems[screen]
        if case .success(let answers) = result, !answers.isEmpty {
            haveAnswered.insert(screen)
            if before != nil { levelProblems[screen] = nil }
            // Such as those for the night. Otherwise it keeps what the user did with its own buttons. It may have got them after all, or
            // the nearest that it has.
            let wanted = profiles.wanted(of: s, night: isNight)
            for (c, level) in answers where missedLevels.remove(LevelKey(screen: screen, control: c)) != nil {
                if case .percent(let v) = level, let w = wanted[c], abs(v - w) > 3 { sendLevel(s, c, w) }
            }
            // It only answered about the others.
            silentRounds[screen] = missedLevels.contains { $0.screen == screen } ? ((silentRounds[screen]?.count ?? 0) + 1, Date()) : nil
        } else {
            let rounds = (silentRounds[screen]?.count ?? 0) + 1
            silentRounds[screen] = (rounds, Date())
            let isFine = haveAnswered.contains(screen) || workspace.isAway(s.identity) || shared.isAway(s)
            if !haveAnswered.contains(screen) { missedAll(s) }
            let problem: LevelProblem? = if case .failure = result { .noLink } else { rounds < 3 ? before : isFine ? nil : .silent }
            if problem != before { levelProblems[screen] = problem }
            if rounds < 3 { DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if self.timer != nil { self.readLevels(all: false) } } }
        }
    }

    /// `sidelong://displays/brightness/<+10, -10 or 60>`, for all screens, or with `/pointer` for the one the pointer is on.
    ///
    /// `sidelong://displays/switch/<pc|mac>`, or with the name of a computer of the workspace. Deskflow (the keyboard/mouse share with the PC) runs
    /// `open -g sidelong://displays/switch/pc` when control leaves this Mac and …/mac when it comes back,
    /// so the shared monitor follows the keyboard. The PC's own exit command switches it back too, since the
    /// monitor may not take a switch from this Mac while it's showing the PC.
    func handleURL(_ path: [String]) -> Bool {
        if path.first == "brightness", path.count == 2 || path.count == 3 && path[2] == "pointer" {
            return changeBrightness(ofAll: path.count == 2) { DeskLight.parse(path[1], from: $0) }
        }
        guard path.count == 2, path[0] == "switch" else { return false }
        if isMember { return switchMember(to: path[1].lowercased()) }
        if workspace.isActive { return workspace.handle(path[1]) }
        return shared.handle(path[1])
    }

    /// A computer's button while this Mac is in another one's workspace.
    func switchMember(to computer: ComputerID) {
        // Without the main Mac, this one can only bring the monitors here.
        if member.isConnected { member.move(to: computer) } else if member.isThisMac(computer) { devices.take() }
    }

    private func switchMember(to name: String) -> Bool {
        let all = member.computers
        guard let c = name == "mac" ? all.first(where: { member.isThisMac($0.id) }) : all.first(where: { $0.name.lowercased() == name })
            ?? (name == "pc" ? all.first { $0.os != "mac" && $0.isOn } ?? all.first { $0.os != "mac" } : nil) else { return false }
        switchMember(to: c.id)
        return true
    }
}
