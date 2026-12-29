// LOGIC_TEST
import XCTest
@testable import Santiago

/// Opening hours with seasons, as the places of the app's own data have them.
final class SeasonalHoursTests: XCTestCase {
    /// "2027-01-14"
    private func on(_ value: String, _ day: String) -> SeasonalHours {
        let d = day.split(separator: "-").compactMap { Int($0) }
        return SeasonalHours(value, on: .init(year: d[0], month: d[1], day: d[2]))
    }
    private func check(_ value: String, _ days: [String: SeasonalHours], line: UInt = #line) {
        for (day, hours) in days { XCTAssertEqual(on(value, day), hours, "\(value) on \(day)", line: line) }
    }

    func testMonths() {
        check(
            "Apr-Oct 10:00-18:00; Nov-Mar 10:00-17:00",
            [
                "2027-01-14": .hours("10:00-17:00"),
                "2027-03-31": .hours("10:00-17:00"),
                "2027-04-01": .hours("10:00-18:00"),
                "2027-10-31": .hours("10:00-18:00"),
                "2027-11-01": .hours("10:00-17:00"),
                "2027-12-31": .hours("10:00-17:00")
            ]
        )
        check(
            "Apr-Oct: Mo-Su,PH 10:00-18:00; Nov-Mar: Mo-Su,PH 11:00-17:00",
            ["2027-01-14": .hours("Mo-Su,PH 11:00-17:00")]
        )
        check(
            "Mar, Apr, Sep, Oct: 08:00-18:00; May-Aug: 08:00-18:30; Jan, Feb, Nov, Dec: 08:00-17:30",
            [
                "2027-02-28": .hours("08:00-17:30"),
                "2027-04-30": .hours("08:00-18:00"),
                "2027-06-01": .hours("08:00-18:30")
            ]
        )
        check(
            "May-Oct : We,Th,Sa,Su 15:00-17:00",
            ["2027-07-15": .hours("We,Th,Sa,Su 15:00-17:00"), "2027-01-14": .closed]
        )
        check(
            "Mar-Nov We-Fr 14:00-18:00; Mar-Nov Sa,Su 11:00-18:00",
            ["2027-07-15": .hours("We-Fr 14:00-18:00; Sa,Su 11:00-18:00"), "2027-02-14": .closed]
        )
        // hours for all year, and others in a season
        check(
            "08:00-18:00; Oct-Mar 08:00-17:00",
            ["2027-07-15": .hours("08:00-18:00"), "2027-01-14": .hours("08:00-17:00")]
        )
        check(
            "Jun-Oct 14:00-17:00; Jul 15-Aug 31 11:00-17:00; Mo off",
            [
                "2027-06-20": .hours("14:00-17:00; Mo off"),
                "2027-07-15": .hours("11:00-17:00; Mo off"),
                "2027-01-14": .closed
            ]
        )
        check("Su[1] 14:00-17:00; Aug off", ["2027-08-01": .closed, "2027-07-04": .hours("Su 14:00-17:00")])
    }

