import XCTest
@testable import Santiago

/// The cases of tools/test_places.mts, run on the Swift port of src/opening-hours.ts.
final class OpeningHoursTests: XCTestCase {
    typealias Wall = OpeningHours.WallClock

    /// "2026-11-25T10:00" as a wall clock.
    private func at(_ iso: String) -> Wall {
        let p = iso.split(whereSeparator: { "-T:".contains($0) }).compactMap { Int($0) }
        return Wall(year: p[0], month: p[1], day: p[2], hour: p.count > 3 ? p[3] : 0, minute: p.count > 4 ? p[4] : 0)
    }
    private func text(_ v: String, _ iso: String) -> String? { OpeningHours.openState(v, now: at(iso))?.text }

    let shop = "Mo-Fr 08:00-18:30; Sa 09:00-16:00; Su off"
    let closedOnHolidays = "Mo-Fr 08:00-18:00; Sa 09:00-16:00; Su,PH off"

    func testWeekdays() {
        XCTAssertEqual(at("2026-11-25T10:00").weekday, 2) // a Wednesday
        XCTAssertEqual(text(shop, "2026-11-25T10:00"), "Open · Closes 18:30")
        XCTAssertEqual(text(shop, "2026-11-25T19:00"), "Closed · Opens tomorrow 08:00")
        XCTAssertEqual(text(shop, "2026-11-28T17:00"), "Closed · Opens Mon 08:00")
        XCTAssertEqual(text(shop, "2026-11-25T07:00"), "Closed · Opens 08:00")
        XCTAssertEqual(OpeningHours.openState(shop, now: at("2026-11-25T10:00"))?.open, true)
    }

    func testAlwaysOpenAndPastMidnight() {
        XCTAssertEqual(text("24/7", "2026-11-25T03:00"), "Open 24 hours")
        XCTAssertEqual(text("Mo-Su 00:00-24:00", "2026-11-25T03:00"), "Open 24 hours")
        XCTAssertEqual(text("Fr-Sa 18:00-02:00", "2026-11-28T01:00"), "Open · Closes 02:00")
        XCTAssertEqual(text("Mo-Fr 11:30-14:00,18:00-22:00", "2026-11-25T15:00"), "Closed · Opens 18:00")
    }

    func testPublicHolidays() {
        XCTAssertEqual(text(closedOnHolidays, "2026-11-25T10:00"), "Open · Closes 18:00")
        XCTAssertEqual(text(closedOnHolidays, "2026-12-25T10:00"), "Closed")
        XCTAssertEqual(text(closedOnHolidays, "2026-12-24T19:00"), "Closed")
        XCTAssertNil(text(closedOnHolidays, "2026-04-03T10:00")) // Good Friday: some cantons only
        XCTAssertEqual(OpeningHours.openState(closedOnHolidays, now: at("2026-05-14T10:00"))?.open, false) // Ascension
        XCTAssertEqual(text("Mo-Su,PH 08:00-20:00", "2026-04-03T10:00"), "Open · Closes 20:00")
        XCTAssertNil(text("Mo-Sa 18:00-02:00; PH off", "2026-04-04T01:00"))
        XCTAssertEqual(text("Mo-Sa 18:00-02:00; PH off", "2026-04-04T03:00"), "Closed · Opens 18:00")
        XCTAssertEqual(text("Su,PH 10:00-17:00", "2026-08-01T11:00"), "Open · Closes 17:00")
        XCTAssertEqual(OpeningHours.weekLines(closedOnHolidays).count, 8)
        XCTAssertEqual(OpeningHours.weekLines(closedOnHolidays)[7], "Public holidays: Closed")
        XCTAssertEqual(OpeningHours.weekLines(shop).count, 7)
    }

    func testHolidayCalendar() {
        func holiday(_ iso: String) -> OpeningHours.Holiday { OpeningHours.publicHoliday(at(iso)) }
        XCTAssertEqual(holiday("2026-04-05T12:00"), .some) // Easter Sunday
        XCTAssertEqual(holiday("2026-04-06T12:00"), .some)
        XCTAssertEqual(holiday("2027-05-06T12:00"), .all) // Ascension 2027
        XCTAssertEqual(holiday("2026-09-10T12:00"), .some) // Jeûne genevois
        XCTAssertEqual(holiday("2026-09-21T12:00"), .some) // the federal fast's Monday
        XCTAssertEqual(holiday("2026-09-20T12:00"), .some)
        XCTAssertEqual(holiday("2026-09-14T12:00"), .none)
        XCTAssertEqual(holiday("2026-05-25T12:00"), .some) // Whit Monday
        XCTAssertEqual(holiday("2026-06-04T12:00"), .some) // Corpus Christi
        XCTAssertEqual(holiday("2026-05-24T12:00"), .some)
        XCTAssertEqual(holiday("2026-04-02T12:00"), .none) // Näfelser Fahrt: a week later in 2026
        XCTAssertEqual(holiday("2026-04-09T12:00"), .some)
        XCTAssertEqual(holiday("2027-04-01T12:00"), .some)
        XCTAssertEqual(holiday("2027-04-08T12:00"), .none)
        XCTAssertEqual(holiday("2026-08-01T12:00"), .all)
    }

