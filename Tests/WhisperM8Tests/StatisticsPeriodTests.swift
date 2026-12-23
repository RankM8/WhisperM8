import XCTest
@testable import WhisperM8

/// Zeiträume „Gestern“, „Letzte Woche“, „Letzter Monat“ und „Eigener Zeitraum“.
final class StatisticsPeriodTests: XCTestCase {
    private var calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
        cal.firstWeekday = 2
        return cal
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    /// Eine Stunde aktive Zeit an jedem Tag von 1. Oktober bis 14. Dezember 2026.
    private func database() -> StatsDatabase {
        var db = StatsDatabase()
        var cursor = date(2026, 10, 1)
        while cursor <= date(2026, 12, 14) {
            db.updateDay(StatisticsTime.dayKey(for: cursor, calendar: calendar)) {
                $0.activeSeconds = 3600
                $0.addHourly(active: 3600, hour: 20)
            }
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor)!
        }
        return db
    }

    /// Montag, 14. Dezember 2026, 15 Uhr.
    private var now: Date { date(2026, 12, 14, 15) }

    private func report(_ period: StatisticsPeriod, custom: StatisticsDayRange? = nil) -> StatisticsReport {
        StatisticsReport.build(database: database(), period: period, customRange: custom, now: now, calendar: calendar,
                               locale: Locale(identifier: "de_DE"))
    }

    func testYesterdayIsTheFullPreviousDayByHour() {
        let report = report(.yesterday)
        XCTAssertEqual(report.rangeStart, date(2026, 12, 13))
        XCTAssertEqual(report.rangeEnd, date(2026, 12, 14))
        XCTAssertEqual(report.activeSeconds, 3600, "heute zählt nicht mit")
        XCTAssertEqual(report.previousActiveSeconds, 3600, "Vergleich mit dem Tag davor")
        XCTAssertEqual(report.buckets.count, 24)
        XCTAssertEqual(report.buckets[20].activeSeconds, 3600)
        XCTAssertFalse(report.buckets.contains(where: \.isFuture), "20 Uhr gestern ist vorbei, auch wenn es heute erst 15 Uhr ist")
    }

    /// Ein Modell, das erst heute über den Proxy lief, darf die Quelle von gestern nicht ändern.
    func testModelSourcesIgnoreTheDayAfterThePeriod() {
        var db = StatsDatabase()
        let usage = TokenUsage(messages: 1, input: 10, output: 10)
        db.updateDay("2026-12-13") { $0.addTokens(usage, model: "gpt-5.6-sol", account: "codex", project: nil) }
        db.updateDay("2026-12-14") { $0.addTokens(usage, model: "gpt-5.6-sol", account: "main", project: nil) }
        let data = StatisticsPageData.build(database: db, period: .yesterday, accountFilter: nil, subscriptions: [],
                                            usdEurRate: 1, now: now, calendar: calendar)
        XCTAssertEqual(data.modelSources["gpt-5.6-sol"], .codex)
    }

    func testLastWeekIsTheFullPreviousWeekWithoutTodayOrTheNextMonday() {
        let report = report(.lastWeek)
        XCTAssertEqual(report.rangeStart, date(2026, 12, 7))
        XCTAssertEqual(report.rangeEnd, date(2026, 12, 14))
        XCTAssertEqual(report.activeSeconds, 7 * 3600, "genau sieben Tage, der Montag danach zählt nicht mit")
        XCTAssertEqual(report.buckets.count, 7)
        XCTAssertFalse(report.buckets.contains(where: \.isFuture))
        XCTAssertEqual(report.previousActiveSeconds, 7 * 3600, "Vergleich mit der Woche davor")
    }

    func testLastMonthIsTheFullPreviousCalendarMonth() {
        let report = report(.lastMonth)
        XCTAssertEqual(report.rangeStart, date(2026, 11, 1))
        XCTAssertEqual(report.rangeEnd, date(2026, 12, 1))
        XCTAssertEqual(report.activeSeconds, 30 * 3600)
        XCTAssertEqual(report.buckets.count, 30)
        XCTAssertEqual(report.previousActiveSeconds, 31 * 3600, "Oktober")
        XCTAssertEqual(StatisticsPeriodText.phrase(for: report, locale: Locale(identifier: "en_US"), calendar: calendar), "in November")
    }

    func testCustomRangeCountsBothBoundaryDaysAndAcceptsSwappedDates() {
        let range = StatisticsDayRange(from: date(2026, 11, 20, 18), to: date(2026, 11, 10, 9))
        let report = report(.custom, custom: range)
        XCTAssertEqual(report.rangeStart, date(2026, 11, 10))
        XCTAssertEqual(report.rangeEnd, date(2026, 11, 21))
        XCTAssertEqual(report.activeSeconds, 11 * 3600)
        XCTAssertEqual(report.buckets.count, 11)
        XCTAssertEqual(report.previousActiveSeconds, 11 * 3600, "gleich viele Tage davor")
    }

    func testLongCustomRangeShowsMonthsLimitedToTheRange() {
        let report = report(.custom, custom: StatisticsDayRange(from: date(2026, 10, 15), to: date(2026, 12, 31)))
        XCTAssertEqual(report.buckets.map(\.activeSeconds), [17.0 * 3600, 30.0 * 3600, 14.0 * 3600],
                       "Oktober ab dem 15., November ganz, Dezember bis heute")
        XCTAssertEqual(StatisticsSettingsPage.bucketUnitText(report, calendar: calendar), String(localized: "Per month"))
    }

    func testSingleDayCustomRange() {
        let day = date(2026, 12, 3)
        let report = report(.custom, custom: StatisticsDayRange(from: day, to: day))
        XCTAssertEqual(report.activeSeconds, 3600)
        XCTAssertEqual(report.buckets.count, 24, "ein Tag zeigt Stunden statt eines einzelnen Balkens")
        XCTAssertEqual(StatisticsSettingsPage.bucketUnitText(report, calendar: calendar), String(localized: "Per hour"))
        let text = StatisticsPeriodText.customRangeText(report, locale: Locale(identifier: "de_DE"), calendar: calendar)
        XCTAssertFalse(text.contains("–"), "ein Tag ohne Bindestrich: \(text)")
    }

    func testCustomWithoutSelectionUsesLastThirtyDays() {
        let report = report(.custom)
        XCTAssertEqual(report.rangeStart, date(2026, 11, 15))
        XCTAssertEqual(report.rangeEnd, date(2026, 12, 15))
        XCTAssertEqual(report.activeSeconds, 30 * 3600)
    }

    func testCurrentPeriodsAreUnchanged() {
        XCTAssertEqual(report(.week).activeSeconds, 3600, "nur der heutige Montag")
        XCTAssertEqual(report(.month).activeSeconds, 14 * 3600)
        XCTAssertEqual(report(.day).buckets.count, 24)
    }
}
