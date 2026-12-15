import Foundation
import ReferenceCore
import XCTest
@testable import Valora

@MainActor
final class LockCoordinatorArchitectureTests: XCTestCase {
    @MainActor
    private final class Fixture {
        let suite = "valora.lock.surface." + UUID().uuidString
        let factory = LockMusicCoordinatorTests.FakeWindowFactory()
        let scheduler = LockMusicCoordinatorTests.FakeScheduler()
        let space = LockMusicCoordinatorTests.FakeSpace()
        let notch = LockMusicCoordinatorTests.FakeNotch(11)
        let model: AppModel
        var frame = CGRect(x: -1280, y: 70, width: 1280, height: 800)
        var checked: [Int] = []
        var composited: Bool? = false

        init() {
            model = AppModel(settings: RevivalSettings(defaults: UserDefaults(suiteName: suite)!))
            model.lockScreen.isSessionLocked = true
            model.lockScreen.indicator.forceLocked()
        }

        func surface() -> LockNotchSurface {
            LockNotchSurface(model: model, overlayWindowFactory: factory, notchWindowProvider: { self.notch },
                             displayFrame: { self.frame }, scheduler: scheduler,
                             lockSpace: space, usePresentationSpace: true, isComposited: { number in
                self.checked.append(number)
                return self.composited
            })
        }

        isolated deinit { model.settings.defaults.removePersistentDomain(forName: suite) }
    }

    func testReusedWindowNumberCannotDeliverOldOverlayCheckToNewWindow() throws {
        let f = Fixture()
        let surface = f.surface()
        surface.sync()
        let old = try XCTUnwrap(f.factory.windows.first)
        let late = try XCTUnwrap(f.scheduler.tasks.first?.action)
        surface.releaseOverlay()
        XCTAssertTrue(old.closed)
        surface.sync()
        XCTAssertEqual(f.factory.windows.count, 2)
        let current = try XCTUnwrap(f.factory.windows.last)
        current.windowNumber = old.windowNumber
        late()
        XCTAssertTrue(f.checked.isEmpty)
        XCTAssertTrue(f.model.lockScreen.overlayReady)
        XCTAssertTrue(current.isVisible)
        XCTAssertFalse(current.closed)
        surface.unmount()
    }

    func testOnlyDefiniteCompositionFailureFallsBackAndRetiredCheckCannotRemount() throws {
        let f = Fixture()
        let surface = f.surface()
        surface.sync()
        let overlay = try XCTUnwrap(f.factory.windows.first)
        XCTAssertTrue(f.model.lockScreen.overlayReady)
        XCTAssertFalse(f.model.lockScreen.notchMounted)
        XCTAssertEqual(f.scheduler.tasks.map(\.delay), [0.25])
        f.scheduler.tasks.first?.fire()
        XCTAssertEqual(f.checked, [overlay.windowNumber])
        XCTAssertTrue(overlay.closed)
        XCTAssertNil(overlay.rootView)
        XCTAssertFalse(f.model.lockScreen.overlayReady)
        XCTAssertTrue(f.model.lockScreen.notchMounted)
        XCTAssertEqual(f.scheduler.tasks.map(\.delay), [0.25, 0.25])
        let late = try XCTUnwrap(f.scheduler.tasks.last?.action)
        surface.retireChecks()
        late()
        XCTAssertEqual(f.checked, [overlay.windowNumber])
        XCTAssertEqual(f.space.detached, [overlay.windowNumber])
        surface.unmount()
        XCTAssertEqual(f.space.detached, [overlay.windowNumber, f.notch.windowNumber])
        XCTAssertFalse(f.model.lockScreen.notchMounted)
    }

    func testOldFallbackCheckCannotDetachANewMountOfTheSameDesktopPanel() throws {
        let f = Fixture()
        let surface = f.surface()
        f.model.lockScreen.indicator.forceHidden()
        f.model.lockScreen.indicator.beginLocking()
        surface.sync()
        let late = try XCTUnwrap(f.scheduler.tasks.first?.action)
        surface.unmount()
        surface.sync()
        XCTAssertEqual(f.scheduler.tasks.count, 2)
        let before = f.space.detached
        late()
        XCTAssertTrue(f.checked.isEmpty)
        XCTAssertEqual(f.space.detached, before)
        f.scheduler.tasks.last?.fire()
        XCTAssertEqual(f.checked, [f.notch.windowNumber])
        XCTAssertEqual(f.space.detached, before + [f.notch.windowNumber])
        XCTAssertTrue(f.model.lockScreen.notchMounted)
        surface.unmount()
    }

    func testUnknownCompositionKeepsOverlayUntilOwnerIsReleased() throws {
        let f = Fixture()
        f.composited = nil
        var surface: LockNotchSurface? = f.surface()
        weak let owner = surface
        surface?.sync()
        let overlay = try XCTUnwrap(f.factory.windows.first)
        f.scheduler.tasks.first?.fire()
        XCTAssertEqual(f.checked, [overlay.windowNumber])
        XCTAssertTrue(overlay.isVisible)
        XCTAssertTrue(f.model.lockScreen.overlayReady)
        surface = nil
        XCTAssertNil(owner)
        XCTAssertTrue(overlay.closed)
        XCTAssertNil(overlay.rootView)
        XCTAssertEqual(f.space.detached, [overlay.windowNumber])
        XCTAssertTrue(f.model.lockScreen.overlayReady, "Owner loss must not reset a potentially reused model")
    }

    func testFailedMigrationRetriesOnlyOnNewFrameOrExplicitInvalidation() {
        let f = Fixture()
        f.space.migrateResult = false
        let surface = f.surface()
        surface.sync()
        surface.sync()
        XCTAssertEqual(f.factory.windows.count, 1)
        XCTAssertTrue(f.model.lockScreen.notchMounted)
        f.frame.origin.x += 0.5
        surface.sync()
        surface.sync()
        XCTAssertEqual(f.factory.windows.count, 2)
        XCTAssertTrue(f.factory.windows.allSatisfy { $0.closed && $0.rootView == nil })
        f.space.migrateResult = true
        surface.allowOverlayRetry()
        surface.sync()
        XCTAssertEqual(f.factory.windows.count, 3)
        XCTAssertTrue(f.model.lockScreen.overlayReady)
        XCTAssertFalse(f.model.lockScreen.notchMounted)
        XCTAssertEqual(f.space.detached, [f.notch.windowNumber])
        surface.unmount()
    }
}
