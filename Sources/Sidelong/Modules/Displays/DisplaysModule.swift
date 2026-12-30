import SwiftUI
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
    /// That shared monitor, with the keyboards and the mouse that move with it.
    let shared: SharedMonitorSwitcher
    /// Brightness and contrast of the screens.
    let levels: LevelStore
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
    /// How many pages show the setup: the settings and the introduction can be open at the same time.
    private var setupPages = 0
    private var timer: Timer?

    init(workspace store: WorkspaceStore, agents: AgentStore) {
        self.agents = agents
        workspace = WorkspaceSwitcher(store: store)
        shared = SharedMonitorSwitcher(workspace: workspace)
        levels = LevelStore(workspace: workspace, shared: shared)
        devices = MemberDevices(member: store.member, agents: agents)
        for change in [workspace.objectWillChange.eraseToAnyPublisher(), store.member.objectWillChange.eraseToAnyPublisher(),
                       devices.objectWillChange.eraseToAnyPublisher(), store.$config.removeDuplicates().map { _ in }.eraseToAnyPublisher(),
                       store.$isUnreadable.removeDuplicates().map { _ in }.eraseToAnyPublisher(),
                       store.$isSettingUp.removeDuplicates().map { _ in }.eraseToAnyPublisher(),
                       store.$requests.map(\.isEmpty).removeDuplicates().map { _ in }.eraseToAnyPublisher()] {
            change.sink { [weak self] in self?.objectWillChange.send() }.store(in: &workspaceChanges)
        }
        // The brightness and the older setup only change what their own views show, which observe them.
        store.$config.map { !$0.computers.isEmpty }.combineLatest(store.member.$main.map { $0 != nil }).map { $0 || $1 }
            .removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.workspaceTurned() }.store(in: &workspaceChanges)
    }

    /// What's left to do in the setup lies in front.
    var cards: [BoardCard] {
        if store.isSettingUp {
            guard !isMember, WorkspaceTasks.areLeft(workspace, member) else { return [] }
            return [BoardCard(id: "\(id).setup", rank: .setup) { isOpen, _ in AnyView(WorkspaceTasksCard(module: self, isOpen: isOpen)) }]
        }
        guard asksForComputers, !workspace.isActive, !isMember, !store.isUnreadable else { return [] }
        return [BoardCard(id: "\(id).offer", rank: .facts, swipe: .clear("Not Now", declineWorkspace)) { isOpen, _ in AnyView(WorkspaceOffer(module: self, isOpen: isOpen)) }]
    }

    static let workspacePage = "displays.workspace"

    var settings: [SettingsPage] {
        [SettingsPage(id: Self.workspacePage, title: "Workspace", symbol: "rectangle.connected.to.line.below", opened: { self.setupOpened() }, closed: { self.setupClosed() }) {
            AnyView(WorkspaceSettings(module: self, store: self.store))
        },
         SettingsPage(id: id, title: "Displays", symbol: "sun.max") {
             AnyView(DisplaysSettings(shared: self.shared, levels: self.levels, keys: self.levels.keys))
         }]
    }

    /// The same setup, once the user wants one.
    var introduction: IntroStep? {
        let isThere = store.isSettingUp || store.isUnreadable || workspace.isActive || isMember || member.problem != nil
        return IntroStep(id: id, title: "Other computers at this desk?", text: "Your monitor, keyboard and mouse go to another computer together.",
                         choice: isThere ? nil : .init(yes: "Find Them", no: "Only This Mac", staysOnYes: true) { self.setUpWorkspace($0) },
                         isLarge: isThere, opened: { self.setupOpened() }, closed: { self.setupClosed() }) {
            isThere ? AnyView(Form { WorkspaceSettings(module: self, store: self.store) }.formStyle(.grouped)) : AnyView(DeskDemo())
        }
    }

    /// While a page shows the setup, and only then, other computers can join. Before there's a workspace, the user has to ask for it.
    private func setupOpened() {
        setupPages += 1
        if workspace.isActive || isMember { store.beginSetup() }
    }

    private func setupClosed() {
        setupPages -= 1
        guard setupPages == 0 else { return }
        store.endSetup()
        member.forgetProblem()      // they've read it there
    }

    /// Shared monitors that show another computer.
    var coveredScreens: Set<CGDirectDisplayID> {
        guard workspace.isActive || isMember else { return [] }
        return Set(ScreenInfo.all().filter { !$0.isBuiltIn && (isMember ? devices.isAway($0.identity) : workspace.isAway($0.identity)) }.map(\.id))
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

    func makeDock() -> AnyView? { AnyView(DisplaysView(module: self, shared: shared, levels: levels)) }
    func makeMenuItems() -> AnyView? { AnyView(DisplaysMenuItems(module: self)) }

    func start() {
        DDC.screensChanged()        // nobody noticed while this was off
        devices.start()
        workspace.start()
        watchAgents(workspace.isActive)
        shared.refresh(.windowActivated)
        levels.start()
        // Notice switches made with the monitor's buttons or from the PC.
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.levels.checkNightShift(); self?.shared.readInput(); self?.levels.readLevels(all: false) }
        }
        shared.start()
    }

    func stop() {
        timer?.invalidate(); timer = nil
        levels.stop()
        // Its page is gone, and nobody would see who asks to join.
        store.endSetup()
        workspace.stop()
        devices.stop()
        watchAgents(false)
        shared.stop()
    }

    func refresh(_ reason: RefreshReason) {
        shared.refresh(reason)
        levels.refresh(reason)
    }

    /// `sidelong://displays/brightness/<+10, -10 or 60>`, for all screens, or with `/pointer` for the one the pointer is on.
    ///
    /// `sidelong://displays/switch/<pc|mac>`, or with the name of a computer of the workspace. Deskflow (the keyboard/mouse share with the PC) runs
    /// `open -g sidelong://displays/switch/pc` when control leaves this Mac and …/mac when it comes back,
    /// so the shared monitor follows the keyboard. The PC's own exit command switches it back too, since the
    /// monitor may not take a switch from this Mac while it's showing the PC.
    func handleURL(_ path: [String]) -> Bool {
        if path.first == "brightness", path.count == 2 || path.count == 3 && path[2] == "pointer" {
            return levels.changeBrightness(ofAll: path.count == 2) { DeskLight.parse(path[1], from: $0) }
        }
        guard path.count == 2, path[0] == "switch" else { return false }
        if isMember { return devices.handle(path[1]) }
        if workspace.isActive { return workspace.handle(path[1]) }
        return shared.handle(path[1])
    }
}
