import AppKit
import XCTest
@testable import Sidelong

final class SystemIconTests: XCTestCase {
    /// macOS draws them from SVG, and leaves out what it can't read.
    func testTheLogosAreDrawn() throws {
        for system in [SystemIcon.System.windows, .linux] {
            let logo = try XCTUnwrap(SystemIcon.logos[system])
            XCTAssertTrue(logo.isTemplate)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48, bitsPerSample: 8,
                                                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            logo.draw(in: NSRect(x: 0, y: 0, width: 48, height: 48))
            NSGraphicsContext.restoreGraphicsState()
            let filled = (0..<48 * 48).filter { bitmap.colorAt(x: $0 % 48, y: $0 / 48)?.alphaComponent ?? 0 > 0.5 }.count
            // The share of the box that each covers in a browser.
            XCTAssertEqual(Double(filled) / (48 * 48), system == .windows ? 0.77 : 0.18, accuracy: 0.03)
        }
    }
}
