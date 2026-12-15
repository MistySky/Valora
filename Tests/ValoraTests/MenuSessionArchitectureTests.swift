import AppKit
import os
import XCTest
@testable import Valora

/// Exercise the real registration objects with a private notification center
/// and manually fired timers. No status items, windows or system reads.
@MainActor
final class MenuSessionArchitectureTests: XCTestCase {
    private func drainMainQueue() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
    }

    func testQueuedSleepAndWakeCannotReachAReplacementMenuSession() async {
        let center = NotificationCenter()
        var deliveries: [String] = []
        var old: MenuBarModuleController.PowerObservation? = .init(center: center,
            onSleep: { deliveries.append("old sleep") }, onWake: { deliveries.append("old wake") })
        weak let released = old
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertTrue(deliveries.isEmpty)
        old = nil
        XCTAssertNil(released)

        let current = MenuBarModuleController.PowerObservation(center: center,
            onSleep: { deliveries.append("sleep") }, onWake: { deliveries.append("wake") })
        defer { withExtendedLifetime(current) {} }
        await drainMainQueue()
        XCTAssertTrue(deliveries.isEmpty)
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertTrue(deliveries.isEmpty)
        await drainMainQueue()
        XCTAssertEqual(deliveries, ["sleep"])
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        await drainMainQueue()
        XCTAssertEqual(deliveries, ["sleep", "wake"])
    }

    func testQueuedTickAndQueuedReadRetireTogetherBeforeRestart() async throws {
        var deliveries: [String] = []
        var previous: SystemMonitor.SamplingSession? = .init { deliveries.append("old") }
        weak let released = previous
        // Retain the same handles as the run loop and background read queue.
        let timer = try XCTUnwrap(previous?.timer)
        let gate = try XCTUnwrap(previous?.allowsSampling)
        XCTAssertTrue(gate.withLock { $0 })
        timer.fire()
        XCTAssertTrue(deliveries.isEmpty)
        previous = nil
        XCTAssertNil(released)
        XCTAssertFalse(timer.isValid)
        XCTAssertFalse(gate.withLock { $0 })

        let current = SystemMonitor.SamplingSession { deliveries.append("current") }
        defer { withExtendedLifetime(current) {} }
        XCTAssertEqual(current.timer.timeInterval, 3)
        XCTAssertEqual(current.timer.tolerance, 0.3, accuracy: 0.0001)
        current.timer.fire()
        XCTAssertTrue(deliveries.isEmpty)
        await drainMainQueue()
        XCTAssertEqual(deliveries, ["current"])
        XCTAssertTrue(current.timer.isValid)
        current.timer.fire()
        await drainMainQueue()
        XCTAssertEqual(deliveries, ["current", "current"])
    }
}
