import AppKit
import Carbon
import XCTest
@testable import Valora

@MainActor
final class LauncherShortcutTests: XCTestCase {
    private let optionSpace = LauncherShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))

    @MainActor private final class Registrar {
        var occupied: [LauncherShortcut] = []
        var allowMonitoring = true
        var recordingTransitions: [Bool] = []
        var registered: [LauncherShortcut] = []
        var attempts: [LauncherShortcut] = []
        var invoke: (@MainActor () -> Void)?

        func register(_ shortcut: LauncherShortcut, invoke: @escaping @MainActor () -> Void) throws -> LauncherHotKeyController.Registration {
            attempts.append(shortcut)
            if case .doubleTap = shortcut, !allowMonitoring { throw LauncherShortcutError.inputMonitoring }
            if occupied.contains(shortcut) { throw LauncherShortcutError.occupied }
            registered.append(shortcut)
            self.invoke = invoke
            return .init(cancel: { self.registered.removeAll { $0 == shortcut } },
                         setRecording: { self.recordingTransitions.append($0) })
        }
    }

    private func withDefaults(_ run: (UserDefaults) -> Void) {
        let suite = "ValoraTests.LauncherShortcut.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        run(defaults)
    }

    func testDefaultStartStopAndRecordingRoute() {
        withDefaults { defaults in
            let registrar = Registrar()
            var invocations = 0
            let controller = LauncherHotKeyController(defaults: defaults, register: registrar.register) { invocations += 1 }
            XCTAssertTrue(registrar.registered.isEmpty)
            controller.start()
            controller.start()
            XCTAssertNil(controller.shortcut)
            XCTAssertTrue(registrar.attempts.isEmpty)
            controller.assign(optionSpace)
            XCTAssertEqual(registrar.attempts, [optionSpace])
            registrar.invoke?()
            XCTAssertEqual(invocations, 1)
            controller.beginRecording()
            registrar.invoke?()
            XCTAssertFalse(controller.isRecording)
            XCTAssertEqual(invocations, 1)
            controller.stop()
            registrar.invoke?()
            XCTAssertTrue(registrar.registered.isEmpty)
            XCTAssertEqual(invocations, 1)
            controller.start()
            XCTAssertEqual(registrar.registered, [optionSpace])
        }
    }

    func testConflictPreservesOldRegistrationAndSuccessfulReplacementPersists() {
        withDefaults { defaults in
            let registrar = Registrar()
            let controller = LauncherHotKeyController(defaults: defaults, register: registrar.register) {}
            controller.start()
            let new = LauncherShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | optionKey))
            controller.assign(optionSpace)
            registrar.occupied = [new]
            controller.assign(new)
            XCTAssertEqual(registrar.registered, [optionSpace])
            XCTAssertEqual(controller.shortcut, optionSpace)
            XCTAssertEqual(controller.message, "快捷键已被占用，原快捷键仍然有效。")
            let afterConflict = LauncherHotKeyController(defaults: defaults, register: registrar.register) {}
            XCTAssertEqual(afterConflict.shortcut, optionSpace)
            registrar.occupied = []
            controller.assign(new)
            XCTAssertEqual(registrar.registered, [new])
            XCTAssertNil(controller.message)
            controller.stop()
            let restarted = LauncherHotKeyController(defaults: defaults, register: registrar.register) {}
            restarted.start()
            XCTAssertEqual(registrar.registered, [new])
        }
    }

    func testClearingSurvivesRestartAndAConflictedChoiceCanBeReplaced() {
        withDefaults { defaults in
            let registrar = Registrar()
            registrar.occupied = [optionSpace]
            let controller = LauncherHotKeyController(defaults: defaults, register: registrar.register) {}
            controller.start()
            controller.assign(optionSpace)
            XCTAssertEqual(controller.message, "快捷键已被占用，请设置其他组合。")
            XCTAssertTrue(registrar.registered.isEmpty)
            let new = LauncherShortcut(keyCode: UInt32(kVK_F13), modifiers: 0)
            controller.assign(new)
            XCTAssertEqual(registrar.registered, [new])
            controller.clear()
            XCTAssertNil(controller.shortcut)
            XCTAssertTrue(registrar.registered.isEmpty)
            let restarted = LauncherHotKeyController(defaults: defaults, register: registrar.register) {}
            restarted.start()
            XCTAssertNil(restarted.shortcut)
            XCTAssertEqual(registrar.attempts, [optionSpace, new])
        }
    }

    func testExplicitLegacyShortcutAndDoubleTapSurviveRelaunch() {
        withDefaults { defaults in
            defaults.set(["keyCode": UInt32(kVK_Space), "modifiers": UInt32(optionKey)], forKey: "launcherGlobalShortcut")
            let registrar = Registrar()
            let controller = LauncherHotKeyController(defaults: defaults, register: registrar.register) {}
            controller.start()
            XCTAssertEqual(registrar.registered, [optionSpace])
            controller.assign(.doubleTap(.shift))
            XCTAssertEqual(registrar.registered, [.doubleTap(.shift)])
            XCTAssertEqual(controller.shortcut?.keyTitle, "轻点两次")
            XCTAssertEqual(controller.shortcut?.modifiers, UInt32(shiftKey))
            controller.stop()
            var opened = 0
            let next = LauncherHotKeyController(defaults: defaults, register: registrar.register) { opened += 1 }
            next.start()
            XCTAssertEqual(registrar.registered, [.doubleTap(.shift)])
            next.beginRecording()
            registrar.invoke?()
            XCTAssertTrue(next.isRecording)
            XCTAssertEqual(opened, 0)
            next.endRecording()
            XCTAssertEqual(registrar.recordingTransitions, [true, false])
            registrar.invoke?()
            XCTAssertEqual(opened, 1)
            next.clear()
            XCTAssertTrue(registrar.registered.isEmpty)
        }
    }

    func testMissingInputMonitoringPreservesActiveBindingAndItsStoredValue() {
        withDefaults { defaults in
            let registrar = Registrar()
            registrar.allowMonitoring = false
            var opened = 0
            let controller = LauncherHotKeyController(defaults: defaults, register: registrar.register) { opened += 1 }
            controller.start()
            controller.assign(optionSpace)
            controller.beginRecording()
            controller.assign(.doubleTap(.option))
            XCTAssertTrue(controller.needsInputMonitoring)
            XCTAssertFalse(controller.isRecording)
            XCTAssertEqual(controller.shortcut, optionSpace)
            XCTAssertEqual(registrar.registered, [optionSpace])
            registrar.invoke?()
            XCTAssertEqual(opened, 1)
            let recovered = LauncherHotKeyController(defaults: defaults, register: registrar.register) {}
            XCTAssertEqual(recovered.shortcut, optionSpace)
            controller.assign(optionSpace)
            XCTAssertFalse(controller.needsInputMonitoring)
            controller.assign(.doubleTap(.control))
            controller.setEnabled(false)
            XCTAssertFalse(controller.needsInputMonitoring)
            XCTAssertNil(controller.message)
            controller.setEnabled(true)
            controller.assign(.doubleTap(.command))
            controller.clear()
            XCTAssertFalse(controller.needsInputMonitoring)
            XCTAssertNil(controller.message)
        }
    }

    func testAHeldShortcutInvokesOnceUntilItsKeyUp() {
        var press = LauncherHotKeyPressState()
        XCTAssertTrue(press.shouldInvoke(keyDown: true))
        XCTAssertFalse(press.shouldInvoke(keyDown: true))
        XCTAssertFalse(press.shouldInvoke(keyDown: false))
        XCTAssertFalse(press.shouldInvoke(keyDown: false))
        XCTAssertTrue(press.shouldInvoke(keyDown: true))
    }

    func testPlainTypingIsPreservedAndFunctionKeysAreAvailable() {
        XCTAssertFalse(LauncherShortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: 0).isAssignable)
        XCTAssertFalse(LauncherShortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(shiftKey)).isAssignable)
        XCTAssertFalse(LauncherShortcut(keyCode: 300, modifiers: UInt32(cmdKey)).isAssignable)
        XCTAssertTrue(LauncherShortcut(keyCode: UInt32(kVK_F1), modifiers: 0).isAssignable)
        XCTAssertEqual(LauncherShortcut.carbonModifiers([.capsLock, .function, .option, .shift]), UInt32(optionKey | shiftKey))
        XCTAssertEqual(optionSpace.title, "⌥空格")
    }

    func testFeatureSwitchReleasesTheRegistrationAndRemembersTheChosenKey() {
        withDefaults { defaults in
            let registrar = Registrar()
            var calls = 0
            let control = LauncherHotKeyController(defaults: defaults, register: registrar.register) { calls += 1 }
            control.start()
            let custom = LauncherShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(optionKey | controlKey))
            control.assign(custom)
            control.beginRecording()
            control.setEnabled(false)
            XCTAssertFalse(control.isRecording)
            registrar.invoke?()
            XCTAssertEqual(calls, 0)
            XCTAssertTrue(registrar.registered.isEmpty)
            let reopened = LauncherHotKeyController(defaults: defaults, register: registrar.register) {}
            reopened.start()
            XCTAssertFalse(reopened.isEnabled)
            XCTAssertEqual(reopened.shortcut, custom)
            XCTAssertTrue(registrar.registered.isEmpty)
            reopened.setEnabled(true)
            XCTAssertEqual(registrar.registered, [custom])
            reopened.stop()
        }
    }
}
