import Foundation
import Observation
import XCTest
@testable import Valora

@MainActor
final class CalendarSelectionDemandTests: XCTestCase {
    private func calendar(_ zone: String = "Asia/Shanghai") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ calendar: Calendar, _ month: Int, _ day: Int, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func assertMatchesRebuild(_ model: CalmonCalendarModel, line: UInt = #line) throws {
        let weeks = model.weeks
        let detail = try XCTUnwrap(model.detail, line: line)
        let menu = model.menuBarText
        model.rebuild()
        XCTAssertEqual(menu, model.menuBarText, line: line)
        XCTAssertEqual(weeks.map(\.id), model.weeks.map(\.id), line: line)
        for (before, rebuilt) in zip(weeks, model.weeks) {
            XCTAssertEqual(before.days.map(\.id), rebuilt.days.map(\.id), line: line)
            for (a, b) in zip(before.days, rebuilt.days) {
                XCTAssertEqual(a.date, b.date, line: line)
                XCTAssertEqual(a.dayNumber, b.dayNumber, line: line)
                XCTAssertEqual(a.isCurrentMonth, b.isCurrentMonth, line: line)
                XCTAssertEqual(a.isToday, b.isToday, line: line)
                XCTAssertEqual(a.isSelected, b.isSelected, line: line)
                XCTAssertEqual(a.isWeekend, b.isWeekend, line: line)
                XCTAssertEqual(a.lunar, b.lunar, line: line)
                XCTAssertEqual(a.solarTerm, b.solarTerm, line: line)
                XCTAssertEqual(a.festivalShort, b.festivalShort, line: line)
                XCTAssertEqual(a.secondLine, b.secondLine, line: line)
                XCTAssertEqual(a.badge, b.badge, line: line)
                XCTAssertEqual(a.showsDot, b.showsDot, line: line)
                XCTAssertEqual(a.accessibilityLabel, b.accessibilityLabel, line: line)
            }
        }
        let rebuilt = try XCTUnwrap(model.detail, line: line)
        XCTAssertEqual(detail.date, rebuilt.date, line: line)
        XCTAssertEqual(detail.summaryDate, rebuilt.summaryDate, line: line)
        XCTAssertEqual(detail.lunarSummary, rebuilt.lunarSummary, line: line)
        XCTAssertEqual(detail.relative, rebuilt.relative, line: line)
        XCTAssertEqual(detail.festivals, rebuilt.festivals, line: line)
        XCTAssertEqual(detail.marker, rebuilt.marker, line: line)
        XCTAssertEqual(detail.sourceNote, rebuilt.sourceNote, line: line)
    }

    func testSelectionAcrossFourFiveAndSixWeekGridsAndMonthEdges() throws {
        let cal = calendar()
        let today = date(cal, 3, 31)
        let model = CalmonCalendarModel(calendar: cal, now: { today })
        model.showMonth(date(cal, 4, 1))
        XCTAssertEqual(model.weeks.flatMap(\.days).filter(\.isSelected).map(\.id), ["2026-03-31"])
        model.select(date(cal, 4, 5))
        XCTAssertEqual(model.weeks.flatMap(\.days).filter(\.isSelected).compactMap(\.solarTerm), ["清明"])
        try assertMatchesRebuild(model)
        model.select(date(cal, 4, 20))
        model.select(date(cal, 4, 30))
        model.moveSelection(byDays: 1)
        XCTAssertEqual(model.monthTitle, "2026年5月")
        try assertMatchesRebuild(model)

        for (month, count) in [(2, 4), (8, 6)] {
            model.showMonth(date(cal, month, 1, year: 2021))
            XCTAssertEqual(model.weeks.count, count)
            model.select(date(cal, month, 1, year: 2021))
            model.moveSelection(byDays: 27)
            try assertMatchesRebuild(model)
        }
    }

