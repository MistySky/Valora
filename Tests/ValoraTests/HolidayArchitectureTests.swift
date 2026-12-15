import EventKit
import Foundation
import XCTest
@testable import Valora

@MainActor
final class HolidayArchitectureTests: XCTestCase {
    private let grid = DateInterval(start: Date(timeIntervalSince1970: 1_790_784_000), duration: 42 * 86_400)

    func testStoreChangesRefreshOnlyTheVisiblePartOfACachedGrid() async {
        let store = NotifyingHolidayTransport()
        let provider = store.open()
        defer { provider.stop() }
        provider.ensureEvents(range: grid)
        await waitUntil { store.ranges.count == 1 }
        let visible = DateInterval(start: grid.start, duration: 35 * 86_400)
        provider.ensureEvents(range: visible)
        XCTAssertEqual(store.ranges, [grid])

        store.title = "更新后的节日"
        store.notify()
        store.notify()
        await waitUntil { provider.systemFestivals(on: visible.start).first?.title == store.title }
        XCTAssertEqual(store.ranges, [grid, visible])
        XCTAssertEqual(store.discoveries, 2)
    }

    func testChangeRejectsLateRecordsForTheSameCalendarAndGrid() async {
        let store = NotifyingHolidayTransport()
        store.blockNextRead = true
        let provider = store.open()
        defer { provider.stop() }
        var publications: [String] = []
        let day = grid.start
        provider.onHolidayDataChanged = { [weak provider] in
            publications.append(provider?.systemFestivals(on: day).first?.title ?? "empty")
        }
        provider.ensureEvents(range: grid)
        await waitUntil { store.ranges.count == 1 }
        store.title = "新记录"
        store.notify()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(store.discoveries, 1, "Metadata must wait behind the blocked read")
        XCTAssertEqual(store.ranges, [grid])
        store.unblock()
        await waitUntil { store.ranges.count == 2 }
        XCTAssertEqual(store.ranges, [grid, grid])
        XCTAssertEqual(publications, ["新记录"])
    }

    func testNavigationDuringAStoreChangeReadsOnlyTheLastGrid() async {
        let store = NotifyingHolidayTransport()
        store.blockNextRead = true
        let provider = store.open()
        defer { provider.stop() }
        let next = DateInterval(start: grid.end, duration: grid.duration)
        let last = DateInterval(start: next.end, duration: grid.duration)
        provider.ensureEvents(range: grid)
        await waitUntil { store.ranges.count == 1 }
        store.notify()
        provider.ensureEvents(range: next)
        await Task.yield()
        provider.ensureEvents(range: last)
        store.unblock()
        await waitUntil { store.ranges.count == 2 }
        XCTAssertEqual(store.ranges, [grid, last])
        XCTAssertTrue(provider.systemFestivals(on: grid.start).isEmpty)
        XCTAssertEqual(provider.systemFestivals(on: last.start).first?.title, store.title)
    }

    func testMissingSourceKeepsVisibleDemandUntilItReturns() async {
        let store = NotifyingHolidayTransport()
        let provider = store.open()
        defer { provider.stop() }
        provider.ensureEvents(range: grid)
        await waitUntil { store.ranges.count == 1 }
        store.available = false
        store.notify()
        await waitUntil { !provider.hasHolidayCalendar }
        XCTAssertTrue(provider.systemFestivals(on: grid.start).isEmpty)
        XCTAssertEqual(store.ranges, [grid])
        let next = DateInterval(start: grid.end, duration: grid.duration)
        provider.ensureEvents(range: next)
        store.available = true
        store.notify()
        await waitUntil { store.ranges.count == 2 }
        XCTAssertEqual(store.ranges, [grid, next])
        XCTAssertEqual(provider.systemFestivals(on: next.start).first?.title, store.title)
    }

    func testClosingDefersKnownChangesUntilNextDemandAndRetiresQueuedCallbacks() async {
        let store = NotifyingHolidayTransport()
        let provider = store.open()
        defer { provider.stop() }
        provider.ensureEvents(range: grid)
        await waitUntil { store.ranges.count == 1 }
        store.title = "重新打开后更新"
        store.notify()
        provider.setPanelVisible(false)
        store.notify()
        provider.setPanelVisible(true)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(store.discoveries, 1)
        XCTAssertEqual(store.ranges, [grid])
        provider.ensureEvents(range: grid)
        await waitUntil { store.ranges.count == 2 }
        XCTAssertEqual(provider.systemFestivals(on: grid.start).first?.title, store.title)
        store.notify()
        store.authorized = false
        provider.releaseHolidaySource()
        store.notify()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(store.discoveries, 2)
        XCTAssertEqual(store.ranges, [grid, grid])
        XCTAssertFalse(provider.hasHolidayCalendar)
    }

    private func waitUntil(_ ready: () -> Bool, line: UInt = #line) async {
        for _ in 0..<100 where !ready() { await Task.yield() }
        XCTAssertTrue(ready(), line: line)
    }
}

@MainActor
private final class NotifyingHolidayTransport: HolidayEventTransport {
    private let center = NotificationCenter()
    let observesStoreChanges = true
    var title = "原记录"
    var available = true
    var authorized = true
    var blockNextRead = false
    private var blocked: CheckedContinuation<Void, Never>?
    private(set) var discoveries = 0
    private(set) var ranges: [DateInterval] = []

    func open() -> HolidayProvider {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let provider = HolidayProvider(calendar: calendar, authorizationCheck: { self.authorized },
                                       storeNotifications: center, transportFactory: { self })
        provider.start()
        provider.setPanelVisible(true)
        return provider
    }

    func notify() { center.post(name: .EKEventStoreChanged, object: nil) }

    func holidayCalendars() -> [HolidayCalendarDescriptor] {
        discoveries += 1
        guard available else { return [] }
        return [HolidayCalendarDescriptor(id: "source", title: "中国节假日",
                                          sourceTitle: "Fixture", isReadOnly: true)]
    }

    func events(calendarID: String, range: DateInterval) async -> [HolidayEventRecord]? {
        let record = HolidayEventRecord(id: "same-id", title: title, start: range.start,
                                        end: range.start.addingTimeInterval(86_400),
                                        calendarID: calendarID, calendarTitle: "中国节假日")
        ranges.append(range)
        if blockNextRead {
            blockNextRead = false
            await withCheckedContinuation { blocked = $0 }
        }
        return [record]
    }

    func unblock() {
        guard let blocked else { return XCTFail("Expected a suspended holiday read") }
        self.blocked = nil
        blocked.resume()
    }
}
