import AppKit
import ReferenceCore
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class HostedQuotaArrivalTests: XCTestCase {
    func testLateQuotaResponseDrawsInAlreadyOpenHeadphoneMonitor() async throws {
        let suite = "valora.tests.hosted-quota-arrival.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["enableCodexUsage": true], forKey: "referenceSettingsUI")
        let settings = RevivalSettings(defaults: defaults)
        settings.bluetoothEnabled = true
        settings.nowPlayingEnabled = false
        let model = AppModel(settings: settings)
        model.notchGeometry = .calculate(screenWidth: 1920, safeAreaTop: 0, auxiliaryLeftWidth: nil,
                                         auxiliaryRightWidth: nil, menuBarHeight: 30, simulated: true)
        model.connection.devices = [AudioDevice(id: "fixture", name: "AirPods 3", left: 86, right: 88,
                                     single: nil, active: true, isAirPods: true, caseBattery: 46)]
        let (responses, reply) = AsyncStream<CodexRateLimits>.makeStream()
        let quota = CodexUsageProvider(readLimits: {
            for await response in responses { return response }
            throw CancellationError()
        })
        model.codexUsage = quota
        quota.start()
        defer { quota.stop(); reply.finish() }
        model.expandedShowsMonitor = true
        let generation = try XCTUnwrap(model.presentation.begin(expanding: true))
        model.presentation.complete(generation: generation)

        let host = EdgeHostingView(rootView: NotchView(model: model, settings: settings))
        host.frame = CGRect(x: 0, y: 0, width: 385, height: 195)
        let panel = NotchPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentView = host
        panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        panel.orderFrontRegardless()
        defer { panel.close() }
        let initial = try ink(in: host)
        XCTAssertTrue(initial.hasText, "The headphone strip should already be visible")
        XCTAssertFalse(initial.hasWeeklyBar)

        // Only the nested provider changes. No pointer, playback tick or new
        // AppModel publication should be necessary to reveal the weekly row.
        reply.yield(.init(fiveHour: nil, week: .init(usedPercent: 51, resetsAt: nil),
                          resetAvailableCount: 4, resetCredits: [], observedAt: Date()))
        let deadline = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < deadline {
            if try ink(in: host).hasWeeklyBar { break }
            try await Task.sleep(for: .milliseconds(12))
        }
        XCTAssertEqual(quota.snapshot.week?.usedPercent, 51)
        XCTAssertTrue(try ink(in: host).hasWeeklyBar)
        XCTAssertEqual(model.presentation.generation, generation)
    }

    private func ink(in host: NSView) throws -> (hasText: Bool, hasWeeklyBar: Bool) {
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let pixels = try XCTUnwrap(bitmap.bitmapData)
        XCTAssertEqual(bitmap.bitsPerPixel, 32)
        var hasText = false
        var hasWeeklyBar = false
        for y in 0..<bitmap.pixelsHigh {
            let row = pixels.advanced(by: y * bitmap.bytesPerRow)
            var greenRun = 0
            for x in 0..<bitmap.pixelsWide {
                let p = row.advanced(by: 4 * x)
                if p[3] > 200, min(p[0], p[1], p[2]) > 180 { hasText = true }
                if p[3] > 200, Int(p[1]) > max(Int(p[0]), Int(p[2])) + 45 {
                    greenRun += 1
                    if greenRun > 30 { hasWeeklyBar = true; break }
                } else { greenRun = 0 }
            }
            if hasText && hasWeeklyBar { break }
        }
        return (hasText, hasWeeklyBar)
    }
}
