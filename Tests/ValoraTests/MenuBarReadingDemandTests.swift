import Observation
import XCTest
@testable import Valora

@MainActor
final class MenuBarReadingDemandTests: XCTestCase {
    @MainActor
    private final class Change {
        private(set) var fired = false

        init(_ read: () -> Void) {
            withObservationTracking(read) {
                MainActor.assumeIsolated { self.fired = true }
            }
        }
    }

    func testFullSnapshotAdvancesWithoutWakingStatusItemForSameDisplayedValues() {
        let monitor = SystemMonitor()
        var sample = SystemMonitor.Snapshot(cpu: .init(usage: 11.5),
                                            memory: .init(total: 1_000, used: 496))
        monitor.verificationApply(snapshot: sample)
        let status = Change { _ = monitor.menuBarReading }
        let panel = Change { _ = monitor.snapshot }
        sample.cpu.usage = 12.49
        sample.memory?.used = 504
        sample.disk = .init(volumePath: "/", total: 100, available: 40, used: 60)
        sample.uptime = "已运行 1 小时"
        sample.timestamp = Date(timeIntervalSince1970: 3)
        monitor.verificationApply(snapshot: sample)

        XCTAssertTrue(panel.fired)
        XCTAssertFalse(status.fired)
        XCTAssertEqual(monitor.snapshot.timestamp, sample.timestamp)
        XCTAssertEqual(monitor.snapshot.memory?.used, 504)
        XCTAssertEqual(monitor.snapshot.cpu.usage, 12.49)
        XCTAssertEqual(monitor.menuBarReading, .init(cpu: 12, memory: 50))
        XCTAssertFalse(monitor.isRunning)
        XCTAssertEqual(monitor.sampleStartCount, 0)
    }

    func testEachPercentageIndependentlyInvalidatesAtItsRoundingBoundary() {
        let monitor = SystemMonitor()
        var sample = SystemMonitor.Snapshot(cpu: .init(usage: 2.49),
                                            memory: .init(total: 32, used: 19))
        monitor.verificationApply(snapshot: sample)
        XCTAssertEqual(monitor.menuBarReading, .init(cpu: 2, memory: 59))
        let cpu = Change { _ = monitor.menuBarReading }
        sample.cpu.usage = 2.5
        monitor.verificationApply(snapshot: sample)
        XCTAssertTrue(cpu.fired)
        XCTAssertEqual(monitor.menuBarReading, .init(cpu: 3, memory: 59))
        let memory = Change { _ = monitor.menuBarReading }
        sample.memory?.used = 20
        monitor.verificationApply(snapshot: sample)
        XCTAssertTrue(memory.fired)
        XCTAssertEqual(monitor.menuBarReading, .init(cpu: 3, memory: 63))
        XCTAssertEqual(UIStyle.percentString(monitor.menuBarReading.cpu), "3%")
        XCTAssertEqual(UIStyle.percentString(monitor.menuBarReading.memory), "63%")
    }

    func testInvalidValuesSharePlaceholderAndRecoveryRemainsObservable() {
        let monitor = SystemMonitor()
        let status = Change { _ = monitor.menuBarReading }
        for usage in [Double.nan, .infinity, -.infinity] {
            monitor.verificationApply(snapshot: .init(cpu: .init(usage: usage),
                                                       memory: .init(total: 0, used: 0)))
            XCTAssertFalse(status.fired)
            XCTAssertEqual(monitor.menuBarReading, .init(cpu: nil, memory: nil))
            XCTAssertEqual(UIStyle.percentString(monitor.menuBarReading.cpu), "--%")
        }
        monitor.verificationApply(snapshot: .init(cpu: .init(usage: 0),
                                                   memory: .init(total: 10, used: 10)))
        XCTAssertTrue(status.fired)
        XCTAssertEqual(monitor.menuBarReading, .init(cpu: 0, memory: 100))
        let missing = Change { _ = monitor.menuBarReading }
        monitor.verificationApply(snapshot: .init())
        XCTAssertTrue(missing.fired)
        XCTAssertEqual(monitor.menuBarReading, .init(cpu: nil, memory: nil))
    }

    func testWakeResetsOnlyCPUBaselineAndRepeatedResetIsSilent() {
        let monitor = SystemMonitor()
        monitor.verificationApply(snapshot: .init(cpu: .init(usage: 42),
                                                   memory: .init(total: 10, used: 7)))
        let first = Change { _ = monitor.menuBarReading }
        monitor.handleWake()
        XCTAssertTrue(first.fired)
        XCTAssertEqual(monitor.menuBarReading, .init(cpu: nil, memory: 70))
        let repeated = Change { _ = monitor.menuBarReading }
        monitor.handleWake()
        XCTAssertFalse(repeated.fired)
        XCTAssertEqual(monitor.sampleStartCount, 0)
    }
}
