import AppKit
import Combine
import ReferenceCore
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class HoverPlayerHandoffTests: XCTestCase {
    func testMonitorButtonKeepsPlayerFootprintWithLyricsOnDisplayWithoutCutout() async throws {
        try await verifyMonitorEntry(physicalNotch: false, showsLyrics: true)
    }

    func testMonitorButtonKeepsPlayerFootprintWithoutLyricsOnPhysicalNotch() async throws {
        try await verifyMonitorEntry(physicalNotch: true, showsLyrics: false)
    }

    private func verifyMonitorEntry(physicalNotch: Bool, showsLyrics: Bool) async throws {
        let suite = "valora.hover-player-handoff.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["showLyrics": showsLyrics], forKey: "referenceSettingsUI")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.settings.bluetoothEnabled = true
        model.previewMode = true
        model.media = MediaController(model, system: PushSystem(), tickScheduler: ManualMediaScheduler())
        model.notchGeometry = .calculate(screenWidth: 1728, safeAreaTop: physicalNotch ? 32 : 0,
                                         auxiliaryLeftWidth: physicalNotch ? 771.5 : nil,
                                         auxiliaryRightWidth: physicalNotch ? 771.5 : nil,
                                         menuBarHeight: physicalNotch ? 32 : 24, simulated: false)
        model.title = "Fixture"
        model.playing = true
        model.duration = 200
        model.output = AudioOutputState(name: "AirPods 3", modelUID: "2013 4c")
        model.lyrics = LyricsDisplayState(status: .ready, timeline: LyricTimeline(lines: [
            LyricLine(start: 0, text: "第一句")
        ]))
        model.connection.devices = [AudioDevice(id: "fixture", name: "AirPods", left: 86, right: 82,
                                     single: nil, active: true, isAirPods: true)]
        model.presenter.mediaStateChanged()
        let host = EdgeHostingView(rootView: NotchView(model: model, settings: model.settings))
        host.frame = CGRect(x: 0, y: 0, width: 460, height: 280)
        let panel = NotchPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentView = host
        panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        panel.orderFrontRegardless()
        defer { model.presenter.resetForScreenChange(); panel.close() }

        model.presenter.pointerEntered(true)
        model.presenter.expandOnHover()
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(model.expanded)
        XCTAssertFalse(model.expandedShowsMonitor, "Hover opens the music player even with monitor data")
        let generation = model.presentation.generation
        let playerSize = model.visibleSize
        let playerBounds = try opaqueVerticalSpan(in: host)
        XCTAssertEqual(playerSize.height, model.expandedSize.height + (showsLyrics ? 40 : 0))
        let shellLeft = host.bounds.midX - playerSize.width / 2
        let topInset = model.contour.topInset
        let buttonPoint = CGPoint(x: shellLeft + 41, y: topInset + 134)
        let outputPoint = CGPoint(x: shellLeft + playerSize.width - 41, y: buttonPoint.y)
        let playerImage = try bitmap(in: host)
        let chart = try XCTUnwrap(glyphBounds(near: buttonPoint, in: playerImage, hostWidth: host.bounds.width))
        let headphones = try XCTUnwrap(glyphBounds(near: outputPoint, in: playerImage, hostWidth: host.bounds.width))
        XCTAssertEqual(chart.midX - shellLeft, 41, accuracy: 1.5)
        XCTAssertEqual(shellLeft + playerSize.width - headphones.midX, 41, accuracy: 1.5)
        XCTAssertEqual(chart.midY, headphones.midY, accuracy: 2)

        try click(buttonPoint, in: host, panel: panel)
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertTrue(model.expandedShowsMonitor, "The small bar chart must open the monitor")
        XCTAssertTrue(model.playing)
        XCTAssertEqual(model.presentation.generation, generation)
        XCTAssertEqual(model.visibleSize, playerSize)
        XCTAssertEqual(try opaqueVerticalSpan(in: host), playerBounds)

        // The monitor only has a headphone strip in this fixture. Its old
        // return-button gutter must have neither visible ink nor a live control.
        let monitorImage = try bitmap(in: host)
        let oldReturnPoint = CGPoint(x: shellLeft + 32, y: buttonPoint.y)
        XCTAssertNil(glyphBounds(near: oldReturnPoint, in: monitorImage, hostWidth: host.bounds.width))
        for point in [oldReturnPoint, buttonPoint, CGPoint(x: host.bounds.midX, y: buttonPoint.y)] {
            try click(point, in: host, panel: panel)
        }
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertTrue(model.expandedShowsMonitor)
        XCTAssertTrue(model.playing)
        XCTAssertFalse(model.showsOutputVolume)
        XCTAssertEqual(model.presentation.generation, generation)

        model.presenter.collapse()
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(model.expanded)
        model.presenter.expandOnHover()
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(model.expanded)
        XCTAssertFalse(model.expandedShowsMonitor)
        XCTAssertEqual(try opaqueVerticalSpan(in: host), playerBounds)

        // The original 18pt header inset, 56pt cover and 11.5pt gap survive reopening.
        let title = try XCTUnwrap(hostedTitle(in: host, text: model.title))
        XCTAssertEqual(title.convert(title.bounds, to: host).minX - shellLeft,
                       18 + 56 + 11.5, accuracy: 1)
    }

    func testPhysicalNotchClickOpensQuotaWithMusicOffAndNoConnectedHeadphones() async throws {
        let suite = "valora.monitor-click." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["enableCodexUsage": true], forKey: "referenceSettingsUI")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.settings.nowPlayingEnabled = false
        XCTAssertFalse(model.hasTrack)
        XCTAssertFalse(model.settings.bluetoothEnabled)
        XCTAssertTrue(model.notchGeometry.hasPhysicalNotch)
        let provider = CodexUsageProvider(readLimits: {
            CodexRateLimits(fiveHour: nil, week: .init(usedPercent: 51, resetsAt: nil),
                            resetAvailableCount: nil, resetCredits: [], observedAt: Date())
        })
        let observer = CodexNotchDemand.observe(model, systemLocked: Just(false).eraseToAnyPublisher(),
            displaysAsleep: Just(false).eraseToAnyPublisher(), makeProvider: { provider })
        defer { observer.cancel(); provider.stop() }
        let host = EdgeHostingView(rootView: NotchView(model: model, settings: model.settings))
        host.frame = CGRect(x: 0, y: 0, width: 460, height: 280)
        let panel = NotchPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        panel.orderFrontRegardless()
        defer { panel.close() }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(provider.requestCount, 0)
        XCTAssertFalse(model.eligibleForIdleStatus)
        try click(CGPoint(x: host.bounds.midX, y: 10), in: host, panel: panel)
        let deadline = ContinuousClock.now + .seconds(2)
        while model.expandedQuotaSnapshot == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(model.expanded)
        XCTAssertTrue(model.expandedShowsMonitor)
        XCTAssertEqual(model.expandedQuotaSnapshot?.week?.usedPercent, 51)
        XCTAssertEqual(provider.requestCount, 1)
        model.presenter.collapse()
        XCTAssertFalse(provider.isRunningForTest)
    }

    private func click(_ pointFromTop: CGPoint, in host: NSView, panel: NSPanel) throws {
        let y = host.isFlipped ? pointFromTop.y : host.bounds.height - pointFromTop.y
        let position = host.convert(CGPoint(x: pointFromTop.x, y: y), to: nil)
        for eventType in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: eventType, location: position,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: eventType == .leftMouseDown ? 1 : 0))
            panel.sendEvent(event)
        }
    }

    private func hostedTitle(in view: NSView, text: String) -> MarqueeLabelView? {
        if let title = view as? MarqueeLabelView, title.accessibilityValue() as? String == text {
            return title
        }
        for child in view.subviews {
            if let title = hostedTitle(in: child, text: text) { return title }
        }
        return nil
    }

    private func bitmap(in host: NSView) throws -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    // Isolate the symbol's painted pixels inside the transport row. The panel
    // stays offscreen, so hover backgrounds never contribute to these bounds.
    private func glyphBounds(near center: CGPoint, in bitmap: NSBitmapImageRep, hostWidth: CGFloat) -> CGRect? {
        let scale = CGFloat(bitmap.pixelsWide) / hostWidth
        var bounds = CGRect.null
        for y in Int((center.y - 18) * scale)..<Int((center.y + 18) * scale) {
            for x in Int((center.x - 18) * scale)..<Int((center.x + 18) * scale) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      color.alphaComponent > 0.8, color.redComponent > 0.25 else { continue }
                bounds = bounds.union(CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale,
                                             width: 1 / scale, height: 1 / scale))
            }
        }
        return bounds.isNull ? nil : bounds
    }

    private func opaqueVerticalSpan(in host: NSView) throws -> ClosedRange<Int> {
        let bitmap = try bitmap(in: host)
        let x = bitmap.pixelsWide / 2
        let opaque = (0..<bitmap.pixelsHigh).filter {
            (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.97
        }
        return try XCTUnwrap(opaque.first)...XCTUnwrap(opaque.last)
    }
}
