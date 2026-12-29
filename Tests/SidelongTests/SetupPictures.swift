import Combine
import SwiftUI
import XCTest
@testable import Sidelong

/// Draws the settings and the introduction into PNG files, in light and dark and with made-up data, for a look at a change:
///
///     SIDELONG_PICTURES=/tmp/pictures swift test --filter SetupPictures
@MainActor
final class SetupPictures: XCTestCase {
    /// A module that isn't started, because it would show what this Mac has.
    private final class Still: MonitorModule {
        let module: any MonitorModule
        init(_ module: any MonitorModule) { self.module = module }
        var id: String { module.id }
        var title: String { module.title }
        var symbol: String { module.symbol }
        var changes: AnyPublisher<Void, Never> { module.changes }
        var settings: [SettingsPage] { module.settings }
        var introduction: IntroStep? { module.introduction }
    }

    private var output = URL(fileURLWithPath: "/")
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func testDraw() async throws {
        guard let path = ProcessInfo.processInfo.environment["SIDELONG_PICTURES"] else { throw XCTSkip("only on request") }
        output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let agents = AgentStore(sources: [])
        let store = WorkspaceStore(folder: folder, port: UInt16.random(in: 20_000...40_000), browses: false)
        let displays = DisplaysModule(workspace: store, agents: agents), usage = AIUsageModule(agents: agents, workspace: store)
        let modules = ModuleRegistry([RuntimesModule(agents: agents, workspace: store), usage, APICostModule(), displays].map(Still.init))
        let panel = SidePanel(modules), alerts = AlertCenter(modules, panel)
        // A tool that's off is listed also if this Mac doesn't have it.
        let hidden = UserDefaults.standard.string(forKey: "usage.hiddenTools")
        defer { UserDefaults.standard.set(hidden, forKey: "usage.hiddenTools") }
        for tool in [AITool.claudeCode, .codex, .gemini] { usage.store.setHidden(true, tool) }
        func draw(_ name: String, _ width: CGFloat, _ height: CGFloat, _ view: some View) async throws {
            try await save(name, NSSize(width: width, height: height), view.environmentObject(modules).environmentObject(panel).environmentObject(alerts))
        }

        for page in SettingsPage.all(modules) {
            let place = SettingsPlace()
            place.open(page)
            try await draw("settings \(page.id)", 760, 680, SettingsView(place: place))
        }
        for i in 0..<6 {
            let introduction = Introduction()
            introduction.go(i)
            try await draw("introduction \(i + 1)", 640, 640, IntroductionView(introduction: introduction) {})
        }

        let pc = ComputerID("pc"), laptop = ComputerID("laptop")
        func drawWorkspace(_ name: String, _ width: CGFloat) async throws {
            try await draw("workspace \(name)", width, 860, Form { displays.settings[0].content() }.formStyle(.grouped).tint(Theme.data))
        }
        store.config.computers = [.init(id: pc, name: "desk-pc", os: "windows", user: "", home: "", key: Data())]
        store.config.monitors = [.init(identity: .init(maker: "DEL", product: 1, serial: 7, name: "U2723QE"), keys: [pc: "a"], inputs: [.mac: .init(write: 17)])]
        store.config.devices = [
            .init(device: .init(id: "1", kind: .mouse, name: "MX Master 3S", bus: "bluetooth", vendor: 1, product: 2, hosts: 3), place: .mac, channels: [.mac: 0, pc: 1]),
            .init(device: .init(id: "2", kind: .keyboard, name: "Keychron K2", bus: "bluetooth", vendor: 1, product: 3), place: .mac),
        ]
        try await drawWorkspace("unfinished", 560)
        store.config.monitors[0].inputs[pc] = .init(write: 15)
        try await drawWorkspace("finished", 560)
        store.config.computers.append(.init(id: laptop, name: "atlas", os: "linux", user: "", home: "", key: Data()))
        store.config.monitors[0].keys[laptop] = "b"
        store.config.monitors[0].inputs[laptop] = .init(write: 27)
        try await drawWorkspace("narrow", 340)
    }

    private func save(_ name: String, _ size: NSSize, _ view: some View) async throws {
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: look)
            // Nobody sees it, but it has to be on screen, or nothing in it begins.
            w.alphaValue = 0
            w.ignoresMouseEvents = true
            let content = NSHostingController(rootView: view)
            content.sizingOptions = []
            content.sceneBridgingOptions = .all
            w.contentViewController = content
            w.setContentSize(size)
            w.orderFrontRegardless()
            try await Task.sleep(for: .seconds(3))
            let frame = try XCTUnwrap(w.contentView?.superview), image = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
            frame.cacheDisplay(in: frame.bounds, to: image)
            try XCTUnwrap(image.representation(using: .png, properties: [:]))
                .write(to: output.appendingPathComponent("\(name) \(look == .aqua ? "light" : "dark").png"))
            w.close()
        }
    }
}
