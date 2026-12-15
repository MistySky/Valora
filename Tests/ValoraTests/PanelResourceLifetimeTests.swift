import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class PanelResourceLifetimeTests: XCTestCase {
    // Never start the menu module or show the popover. Drive only delegate
    // callbacks with a disposable controller in place of a hosting hierarchy.
    private func menu() -> MenuBarModuleController {
        MenuBarModuleController(monitor: SystemMonitor(), calendar: CalmonCalendarModel(preview: true),
                                onSettings: {}, onQuit: {})
    }

    private func host() -> NSViewController {
        let host = NSViewController()
        host.view = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        return host
    }

    func testPopoverReleasesContentOnlyWhenCloseCompletes() {
        let menu = menu()
        let popover = menu.calendarPopoverForDiagnostics
        weak var retained: NSViewController?
        autoreleasepool {
            let content = host()
            retained = content
            popover.contentViewController = content
            menu.popoverWillClose(Notification(name: NSPopover.willCloseNotification, object: popover))
            XCTAssertTrue(popover.contentViewController === content)
            menu.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover))
            XCTAssertNil(popover.contentViewController)
        }
        XCTAssertNil(retained)
        XCTAssertEqual(menu.panelCloseCount, 1)
    }

    func testDelayedPopoverCloseCannotClearReplacementHost() {
        let menu = menu()
        let popover = menu.calendarPopoverForDiagnostics
        let first = host()
        let replacement = host()
        popover.contentViewController = first
        menu.popoverWillClose(Notification(name: NSPopover.willCloseNotification, object: popover))
        popover.contentViewController = replacement
        menu.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover))
        XCTAssertTrue(popover.contentViewController === replacement)
        XCTAssertEqual(menu.panelCloseCount, 0)
        menu.popoverWillClose(Notification(name: NSPopover.willCloseNotification, object: popover))
        menu.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover))
        XCTAssertNil(popover.contentViewController)
        XCTAssertEqual(menu.panelCloseCount, 1)
    }

    @MainActor
    private final class LockFixture {
        let factory = LockMusicCoordinatorTests.FakeWindowFactory()
        let space = LockMusicCoordinatorTests.FakeSpace()
        let events = LockMusicCoordinatorTests.FakeEventSource()
        let scheduler = LockMusicCoordinatorTests.FakeScheduler()
        let sound = LockMusicCoordinatorTests.SoundSpy()
        let suite = "valora.panel-lifetime.\(UUID().uuidString)"
        let model: AppModel

        init() {
            let defaults = UserDefaults(suiteName: suite)!
            defaults.set(["enableLockScreen": true, "showOnDisplay": "All displays"],
                         forKey: "referenceSettingsUI")
            model = AppModel(settings: RevivalSettings(defaults: defaults))
            model.title = "Fixture"
            model.playing = true
        }

        isolated deinit { model.settings.defaults.removePersistentDomain(forName: suite) }

        func coordinator() -> LockMusicCoordinator {
            let screens = [0, 1].map { index in
                DisplayDescriptor(id: "fake-\(index)", name: "Fixture",
                                  frame: CGRect(x: CGFloat(index) * 1440, y: 0, width: 1440, height: 900),
                                  safeAreaTop: 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil,
                                  menuBarHeight: 24)
            }
            return LockMusicCoordinator(model, windowFactory: factory, overlayWindowFactory: factory,
                                        displayProvider: { screens }, spaceFactory: { [space] in space },
                                        eventSource: events, scheduler: scheduler, clock: { 100 },
                                        sessionLocked: { true }, sound: sound)
        }
    }

    func testRetainedCardViewsAndVolumeBindingDoNotOwnTheSession() {
        let fixture = LockFixture()
        var session: LockMusicCoordinator? = fixture.coordinator()
        weak let owner = session
        let music = LockMusicView(model: fixture.model, settings: fixture.model.settings, coordinator: session!)
        let information = LockInformationView(coordinator: session!)
        var changes = 0
        let observation = session!.cardUpdates.objectWillChange.sink { changes += 1 }
        let binding = music.volumeBinding
        binding.wrappedValue = true
        XCTAssertTrue(binding.wrappedValue)
        XCTAssertEqual(session?.showsVolume, true)
        XCTAssertEqual(changes, 1)
        session = nil
        withExtendedLifetime((music, information, observation)) {
            XCTAssertNil(owner)
            binding.wrappedValue = true
            XCTAssertFalse(binding.wrappedValue)
            XCTAssertEqual(changes, 1)
        }
    }

    func testAbandonedSessionReleasesBothScreensAndPendingWork() {
        let fixture = LockFixture()
        var session: LockMusicCoordinator? = fixture.coordinator()
        weak let owner = session
        session?.setEnabled(true)
        let windows = fixture.factory.windows
        XCTAssertEqual(windows.count, 6)
        XCTAssertTrue(windows.allSatisfy { $0.rootView != nil })
        XCTAssertFalse(fixture.scheduler.tasks.isEmpty)
        session = nil
        XCTAssertNil(owner)
        XCTAssertTrue(windows.allSatisfy { $0.closed && !$0.isVisible && $0.rootView == nil })
        XCTAssertTrue(windows.allSatisfy { fixture.space.detached.contains($0.windowNumber) })
        XCTAssertTrue(fixture.scheduler.tasks.allSatisfy(\.cancelled))
        XCTAssertEqual(fixture.events.stopCount, 1)
        XCTAssertNil(fixture.events.onLocked)
        XCTAssertNil(fixture.events.onSleep)
        XCTAssertNil(fixture.events.onWake)
        XCTAssertNil(fixture.events.onScreensChanged)
        XCTAssertEqual(fixture.sound.stopCount, 1)
    }

    func testExplicitStopDoesNotRepeatResourceTeardownAtDeinit() {
        let fixture = LockFixture()
        var session: LockMusicCoordinator? = fixture.coordinator()
        weak let owner = session
        session?.setEnabled(true)
        session?.stop()
        let detached = fixture.space.detached
        XCTAssertFalse(detached.isEmpty)
        session = nil
        XCTAssertNil(owner)
        XCTAssertEqual(fixture.space.detached, detached)
        XCTAssertEqual(fixture.events.stopCount, 1)
        XCTAssertEqual(fixture.sound.stopCount, 1)
    }
}