    func testOverlapsAndRuleOrder() {
        let lateThursday = "Mo-Fr 07:30-19:00, Th 07:30-21:00, Sa 07:30-17:00"
        XCTAssertEqual(text(lateThursday, "2026-11-26T10:00"), "Open · Closes 21:00")
        XCTAssertEqual(OpeningHours.weekLines(lateThursday)[3], "Thursday: 07:30–21:00")
        XCTAssertNil(text("Mo-Fr 08:00-21:00; Su,PH 10:00-20:00; Sa 08:00-20:00", "2026-08-01T09:00"))
        XCTAssertEqual(text("Sa 08:00-20:00; Su,PH 10:00-20:00", "2026-08-01T09:00"), "Closed · Opens 10:00")
        XCTAssertEqual(text("Mo-Sa 00:00-24:00; Su,PH 10:00-24:00", "2027-01-01T23:00"), "Open")
        XCTAssertEqual(text("Fr 10:00-16:00; PH off", "2026-12-24T17:00"), "Closed")
        XCTAssertNil(text("Tu-Su 10:00-17:00; PH off", "2026-04-05T11:00"))
    }

    func testHoursPastMidnightAroundHolidays() {
        let bar = "Mo-Th 17:00-01:30; Fr-Sa 17:00-02:30; Su off; PH off"
        XCTAssertNil(text(bar, "2026-12-25T00:15"))
        XCTAssertEqual(text(bar, "2026-12-24T23:45"), "Open")
        XCTAssertEqual(text(bar, "2026-12-25T03:00"), "Closed")
        XCTAssertEqual(text(bar, "2026-11-26T00:15"), "Open · Closes 01:30")
        let lift = "Mo-Sa 06:00-20:30, Su,PH 07:00-20:30"
        XCTAssertNil(text(lift, "2026-12-25T06:30"))
        XCTAssertEqual(text(lift, "2026-11-27T06:30"), "Open · Closes 20:30")
        XCTAssertNil(text("Mo-Fr 09:00-12:00; 13:00-16:00; Sa-Su off; PH off", "2026-11-23T10:00"))
        XCTAssertEqual(text("Sa 16:00-03:00, Su 01:00-04:00", "2026-11-28T23:00"), "Open · Closes 04:00")
        XCTAssertEqual(text("Sa 16:00-03:00, Su 01:00-04:00", "2026-11-29T00:30"), "Open · Closes 04:00")
        let club = "Mo-Sa 17:00-02:00; Su,PH off"
        XCTAssertEqual(text(club, "2026-11-28T23:00"), "Open · Closes 02:00")
        XCTAssertEqual(text(club, "2026-11-29T00:30"), "Open · Closes 02:00")
        XCTAssertEqual(text("Sa 18:00-05:00; Su 01:00-03:00", "2026-11-29T01:30"), "Open · Closes 05:00")
        XCTAssertEqual(text("Mo-Th 18:00-03:00; Fr 08:00-18:00; PH 00:00-02:00", "2026-12-25T01:00"), "Open")
    }

    func testClosingADayOrMoreAhead() {
        XCTAssertEqual(text("Mo-Su 00:00-24:00; PH off", "2026-12-21T10:00"), "Open · Closes Fri 00:00")
        XCTAssertEqual(text("Mo-Fr 17:00-07:00; Sa-Su, PH 00:00-24:00", "2026-11-28T10:00"), "Open · Closes Mon 00:00")
    }

    func testTodayLine() {
        let lines = OpeningHours.weekLines(closedOnHolidays)
        XCTAssertEqual(OpeningHours.todayLine(lines, now: at("2026-12-25T10:00")), 7)
        XCTAssertEqual(OpeningHours.todayLine(lines, now: at("2026-11-25T10:00")), 2)
        XCTAssertEqual(OpeningHours.todayLine(OpeningHours.weekLines(shop), now: at("2026-12-25T10:00")), 4)
    }

    func testUnreadableValuesAreNil() {
        XCTAssertNil(OpeningHours.openState(nil, now: at("2026-11-25T10:00")))
        XCTAssertNil(OpeningHours.openState("", now: at("2026-11-25T10:00")))
        XCTAssertNil(OpeningHours.openState("sunrise-sunset", now: at("2026-11-25T10:00")))
        XCTAssertNil(OpeningHours.openState("Mo-Fr 08:00+", now: at("2026-11-25T10:00")))
        XCTAssertNil(OpeningHours.openState("Mo-Fr 08:00-12:00; Jan off", now: at("2026-11-25T10:00")))
        XCTAssertEqual(OpeningHours.weekLines("whenever"), [])
    }
}
