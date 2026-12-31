// LOGIC_TEST
import XCTest
@testable import Santiago

final class JourneyActionsTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    /// Bern → Zürich HB, leaving 12:05 Swiss time on 2026-12-08, as timetabled (running 4 min late).
    private var journey: Journey {
        Journey(Fx.direct("j", dep: 5, late: 4))
    }

    func testTheTicketLinkIsSBBsOwnFormatForTheExactConnection() throws {
        let url = try XCTUnwrap(TicketLink.url(for: journey))
        XCTAssertEqual(url.absoluteString,
                       "https://www.sbb.ch/en/offer?stops=Bern_I8507000%7EZ%C3%BCrich+HB_I8503000&day=2026-12-08&time=12_05&moment=dep&trip=0_0")
    }

    func testTheTicketIsForTheServiceAsTimetabledHoweverLateItRuns() throws {
        let late = try XCTUnwrap(TicketLink.url(for: Journey(Fx.direct("j", dep: 5, late: 30))))
        XCTAssertTrue(late.absoluteString.contains("time=12_05"))
    }

    func testTheTimeIsSwissInSummerToo() {
        // 2026-07-08 12:00 CEST = 10:00 UTC
        XCTAssertEqual(TicketLink.swissParts(1_783_504_800).day, "2026-07-08")
        XCTAssertEqual(TicketLink.swissParts(1_783_504_800).time, "12_00")
        // just before midnight in Zürich is already the next day in UTC+... : 2026-12-08 23:30 CET = 22:30 UTC
        XCTAssertEqual(TicketLink.swissParts(Fx.noon + 11 * 3600 + 1800).day, "2026-12-08")
        XCTAssertEqual(TicketLink.swissParts(Fx.noon + 12 * 3600).day, "2026-12-09")
    }

    func testThereIsNoTicketForAWalkOrAStopWithoutAnId() {
        XCTAssertNil(TicketLink.url(for: Journey(Fx.journey("w", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(10))]))))
        let a = Fx.call(
            1,
            "Somewhere",
            id: "st:other:1",
            label: "1",
            dep: Fx.at(5),
            quay: "other:1:0:1"
        ), b = Fx.call(
            2,
            "Elsewhere",
            id: "st:Parentch:1:sloid:3000",
            label: "2",
            arr: Fx.at(30)
        )
        XCTAssertNil(TicketLink.url(for: Journey(Fx.journey(
            "x",
            [Fx.ride("t", line: Fx.ic, headsign: "z", from: a, to: b)]
        ))))
    }

    func testTheTicketIsForTheFirstStopBoardedAndTheLastLeft() throws {
        let a = Fx.call(1, "A", id: "st:Parentch:1:sloid:1000", label: "1", dep: Fx.at(5))
        let m = Fx.call(2, "M_x~y", id: "st:Parentch:1:sloid:2000", label: "2", arr: Fx.at(20)), m2 = Fx.call(
            1,
            "M_x~y",
            id: "st:Parentch:1:sloid:2000",
            label: "3",
            dep: Fx.at(25)
        )
        let z = Fx.call(2, "Z", id: "st:Parentch:1:sloid:3000", label: "4", arr: Fx.at(50))
        let url = try XCTUnwrap(TicketLink.url(for: Journey(Fx.journey(
            "c",
            [
                Fx.ride("t1", line: Fx.ic, headsign: "M", from: a, to: m),
                Fx.ride("t2", line: Fx.ic, headsign: "Z", from: m2, to: z)
            ]
        ))))
        XCTAssertEqual(
            url.absoluteString,
            "https://www.sbb.ch/en?stops=A_I8501000%7EM+x+y_I8502000%7EZ_I8503000&day=2026-12-08&time=12_05&moment=dep&via=true"
        )
    }

    /// Oberdiessbach–Zug by Bern and Zürich: SBB's first connection leaves in the same minute, by Luzern, for another price.
    func testATicketWithChangesIsAskedForByTheWayOfTheJourney() throws {
        func at(_ name: String, _ id: Int, dep: Int) -> Kante_V1_StopCall {
            Fx.call(
                1,
                name,
                id: "st:Parentch:1:sloid:\(id)",
                label: "1",
                dep: Fx.at(dep)
            )
        }
        func to(_ name: String, _ id: Int, arr: Int) -> Kante_V1_StopCall {
            Fx.call(
                2,
                name,
                id: "st:Parentch:1:sloid:\(id)",
                label: "1",
                arr: Fx.at(arr)
            )
        }
        let trains = [
            Fx.ride(
                "t1",
                line: Fx.ic,
                headsign: "",
                from: at("Oberdiessbach", 8255, dep: 5),
                to: to("Konolfingen", 8202, arr: 11)
            ),
            Fx.ride(
                "t2",
                line: Fx.ic,
                headsign: "",
                from: at("Konolfingen", 8202, dep: 19),
                to: to("Bern", 7000, arr: 39)
            ),
            Fx.ride(
                "t3",
                line: Fx.ic,
                headsign: "",
                from: at("Bern", 7000, dep: 43),
                to: to("Zürich HB", 3000, arr: 100)
            )
        ]
        let url = try XCTUnwrap(TicketLink.url(for: Journey(Fx.journey("c", trains))))
        XCTAssertEqual(url.path(), "/en")
        XCTAssertTrue(
            url.absoluteString
                .contains(
                    "stops=Oberdiessbach_I8508255%7EKonolfingen_I8508202%7EBern_I8507000%7EZ%C3%BCrich+HB_I8503000&"
                ),
            url.absoluteString
        )
        XCTAssertTrue(url.absoluteString.hasSuffix("&via=true"))
    }

    /// From a tram to a train there is a choice too, but no way to name.
    func testATramBeforeTheTrainIsNoVia() throws {
        let a = Fx.call(1, "A", id: "st:Parentch:1:sloid:1000", label: "1", dep: Fx.at(5)), b = Fx.call(
            2,
            "B",
            id: "st:Parentch:1:sloid:2000",
            label: "2",
            arr: Fx.at(20)
        )
        let b2 = Fx.call(1, "B", id: "st:Parentch:1:sloid:2000", label: "3", dep: Fx.at(25)), z = Fx.call(
            2,
            "Z",
            id: "st:Parentch:1:sloid:3000",
            label: "4",
            arr: Fx.at(50)
        )
        let url = try XCTUnwrap(TicketLink.url(for: Journey(Fx.journey(
            "c",
            [
                Fx.ride("t1", line: Fx.tram9, headsign: "B", from: a, to: b),
                Fx.ride("t2", line: Fx.ic, headsign: "Z", from: b2, to: z)
            ]
        ))))
        XCTAssertEqual(
            url.absoluteString,
            "https://www.sbb.ch/en?stops=A_I8501000%7EZ_I8503000&day=2026-12-08&time=12_05&moment=dep"
        )
    }

    func testStopIDsAreSevenDigits() {
        XCTAssertEqual(TicketLink.sbbStopID("8507000"), "8507000")
        XCTAssertEqual(TicketLink.sbbStopID("08507000"), "8507000")
        XCTAssertNil(TicketLink.sbbStopID("st:Parentch:1:sloid:7000"))
        XCTAssertNil(TicketLink.sbbStopID("85070"))
        XCTAssertNil(TicketLink.sbbStopID(""))
    }

    func testFormEncodingIsURLSearchParams() {
        XCTAssertEqual(TicketLink.formEncode("a b~c*d-e.f_g"), "a+b%7Ec*d-e.f_g")
        XCTAssertEqual(TicketLink.formEncode("Zürich"), "Z%C3%BCrich")
        XCTAssertEqual(TicketLink.formEncode("14_05"), "14_05")
    }

    func testUICNumbers() {
        XCTAssertEqual(Station.uic(of: "st:Parentch:1:sloid:7000"), "8507000")
        XCTAssertEqual(Station.uic(of: "st:Parentch:1:sloid:1"), "8500001")
        XCTAssertNil(Station.uic(of: "st:other"))
        XCTAssertEqual(Station.id(uic: "8507000"), "st:Parentch:1:sloid:7000")
        XCTAssertNil(Station.id(uic: "7000"))
    }

    func testTheStationsWith3DModelsAreKnownByTheirUIC() {
        let index = ["8507000": "bern"]
        XCTAssertEqual(
            StationModels.model(for: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "7"), in: index),
            "bern"
        )
        XCTAssertNil(StationModels.model(
            for: Fx.call(1, "Thun", id: "st:Parentch:1:sloid:7100", label: "7"),
            in: index
        ))
    }
}
