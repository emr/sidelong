import Combine
import XCTest
@testable import Sidelong

@MainActor
final class DisplaysModuleTests: XCTestCase {
    /// A drag on the brightness bar changes what the bar shows, not the pile.
    func testBrightnessDoesntChangeThePile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let module = DisplaysModule(workspace: WorkspaceStore(folder: folder, port: UInt16.random(in: 20_000...40_000), browses: false),
                                    agents: AgentStore(sources: []))
        var changes = 0
        let watch = module.changes.sink { changes += 1 }
        defer { watch.cancel() }
        module.levels.objectWillChange.send()
        module.levels.keys.objectWillChange.send()
        module.shared.objectWillChange.send()
        XCTAssertEqual(changes, 0)
        module.workspace.objectWillChange.send()
        XCTAssertEqual(changes, 1)
    }
}
