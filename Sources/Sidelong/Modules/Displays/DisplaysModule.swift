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
        for change in [shared.objectWillChange, levels.objectWillChange, levels.keys.objectWillChange] {
            change.sink { [weak self] in self?.objectWillChange.send() }.store(in: &workspaceChanges)
        }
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

    func makeDock() -> AnyView? { AnyView(DisplaysView(module: self, shared: shared, levels: levels)) }
    func makeSettings() -> AnyView? { AnyView(DisplaysSettings(module: self, shared: shared, levels: levels, keys: levels.keys)) }
    func makeMenuItems() -> AnyView? { AnyView(DisplaysMenuItems(module: self, shared: shared)) }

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
        // Its card is gone, and nobody would see who asks to join.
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
