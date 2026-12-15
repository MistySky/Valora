import Combine
import Foundation
import Observation
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class MonitorSummaryDependencyTests: XCTestCase {
    @MainActor
    private final class Change {
        private(set) var fired = false

        init(_ read: () -> Void) {
            withObservationTracking(read) {
                MainActor.assumeIsolated { self.fired = true }
            }
        }
    }

    private let gib: UInt64 = 1_073_741_824
    private let gb: UInt64 = 1_000_000_000

    private var sample: SystemMonitor.Snapshot {
        .init(cpu: .init(usage: 10), memory: .init(total: 32 * gib, used: 24 * gib),
              disk: .init(volumePath: "/", total: 500 * gb, available: 120 * gb, used: 380 * gb),
              uptime: "已运行 2 天")
    }

    func testOnlyVisibleSectionReadsTheSnapshotWhenBuildingThePanel() {
        let monitor = SystemMonitor()
        let visibility = MenuBarPanelVisibility()
        let calendar = CalmonCalendarModel(provider: .nonReading(), now: { Date(timeIntervalSince1970: 1_780_000_000) })
        let panel = CalendarMonitorSharedView(monitor: monitor, calendar: calendar, visibility: visibility,
                                              maxHeight: 600, onClose: {})
        let summary = MonitorSummarySection(monitor: monitor)
        let panelChange = Change { _ = panel.body }
        let sectionChange = Change { _ = summary.body }
        monitor.verificationApply(snapshot: sample)
        XCTAssertFalse(panelChange.fired)
        XCTAssertTrue(sectionChange.fired)

        visibility.monitorVisible = false
        let calendarOnly = Change { _ = panel.body }
        monitor.verificationApply(snapshot: .init())
        XCTAssertFalse(calendarOnly.fired)
        XCTAssertFalse(monitor.isRunning)
        XCTAssertEqual(monitor.sampleStartCount, 0)
    }

    func testUnrelatedAndSubprecisionValuesKeepTheSameCard() {
        let original = MonitorSummaryCard(snapshot: sample)
        var next = sample
        next.cpu.usage = 94.5
        next.timestamp = Date(timeIntervalSince1970: 100)
        next.device.chip = "Fixture"
        next.memory?.used += 1
        next.disk?.available -= 1
        let card = MonitorSummaryCard(snapshot: next)
        XCTAssertEqual(original, card)
        XCTAssertEqual(original.accessibilityText, card.accessibilityText)
    }

    func testAllFiveDisplayedFieldsAndMissingSamplesAffectTheCard() {
        let original = MonitorSummaryCard(snapshot: sample)
        var next = sample
        next.memory = .init(total: 64 * gib, used: 56 * gib)
        XCTAssertNotEqual(original, MonitorSummaryCard(snapshot: next))
        next = sample
        next.memory?.used += gib
        XCTAssertNotEqual(original, MonitorSummaryCard(snapshot: next))
        next = sample
        next.disk?.total += gb
        XCTAssertNotEqual(original, MonitorSummaryCard(snapshot: next))
        next = sample
        next.disk?.available -= gb
        XCTAssertNotEqual(original, MonitorSummaryCard(snapshot: next))
        next = sample
        next.uptime = "已运行 3 天"
        XCTAssertNotEqual(original, MonitorSummaryCard(snapshot: next))
        let empty = MonitorSummaryCard(snapshot: .init())
        XCTAssertNotEqual(original, empty)
        XCTAssertEqual(empty.accessibilityText, "内存 --，剩余 --，磁盘 --，剩余 --，--")
    }

    func testReapplyingVisibilityOnlyPublishesActualSectionChanges() {
        let visibility = MenuBarPanelVisibility()
        var notifications = 0
        let token = visibility.objectWillChange.sink { notifications += 1 }
        defer { token.cancel() }
        visibility.monitorVisible = true
        visibility.calendarVisible = true
        XCTAssertEqual(notifications, 0)
        visibility.monitorVisible = false
        visibility.monitorVisible = false
        XCTAssertEqual(notifications, 1)
        XCTAssertTrue(visibility.calendarVisible)
        visibility.calendarVisible = false
        visibility.calendarVisible = false
        XCTAssertEqual(notifications, 2)
        visibility.monitorVisible = true
        visibility.calendarVisible = true
        XCTAssertEqual(notifications, 4)
    }
}
