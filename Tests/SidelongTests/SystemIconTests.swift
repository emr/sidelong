import AppKit
import XCTest
@testable import Sidelong

final class SystemIconTests: XCTestCase {
    /// macOS draws them from SVG, and leaves out what it can't read.
    func testTheLogosAreDrawn() throws {
        for (system, share) in [SystemIcon.System.windows: 0.77, .linux: 0.18] {
            XCTAssertEqual(try filled(try XCTUnwrap(SystemIcon.logos[system])), share, accuracy: 0.03)
        }
        let tools = ["claude": 0.398, "claude-code": 0.422, "codex": 0.701, "gemini-cli": 0.308, "copilot-cli": 0.296, "opencode": 0.389, "grok": 0.226,
                     "qwen-code": 0.498, "amp": 0.401, "goose": 0.418, "kimi-code": 0.253, "chatgpt": 0.362, "kilo-code": 0.432, "cline": 0.586, "pi": 0.525,
                     "devin": 0.44, "mistral-vibe": 0.408, "cursor": 0.477, "antigravity": 0.344]
        XCTAssertEqual(Set(ToolLogo.logos.keys), Set(tools.keys))
        for (tool, share) in tools { XCTAssertEqual(try filled(try XCTUnwrap(ToolLogo.logos[tool])), share, accuracy: 0.03, tool) }
        XCTAssertTrue(Set(tools.keys).subtracting(["claude", "chatgpt"]).isSubset(of: AITool.all.map(\.id)))
    }

    /// macOS has no symbol for a name it doesn't know, and shows nothing.
    @MainActor
    func testTheMarksAreSymbols() {
        for name in PlatformStatus.Mark.allCases.flatMap({ [$0.symbol] + ($0.bubble.map { [$0] } ?? []) }) + AITool.all.map(\.symbol) + ["cloud", "bubble.left.fill", "arrow.triangle.branch", "chevron.up"] {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
    }

    /// The share of the box that a logo covers.
    private func filled(_ logo: NSImage) throws -> Double {
        XCTAssertTrue(logo.isTemplate)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        logo.draw(in: NSRect(x: 0, y: 0, width: 48, height: 48))
        NSGraphicsContext.restoreGraphicsState()
        return Double((0..<48 * 48).filter { bitmap.colorAt(x: $0 % 48, y: $0 / 48)?.alphaComponent ?? 0 > 0.5 }.count) / (48 * 48)
    }
}
