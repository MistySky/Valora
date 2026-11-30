import XCTest
@testable import Valora

@MainActor
final class MonitorSummaryAccessibilityTests: XCTestCase {
    func testSummaryAnnouncesOnlyTheThreeSystemMonitorValues() {
        let gib: UInt64 = 1_073_741_824
        let gb: UInt64 = 1_000_000_000
        let snapshot = SystemMonitor.Snapshot(
            memory: .init(total: 32 * gib, used: 24 * gib),
            disk: .init(volumePath: "/", total: 500 * gb, available: 120 * gb, used: 380 * gb),
            uptime: "已运行 2 天")
        let card = MonitorSummaryCard(snapshot: snapshot)
        XCTAssertEqual(card.accessibilityText, "内存 32 GB，剩余 8.0 GB，磁盘 500 GB，剩余 120 GB，已运行 2 天")
    }

    func testUnavailableSystemReadingsUsePlaceholders() {
        let card = MonitorSummaryCard(snapshot: .init())
        XCTAssertEqual(card.accessibilityText, "内存 --，剩余 --，磁盘 --，剩余 --，--")
    }
}
