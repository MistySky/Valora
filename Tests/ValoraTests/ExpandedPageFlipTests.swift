import AppKit
import ReferenceCore
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class ExpandedPageFlipTests: XCTestCase {
    func testCancelBeforeMidpointCannotChangeTheNextPageAndReducedMotionSwitchesImmediately() async throws {
        let flip = ExpandedPageFlip()
        var pages: [String] = []
        flip.start(animated: true) { pages.append("old monitor") }
        flip.cancel()
        flip.start(animated: false) { pages.append("new player") }
        XCTAssertEqual(pages, ["new player"])
        XCTAssertFalse(flip.isRunning)
        XCTAssertEqual(flip.scale, 1)
        XCTAssertEqual(flip.blur, 0)
        XCTAssertEqual(flip.brightness, 0)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(pages, ["new player"])
    }

    private struct Frame {
        // The opaque left and right boundary at every sampled scan line.
        let contour: [ClosedRange<Int>?]
        let inkWidth: CGFloat
    }

    private func capture(_ host: NSView) throws -> Frame {
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let pixels = try XCTUnwrap(bitmap.bitmapData)
        XCTAssertEqual(bitmap.bitsPerPixel, 32)
        let width = bitmap.pixelsWide
        let scale = CGFloat(width) / host.bounds.width
        var shape: [ClosedRange<Int>?] = []
        var left = width
        var right = -1
        for y in 0..<bitmap.pixelsHigh {
            let row = pixels.advanced(by: y * bitmap.bytesPerRow)
            if y.isMultiple(of: 4) {
                let leading = (0..<width).first { row[$0 * 4 + 3] > 200 }
                let trailing = (0..<width).last { row[$0 * 4 + 3] > 200 }
                if let leading, let trailing { shape.append(leading...trailing) }
                else { shape.append(nil) }
            }
            for x in 0..<width {
                let i = x * 4
                if row[i + 3] > 200 && row[i] > 160 && row[i + 1] > 160 && row[i + 2] > 160 {
                    left = min(left, x)
                    right = max(right, x)
                }
            }
        }
        return Frame(contour: shape, inkWidth: CGFloat(max(0, right - left + 1)) / scale)
    }

    private func tapPageButton(in host: NSView, panel: NSPanel, model: AppModel) throws {
        let topY = model.contour.topInset + 134
        let point = CGPoint(x: host.bounds.midX - model.visibleSize.width / 2 + 41,
                            y: host.isFlipped ? topY : host.bounds.height - topY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: host.convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            panel.sendEvent(event)
        }
    }

    func testMonitorEntryFlipsTheVisibleContentInsideTheSameRenderedContour() async throws {
        let suite = "valora.tests.expanded-flip.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.settings.bluetoothEnabled = true
        model.previewMode = true
        model.media = MediaController(model, system: PushSystem(), tickScheduler: ManualMediaScheduler())
        model.notchGeometry = .calculate(screenWidth: 1920, safeAreaTop: 0, auxiliaryLeftWidth: nil,
                                         auxiliaryRightWidth: nil, menuBarHeight: 30, simulated: false)
        model.connection.devices = [AudioDevice(id: "fixture", name: "AirPods 3", left: 97, right: 91, single: nil,
                                     active: true, isAirPods: true, caseBattery: 62, productID: 0x2013)]
        model.title = "A fixture song"
        model.artist = "A fixture artist"
        model.duration = 200
        model.playing = true
        model.presenter.mediaStateChanged()
        let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let host = EdgeHostingView(rootView: NotchView(model: model, settings: model.settings))
        host.frame = NSRect(x: 0, y: 0, width: 401, height: 200)
        let panel = NotchPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentView = host
        panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        panel.orderFrontRegardless()
        defer { model.presenter.resetForScreenChange(); panel.close() }

        model.presenter.expand()
        try await Task.sleep(for: .milliseconds(750))
        let initial = try capture(host)
        XCTAssertEqual(model.visibleSize, CGSize(width: 345, height: 175))
        XCTAssertGreaterThan(initial.inkWidth, 150)
        let generation = model.presentation.generation
        try tapPageButton(in: host, panel: panel, model: model)
        let deadline = ContinuousClock.now + .milliseconds(850)
        var widths: [CGFloat] = []
        var contourChanged = false
        repeat {
            let frame = try capture(host)
            contourChanged = contourChanged || frame.contour != initial.contour
            widths.append(frame.inkWidth)
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        let settled = try capture(host)
        XCTAssertTrue(model.expandedShowsMonitor)
        XCTAssertEqual(model.presentation.generation, generation)
        XCTAssertFalse(contourChanged)
        XCTAssertEqual(settled.contour, initial.contour)
        XCTAssertGreaterThan(settled.inkWidth, 150)
        let narrow = min(initial.inkWidth, settled.inkWidth) * 0.7
        let hasCompressedFrame = widths.contains { $0 > 2 && $0 < narrow }
        XCTAssertEqual(hasCompressedFrame, !reducedMotion,
                       "Intermediate content widths: \(widths)")
    }
}
