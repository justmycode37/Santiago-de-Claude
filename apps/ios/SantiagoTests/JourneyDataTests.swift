// LOGIC_TEST
import Foundation
import XCTest
@testable import Santiago

/// What today's web data and helpers add: shown categories, Zürich's trams, trains that divide, Swiss wall times.
final class JourneyDataTests: XCTestCase {
    func testALineWhoseCategorySaysAnotherModeIsShownByItsMode() {
        func label(_ name: String, _ category: String, _ mode: Kante_V1_Mode) -> String {
            ShownLine(
                Fx.line(name, category: category, mode: mode),
                to: ""
            ).name
        }
        XCTAssertEqual(label("CC R88", "CC", .rack), "R CC R88")
        XCTAssertEqual(LineColors.shownCategory(.rack, "CC"), "R")
        XCTAssertEqual(LineColors.shownCategory(.rail, "S"), "S")
        XCTAssertEqual(LineColors.shownCategory(.cableway, "PB"), "PB")
        XCTAssertEqual(LineColors.shownCategory(.tram, "B"), "T")
        XCTAssertEqual(LineColors.shownCategory(.unspecified, "CC"), "CC", "no mode: its own")
        XCTAssertEqual(label("S5", "S", .rail), "S 5")
        XCTAssertEqual(label("63", "CC", .rail), "R 63")
    }

    // MARK: A train that divides

    private func split(
        _ head: String,
        _ branch: String,
        stay: Bool = true,
        mode: Kante_V1_Mode = .rail,
        station: String = "st:b"
    ) -> TrainSplit? {
        let line = Fx.line("RE1", category: "RE", mode: mode)
        let a = Fx.ride(
            "1",
            line: line,
            headsign: head,
            from: Fx.call(1, "Bern", dep: Fx.at(0)),
            to: Fx.call(2, "Spiez", id: "st:b", arr: Fx.at(30))
        )
        let b = Fx.ride(
            "2",
            line: line,
            headsign: branch,
            from: Fx.call(1, "Spiez", id: station, dep: Fx.at(35)),
            to: Fx.call(2, "Z", arr: Fx.at(60)),
            stay: stay
        )
        return TrainSplit(legs: [a.ride, b.ride])
    }

    func testWhichSectionToBoardWhereTheTrainDivides() {
        let s = split("Zweisimmen | Domodossola (I)", "Domodossola")
        XCTAssertEqual(s?.at, "Spiez")
        XCTAssertEqual(s?.destination, "Domodossola")
        XCTAssertEqual(s?.next, 1)
        XCTAssertNil(split("Domodossola", "Domodossola"), "one destination: it does not divide")
        XCTAssertNil(split("Zweisimmen | Brig", "Domodossola"))
        XCTAssertNil(split("Brig | Brig", "Brig"))
        XCTAssertNil(split("Zweisimmen | ", "Zweisimmen"))
        XCTAssertNil(split("Zweisimmen | Brig", "Brig", stay: false))
        XCTAssertNil(split("Zweisimmen | Brig", "Brig", mode: .bus))
        XCTAssertNil(split("Zweisimmen | Brig", "Brig", station: "st:c"))
    }

    // MARK: Swiss time

    func testTheMomentOfASwissWallTime() throws {
        func ms(_ d: String, _ t: String,
                hint: Date? = nil) -> Double?
        {
            SwissTime.moment(date: d, time: t, hint: hint)?.timeIntervalSince1970
        }
        XCTAssertEqual(ms("2026-12-08", "12:00"), Double(Fx.noon))
        // 25 October 2026: 02:45 comes twice, 00:45 and 01:45 UTC
        let second = 1_792_892_700.0
        XCTAssertEqual(ms("2026-10-25", "02:45"), second - 3600)
        XCTAssertEqual(ms("2026-10-25", "02:45", hint: Date(timeIntervalSince1970: second + 20)), second)
        XCTAssertEqual(ms("2026-10-25", "02:50", hint: Date(timeIntervalSince1970: second)), second - 3600 + 300)
        for (d, t) in [("2026-02-30", "10:00"), ("2026-12-08", "24:00"), ("2026-12-8", "10:00"), (
            "2026-12-08",
            "ten"
        )] {
            XCTAssertNil(
                ms(d, t),
                "\(d) \(t)"
            )
        }
    }

    func testADayOfAnotherYearSaysSo() {
        XCTAssertEqual(
            SwissTime.dayLabel(Date(kante: Fx.noon + 24 * 86400), now: Date(kante: Fx.noon)),
            "Fri 1 Jan 2027"
        )
    }

    func testWhatTheEngineRefusesOutsideItsTimetable() {
        XCTAssertTrue(KanteError.status(11, message: nil).isOutsideTimetable)
        XCTAssertFalse(KanteError.status(3, message: nil).isOutsideTimetable)
    }
}