    func testDates() {
        // (over the turn of the year)
        check("Dec 21-Mar 20: Mo-Th 09:00-18:00; Dec 21-Mar 20: Fr-Su 09:00-22:00; Mar 21-Dec 20: Mo-Su 09:00-sunset", [
            "2026-12-20": .unknown, "2026-12-21": .hours("Mo-Th 09:00-18:00; Fr-Su 09:00-22:00"),
            "2027-01-14": .hours("Mo-Th 09:00-18:00; Fr-Su 09:00-22:00"), "2027-03-21": .unknown
        ])
        check(
            "Tu-Su 10:00-17:00; Apr 1-Oct 15: Mo 13:00-17:00, Tu-Su 10:00-17:00; Dec 25 - Jan 15: closed",
            ["2026-12-25": .closed, "2027-01-14": .closed, "2027-01-16": .hours("Tu-Su 10:00-17:00")]
        )
        check(
            "Apr 01-Oct 24: Mo-Su 08:00-19:00; Oct 25-Mar 31: Mo-Su 08:00-17:00",
            ["2027-10-24": .hours("Mo-Su 08:00-19:00"), "2027-10-25": .hours("Mo-Su 08:00-17:00")]
        )
        check(
            "Apr 01 -Nov 01 Mo-Sa 09:00-11:30, 13:30-17:00; Nov 02 -Mar 31 Mo-Sa 09:00-11:30",
            ["2027-11-01": .hours("Mo-Sa 09:00-11:30,13:30-17:00"), "2027-11-02": .hours("Mo-Sa 09:00-11:30")]
        )
        check(
            "Tu, Th, Sa, Su[1] 14:00-17:00; Nov 1-Dec 27, Apr 30-May 31: closed",
            [
                "2026-12-24": .closed,
                "2027-05-01": .closed,
                "2026-12-29": .hours("Tu,Th,Sa 14:00-17:00"),
                "2027-01-03": .hours("Tu,Th,Sa,Su 14:00-17:00")
            ]
        )
        check(
            "Apr-Oct Tu-Su, PH10:00-18:00; Nov-Mar Tu-Su, PH 10:00-17:00; Dec 24, 25, 31 off; Jan 01 off",
            [
                "2026-12-24": .closed,
                "2026-12-31": .closed,
                "2027-01-01": .closed,
                "2026-12-27": .hours("Tu-Su,PH 10:00-17:00")
            ]
        )
        // (by the letter the usual week would open it again on 25 December)
        let zoo = "Dec 25,26,31,Jan 01 off; Tu-Su,PH 10:00-17:00; easter +1 day,easter +50 days,Aug 01 10:00-17:00"
        check(
            zoo,
            [
                "2026-12-25": .closed,
                "2027-01-01": .closed,
                "2027-01-14": .hours("Tu-Su,PH 10:00-17:00"),
                "2027-03-29": .hours("Mo-Su,PH 10:00-17:00"),
                "2027-05-17": .hours("Mo-Su,PH 10:00-17:00"),
                "2027-08-01": .hours("Mo-Su,PH 10:00-17:00")
            ]
        )
    }

    func testEasterAndWeekdaysOfAMonth() {
        check(
            "easter -7 days-Nov 01: Tu-Sa 10:00-12:00,13:30-17:00; easter -7 days-Nov 01: Su,PH 11:00-17:00",
            ["2027-03-20": .closed, "2027-03-21": .hours("Tu-Sa 10:00-12:00,13:30-17:00; Su,PH 11:00-17:00")]
        )
        check(
            "Oct Su[-1]-Mar Su[-1] -1 day: Mo-Su,PH 09:00-16:00; Mar Su[-1]-Oct Su[-1] -1 day: Mo-Su,PH 09:00-19:00",
            [
                "2027-01-14": .hours("Mo-Su,PH 09:00-16:00"), "2027-03-27": .hours("Mo-Su,PH 09:00-16:00"),
                "2027-03-28": .hours("Mo-Su,PH 09:00-19:00"), "2027-10-31": .hours("Mo-Su,PH 09:00-16:00")
            ]
        )
        check(
            "Apr-Oct: Su[1,3] 14:00-17:00",
            ["2027-04-04": .hours("Su 14:00-17:00"), "2027-04-11": .closed, "2027-04-18": .hours("Su 14:00-17:00")]
        )
        check(
            "Tu-Su 10:00-17:00; We [1] 10:00-20:00; Mo off",
            [
                "2027-01-06": .hours("Tu-Su 10:00-17:00; We 10:00-20:00; Mo off"),
                "2027-01-13": .hours("Tu-Su 10:00-17:00; Mo off")
            ]
        )
    }

    func testRemarks() {
        check(
            "Apr-Oct 09:00-18:00 \"Sommerzeit\"; Nov-Mar 10:00-17:00 \"Winterzeit\"; Dec 25 off; Jan 1 off",
            ["2027-01-14": .hours("10:00-17:00"), "2026-12-25": .closed]
        )
        check(
            "Tu-Su 10:00-17:00 \"Führungen und Extraöffnungen auf Anfrage\"",
            ["2027-01-14": .hours("Tu-Su 10:00-17:00")]
        )
        check("Apr-Oct 10:00-17:00; Nov-Mar \"Gebäude geschlossen, Gebiet zugänglich\"", ["2027-01-14": .closed])
        check(
            "Feb 1-Dec 15: Su 14:00-17:00 || \"Führungen jederzeit auf Anfrage\"",
            ["2027-01-14": .closed, "2027-02-07": .hours("Su 14:00-17:00")]
        )
        check(
            "Su[1] 14:00-16:00; Jun-Oct \"nur auf Voranmeldung\"",
            ["2027-07-04": .closed, "2027-05-02": .hours("Su 14:00-16:00")]
        )
        for value in [
            "\"nach Vereinbarung\"",
            "\"sur rendez-vous\"",
            "\"on appointment\"",
            "closed \"Aktuell geschlossen. Private Führungen sind auf Anfrage möglich.\""
        ] { check(value, ["2027-01-14": .closed]) }
    }

