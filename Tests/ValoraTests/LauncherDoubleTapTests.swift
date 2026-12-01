import AppKit
import Carbon
import XCTest
@testable import Valora

final class LauncherDoubleTapTests: XCTestCase {
    private func tap(_ detector: inout LauncherDoubleTapDetector, key: Int, flag: NSEvent.ModifierFlags,
                     at time: TimeInterval, holding: TimeInterval = 0.06) -> LauncherModifier? {
        XCTAssertNil(detector.flagsChanged(key: key, flags: flag, at: time))
        return detector.flagsChanged(key: key, flags: [], at: time + holding)
    }

    func testFourModifiersOnEitherSideFireOnlyAfterTheSecondRelease() {
        for (modifier, flag, left, right): (LauncherModifier, NSEvent.ModifierFlags, Int, Int) in [
            (.shift, .shift, kVK_Shift, kVK_RightShift), (.control, .control, kVK_Control, kVK_RightControl),
            (.option, .option, kVK_Option, kVK_RightOption), (.command, .command, kVK_Command, kVK_RightCommand)
        ] {
            var detector = LauncherDoubleTapDetector()
            XCTAssertNil(tap(&detector, key: left, flag: flag, at: 0))
            XCTAssertEqual(tap(&detector, key: right, flag: flag, at: 0.16), modifier)
            XCTAssertNil(tap(&detector, key: right, flag: flag, at: 0.3))
        }
    }

    func testMixedModifiersOverlappingSidesDisabledRecorderAndTimingCannotComplete() {
        var detector = LauncherDoubleTapDetector()
        XCTAssertNil(tap(&detector, key: kVK_Control, flag: .control, at: 0))
        XCTAssertNil(tap(&detector, key: kVK_Shift, flag: .shift, at: 0.14))
        XCTAssertNil(tap(&detector, key: kVK_Shift, flag: .shift, at: 1))
        XCTAssertNil(tap(&detector, key: kVK_Shift, flag: .shift, at: 1.15, holding: 0.50))
        XCTAssertNil(tap(&detector, key: kVK_Shift, flag: .shift, at: 1.8))
        detector.reset()
        XCTAssertNil(tap(&detector, key: kVK_Shift, flag: .shift, at: 1.96))
        XCTAssertNil(detector.flagsChanged(key: kVK_Shift, flags: .shift, at: 2.1))
        XCTAssertNil(detector.flagsChanged(key: kVK_RightShift, flags: .shift, at: 2.11))
        XCTAssertNil(detector.flagsChanged(key: kVK_Shift, flags: .shift, at: 2.14))
        XCTAssertNil(detector.flagsChanged(key: kVK_RightShift, flags: [], at: 2.18))
        XCTAssertNil(tap(&detector, key: kVK_Shift, flag: .shift, at: 2.29))
    }

    func testAdditionalModifierAndFnCancelTheGestureButCapsLockCanStayOn() {
        var detector = LauncherDoubleTapDetector()
        XCTAssertNil(tap(&detector, key: kVK_Command, flag: .command, at: 0))
        XCTAssertNil(detector.flagsChanged(key: kVK_Command, flags: .command, at: 0.12))
        XCTAssertNil(detector.flagsChanged(key: kVK_Shift, flags: [.command, .shift], at: 0.13))
        XCTAssertNil(detector.flagsChanged(key: kVK_Control, flags: [.command, .shift, .control], at: 0.14))
        XCTAssertNil(detector.flagsChanged(key: kVK_Control, flags: [.command, .shift], at: 0.15))
        XCTAssertNil(detector.flagsChanged(key: kVK_Shift, flags: .command, at: 0.16))
        XCTAssertNil(detector.flagsChanged(key: kVK_Command, flags: [], at: 0.17))
        XCTAssertNil(tap(&detector, key: kVK_Command, flag: [.command, .function], at: 0.25))
        for time in [1.0, 1.14] {
            XCTAssertNil(detector.flagsChanged(key: kVK_Command, flags: [.command, .capsLock], at: time))
            XCTAssertEqual(detector.flagsChanged(key: kVK_Command, flags: .capsLock, at: time + 0.06),
                           time == 1 ? nil : .command)
        }
    }

    @MainActor func testTypingAndMouseClicksCancelBothDuringAndBetweenTaps() throws {
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                 timestamp: 1, windowNumber: 0, context: nil, characters: "x",
                                                 charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7))
        let mouse = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                                                      timestamp: 1, windowNumber: 0, context: nil, eventNumber: 1,
                                                      clickCount: 1, pressure: 1))
        for event in [key, mouse] {
            var detector = LauncherDoubleTapDetector()
            XCTAssertNil(tap(&detector, key: kVK_Option, flag: .option, at: 0.85))
            XCTAssertNil(detector.handle(event))
            XCTAssertNil(tap(&detector, key: kVK_Option, flag: .option, at: 1.02))
            XCTAssertNil(detector.flagsChanged(key: kVK_Option, flags: .option, at: 1.15))
            XCTAssertNil(detector.handle(event))
            XCTAssertNil(detector.flagsChanged(key: kVK_Option, flags: [], at: 1.21))
            XCTAssertNil(tap(&detector, key: kVK_Option, flag: .option, at: 1.3))
        }
    }
}
