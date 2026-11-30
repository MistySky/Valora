import Foundation
import XCTest
@testable import Valora

@MainActor
final class IdleNotchMonitorViewTests: XCTestCase {
    func testCreditsHaveTheirOwnUpcomingExpiryIndependentOfWindowResets() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var quota = CodexUsageSnapshot.initial
        XCTAssertFalse(quota.hasMonitorDetail)
        quota.resetAvailableCount = 4
        quota.resetCredits = [
            .init(id: "later", expiresAt: now.addingTimeInterval(900)),
            .init(id: "expired", expiresAt: now),
            .init(id: "undated", expiresAt: nil),
            .init(id: "soon", expiresAt: now.addingTimeInterval(300))
        ]
        quota.week = .init(usedPercent: nil, resetsAt: now.addingTimeInterval(10))
        XCTAssertTrue(quota.hasMonitorDetail)
        XCTAssertEqual(quota.nextCreditExpiration(after: now), now.addingTimeInterval(300))
        quota.resetAvailableCount = 0
        XCTAssertNil(quota.nextCreditExpiration(after: now))
    }

    func testMissingPercentStillShowsKnownDatesAndZeroCardCount() {
        var quota = CodexUsageSnapshot.initial
        quota.resetAvailableCount = 0
        XCTAssertTrue(quota.hasMonitorDetail)
        quota.resetAvailableCount = nil
        quota.week = .init(usedPercent: nil, resetsAt: Date())
        XCTAssertTrue(quota.hasMonitorDetail)
        quota.week = .init(usedPercent: nil, resetsAt: nil)
        XCTAssertFalse(quota.hasMonitorDetail)
    }
}