    /// Neither open nor shut: that is not known.
    func testWhatCannotBeRead() {
        for value in [
            "open \"select days only, see website\"",
            "\"je nach Ausstellung verschieden, siehe birsfeldermuseum.ch\"",
            "Mo-Tu,Th-Fr,Su off; We,Sa 14:00-17:00; SH off",
            "Mo-Su 10:00-sunset",
            "week 1-20 Mo-Fr 10:00-12:00",
            "Jan-Foo 10:00-12:00",
            "Mar 40-May 10 10:00-12:00",
            "10:00",
            "",
            "2023 Apr 01-Oct 29: Tu-Su 10:00-17:00; Mo off",
            "2026 Apr 17-2026 Nov 29 Tu,We,Fr,Sa,Su 12:00-18:00; 2026 Apr 17-2026 Nov 29 Th 12:00-20:00; Mo off"
        ] { check(value, ["2027-01-14": .unknown]) }
        check(
            "2026 Apr 17-2026 Nov 29 Tu,We,Fr,Sa,Su 12:00-18:00; 2026 Apr 17-2026 Nov 29 Th 12:00-20:00; Mo off",
            ["2026-07-15": .hours("Tu,We,Fr,Sa,Su 12:00-18:00; Th 12:00-20:00; Mo off")]
        )
    }

    /// Without a season they are read as before.
    func testPlainHours() {
        for value in ["24/7", "Tu-Su 10:00-17:00", "Mo-Fr 08:00-12:00,14:00-18:00, Sa,Su 09:00-16:00; PH off"] { check(
            value,
            ["2027-01-14": .hours(value)]
        ) }
    }

    /// A day that is shut by its date stays so, whatever season is named after it; one with hours of its own does not.
    func testADayBeforeASeason() {
        check(
            "Dec 25 off; Nov-Mar Mo-Su,PH 11:00-17:00",
            ["2026-12-25": .closed, "2026-12-27": .hours("Mo-Su,PH 11:00-17:00")]
        )
        check("Dec 25 off; Tu-Su,PH 11:00-17:00", ["2026-12-25": .closed])
        check("Nov-Mar off; Dec 25 11:00-17:00", ["2026-12-25": .hours("Mo-Su,PH 11:00-17:00"), "2026-12-27": .closed])
        check(
            "Dec 24-26 off; Dec 26 11:00-17:00",
            ["2026-12-24": .closed, "2026-12-26": .hours("Mo-Su,PH 11:00-17:00")]
        )
        check("Oct-Mar off; Jan 10:00-16:00", ["2027-01-14": .hours("10:00-16:00"), "2027-02-14": .closed])
    }

    /// From Christmas Eve to 2 January a place is only said to be open where its hours speak of holidays, of that very day, or are always the same.
    func testTheAppsPlacesOverTheHolidays() {
        let data = ExploreData { name in
            try? Data(contentsOf: RepoFiles.root
                .appending(path: "apps/ios/Santiago/Resources/Data/Explore/\(name).json"))
        }
        for (day, name) in [
            ("2026-12-24", "Dec 24"),
            ("2026-12-25", "Dec 25"),
            ("2026-12-26", "Dec 26"),
            ("2026-12-31", "Dec 31"),
            ("2027-01-01", "Jan 01"),
            ("2027-01-02", "Jan 02")
        ] {
            var open = 0
            for t in data.trips where !t.isOutside {
                guard case .open = Visit.ask(t.hours, from: AppClock.parse("\(day)T11:00")!) else { continue }
                open += 1
                XCTAssertTrue(
                    ["PH", "24/7", "Mo-Su 00:00-24:00", name].contains(where: t.hours.contains),
                    "\(day): \(t.name), \(t.hours)"
                )
            }
            XCTAssertGreaterThan(open, 5, day)
        }
    }

    /// All of the app's places, once a month: read, or known not to be, and most of them are.
    func testTheAppsPlaces() {
        let data = ExploreData { name in
            try? Data(contentsOf: RepoFiles.root
                .appending(path: "apps/ios/Santiago/Resources/Data/Explore/\(name).json"))
        }
        let places = data.trips.filter { !$0.isOutside }, first = OpeningHours.WallClock(year: 2027, month: 1, day: 1)
        for n in stride(from: 0, to: 365, by: 31) {
            let unknown = places.filter { SeasonalHours($0.hours, on: first.adding(days: n)) == .unknown }
            XCTAssertLessThan(unknown.count, places.count / 20, "day \(n): \(unknown.map(\.hours))")
        }
    }
}
