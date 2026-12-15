import Foundation
import XCTest
@testable import Valora

@MainActor
final class HolidayDiscoveryArchitectureTests: XCTestCase {
    private let grid = DateInterval(start: Date(timeIntervalSince1970: 1_790_784_000), duration: 42 * 86_400)

    func testOnlyTheLastVisibleMonthIsReadAfterDiscovery() async {
        let source = SuspendedCalendarSource()
        let provider = source.open()
        defer { provider.stop() }
        provider.ensureEvents(range: grid)
        await waitUntil { source.pending != nil }
        let next = DateInterval(start: grid.end, duration: grid.duration)
        provider.ensureEvents(range: next)
        provider.ensureEvents(range: DateInterval(start: next.end, duration: grid.duration))
        provider.ensureEvents(range: next)
        XCTAssertNil(provider.selectedCalendarID)
        XCTAssertTrue(source.reads.isEmpty)
        source.resolve(id: "visible")
        await waitUntil { !source.reads.isEmpty }
        XCTAssertEqual(source.discoveries, 1)
        XCTAssertEqual(source.reads, [next])
        XCTAssertEqual(provider.selectedCalendarID, "visible")
    }

    func testReopenDoesNotAdoptOldSourceOrOverlapDiscovery() async {
        let source = SuspendedCalendarSource()
        let provider = source.open()
        defer { provider.stop() }
        provider.ensureEvents(range: grid)
        await waitUntil { source.pending != nil }
        provider.setPanelVisible(false)
        provider.setPanelVisible(true)
        provider.ensureEvents(range: grid)
        XCTAssertEqual(source.discoveries, 1)
        source.resolve(id: "retired")
        await waitUntil { source.discoveries == 2 }
        XCTAssertNil(provider.selectedCalendarID)
        XCTAssertTrue(source.reads.isEmpty)
        source.resolve(id: "fresh")
        await waitUntil { !source.reads.isEmpty }
        XCTAssertEqual(source.reads, [grid])
        XCTAssertEqual(provider.selectedCalendarID, "fresh")
    }

    func testRevocationDuringDiscoveryCannotPublishOrStartAnEventRead() async {
        let source = SuspendedCalendarSource()
        let provider = source.open()
        defer { provider.stop() }
        provider.ensureEvents(range: grid)
        await waitUntil { source.pending != nil }
        source.allowed = false
        XCTAssertTrue(provider.releaseHolidaySource())
        source.resolve(id: "expired")
        await waitUntil { source.returned }
        await Task.yield()
        XCTAssertTrue(source.reads.isEmpty)
        XCTAssertFalse(provider.hasHolidayCalendar)
        XCTAssertEqual(provider.sourceStatus, .inactive)
    }

    func testBlockedDiscoveryDoesNotExtendProviderLifetime() async {
        let source = SuspendedCalendarSource()
        var provider: HolidayProvider? = source.open()
        weak let released = provider
        provider?.ensureEvents(range: grid)
        await waitUntil { source.pending != nil }
        provider = nil
        XCTAssertNil(released)
        source.resolve(id: "expired")
        await waitUntil { source.returned }
        XCTAssertTrue(source.reads.isEmpty)
    }

    private func waitUntil(_ ready: () -> Bool, line: UInt = #line) async {
        for _ in 0..<100 where !ready() { await Task.yield() }
        XCTAssertTrue(ready(), line: line)
    }
}

@MainActor
private final class SuspendedCalendarSource: HolidayEventTransport {
    let observesStoreChanges = false
    var allowed = true
    private(set) var pending: CheckedContinuation<[HolidayCalendarDescriptor], Never>?
    private(set) var discoveries = 0
    private(set) var returned = false
    private(set) var reads: [DateInterval] = []

    func open() -> HolidayProvider {
        let provider = HolidayProvider(authorizationCheck: { self.allowed }, transportFactory: { self })
        provider.start()
        provider.setPanelVisible(true)
        return provider
    }

    func holidayCalendars() async -> [HolidayCalendarDescriptor] {
        discoveries += 1
        XCTAssertNil(pending)
        defer { returned = true }
        return await withCheckedContinuation { pending = $0 }
    }

    func resolve(id: String) {
        guard let pending else { return XCTFail("No pending discovery") }
        self.pending = nil
        pending.resume(returning: [HolidayCalendarDescriptor(id: id, title: "中国节假日",
                                                             sourceTitle: "Fixture", isReadOnly: true)])
    }

    func events(calendarID: String, range: DateInterval) async -> [HolidayEventRecord]? {
        reads.append(range)
        return []
    }
}
