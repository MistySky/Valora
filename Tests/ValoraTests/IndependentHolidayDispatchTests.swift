import Foundation
import XCTest
@testable import Valora

@MainActor
final class IndependentHolidayDispatchTests: XCTestCase {
    func testOpeningCalendarRequestsTheHolidayRangeOnce() async {
        var gateChecks = 0
        let transport = FixtureHolidayTransport(calendars: [
            HolidayCalendarDescriptor(id: "test", title: "中国节假日",
                                      sourceTitle: "Fixture", isReadOnly: true)
        ], records: [])
        let provider = HolidayProvider(authorizationCheck: { true }, transportFactory: { transport })
        let model = CalmonCalendarModel(provider: provider, readGate: {
            gateChecks += 1
            return true
        })
        model.start()
        defer { model.stop() }
        gateChecks = 0
        model.setPanelVisibility(panel: true, calendarModule: true)
        XCTAssertEqual(gateChecks, 1)
        for _ in 0..<30 where transport.eventReadCount == 0 { await Task.yield() }
        XCTAssertEqual(transport.eventReadCount, 1)
    }

    func testDisablingHolidayReadsReleasesTheStoreWhileBaseCalendarRemainsOpen() async {
        var enabled = true
        var creations = 0
        weak var currentTransport: FixtureHolidayTransport?
        let provider = HolidayProvider(authorizationCheck: { enabled }, transportFactory: {
            creations += 1
            let fixture = FixtureHolidayTransport(calendars: [
                HolidayCalendarDescriptor(id: "test", title: "中国节假日",
                                          sourceTitle: "Fixture", isReadOnly: true)
            ], records: [])
            currentTransport = fixture
            return fixture
        })
        let model = CalmonCalendarModel(provider: provider, readGate: { enabled })
        model.start()
        model.setPanelVisibility(panel: true, calendarModule: true)
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(creations, 1)
        XCTAssertNotNil(currentTransport)
        enabled = false
        model.refreshCalendarHolidays()
        for _ in 0..<30 { await Task.yield() }
        XCTAssertNil(currentTransport)
        XCTAssertFalse(model.weeks.isEmpty)
        XCTAssertFalse(provider.hasHolidayCalendar)
        enabled = true
        model.refreshCalendarHolidays()
        XCTAssertEqual(creations, 2)
        for _ in 0..<30 where !provider.hasHolidayCalendar { await Task.yield() }
        XCTAssertTrue(provider.hasHolidayCalendar)
        model.stop()
    }

    func testCancelledUtilityQueueReadNeverEntersSystemAPI() async {
        let queue = DispatchQueue(label: "test.valora.cancelled-read")
        queue.suspend()
        let task = Task {
            await queue.readUnlessCancelled {
                XCTFail("A cancelled read must not enter the synchronous API")
                return 1
            }
        }
        await Task.yield()
        task.cancel()
        queue.resume()
        let value = await task.value
        XCTAssertNil(value)
    }

    func testHidingBeforeQueuedHolidayReadPreventsTransportCall() async {
        let transport = FixtureHolidayTransport(calendars: [
            HolidayCalendarDescriptor(id: "qa-holiday", title: "中国节假日",
                                      sourceTitle: "Fixture", isReadOnly: true)
        ], records: [])
        let provider = HolidayProvider(authorizationCheck: { true }, transportFactory: { transport })
        provider.start()
        provider.setPanelVisible(true)
        let start = Date(timeIntervalSince1970: 1_790_784_000)
        provider.ensureEvents(range: DateInterval(start: start, duration: 31 * 86_400))
        provider.setPanelVisible(false)
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(transport.eventReadCount, 0,
                       "queued work must recheck panel/feature lifetime before invoking the transport")
        provider.stop()
    }
}
