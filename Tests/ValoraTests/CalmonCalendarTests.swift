import AppKit
import Foundation
import XCTest
@testable import Valora

@MainActor
final class CalmonCalendarTests: XCTestCase {
    private func makeCalendar(_ timeZone: String = "UTC") -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: timeZone)!
        c.locale = Locale(identifier: "zh_CN")
        return c
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ timeZone: String = "UTC") -> Date {
        makeCalendar(timeZone).date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    func testDefaultMenuBarFormatAndMondayFirstGrid() {
        let now = date(2026, 10, 25)
        let model = CalmonCalendarModel(calendar: makeCalendar(), now: { now })
        XCTAssertEqual(model.menuBarText, "10月25日 周日")
        XCTAssertEqual(model.orderedWeekdaySymbols.first, "周一")
        XCTAssertEqual(model.orderedWeekdaySymbols.last, "周日")
        XCTAssertEqual(model.weeks.flatMap(\.days).filter(\.isCurrentMonth).count, 31)
        XCTAssertEqual(model.detail?.lunarSummary, "丙午年（马）九月十六")
    }

    func testFourFiveSixWeekMonthsAndYearNavigation() {
        let now = date(2026, 2, 1)
        let model = CalmonCalendarModel(calendar: makeCalendar(), now: { now })
        model.showMonth(date(2026, 2, 1))
        XCTAssertEqual(model.weeks.count, 5)
        model.showMonth(date(2021, 2, 1))
        XCTAssertEqual(model.weeks.count, 4)
        model.showMonth(date(2021, 8, 1))
        XCTAssertEqual(model.weeks.count, 6)
        model.showMonth(date(2026, 9, 15))
        model.goToNextYear()
        XCTAssertEqual(model.calendarYear, 2027)
        model.goToPreviousYear()
        XCTAssertEqual(model.calendarYear, 2026)
    }

    func testLunarAndSolarTermsSurviveMigration() {
        let model = CalmonCalendarModel(calendar: makeCalendar(), now: { self.date(2026, 9, 25) })
        XCTAssertEqual(model.lunarDate(for: date(2026, 9, 25), calendar: makeCalendar()).monthDay, "八月十五")
        XCTAssertEqual(model.lunarDate(for: date(2026, 2, 17), calendar: makeCalendar()).ganzhi, "丙午")
        XCTAssertEqual(model.lunarDate(for: date(2025, 7, 25), calendar: makeCalendar()).isLeapMonth, true)
        XCTAssertEqual(HolidayProvider().solarTerm(on: date(2026, 4, 5)), "清明")
        XCTAssertEqual(HolidayProvider().solarTerm(on: date(2026, 12, 22)), "冬至")
    }

    func testSixWeekRebuildSamplesHolidayGateOnceForGridAndDetail() throws {
        let calendar = makeCalendar()
        let now = date(2021, 8, 1)
        let start = calendar.startOfDay(for: now)
        let end = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: start))
        let provider = HolidayProvider(calendar: calendar, authorizationCheck: { false })
        let records = ["测试节", "测试节（休）"].map { title in
            HolidayEventRecord(id: title, title: title, start: start, end: end,
                               calendarID: "fixture", calendarTitle: "测试节假日")
        }
        provider.applyFixture(records: records, range: DateInterval(start: start, end: end))
        var allowed = true
        var gateReads = 0
        let model = CalmonCalendarModel(provider: provider, calendar: calendar, now: { now },
                                        readGate: { gateReads += 1; return allowed })
        let days = model.weeks.flatMap(\.days)
        XCTAssertEqual(days.count, 42)
        XCTAssertEqual(gateReads, 1)
        let selected = try XCTUnwrap(days.first(where: \.isSelected))
        XCTAssertEqual(selected.festivalShort, "测试节")
        XCTAssertEqual(selected.badge, .holiday)
        XCTAssertEqual(model.detail?.marker, .holiday)
        XCTAssertEqual(model.detail?.festivals.count, 2)

        allowed = false
        gateReads = 0
        model.rebuild()
        XCTAssertEqual(gateReads, 1)
        let hidden = try XCTUnwrap(model.weeks.flatMap(\.days).first(where: \.isSelected))
        XCTAssertEqual(hidden.id, selected.id)
        XCTAssertEqual(hidden.lunar, selected.lunar)
        XCTAssertNil(hidden.festivalShort)
        XCTAssertNil(hidden.badge)
        XCTAssertNil(model.detail?.marker)
        XCTAssertEqual(model.detail?.festivals.count, 0)
    }

    func testCalendarRebuildUsesDisplayTimeZoneForDayKeysLunarDatesAndSolarTerms() throws {
        for zone in ["UTC", "Asia/Shanghai", "America/Los_Angeles"] {
            let calendar = makeCalendar(zone)
            let now = date(2026, 4, 5, zone)
            let model = CalmonCalendarModel(calendar: calendar, now: { now })
            let selected = try XCTUnwrap(model.weeks.flatMap(\.days).first(where: \.isSelected))
            XCTAssertEqual(selected.id, "2026-04-05", zone)
            XCTAssertEqual(selected.solarTerm, "清明", zone)
            XCTAssertTrue(selected.accessibilityLabel.hasPrefix("2026年4月5日 星期日"), zone)
            XCTAssertEqual(model.weeks.first?.id, "week-0-2026-03-30", zone)
            for cell in model.weeks.flatMap(\.days) {
                XCTAssertEqual(cell.id, CalmonCalendarModel.key(cell.date, calendar), zone)
                XCTAssertEqual(cell.lunar, model.lunarDate(for: cell.date, calendar: calendar), zone)
            }
            model.select(date(2026, 9, 25, zone))
            XCTAssertEqual(model.detail?.lunarSummary, "丙午年（马）八月十五", zone)
        }
    }

    func testResetToTodayUsesInjectedClock() {
        var now = date(2026, 10, 25)
        let model = CalmonCalendarModel(calendar: makeCalendar(), now: { now })
        model.showMonth(date(2020, 1, 1))
        now = date(2026, 10, 26)
        model.resetToToday()
        XCTAssertTrue(makeCalendar().isDate(model.selectedDate, inSameDayAs: now))
        XCTAssertEqual(model.menuBarText, "10月26日 周一")
    }

    func testReopeningPanelSelectsTodayAndClearsThePreviousDetail() {
        let now = date(2026, 12, 15)
        let model = CalmonCalendarModel(calendar: makeCalendar(), now: { now })
        model.setPanelVisibility(panel: true, calendarModule: true)
        model.select(date(2026, 12, 18))
        model.setPanelVisibility(panel: true, calendarModule: true)
        XCTAssertTrue(model.showsTodayButton)
        XCTAssertEqual(model.detail?.date, makeCalendar().startOfDay(for: date(2026, 12, 18)))

        model.setPanelVisibility(panel: false, calendarModule: true)
        model.setPanelVisibility(panel: true, calendarModule: true)
        XCTAssertFalse(model.showsTodayButton)
        XCTAssertEqual(model.selectedDate, makeCalendar().startOfDay(for: now))
        XCTAssertEqual(model.detail?.date, model.selectedDate)
        XCTAssertEqual(model.weeks.flatMap(\.days).filter(\.isSelected).map(\.date), [model.today])
    }

    func testReopeningAfterYearChangeUsesCurrentDayAndMonthWithoutNotifications() {
        var now = date(2026, 12, 31)
        let model = CalmonCalendarModel(calendar: makeCalendar(), now: { now })
        model.setPanelVisibility(panel: true, calendarModule: true)
        model.goToPreviousYear()
        model.setPanelVisibility(panel: false, calendarModule: true)
        now = date(2027, 1, 1)
        model.setPanelVisibility(panel: true, calendarModule: true)
        XCTAssertEqual(model.monthTitle, "2027年1月")
        XCTAssertEqual(model.today, makeCalendar().startOfDay(for: now))
        XCTAssertEqual(model.detail?.date, model.today)
        XCTAssertFalse(model.showsTodayButton)
        XCTAssertTrue(model.weeks.flatMap(\.days).contains { $0.isToday && $0.isSelected && $0.isCurrentMonth })
    }

    func testSwitchingSharedPanelAnchorsKeepsBrowsingUntilDismissed() {
        let now = date(2026, 12, 15)
        let model = CalmonCalendarModel(calendar: makeCalendar(), now: { now })
        model.setPanelVisibility(panel: true, calendarModule: true)
        model.goToNextMonth()
        let chosen = model.selectedDate
        model.setPanelVisibility(panel: false, calendarModule: true)
        model.setPanelVisibility(panel: true, calendarModule: true, switchingAnchor: true)
        XCTAssertEqual(model.selectedDate, chosen)
        XCTAssertEqual(model.monthTitle, "2027年1月")
        model.setPanelVisibility(panel: false, calendarModule: true)
        model.setPanelVisibility(panel: true, calendarModule: true)
        XCTAssertEqual(model.monthTitle, "2026年12月")
        XCTAssertEqual(model.selectedDate, model.today)
    }

    func testMondayAndWeekendFlags() {
        let model = CalmonCalendarModel(calendar: makeCalendar(), now: { self.date(2026, 9, 19) })
        XCTAssertEqual(model.orderedWeekdayIsWeekend,
                       [false, false, false, false, false, true, true])
        XCTAssertTrue(model.weeks.flatMap(\.days).first {
            makeCalendar().isDate($0.date, inSameDayAs: self.date(2026, 9, 19))
        }!.isWeekend)
        XCTAssertFalse(model.weeks.flatMap(\.days).first {
            makeCalendar().isDate($0.date, inSameDayAs: self.date(2026, 9, 18))
        }!.isWeekend)
    }
}
