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

    func testZurichsTramsHaveTodaysColourWhicheverNameTheyRunUnder() {
        let info = "verkehrsbetriebe zürich info+", vbz = "verkehrsbetriebe zürich", vbg = "verkehrsbetriebe glattal"
        let table: LineColors.Table = [
            info: ["10": "E4007D", "12": "78CDD0"],
            vbz: ["10": "111111", "12": "222222"],
            vbg: ["12": "333333"]
        ]
        func bg(_ op: String, _ ref: String) -> UInt32 {
            LineColors.colorOf(operator: op, refs: [ref], table: table).bg
        }
        XCTAssertEqual(bg(vbz, "T10"), 0xE4007D)
        XCTAssertEqual(bg(info, "T10"), 0x111111)
        XCTAssertEqual(bg(vbg, "T12"), 0x78CDD0, "the 12 is Glattal's")
        XCTAssertEqual(bg(info, "T12"), 0x333333)
        XCTAssertEqual(bg(vbz, "TRAM6"), 0xD89D3E)
        XCTAssertEqual(bg(vbz, "10"), 0x111111, "a bus of that number is not a tram")
    }

    func testTheBadgesTextCanBeRead() {
        for bg: UInt32 in [0x808080, 0x7A7A7A, 0x9A6A20, 0xEB0000, 0x5B6370, 0x00A0E0] {
            let c = LineColors.colorsOf(bg: bg)
            XCTAssertGreaterThanOrEqual(LineColors.contrast(c.bg, c.fg), 4.5, String(bg, radix: 16))
        }
    }

    func testThePackedShelterData() {
        let s = Shelter(packed: "10 0:1751r43,0:19o62;3 0:Au,i5;2 bad!,1:1r")
        XCTAssertEqual(s.covers["10:0:1751"]?.0, .roof)
        XCTAssertEqual(s.covers["10:0:1751"]?.1, 43)
        XCTAssertEqual(s.covers["10:0:19"]?.0, .open)
        XCTAssertEqual(s.covers["13:0:A"]?.0, .under)
        XCTAssertNil(s.covers["13:0:A"]?.1)
        XCTAssertEqual(s.covers["13"]?.0, .indoor)
        XCTAssertEqual(s.covers["15:1:1"]?.0, .roof)
        XCTAssertEqual(s.covers.count, 5)
        XCTAssertTrue(Shelter(packed: "").covers.isEmpty)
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
        XCTAssertFalse(KanteClient(baseURL: nil).has("via"), "unknown until the engine has said")
    }
}
