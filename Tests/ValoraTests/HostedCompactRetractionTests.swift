import AppKit
import SwiftUI
import XCTest
import ReferenceCore
@testable import Valora

@MainActor
final class HostedCompactRetractionTests: XCTestCase {
    private struct Frame {
        let width: CGFloat
        let hasReadout: Bool
    }

    private func capture(_ host: NSView) -> Frame? {
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let pixels = bitmap.bitmapData, bitmap.bitsPerPixel == 32 else { return nil }
        let center = bitmap.pixelsWide / 2
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        let rows = (0..<bitmap.pixelsHigh).filter { y in
            pixels[y * bitmap.bytesPerRow + center * 4 + 3] > 200
        }
        guard let top = rows.first, let bottom = rows.last else { return nil }

        // Measure halfway down the solid cutout, clear of the top shoulders.
        let rowStart = ((top + bottom) / 2) * bitmap.bytesPerRow
        let solid = (0..<bitmap.pixelsWide).filter { pixels[rowStart + $0 * 4 + 3] > 200 }
        guard let left = solid.first, let right = solid.last else { return nil }
        let width = CGFloat(right - left + 1) / scale

        // With a single battery summary the only white ink in this central
        // region comes from its glyph and digits. Music artwork and controls
        // live in the side wings. A single anti-aliased edge is not a readout.
        let radius = Int(18 * scale)
        var brightPixels = 0
        for y in top...bottom {
            for x in (center - radius)...(center + radius) {
                let index = y * bitmap.bytesPerRow + x * 4
                if pixels[index + 3] > 200 && pixels[index] > 180 &&
                    pixels[index + 1] > 180 && pixels[index + 2] > 180 {
                    brightPixels += 1
                    if brightPixels >= 5 { return Frame(width: width, hasReadout: true) }
                }
            }
        }
        return Frame(width: width, hasReadout: false)
    }

    private func observe(_ host: NSView, until matches: (Frame) -> Bool) async throws -> Frame? {
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            if let frame = capture(host), matches(frame) { return frame }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        return nil
    }

    func testSessionLossRendersIntermediateWidthsBeforeTheIdleReadout() async throws {
        let suite = "valora.tests.hosted-compact-retraction.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "forceSimulatedNotch")
        defaults.set(true, forKey: "bluetoothEnabled")
        let settings = RevivalSettings(defaults: defaults)
        let model = AppModel(settings: settings)
        model.notchGeometry = .calculate(screenWidth: 1920, safeAreaTop: 0, auxiliaryLeftWidth: nil,
                                         auxiliaryRightWidth: nil, menuBarHeight: 30, simulated: true)
        model.connection.devices = [AudioDevice(id: "fixture", name: "AirPods", left: 88, right: 88,
                                     single: nil, active: true, isAirPods: true)]
        let source = PushSystem()
        let controller = MediaController(model, system: source, tickScheduler: ManualMediaScheduler())
        controller.start()
        defer { controller.stop() }

        let host = EdgeHostingView(rootView: NotchView(model: model, settings: settings))
        host.frame = CGRect(x: 0, y: 0, width: 340, height: 80)
        let panel = NotchPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentView = host
        panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        panel.orderFrontRegardless()
        defer { panel.close() }

        let idle = try await observe(host) { abs($0.width - 140) <= 2 && $0.hasReadout }
        let idleWidth = try XCTUnwrap(idle, "Initial idle outline and battery digits").width
        let track = try XCTUnwrap(SystemMediaSnapshot([
            "bundleIdentifier": "com.test.player", "title": "Fixture", "playing": true, "playbackRate": 1.0
        ]))
        source.push(track)
        let playing = try await observe(host) { abs($0.width - 214) <= 2 && !$0.hasReadout }
        let playingWidth = try XCTUnwrap(playing, "Compact music wings must be visible before withdrawal").width

        source.push(nil)
        var intermediateWidths: [CGFloat] = []
        var showedReadoutMidway = false
        let final = try await observe(host) { frame in
            if frame.width > idleWidth + 4 && frame.width < playingWidth - 4 {
                intermediateWidths.append(frame.width)
                if frame.hasReadout { showedReadoutMidway = true }
            }
            return abs(frame.width - idleWidth) <= 2 && frame.hasReadout
        }
        XCTAssertNotNil(final, "Idle geometry and digits should both return")
        XCTAssertFalse(intermediateWidths.isEmpty, "The rendered shell jumped directly between endpoints")
        XCTAssertFalse(showedReadoutMidway, "The battery summary appeared on the still-wide shell: \(intermediateWidths)")
    }
}
