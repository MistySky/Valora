import Foundation
import XCTest
@testable import Valora

@MainActor
final class LauncherWindowPlacementTests: XCTestCase {
    func testDraggedWindowKeepsItsAnchorAndStaysInsideTheDisplay() {
        let bounds = CGRect(x: -1440, y: 120, width: 1440, height: 900)
        let size = TinycastPalettePlacement.frame(in: bounds).size
        let anchor = CGPoint(x: -930, y: 845)
        let dragged = TinycastPalettePlacement.frame(size: size, under: anchor, in: bounds)
        XCTAssertEqual(dragged.midX, anchor.x)
        XCTAssertEqual(dragged.maxY, anchor.y)
        let clamped = TinycastPalettePlacement.frame(size: size, under: .init(x: -1400, y: 400), in: bounds)
        XCTAssertTrue(bounds.insetBy(dx: 12, dy: 12).contains(clamped))
        XCTAssertEqual(clamped.minX, bounds.minX + 12)
        XCTAssertEqual(clamped.minY, bounds.minY + 12)
    }

    func testFullWindowFitsAndCentersOnEachDisplay() {
        for bounds in [CGRect(x: -1440, y: 200, width: 1440, height: 900),
                       CGRect(x: 1920, y: -100, width: 720, height: 550)] {
            let panel = TinycastPalettePlacement.frame(in: bounds)
            XCTAssertEqual(panel.width, min(800, bounds.width - 24))
            XCTAssertEqual(panel.height, min(600, bounds.height - 24))
            XCTAssertEqual(panel.midX, bounds.midX, accuracy: 0.5)
            XCTAssertEqual(panel.midY, bounds.midY, accuracy: 0.5)
            XCTAssertTrue(bounds.insetBy(dx: 12, dy: 12).contains(panel))
        }
    }
}
