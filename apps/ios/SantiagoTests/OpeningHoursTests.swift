// LOGIC_TEST
import XCTest
@testable import Santiago

/// The cases of apps/web/tests/test_places_storage.mts, run through the Swift adapter.
final class OpeningHoursTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    typealias Wall = OpeningHours.WallClock

    /// "2026-11-25T10:00" as a wall clock.
    private func at(_ iso: String) -> Wall {
        let p = iso.split(whereSeparator: { "-T:".contains($0) }).compactMap { Int($0) }
        return Wall(year: p[0], month: p[1], day: p[2], hour: p.count > 3 ? p[3] : 0, minute: p.count > 4 ? p[4] : 0)
    }
    private func text(_ v: String, _ iso: String) -> String? {
        OpeningHours.openState(v, now: at(iso))?.text
    }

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
        func holiday(_ iso: String) -> OpeningHours.Holiday {
            OpeningHours.publicHoliday(at(iso))
        }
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
        XCTAssertEqual(OpeningHours.todayLine(OpeningHours.weekLines(shop), now: at("2026-12-25T10:00")), -1)
    }

    func testUnreadableValuesAreNil() {
        XCTAssertNil(OpeningHours.openState(nil, now: at("2026-11-25T10:00")))
        XCTAssertNil(OpeningHours.openState("", now: at("2026-11-25T10:00")))
        XCTAssertNil(OpeningHours.openState("sunrise-sunset", now: at("2026-11-25T10:00")))
        XCTAssertNil(OpeningHours.openState("Mo-Fr 08:00+", now: at("2026-11-25T10:00")))
        XCTAssertNil(OpeningHours.openState("Mo-Fr 08:00-12:00; Jan off", now: at("2026-11-25T10:00")))
        XCTAssertEqual(OpeningHours.weekLines("whenever"), [])
    }

    /// The whole table of the web's test, line by line.
    func testTheWebsTable() {
        let shop = "Mo-Fr 08:00-18:30; Sa 09:00-16:00; Su off", hol = "Mo-Fr 08:00-18:00; Sa 09:00-16:00; Su,PH off"
        let bar = "Mo-Th 17:00-01:30; Fr-Sa 17:00-02:30; Su off; PH off", lift = "Mo-Sa 06:00-20:30, Su,PH 07:00-20:30"
        let club = "Mo-Sa 17:00-02:00; Su,PH off", eve = "Mo-Fr 08:00-18:30; Sa,PH -1 day 07:30-17:00; Su,PH off"
        let late = "Mo-Su 17:00-01:30", H = "Public holiday · hours may differ"
        let O = "Open · Closes ", C = "Closed · Opens ", W = "2026-11-25T", X = "2026-12-25T"
        let table: [(String, String, String?)] = [
            (shop, W + "10:00", O + "18:30"), (shop, W + "19:00", C + "tomorrow 08:00"), (
                shop,
                "2026-11-28T17:00",
                C + "Mon 08:00"
            ), (shop, W + "07:00", C + "08:00"),
            ("24/7", W + "03:00", "Open 24 hours"), ("Mo-Su 00:00-24:00", W + "03:00", "Open 24 hours"), (
                "Fr-Sa 18:00-02:00",
                "2026-11-28T01:00",
                O + "02:00"
            ),
            ("Mo-Fr 11:30-14:00,18:00-22:00", W + "15:00", C + "18:00"), (hol, W + "10:00", O + "18:00"), (
                hol,
                X + "10:00",
                "Closed"
            ), (hol, "2026-12-24T19:00", "Closed"),
            (hol, "2026-04-03T10:00", nil), ("Mo-Su,PH 08:00-20:00", "2026-04-03T10:00", O + "20:00"), (
                "Mo-Sa 18:00-02:00; PH off",
                "2026-04-04T01:00",
                nil
            ),
            ("Mo-Sa 18:00-02:00; PH off", "2026-04-04T03:00", C + "18:00"), (
                "Su,PH 10:00-17:00",
                "2026-08-01T11:00",
                O + "17:00"
            ),
            ("Mo-Fr 07:30-19:00, Th 07:30-21:00, Sa 07:30-17:00", "2026-11-26T10:00", O + "21:00"), (
                "Mo-Fr 08:00-21:00; Su,PH 10:00-20:00; Sa 08:00-20:00",
                "2026-08-01T09:00",
                nil
            ),
            ("Sa 08:00-20:00; Su,PH 10:00-20:00", "2026-08-01T09:00", C + "10:00"), (
                "Mo-Sa 00:00-24:00; Su,PH 10:00-24:00",
                "2027-01-01T23:00",
                "Open"
            ),
            ("Fr 10:00-16:00; PH off", "2026-12-24T17:00", "Closed"), (
                "Tu-Su 10:00-17:00; PH off",
                "2026-04-05T11:00",
                nil
            ), (bar, X + "00:15", nil),
            (bar, "2026-12-24T23:45", "Open"), (bar, X + "03:00", "Closed"), (bar, "2026-11-26T00:15", O + "01:30"), (
                lift,
                X + "06:30",
                nil
            ), (lift, "2026-11-27T06:30", O + "20:30"),
            ("Mo-Fr 09:00-12:00; 13:00-16:00; Sa-Su off; PH off", "2026-11-23T10:00", nil), (
                "Sa 16:00-03:00, Su 01:00-04:00",
                "2026-11-28T23:00",
                O + "04:00"
            ),
            ("Sa 16:00-03:00, Su 01:00-04:00", "2026-11-29T00:30", O + "04:00"),
            (club, "2026-11-28T23:00", O + "02:00"),
            (
                club,
                "2026-11-29T00:30",
                O + "02:00"
            ),
            ("Sa 18:00-05:00; Su 01:00-03:00", "2026-11-29T01:30", O + "05:00"), (
                "Mo-Th 18:00-03:00; Fr 08:00-18:00; PH 00:00-02:00",
                X + "01:00",
                "Open"
            ),
            ("Mo-Su 00:00-24:00; PH off", "2026-12-21T10:00", O + "Fri 00:00"), (
                "Mo-Fr 17:00-07:00; Sa-Su, PH 00:00-24:00",
                "2026-11-28T10:00",
                O + "Mon 00:00"
            ),
            ("PH 10:00-16:00; Mo-Fr 08:00-18:00; PH off", X + "10:00", C + "Mon 08:00"), (
                ", Mo-Fr 08:00-18:00",
                W + "10:00",
                nil
            ), ("Fr 24:00-05:00", "2026-11-26T10:00", nil),
            ("Sa 09:00-16:00", "2026-11-28T17:00", C + "Sat 09:00"), ("PH +2 days 08:00-17:00", W + "10:00", nil), (
                "Mo-Fr 16:00+",
                W + "10:00",
                nil
            ),
            ("Mo-Fr 08:00-12:99", W + "10:00", nil), ("Su[1] 10:00-16:00", W + "10:00", nil), (
                eve,
                "2026-12-24T10:00",
                O + "17:00"
            ), (eve, "2026-12-23T10:00", O + "18:30"),
            (shop, X + "10:00", H), (shop, X + "03:00", H), (shop, "2026-12-24T10:00", O + "18:30"), (
                shop,
                "2026-12-24T19:00",
                "Closed"
            ), (shop, "2026-12-26T10:00", O + "16:00"),
            ("24/7", X + "10:00", "Open 24 hours"), (late, "2026-12-24T23:45", "Open"), (late, X + "00:15", H), (
                late,
                "2026-12-26T00:15",
                nil
            ), (late, "2026-12-26T03:00", C + "17:00"),
            ("Mo-Fr 08:00 - 17:00", W + "10:00", O + "17:00"), ("Mo - Fr 08:00-16:00", W + "10:00", O + "16:00"), (
                "Mo – Fr 08:00–12:00, 13:30 – 18:00; PH off",
                W + "14:00",
                O + "18:00"
            ),
            (eve.replacingOccurrences(of: "0-", with: "0 - "), "2026-12-24T10:00", O + "17:00"), (
                "PH 10:00 - 16:00; Mo-Fr 08:00 -18:00",
                "2026-11-26T10:00",
                O + "18:00"
            ),
            (eve, "2026-07-31T18:00", C + "Mon 08:00"), (eve, "2026-04-02T10:00", nil), (
                "sunrise-sunset",
                W + "10:00",
                nil
            ),
        ]
        for (spec, iso, want) in table { XCTAssertEqual(text(spec, iso), want, "\(spec) @ \(iso)") }
        XCTAssertNil(
            OpeningHours.openState(shop, now: at(X + "10:00"))?.open,
            "a holiday without a rule is neither open nor closed"
        )
        XCTAssertNotNil(OpeningHours.openState(shop, now: at(X + "10:00")))

        let holW = OpeningHours.weekLines(hol), shopW = OpeningHours.weekLines(shop), eveW = OpeningHours.weekLines(eve)
        XCTAssertEqual(eveW.count, 9)
        XCTAssertEqual(eveW[5], "Saturday: 07:30–17:00")
        XCTAssertEqual(eveW[7], "Public holidays: Closed")
        XCTAssertEqual(eveW[8], "Day before a public holiday: 07:30–17:00")
        func line(_ w: [String], _ iso: String) -> Int {
            OpeningHours.todayLine(w, now: at(iso))
        }
        XCTAssertEqual(line(holW, X + "10:00"), 7)
        XCTAssertEqual(line(holW, W + "10:00"), 2)
        XCTAssertEqual(line(shopW, X + "10:00"), -1)
        XCTAssertEqual(line(OpeningHours.weekLines("24/7"), X + "10:00"), 4)
        XCTAssertEqual(line(holW, "2026-04-03T10:00"), -1)
        XCTAssertEqual(line(OpeningHours.weekLines("Mo-Su,PH 08:00-20:00"), "2026-04-03T10:00"), 4)
        XCTAssertEqual(line(eveW, "2026-12-24T10:00"), 8)
        XCTAssertEqual(line(eveW, X + "10:00"), 7)
        XCTAssertEqual(line(eveW, "2026-04-02T10:00"), -1)
        XCTAssertEqual(line(eveW, "2026-12-23T10:00"), 2)
        XCTAssertEqual(line([], X + "10:00"), -1)
    }
}
