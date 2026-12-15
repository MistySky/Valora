import Combine
import ReferenceCore
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class IdleNotchStatusTests: XCTestCase {
    func testSubscriptionsAndWindowsUseOneRemainingPercentage() throws {
        for (plan, expected) in [("plus", 79), ("pro", 38), ("prolite", 38), ("unknown", 79)] {
            let result = try CodexRateLimitsParser.parse(object: ["rateLimitsByLimitId": [
                "codex": ["planType": plan,
                          "primary": ["windowDurationMins": 300, "usedPercent": 21],
                          "secondary": ["windowDurationMins": 10080, "usedPercent": 62]]
            ]])
            XCTAssertEqual(CodexUsageSnapshot(reading: result, now: Date()).idleRemainingPercent, expected)
        }
        let weekOnly = try CodexRateLimitsParser.parse(object: ["rateLimits": [
            "secondary": ["windowDurationMins": 10080, "usedPercent": 100]
        ]])
        XCTAssertEqual(CodexUsageSnapshot(reading: weekOnly, now: Date()).idleRemainingPercent, 0)
        XCTAssertNil(CodexUsageSnapshot.initial.idleRemainingPercent)
    }

    func testMasterSwitchAloneControlsDesktopQuotaAcrossLockHideSleepAndDisplayChanges() async throws {
        let suite = "valora.notch-demand." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Old location choices can be present in users' existing preferences.
        var preferences = ["enableCodexUsage": false, "codexUsagePanel": true, "codexUsageIdle": false]
        defaults.set(preferences, forKey: "referenceSettingsUI")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.settings.nowPlayingEnabled = false
        XCTAssertFalse(model.hasTrack)
        let external = NotchGeometry.calculate(screenWidth: 1920, safeAreaTop: 0, auxiliaryLeftWidth: nil,
            auxiliaryRightWidth: nil, menuBarHeight: 24, simulated: false)
        let physical = model.notchGeometry
        model.notchGeometry = external
        let locked = CurrentValueSubject<Bool, Never>(false)
        let asleep = CurrentValueSubject<Bool, Never>(false)
        let provider = CodexUsageProvider(readLimits: {
            CodexRateLimits(fiveHour: nil, week: .init(usedPercent: 51, resetsAt: nil),
                            resetAvailableCount: 4, resetCredits: [], observedAt: Date())
        })
        var lockSubscriptions = 0
        let lockEvents = locked.handleEvents(receiveSubscription: { _ in lockSubscriptions += 1 },
                                             receiveCancel: { lockSubscriptions -= 1 })
        let observer = CodexNotchDemand.observe(model, systemLocked: lockEvents.eraseToAnyPublisher(),
            displaysAsleep: asleep.eraseToAnyPublisher(), makeProvider: { provider })
        defer { observer.cancel(); provider.stop() }
        XCTAssertNil(model.codexUsage)
        XCTAssertEqual(lockSubscriptions, 0)
        preferences["enableCodexUsage"] = true
        defaults.set(preferences, forKey: "referenceSettingsUI")
        model.settings.reloadPreferences()
        let deadline = ContinuousClock.now + .seconds(2)
        while provider.snapshot.week == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(provider.snapshot.week?.usedPercent, 51)
        XCTAssertEqual(provider.requestCount, 1)
        XCTAssertEqual(lockSubscriptions, 1)
        XCTAssertTrue(model.eligibleForIdleStatus)
        XCTAssertNil(model.expandedMonitorDevice)
        locked.send(true) // Lock-card presentation can be disabled independently.
        XCTAssertFalse(provider.isRunningForTest)
        XCTAssertFalse(model.lockScreen.isSessionLocked)
        model.notchSurfaceOnScreen = false
        locked.send(false)
        XCTAssertFalse(provider.isRunningForTest)
        model.notchSurfaceOnScreen = true
        XCTAssertEqual(provider.snapshot.week?.usedPercent, 51)
        XCTAssertEqual(provider.requestCount, 1)
        model.lockScreen.isSessionLocked = true
        XCTAssertFalse(provider.isRunningForTest)
        model.lockScreen.isSessionLocked = false
        asleep.send(true)
        XCTAssertFalse(provider.isRunningForTest)
        asleep.send(false)
        XCTAssertTrue(provider.isRunningForTest)
        model.notchGeometry = physical
        XCTAssertFalse(provider.isRunningForTest)
        model.presenter.expand()
        XCTAssertTrue(model.expandedShowsMonitor)
        XCTAssertTrue(provider.isRunningForTest)
        XCTAssertEqual(provider.requestCount, 1)
        model.presenter.collapse()
        XCTAssertFalse(provider.isRunningForTest)
        preferences["enableCodexUsage"] = false
        defaults.set(preferences, forKey: "referenceSettingsUI")
        model.settings.reloadPreferences()
        model.notchGeometry = external
        XCTAssertEqual(lockSubscriptions, 0)
        XCTAssertFalse(provider.isRunningForTest)
        preferences["enableCodexUsage"] = true
        defaults.set(preferences, forKey: "referenceSettingsUI")
        model.settings.reloadPreferences()
        XCTAssertNil(provider.snapshot.week)
        XCTAssertEqual(provider.requestCount, 2)
    }

    func testMusicOffCompactReadoutsFollowEachMasterAndStayVisibleWhileFloating() async throws {
        let suite = "valora.idle-host.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let draft = SettingsDraft(defaults: defaults)
        draft.binding("enableCodexUsage", false).wrappedValue = true
        let settings = RevivalSettings(defaults: defaults)
        settings.bluetoothEnabled = true
        settings.nowPlayingEnabled = false
        let model = AppModel(settings: settings)
        XCTAssertFalse(model.hasTrack)
        model.notchGeometry = .calculate(screenWidth: 1920, safeAreaTop: 0, auxiliaryLeftWidth: nil,
                                         auxiliaryRightWidth: nil, menuBarHeight: 24, simulated: false)
        let device = AudioDevice(id: "ears", name: "AirPods", left: 100, right: 100,
                                 single: nil, active: true, isAirPods: true)
        let quota = CodexUsageProvider(readLimits: {
            CodexRateLimits(fiveHour: CodexQuotaWindow(usedPercent: 0, resetsAt: nil),
                            week: nil, resetAvailableCount: nil, resetCredits: [], observedAt: Date())
        })
        model.codexUsage = quota
        quota.start()
        defer { quota.stop() }
        model.connection.devices = [device]
        let host = NSHostingView(rootView: NotchView(model: model, settings: settings))
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 200)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
        defer { window.close() }

        // The active pixels of the white readouts and the black contour are independent.
        func spans() throws -> (ink: ClosedRange<Int>?, outline: ClosedRange<Int>?) {
            host.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            let data = try XCTUnwrap(image.bitmapData)
            var ink: ClosedRange<Int>?
            var outline: ClosedRange<Int>?
            for y in 0..<image.pixelsHigh {
                for x in 0..<image.pixelsWide {
                    let i = y * image.bytesPerRow + x * 4
                    guard data[i+3] > 200 else { continue }
                    if data[i] > 180 && data[i+1] > 180 && data[i+2] > 180 {
                        ink = min(ink?.lowerBound ?? x, x)...max(ink?.upperBound ?? x, x)
                    } else if data[i] < 12 && data[i+1] < 12 && data[i+2] < 12 {
                        outline = min(outline?.lowerBound ?? x, x)...max(outline?.upperBound ?? x, x)
                    }
                }
            }
            return (ink, outline)
        }
        try await Task.sleep(for: .milliseconds(180))
        let original = try spans()
        let outline = try XCTUnwrap(original.outline)
        let both = try XCTUnwrap(original.ink)
        settings.bluetoothEnabled = false
        try await Task.sleep(for: .milliseconds(100))
        let one = try XCTUnwrap(spans().ink)
        XCTAssertLessThan(one.count, both.count)
        XCTAssertEqual(one.lowerBound + one.upperBound, outline.lowerBound + outline.upperBound, accuracy: 8)
        XCTAssertEqual(try spans().outline, outline)
        model.isPointerInside = true
        try await Task.sleep(for: .milliseconds(100))
        let floating = try XCTUnwrap(spans().ink)
        XCTAssertEqual(floating.lowerBound + floating.upperBound, outline.lowerBound + outline.upperBound, accuracy: 8)
        model.isPointerInside = false
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(try spans().ink, one)
        draft.binding("enableCodexUsage", false).wrappedValue = false
        settings.bluetoothEnabled = true
        try await Task.sleep(for: .milliseconds(120))
        let ears = try XCTUnwrap(spans().ink)
        XCTAssertEqual(ears.lowerBound + ears.upperBound, outline.lowerBound + outline.upperBound, accuracy: 8)
        model.connection.devices = []
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNil(try spans().ink)
        XCTAssertEqual(try spans().outline, outline)
    }

    func testIdleIsEligibleAgainOnlyAfterCollapseCompletes() throws {
        let suite = "valora.idle-notch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["enableCodexUsage": true], forKey: "referenceSettingsUI")
        let settings = RevivalSettings(defaults: defaults)
        let model = AppModel(settings: settings)
        model.notchGeometry = .calculate(screenWidth: 1920, safeAreaTop: 0, auxiliaryLeftWidth: nil,
                                         auxiliaryRightWidth: nil, menuBarHeight: 24, simulated: false)
        let idleSize = model.visibleSize
        XCTAssertTrue(model.eligibleForIdleStatus)
        model.isPointerInside = true
        XCTAssertTrue(model.eligibleForIdleStatus)
        model.isPointerInside = false
        model.title = "Paused track"
        model.presenter.mediaStateChanged()
        XCTAssertFalse(model.eligibleForIdleStatus, "Paused music still owns its compact wings until its own timeout")
        var idle = model.mediaIdle
        XCTAssertTrue(idle.expire(generation: idle.generation))
        model.mediaIdle = idle
        XCTAssertTrue(model.eligibleForIdleStatus)
        XCTAssertTrue(model.canExpandActivity)
        let opened = try XCTUnwrap(model.presentation.begin(expanding: true))
        XCTAssertFalse(model.eligibleForIdleStatus)
        model.presentation.complete(generation: opened)
        XCTAssertFalse(model.eligibleForIdleStatus)
        let closed = try XCTUnwrap(model.presentation.begin(expanding: false))
        XCTAssertFalse(model.eligibleForIdleStatus)
        model.presentation.complete(generation: closed)
        XCTAssertTrue(model.eligibleForIdleStatus)
        XCTAssertEqual(model.visibleSize, idleSize)
        model.playing = true
        model.presenter.mediaStateChanged()
        XCTAssertFalse(model.eligibleForIdleStatus)
        XCTAssertGreaterThan(model.visibleSize.width, idleSize.width)
        settings.nowPlayingEnabled = false
        model.playing = false
        model.presenter.musicVisibilityChanged()
        XCTAssertTrue(model.eligibleForIdleStatus)
        model.lockScreen.isSessionLocked = true
        XCTAssertFalse(model.eligibleForIdleStatus)
    }
}