    func testSelectionUsesCivilDaysAcrossDSTAndWake() throws {
        let cal = calendar("America/Los_Angeles")
        var now = date(cal, 3, 7)
        let shanghai = calendar()
        let model = CalmonCalendarModel(calendar: cal, now: { now }, timeZoneProvider: { shanghai.timeZone })
        model.start()
        defer { model.stop() }
        model.moveSelection(byDays: 2)
        XCTAssertEqual(model.weeks.flatMap(\.days).filter(\.isSelected).map(\.id), ["2026-03-09"])
        try assertMatchesRebuild(model)
        model.select(date(cal, 11, 1))
        model.moveSelection(byDays: 1)
        XCTAssertEqual(model.weeks.flatMap(\.days).filter(\.isSelected).map(\.id), ["2026-11-02"])
        try assertMatchesRebuild(model)
        now = date(shanghai, 11, 6)
        model.handleWake()
        model.select(date(shanghai, 11, 7))
        XCTAssertEqual(model.currentTimeZone, shanghai.timeZone)
        XCTAssertEqual(model.weeks.flatMap(\.days).filter(\.isToday).map(\.id), ["2026-11-06"])
        try assertMatchesRebuild(model)
    }

    private func installHolidays(_ provider: HolidayProvider, calendar: Calendar) {
        let start = calendar.startOfDay(for: date(calendar, 4, 5))
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        let records = ["节日", "节日（休）"].map { title in
            HolidayEventRecord(id: title, title: title, start: start, end: end,
                               calendarID: "fixture", calendarTitle: "中国节假日")
        }
        provider.applyFixture(records: records, range: DateInterval(start: start, end: end))
    }

    func testChangedReadGateAndSilentInvalidationRebuildHolidayCells() throws {
        let cal = calendar()
        let provider = HolidayProvider(calendar: cal, authorizationCheck: { false })
        installHolidays(provider, calendar: cal)
        var allowed = false
        let today = date(cal, 4, 1)
        let model = CalmonCalendarModel(provider: provider, calendar: cal, now: { today },
                                        readGate: { allowed })
        let holiday = date(cal, 4, 5)
        allowed = true
        model.select(holiday)
        XCTAssertEqual(model.detail?.marker, .holiday)
        XCTAssertEqual(model.detail?.festivals.count, 2)
        try assertMatchesRebuild(model)
        model.select(date(cal, 4, 6))
        model.select(holiday)
        try assertMatchesRebuild(model)
        provider.invalidateEvents()
        model.select(holiday)
        XCTAssertNil(model.detail?.marker)
        try assertMatchesRebuild(model)
        installHolidays(provider, calendar: cal)
        allowed = false
        model.select(holiday)
        XCTAssertFalse(provider.hasHolidayCalendar)
        XCTAssertTrue(model.weeks.flatMap(\.days).allSatisfy { $0.badge == nil && $0.festivalShort == nil })
        try assertMatchesRebuild(model)
    }

    func testProviderRevocationDuringRefreshClearsOldMarkersImmediately() throws {
        let cal = calendar()
        var authorized = true
        let provider = HolidayProvider(calendar: cal, authorizationCheck: { authorized })
        installHolidays(provider, calendar: cal)
        let today = date(cal, 4, 1)
        let model = CalmonCalendarModel(provider: provider, calendar: cal, now: { today }, readGate: { true })
        model.start()
        defer { model.stop() }
        model.setPanelVisibility(panel: true, calendarModule: true)
        authorized = false
        model.select(date(cal, 4, 5))
        XCTAssertNil(model.detail?.marker)
        XCTAssertEqual(model.detail?.festivals, [])
        try assertMatchesRebuild(model)
    }

    func testReselectingSameCivilDayDoesNotRepublishGrid() {
        let cal = calendar()
        let today = date(cal, 4, 1)
        let model = CalmonCalendarModel(calendar: cal, now: { today })
        withObservationTracking {
            _ = model.weeks
        } onChange: {
            XCTFail("An unchanged selection must keep the existing grid")
        }
        model.select(today)
    }
}
