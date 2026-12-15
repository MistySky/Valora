import AppKit
import SwiftUI
import XCTest
@testable import Valora

/// Window-local events only. No cursor warping, system event posting, or real playback.
@MainActor
final class DesktopPointerRoutingTests: XCTestCase {
    // 1.0.6 installed movement monitors only after hover. A direct call to
    // verificationTrackMouse cannot detect that WindowServer still sends events.
    func testDesktopInputDoesNotReinstallSessionWideMonitors() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for name in ["WindowCoordinator", "DesktopSurface", "DesktopHitRegion"] {
            let url = root.appendingPathComponent("Sources/Valora/\(name).swift")
            let source = try String(contentsOf: url, encoding: .utf8)
            for api in ["addGlobalMonitorForEvents", "addLocalMonitorForEvents", "CGEventTapCreate"] {
                XCTAssertFalse(source.contains(api), "\(name) must use the local notch tracking areas, found \(api)")
            }
        }
    }

    private enum Click { case center, waveform, controlClick, drag, locked, corner, duringDrag }

    private enum Handoff { case none, startup, reconnect, lockOverlay }

    /// A larger hit target alone does not mean SwiftUI painted the player.
    private func paintedHeight(of host: NSView) throws -> CGFloat {
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let center = image.pixelsWide / 2
        let opaque = (0..<image.pixelsHigh).filter {
            (image.colorAt(x: center, y: $0)?.alphaComponent ?? 0) > 0.95
        }
        return CGFloat(opaque.count) * host.bounds.height / CGFloat(image.pixelsHigh)
    }

    private func hasPlayerTitle(in view: NSView) -> Bool {
        if view is MarqueeLabelView { return true }
        return view.subviews.contains { hasPlayerTitle(in: $0) }
    }

    private func exercise(playing: Bool, missedEntry: Bool, click: Click = .center,
                          handoff: Handoff = .none) async throws {
        let suite = "valora.pointer-routing.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["showOnDisplay": "display:qa"], forKey: "referenceSettingsUI")
        let settings = RevivalSettings(defaults: defaults)
        settings.nowPlayingEnabled = true
        settings.bluetoothEnabled = true
        settings.hoverEnabled = false
        settings.hideWhenIdle = false
        settings.forceSimulatedNotch = true
        let model = AppModel(settings: settings)
        if playing {
            model.title = "Fixture"
            model.duration = 180
            model.playing = true
        }
        let display = DisplayDescriptor(id: "qa", name: "QA",
            frame: CGRect(x: -20000, y: -20000, width: 1920, height: 1080),
            safeAreaTop: 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 31)
        let center = CGPoint(x: display.frame.midX, y: display.frame.maxY - 12)
        var location = center
        var reads = 0
        var displays = [display]
        let coordinator = WindowCoordinator(model, displayProvider: { displays },
            pointerLocationProvider: { reads += 1; return location })
        coordinator.start(trackPointer: false)
        defer { coordinator.cancelPendingHover(); model.presenter.resetForScreenChange() }
        if handoff != .startup { try await Task.sleep(for: .milliseconds(120)) }
        switch handoff {
        case .none, .startup: break
        case .reconnect:
            let fallback = DisplayDescriptor(id: "fallback", name: "QA built-in",
                frame: CGRect(x: -18000, y: -21000, width: 1728, height: 1117),
                safeAreaTop: 32, auxiliaryLeftWidth: 770, auxiliaryRightWidth: 770,
                menuBarHeight: 32, isBuiltIn: true)
            for screens in [[fallback], [display, fallback]] {
                displays = screens
                NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
                try await Task.sleep(for: .milliseconds(120))
                XCTAssertEqual(coordinator.verificationActiveScreenID, screens.first?.id)
            }
        case .lockOverlay:
            // Simulate the second observer without touching the system lock or any Space.
            model.lockScreen.isSessionLocked = true
            let overlay = NSHostingView(rootView: NotchView(model: model, settings: settings,
                allowsDynamic: false, lockSurface: true))
            overlay.frame = CGRect(x: 0, y: 0, width: 624, height: 320)
            overlay.layoutSubtreeIfNeeded()
            model.lockScreen.notchMounted = true
            model.lockScreen.overlayReady = true
            try await Task.sleep(for: .milliseconds(120))
            withExtendedLifetime(overlay) {
                model.lockScreen.overlayReady = false
                model.lockScreen.notchMounted = false
                model.lockScreen.isSessionLocked = false
            }
        }
        if handoff == .reconnect || handoff == .lockOverlay {
            try await Task.sleep(for: .milliseconds(150))
        }
        let panel = try XCTUnwrap(coordinator.panel)
        let viewport = try XCTUnwrap(panel.contentView)
        let host = try XCTUnwrap(viewport.subviews.first as? EdgeHostingView)
        func checkCanvas() {
            let rect = panel.convertToScreen(host.convert(host.bounds, to: nil))
            XCTAssertEqual(rect, NotchDisplayLayout.canvas(on: display.frame))
            XCTAssertEqual(panel.frame.maxY, display.frame.maxY)
            XCTAssertEqual(panel.frame.midX, display.frame.midX)
        }
        let sensor = try XCTUnwrap(panel.childWindows?.first { $0.contentView is NotchHoverSensorView })
        XCTAssertTrue(sensor.frame.contains(center))
        if handoff != .none { XCTAssertEqual(try paintedHeight(of: host), 30, accuracy: 1) }
        XCTAssertTrue(coordinator.verificationContains(screenID: display.id, point: center))
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(coordinator.verificationHoverExitTrackingActive)
        let sensorView = try XCTUnwrap(sensor.contentView as? NotchHoverSensorView)
        func enterSensor() throws {
            let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered,
                location: sensor.convertPoint(fromScreen: center), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sensor.windowNumber,
                context: nil, eventNumber: 1, trackingNumber: 0, userData: nil))
            sensorView.mouseEntered(with: event)
        }
        if !missedEntry { try enterSensor() }
        let target = panel.ignoresMouseEvents ? sensor : panel
        XCTAssertTrue(target === (missedEntry ? sensor : panel))
        let frame = panel.frame
        checkCanvas()
        XCTAssertFalse(frame.contains(CGPoint(x: center.x, y: display.frame.maxY - 150)))
        sensorView.updateTrackingAreas()
        let areas = sensorView.trackingAreas
        XCTAssertTrue(areas.contains { $0.options.contains(.mouseEnteredAndExited) })
        XCTAssertFalse(areas.contains { $0.options.contains(.mouseMoved) })
        var position = center
        var modifiers = NSEvent.ModifierFlags()
        var events: [NSEvent.EventType] = [.leftMouseDown, .leftMouseUp]
        switch click {
        case .waveform:
            XCTAssertTrue(model.showsCompactWaveform)
            position.x = sensor.frame.maxX - 10
            XCTAssertTrue(coordinator.verificationContains(screenID: display.id, point: position))
        case .controlClick: modifiers = [.control]
        case .drag: events.insert(.leftMouseDragged, at: 1)
        case .locked: model.lockScreen.isSessionLocked = true
        case .duringDrag: model.beginPointerInteraction()
        case .corner:
            position = CGPoint(x: sensor.frame.minX + 1, y: sensor.frame.minY + 1)
            XCTAssertFalse(coordinator.verificationContains(screenID: display.id, point: position))
        case .center: break
        }
        for kind in events {
            if kind == .leftMouseDragged { position.x += 35 }
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: kind,
                location: target.convertPoint(fromScreen: position), modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0))
            target.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(90))
        checkCanvas()
        if click != .center {
            XCTAssertFalse(model.expanded)
            XCTAssertTrue(panel.ignoresMouseEvents)
            XCTAssertFalse(coordinator.verificationHoverExitTrackingActive)
            XCTAssertEqual(reads, 0)
            return
        }
        XCTAssertTrue(model.expanded, "A first click inside the notch must reach the presenter even after a missed entry")
        XCTAssertTrue(coordinator.verificationHoverExitTrackingActive)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.acceptsMouseMovedEvents)
        try await Task.sleep(for: .milliseconds(620))
        checkCanvas()
        XCTAssertEqual(panel.frame, NotchDisplayLayout.canvas(on: display.frame))
        XCTAssertTrue(hasPlayerTitle(in: host), "The expanded player must mount without a forced layout")
        XCTAssertEqual(sensor.frame.height, model.expandedSize.height, accuracy: 1)
        XCTAssertEqual(try paintedHeight(of: host), model.expandedSize.height, accuracy: 1)
        XCTAssertTrue(host.trackingAreas.contains { $0.options.contains(.mouseMoved) })
        location = CGPoint(x: display.frame.minX + 100, y: display.frame.minY + 80)
        coordinator.verificationFireHoverExitCheck()
        XCTAssertFalse(coordinator.verificationHoverExitTrackingActive)
        XCTAssertTrue(panel.ignoresMouseEvents)
        if model.presentation.phase != .collapsed {
            XCTAssertEqual(panel.frame, NotchDisplayLayout.canvas(on: display.frame))
        }
        let stoppedReads = reads
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(model.expanded)
        XCTAssertEqual(try paintedHeight(of: host), model.visibleSize.height, accuracy: 1)
        checkCanvas()
        XCTAssertEqual(panel.frame, frame)
        XCTAssertEqual(try paintedHeight(of: viewport), model.visibleSize.height, accuracy: 1)
        // Leaving the notch used to leave a global movement monitor running.
        // Even if AppKit delivers another boundary, do not touch the path or window.
        NotchHitTestDiagnostics.reset()
        PointerStateDiagnostics.reset()
        defer { NotchHitTestDiagnostics.reset(); PointerStateDiagnostics.reset() }
        for dx in [100, 640, 1200] {
            coordinator.verificationTrackMouse(at: CGPoint(x: display.frame.minX + CGFloat(dx),
                                                          y: display.frame.minY + 80))
            coordinator.verificationFireHoverExitCheck()
        }
        XCTAssertEqual(reads, stoppedReads)
        XCTAssertEqual(NotchHitTestDiagnostics.coarseExclusions, 3)
        XCTAssertEqual(NotchHitTestDiagnostics.pathConstructions, 0)
        XCTAssertEqual(PointerStateDiagnostics.assignments, 0)
        XCTAssertFalse(coordinator.verificationHoverExitTrackingActive)

        // A compact waveform still needs SwiftUI hover after the next entry.
        if playing {
            location = center
            try enterSensor()
            XCTAssertTrue(model.isPointerInside)
            XCTAssertTrue(panel.acceptsMouseMovedEvents)
            XCTAssertTrue(host.trackingAreas.contains { $0.options.contains(.mouseMoved) })
            XCTAssertFalse(model.expanded)
        }
    }

    func testCompactWindowKeepsNativeHoverAndSensorWhenPlayerCloses() async throws {
        let suite = "valora.compact-window.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = RevivalSettings(defaults: defaults)
        settings.nowPlayingEnabled = true
        settings.hoverEnabled = false
        settings.forceSimulatedNotch = true
        let model = AppModel(settings: settings)
        model.playing = true
        model.title = "Fixture"
        let display = DisplayDescriptor(id: "test", name: "QA",
            frame: CGRect(x: -20000, y: -20000, width: 1920, height: 1080),
            safeAreaTop: 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 31)
        var pointer = CGPoint(x: display.frame.midX, y: display.frame.maxY - 12)
        let coordinator = WindowCoordinator(model, displayProvider: { [display] },
                                            pointerLocationProvider: { pointer })
        coordinator.start(trackPointer: false)
        defer { coordinator.cancelPendingHover(); model.presenter.resetForScreenChange() }
        try await Task.sleep(for: .milliseconds(150))
        let panel = try XCTUnwrap(coordinator.panel)
        let host = try XCTUnwrap(panel.contentView?.subviews.first as? EdgeHostingView)
        let sensor = try XCTUnwrap(panel.childWindows?.first { $0.contentView is NotchHoverSensorView })
        let layout = NotchDisplayLayout(display: display, simulated: true)
        let originalSensor = sensor.frame
        XCTAssertEqual(panel.frame, layout.compactWindowFrame)
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited,
            .activeAlways, .inVisibleRect], owner: host, userInfo: nil)
        host.addTrackingArea(area)
        defer { host.removeTrackingArea(area) }
        coordinator.verificationTrackMouse(at: pointer)
        coordinator.expand()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(panel.frame, layout.canvasFrame)
        pointer.y -= 360
        coordinator.verificationFireHoverExitCheck()
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(model.expanded)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(coordinator.verificationHoverExitTrackingActive)
        XCTAssertEqual(panel.frame, layout.compactWindowFrame)
        XCTAssertEqual(sensor.frame, originalSensor)
        XCTAssertEqual(panel.convertToScreen(host.convert(host.bounds, to: nil)), layout.canvasFrame)
        XCTAssertTrue(host.trackingAreas.contains { $0 === area }, "AppKit must still be able to deliver hover exit")
    }

    func testFirstClickSurvivesInitialDisplayPreferences() async throws {
        // Deliver the click before any main-queue preference replays can run.
        try await exercise(playing: false, missedEntry: false, handoff: .startup)
    }

    func testClickPaintsPlayerAfterPreferredScreenReturns() async throws {
        try await exercise(playing: false, missedEntry: false, handoff: .reconnect)
    }

    func testClickPaintsPlayerAfterLockOverlayUnmounts() async throws {
        try await exercise(playing: false, missedEntry: false, handoff: .lockOverlay)
    }

    func testNormalPanelClick() async throws { try await exercise(playing: true, missedEntry: false) }
    func testFirstClickAfterMissedEntryWithTrack() async throws { try await exercise(playing: true, missedEntry: true) }
    func testFirstClickAfterMissedEntryWhileIdle() async throws { try await exercise(playing: false, missedEntry: true) }
    func testWaveformDoesNotExpand() async throws { try await exercise(playing: true, missedEntry: true, click: .waveform) }
    func testControlClickDoesNotExpand() async throws { try await exercise(playing: true, missedEntry: true, click: .controlClick) }
    func testDragDoesNotExpand() async throws { try await exercise(playing: true, missedEntry: true, click: .drag) }
    func testLockedClickIsIgnored() async throws { try await exercise(playing: true, missedEntry: true, click: .locked) }
    func testTransparentCornerIsIgnored() async throws { try await exercise(playing: true, missedEntry: true, click: .corner) }
    func testActiveDragRetainsOwnership() async throws { try await exercise(playing: true, missedEntry: true, click: .duringDrag) }
}
