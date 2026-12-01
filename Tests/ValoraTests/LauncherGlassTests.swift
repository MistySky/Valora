import AppKit
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class LauncherGlassTests: XCTestCase {
    func testReducedTransparencyFillsPanelAndLeavesRoundedCornersClear() throws {
        for scheme in [ColorScheme.light, .dark] {
            let view = LauncherPanelBackdrop(reduceTransparency: true)
                .frame(width: 120, height: 56)
                .environment(\.colorScheme, scheme)
            let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            for x in [24, 60, 96] {
                let interior = try XCTUnwrap(bitmap.colorAt(x: x, y: 28))
                XCTAssertEqual(interior.alphaComponent, 1, accuracy: 0.005)
            }
            for x in [0, 119] {
                for y in [0, 55] {
                    let corner = try XCTUnwrap(bitmap.colorAt(x: x, y: y))
                    XCTAssertEqual(corner.alphaComponent, 0, accuracy: 0.005)
                }
            }
        }
    }
}
