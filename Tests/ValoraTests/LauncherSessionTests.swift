import CoreGraphics
import XCTest
@testable import Valora

@MainActor
final class LauncherSessionTests: XCTestCase {
    func testOnlyAnUnlockedConsoleSessionCanPresentTheLauncher() {
        let console = kCGSessionOnConsoleKey as String
        let locked = "CGSSessionScreenIsLocked"
        XCTAssertTrue(AppDelegate.canPresentLauncher(in: [console: true]))
        XCTAssertTrue(AppDelegate.canPresentLauncher(in: [console: true, locked: false]))
        XCTAssertFalse(AppDelegate.canPresentLauncher(in: [console: true, locked: true]))
        XCTAssertFalse(AppDelegate.canPresentLauncher(in: [console: false, locked: false]))
        XCTAssertFalse(AppDelegate.canPresentLauncher(in: [locked: false]))
        XCTAssertFalse(AppDelegate.canPresentLauncher(in: nil))
    }
}
