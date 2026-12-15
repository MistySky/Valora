import Foundation
import Observation
import XCTest
@testable import Valora

@MainActor
final class MenuPerformanceTests: XCTestCase {
    private func calendar(_ zone: String = "Asia/Shanghai") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func installFixture(in provider: HolidayProvider, calendar: Calendar, day: Date) throws {
        let first = calendar.startOfDay(for: day)
        let end = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: first))
        let records = ["测试节", "测试节（休）"].map {
            HolidayEventRecord(id: $0, title: $0, start: first, end: end,
                               calendarID: "fixture", calendarTitle: "中国节假日")
        }
        provider.applyFixture(records: records, range: DateInterval(start: first, end: end))
    }

    func testStartupWakeRechecksDemandWithoutPublishingASecondSixWeekGrid() throws {
        let cal = calendar()
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2021, month: 8, day: 1)))
        var checks = 0
        let provider = HolidayProvider(calendar: cal, authorizationCheck: { false })
        let model = CalmonCalendarModel(provider: provider, calendar: cal, now: { now },
                                        timeZoneProvider: { cal.timeZone },
                                        readGate: { checks += 1; return true })
        model.start()
        defer { model.stop() }
        XCTAssertEqual(model.weeks.count, 6)
        checks = 0
        withObservationTracking {
            _ = model.weeks
            _ = model.detail
            _ = model.menuBarText
        } onChange: {
            XCTFail("An unchanged wake must not rebuild or republish the calendar")
        }
        model.handleWake()
        XCTAssertGreaterThan(checks, 0)
        XCTAssertFalse(provider.hasHolidayCalendar)
    }

    func testWakeStillMovesTodayAndKeepsASelectionAwayFromToday() throws {
        let cal = calendar()
        var now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 31)))
        let model = CalmonCalendarModel(calendar: cal, now: { now }, timeZoneProvider: { cal.timeZone })
        model.start()
        defer { model.stop() }
        now = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: now))
        model.handleWake()
        XCTAssertEqual(model.selectedDate, now)
        XCTAssertEqual(model.monthTitle, "2026年4月")
        XCTAssertEqual(model.menuBarText, "4月1日 周三")
        model.moveSelection(byDays: 4)
        let selected = model.selectedDate
        now = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: now))
        model.handleWake()
        XCTAssertEqual(model.selectedDate, selected)
        XCTAssertEqual(model.detail?.relative, "距今天还有 3 天")
        XCTAssertEqual(model.weeks.flatMap(\.days).filter(\.isToday).map(\.id), ["2026-04-02"])
        XCTAssertEqual(model.weeks.flatMap(\.days).filter(\.isSelected).map(\.id), ["2026-04-05"])
    }

    func testDisplaySolarTermAndSourceHolidayKeepIndependentCivilDates() throws {
        let display = calendar()
        let source = calendar("UTC")
        let now = try XCTUnwrap(display.date(from: DateComponents(year: 2026, month: 4, day: 5)))
        XCTAssertEqual(HolidayProvider.dayKey(now, calendar: source), "2026-04-04")
        let provider = HolidayProvider(calendar: source, authorizationCheck: { false })
        try installFixture(in: provider, calendar: source, day: now)
        var allowed = true
        let model = CalmonCalendarModel(provider: provider, calendar: display, now: { now },
                                        timeZoneProvider: { display.timeZone }, readGate: { allowed })
        model.start()
        defer { model.stop() }

        let day = try XCTUnwrap(model.weeks.flatMap(\.days).first(where: \.isSelected))
        XCTAssertEqual(day.id, "2026-04-05")
        XCTAssertEqual(day.solarTerm, "清明")
        XCTAssertEqual(day.festivalShort, "测试节")
        XCTAssertEqual(day.badge, .holiday)
        XCTAssertEqual(day.secondLine, "测试节")
        XCTAssertEqual(model.detail?.marker, .holiday)
        XCTAssertEqual(model.detail?.festivals.count, 2)
        for cell in model.weeks.flatMap(\.days) {
            XCTAssertEqual(cell.badge, provider.marker(on: cell.date))
            XCTAssertEqual(cell.festivalShort, provider.systemFestivals(on: cell.date).first?.title)
            XCTAssertEqual(cell.solarTerm, provider.solarTerm(on: cell.date, calendar: display))
        }

        allowed = false
        model.handleWake()
        let hidden = try XCTUnwrap(model.weeks.flatMap(\.days).first(where: \.isSelected))
        XCTAssertEqual(hidden.secondLine, "清明")
        XCTAssertNil(hidden.festivalShort)
        XCTAssertNil(hidden.badge)
        XCTAssertEqual(model.detail?.festivals, [])
        XCTAssertNil(model.detail?.marker)
    }

    func testSilentInvalidationStillRefreshesTheSameDayOnWake() throws {
        let cal = calendar()
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 4, day: 5)))
        let provider = HolidayProvider(calendar: cal, authorizationCheck: { false })
        try installFixture(in: provider, calendar: cal, day: now)
        let model = CalmonCalendarModel(provider: provider, calendar: cal, now: { now },
                                        timeZoneProvider: { cal.timeZone }, readGate: { true })
        model.start()
        defer { model.stop() }
        XCTAssertEqual(model.detail?.marker, .holiday)
        provider.invalidateEvents()
        model.handleWake()
        XCTAssertNil(model.detail?.marker)
        XCTAssertTrue(model.weeks.flatMap(\.days).allSatisfy { $0.badge == nil && $0.festivalShort == nil })
    }
}
