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
    /// What the shared monitor last reported; nil when unknown.
    @Published private(set) var current: MonitorInput?
    /// A switch whose result hasn't been confirmed yet. `current` already shows its target.
    @Published private(set) var switching: MonitorInput?
    @Published private(set) var message: String?
    /// The message goes as soon as the monitor answers.
    private var messageIsAboutReading = false
    /// Brightness/contrast (0–100) by screen (`ScreenInfo.key`) as last set or read; a missing value isn't known yet.
    @Published private(set) var levels: [String: [LevelControl: Int]] = [:]
    /// Night Shift as last checked; nil if it can't be read (then it's always day).
    @Published private(set) var nightShift: NightShift.Status?
    /// Night levels apply while Night Shift is on, day levels otherwise.
    var isNight: Bool { nightShift?.isOn ?? false }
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
    /// Status reads run here; a switch runs right away on its own and cancels any read in progress.
    private let readQueue = DispatchQueue(label: "displays.read", qos: .utility)
    private let switchQueue = DispatchQueue(label: "displays.switch", qos: .userInteractive)
    private var readCancellation: DDC.ReadCancellation?
    private var lastRead = Date.distantPast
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

    /// The monitor follows the keyboards, and the mouse follows the monitor (see "Following the keyboards").
    @Published var followKeyboard = UserDefaults.standard.object(forKey: "displays.followKeyboard") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(followKeyboard, forKey: "displays.followKeyboard")
            if followKeyboard { startFollowing() } else { stopFollowing() }
        }
    }
    /// What following last did, for the dashboard.
    @Published private(set) var followStatus: String?
    @Published private(set) var keyboardPermission = KeyboardWatcher.hasPermission
    private let keyboards = KeyboardWatcher()
    /// Instant notices to and from the PC's watcher; monitor reads are the fallback when it's down.
    private let pcLink = PCLink()
    @Published private(set) var pcLinked = false
    private var following = false
    /// Reads the monitor's input often while the mouse is here, so the mouse can follow it to the PC.
    private var mouseWatchTimer: Timer?
    private var sendingMouse = false
    private var mouseSentAt = Date.distantPast
    /// The mouse left because this Mac sent it to the PC, so its next connect here means it came back, not that it
    /// woke up. Saved, so it survives the app restarting while the mouse is away.
    private var mouseOnPC = UserDefaults.standard.bool(forKey: "displays.mouseOnPC") {
        didSet { if mouseOnPC != oldValue { UserDefaults.standard.set(mouseOnPC, forKey: "displays.mouseOnPC") } }
    }
    /// The last time the monitor or the mouse was on its way to the PC.
    private var lastHandOff = Date.distantPast
    /// The mouse came back while the monitor was thought to be on the Mac: if the next answered read finds it on the
    /// PC, bring it here rather than send the mouse away again.
    private var mouseCameBack = false
    /// A key press on the Mac's keyboard while the monitor was thought to be on the Mac: read it, and switch if it's the PC.
    private var macIfPCAfterRead = false
    private var lastStayingCheck = Date.distantPast
    private let mouseQueue = DispatchQueue(label: "displays.mouse", qos: .userInteractive)
    /// What the dual-boot PC is running (nil until first checked); decides the mouse's channel there.
    @Published private(set) var pcSystem: PCSystem?
    private var pcCheckedAt = Date.distantPast
    private var pcTimer: Timer?
    private let pcQueue = DispatchQueue(label: "displays.pc", qos: .utility)

    init(workspace store: WorkspaceStore, agents: AgentStore) {
        self.agents = agents
        workspace = WorkspaceSwitcher(store: store)
        devices = MemberDevices(member: store.member, agents: agents)
        for change in [workspace.objectWillChange.eraseToAnyPublisher(), store.member.objectWillChange.eraseToAnyPublisher(),
                       devices.objectWillChange.eraseToAnyPublisher(), store.$config.removeDuplicates().map { _ in }.eraseToAnyPublisher(),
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

    /// The shared monitor of the older setup file is in use.
    var usesSetupFile: Bool { SharedMonitor.isConfigured && !workspace.isActive && !isMember }

    /// Devices to follow are set up.
    var canFollow: Bool { usesSetupFile && DisplaysSetup.current?.follows ?? false }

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
        if workspace.isActive || isMember {
            stopFollowing()
            readCancellation?.cancel()
            readCancellation = nil
        } else if followKeyboard {
            startFollowing()
        }
    }

    /// For the mark on this Mac's button, also while the modules that show the agents are off.
    private func watchAgents(_ isOn: Bool) {
        guard isOn != watchesAgents else { return }
        watchesAgents = isOn
        if isOn { agents.start() } else { agents.stop() }
    }

    func makeDock() -> AnyView? { AnyView(DisplaysView(module: self)) }
    func makeSettings() -> AnyView? { AnyView(DisplaysSettings(module: self, keys: keys)) }
    func makeMenuItems() -> AnyView? { AnyView(DisplaysMenuItems(module: self)) }

    func start() {
        DDC.screensChanged()        // nobody noticed while this was off
        devices.start()
        workspace.start()
        watchAgents(workspace.isActive)
        message = DisplaysSetup.problem
        nightShift = NightShift.status()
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
            Task { @MainActor in self?.checkNightShift(); self?.readInput(); self?.readLevels(all: false) }
        }
        screenChanges = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.screensChanged() }
        if followKeyboard { startFollowing() }
        checkPC()
        pcTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkPC() }
        }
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
        pcTimer?.invalidate(); pcTimer = nil
        stopFollowing()
    }

    func refresh(_ reason: RefreshReason) {
        keyboardPermission = KeyboardWatcher.hasPermission
        screens = ScreenInfo.all()
        // Tapping the window to bring it forward shouldn't start a read that the tap's switch then interrupts.
        if reason == .user || Date().timeIntervalSince(lastRead) > 10 { readInput() }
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
        let now = Date(), asked = readingLevels || switching != nil ? [] : screens.map { ($0, LevelBackend($0)) }.filter { s, backend in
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

    /// Re-reads Night Shift; when it turned on or off (or `apply`), sends the now-current period's levels.
    private func checkNightShift(apply: Bool = false) {
        let wasNight = isNight
        let status = NightShift.status()
        if status != nightShift { nightShift = status }
        if apply || isNight != wasNight { applyProfile() }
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

    /// Some monitors miss changes, so the last one of a drag is sent again until the monitor tells that it has it.
    private func checkLevel(_ key: LevelKey, _ backend: LevelBackend, _ v: Int) {
        guard !backend.isApple, levelProblems[key.screen] == nil, let written = lastLevelWrite[key] else { return }
        // One that doesn't answer at the moment gets it later (`missed`).
        let answers = haveAnswered.contains(key.screen) && silentRounds[key.screen] == nil
        checkLevel(key, backend, LevelCheck(wanted: v, most: answers ? 6 : 2), written, after: 0.5)
    }

    private func checkLevel(_ key: LevelKey, _ backend: LevelBackend, _ check: LevelCheck, _ written: Date, after pause: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + pause) {
            guard self.lastLevelWrite[key] == written else { return }
            guard self.switching == nil else { return self.missed(key) }
            self.levelQueue.async {
                var check = check
                let answer = try? backend.read(key.control)
                if answer == .unsupported { return }
                let told: Int? = if case .percent(let now) = answer { now } else { nil }
                let next = check.next(told)
                if next == .again { try? backend.write(key.control, check.wanted) }
                DispatchQueue.main.async { [check] in
                    guard self.lastLevelWrite[key] == written else { return }
                    if next == .again { return self.checkLevel(key, backend, check, written, after: 0.3) }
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
            guard self.lastLevelWrite[key] == written, self.switching == nil else { return }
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
        guard !readingLevels, switching == nil else {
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
            let isFine = haveAnswered.contains(screen) || workspace.isAway(s.identity) || usesSetupFile && current == SharedMonitor.pc && DDC.isLoosely(SharedMonitor.name, s.name)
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
        guard usesSetupFile, let input = SharedMonitor.inputs.first(where: { $0.id == path[1] }) else { return false }
        requestSwitch(input)
        return true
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

    /// Like `switchTo`, but one asked for during another switch runs after it instead of being dropped.
    private func requestSwitch(_ input: MonitorInput) {
        if switching != nil { queuedSwitch = input } else { switchTo(input) }
    }

    // MARK: Following the keyboards

    /// The rules: the dashboard buttons, a key on the keyboard that stays with this Mac, and the travelling keyboard
    /// connecting over Bluetooth to this Mac switch the monitor here; the dashboard's PC button, and on the PC a key on
    /// the travelling keyboard while it's wired there or that keyboard connecting there, switch it to the PC.
    /// Each computer only moves the monitor. The mouse (a channel per computer) follows the monitor: only the
    /// computer it's connected to can send it away, so whichever has it watches the monitor's input and sends it on.
    /// It also leads once: coming back from the PC (the button under it) brings the monitor here, which needs nothing
    /// running on the PC. Just waking up here doesn't; then it follows the monitor as usual.
    /// The PC's half is companions/linux/kvm-follow.py. The keyboard itself can't be switched by software.
    private func startFollowing() {
        guard !following, canFollow else { return }
        following = true
        keyboards.onTravellingConnected = { [weak self] in self?.travellingKeyboardConnected() }
        keyboards.onStayingKey = { [weak self] in self?.stayingKeyPressed() }
        keyboards.onMouseChange = { [weak self] in self?.mouseChanged(connected: $0, initial: $1) }
        keyboards.start()
        pcLink.onSystem = { [weak self] in self?.pcDetected($0) }
        pcLink.onPCTakesMonitor = { [weak self] in self?.pcTookMonitor() }
        pcLink.onConnectedChange = { [weak self] in self?.pcLinked = $0 }
        pcLink.start()
        if !KeyboardWatcher.hasPermission { KeyboardWatcher.requestPermission() }
        keyboardPermission = KeyboardWatcher.hasPermission
    }

    private func stopFollowing() {
        guard following else { return }
        following = false
        keyboards.stop()
        pcLink.stop()
        mouseChanged(connected: false, initial: false)
    }

    private func travellingKeyboardConnected() {
        guard switching != SharedMonitor.mac, switching != nil || current != SharedMonitor.mac else { return }
        followStatus = "\(KeyboardWatcher.travellingName ?? "Keyboard") connected here: switching to this Mac"
        requestSwitch(SharedMonitor.mac)
    }

    private func stayingKeyPressed() {
        guard switching != SharedMonitor.mac else { return }
        if switching != nil || current != SharedMonitor.mac {
            followStatus = "\(KeyboardWatcher.stayingName ?? "Keyboard") used: switching to this Mac"
            requestSwitch(SharedMonitor.mac)
        } else if !keyboards.mouseConnected, Date().timeIntervalSince(lastStayingCheck) > 5 {
            // The mouse is on the PC, so the PC may have taken the monitor since the last read: check first.
            lastStayingCheck = Date()
            macIfPCAfterRead = true
            readInput()
        }
    }

    /// While the mouse is here, keep reading the monitor's input, back to back, in case the PC took it without the link
    /// telling us.
    private func mouseChanged(connected: Bool, initial: Bool) {
        mouseWatchTimer?.invalidate()
        mouseWatchTimer = nil
        mouseCameBack = false
        guard following else { return }
        guard connected else {
            mouseOnPC = sendingMouse || Date().timeIntervalSince(mouseSentAt) < 5
            return
        }
        let cameBack = mouseOnPC && !initial
        mouseOnPC = false
        mouseWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.readInput() }
        }
        if cameBack { mouseReturned() }
    }

    /// The mouse is back from the PC: the monitor comes too. Not while the monitor is only just going to the PC:
    /// then it's the PC's watcher returning the mouse because it still saw the Mac's picture, or the mouse not
    /// getting through to the PC, and it's sent there again once the monitor reads as the PC.
    private func mouseReturned() {
        guard switching == nil, Date().timeIntervalSince(lastHandOff) > 5 else { return }
        if current != SharedMonitor.mac {
            followStatus = "\(LogiHost.productName ?? "Mouse") came back: switching to this Mac"
            requestSwitch(SharedMonitor.mac)
        } else {
            mouseCameBack = true
        }
    }

    /// The PC said it's taking the monitor: the mouse goes now, while the monitor is still switching.
    private func pcTookMonitor() {
        guard switching == nil else { return }
        current = SharedMonitor.pc
        lastHandOff = Date()
        mouseCameBack = false
        sendMouseToPC(why: "PC took the monitor")
    }

    /// A read found the monitor on the PC (fallback for when the link didn't say so): the mouse goes there too.
    private func monitorConfirmed(_ input: MonitorInput?) {
        if input == SharedMonitor.pc { sendMouseToPC(why: "Monitor is on the PC") }
    }

    /// Sends the mouse, if it's here, to the PC's channel for the system it's running (as the link or the last
    /// check said; checked now only if neither is known).
    private func sendMouseToPC(why: String) {
        guard following, keyboards.mouseConnected, !sendingMouse else { return }
        sendingMouse = true
        lastHandOff = Date()
        let known = pcSystem
        mouseQueue.async {
            let system = known ?? PCSystem.detect()
            let result = Result { () -> Void in
                guard let host = system.mouseHost else { throw LogiHost.Failure.unsupported }
                try LogiHost.switchTo(host: host)
            }
            DispatchQueue.main.async {
                self.sendingMouse = false
                if PCSystem.host != nil { self.pcDetected(system) }
                switch result {
                case .success:
                    self.mouseSentAt = Date()
                    self.followStatus = "\(why) (\(system.name)): sent the mouse there"
                case .failure where system == .off:
                    self.mouseOnPC = false
                    self.followStatus = "\(why), but the PC doesn't answer: mouse left here"
                case .failure(let e):
                    self.mouseOnPC = false
                    self.followStatus = "\(why) (\(system.name)). Mouse: \(e.localizedDescription)"
                }
            }
        }
    }

    // MARK: The PC's system

    private func checkPC() {
        guard usesSetupFile, PCSystem.host != nil else { return }
        pcQueue.async {
            let system = PCSystem.detect()
            DispatchQueue.main.async { self.pcDetected(system) }
        }
    }

    private func pcDetected(_ system: PCSystem) {
        pcCheckedAt = Date()
        if pcSystem != system { pcSystem = system }
    }

    /// A link's switch that arrived while another was running: the latest one runs when that ends.
    private var queuedSwitch: MonitorInput?

    /// Shows the target at once and writes right away; confirmation happens in the background.
    func switchTo(_ input: MonitorInput) {
        guard usesSetupFile, switching == nil else { return }
        let previous = current
        readCancellation?.cancel()
        readCancellation = nil
        switching = input
        current = input
        (message, messageIsAboutReading) = (nil, false)
        mouseCameBack = false
        if input == SharedMonitor.pc { lastHandOff = Date() }
        // Hand the mouse over now rather than after the ~1.5 s confirmation; if the switch fails, the side that
        // ends up with the mouse sees the monitor elsewhere and sends it back.
        if input == SharedMonitor.mac { pcLink.macTakesMonitor() } else { sendMouseToPC(why: "Switched to the PC") }
        switchQueue.async {
            let result = Result { try DDC.switchInput(SharedMonitor.name, to: input) }
            DispatchQueue.main.async {
                self.switching = nil
                if input == SharedMonitor.pc { self.lastHandOff = Date() }
                switch result {
                case .success(true):
                    break
                case .success(false):
                    self.current = previous
                    self.message = "The monitor didn't switch to \(input.name). Try again."
                case .failure(let e):
                    self.current = previous
                    self.message = e.localizedDescription
                }
                if let next = self.queuedSwitch {
                    self.queuedSwitch = nil
                    if next != input || self.current != input { self.switchTo(next) }
                }
            }
        }
    }

    private func readInput() {
        guard usesSetupFile, switching == nil, readCancellation == nil else { return }
        let cancellation = DDC.ReadCancellation()
        readCancellation = cancellation
        lastRead = Date()
        readQueue.async {
            let result = Result { try DDC.readInput(SharedMonitor.name, cancellation: cancellation) }
            DispatchQueue.main.async {
                guard self.readCancellation === cancellation else { return }   // cancelled by a switch: its result wins
                self.readCancellation = nil
                let macIfPC = self.macIfPCAfterRead
                self.macIfPCAfterRead = false
                switch result {
                case .success(let code?):
                    if self.messageIsAboutReading { (self.message, self.messageIsAboutReading) = (nil, false) }
                    self.current = SharedMonitor.inputs.first { $0.readCode == code }
                    let mouseCameBack = self.mouseCameBack
                    self.mouseCameBack = false
                    if macIfPC || mouseCameBack, self.current == SharedMonitor.pc {
                        self.followStatus = macIfPC ? "\(KeyboardWatcher.stayingName ?? "Keyboard") used: switching to this Mac"
                            : "\(LogiHost.productName ?? "Mouse") came back: switching to this Mac"
                        self.switchTo(SharedMonitor.mac)
                    } else {
                        self.monitorConfirmed(self.current)
                    }
                case .success(nil):
                    break   // no reply this time: keep the last known input
                case .failure(let e):
                    if self.message == nil { (self.message, self.messageIsAboutReading) = (e.localizedDescription, true) }
                }
            }
        }
    }
}

struct ScreenInfo: Identifiable {
    let id: CGDirectDisplayID
    /// The same whenever it's connected (its UUID), also for each of two monitors of one model.
    let key: String
    /// macOS numbers two of one model: "DELL U2723QE (1)".
    let name: String
    /// Size in points ("looks like").
    let size: CGSize
    let refreshRate: Int
    let isMain: Bool
    let isBuiltIn: Bool
    let rotation: Int

    /// Not on a cable. While the displays sleep or another account is in front, macOS lists stand-ins that look the same:
    /// " (AirPlay) (1)".
    var isAirPlay: Bool { name.contains("(AirPlay)") }

    /// Its name without that number.
    var model: String { name.replacingOccurrences(of: #" \(\d+\)$"#, with: "", options: .regularExpression) }

    static func all() -> [ScreenInfo] {
        let main = CGMainDisplayID()
        return NSScreen.screens.compactMap { s in
            guard let id = s.displayId else { return nil }
            let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
            return ScreenInfo(id: id, key: uuid ?? s.localizedName, name: s.localizedName, size: s.frame.size,
                              refreshRate: s.maximumFramesPerSecond, isMain: id == main,
                              isBuiltIn: CGDisplayIsBuiltin(id) != 0, rotation: Int(CGDisplayRotation(id)))
        }
        .sorted { ($0.isMain ? 0 : 1, $0.isBuiltIn ? 2 : 1) < ($1.isMain ? 0 : 1, $1.isBuiltIn ? 2 : 1) }
    }
}

extension NSScreen {
    var displayId: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}
