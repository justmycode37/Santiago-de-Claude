// LOGIC_TEST
import XCTest
@testable import Santiago

final class JourneyActionsTests: XCTestCase {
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
        let a = Fx.call(1, "Somewhere", id: "st:other:1", label: "1", dep: Fx.at(5)), b = Fx.call(2, "Elsewhere", id: "st:Parentch:1:sloid:3000", label: "2", arr: Fx.at(30))
        XCTAssertNil(TicketLink.url(for: Journey(Fx.journey("x", [Fx.ride("t", line: Fx.ic, headsign: "z", from: a, to: b)]))))
    }

    func testTheTicketIsForTheFirstStopBoardedAndTheLastLeft() throws {
        let a = Fx.call(1, "A", id: "st:Parentch:1:sloid:1000", label: "1", dep: Fx.at(5))
        let m = Fx.call(2, "M_x~y", id: "st:Parentch:1:sloid:2000", label: "2", arr: Fx.at(20)), m2 = Fx.call(1, "M_x~y", id: "st:Parentch:1:sloid:2000", label: "3", dep: Fx.at(25))
        let z = Fx.call(2, "Z", id: "st:Parentch:1:sloid:3000", label: "4", arr: Fx.at(50))
        let url = try XCTUnwrap(TicketLink.url(for: Journey(Fx.journey("c", [Fx.ride("t1", line: Fx.ic, headsign: "M", from: a, to: m), Fx.ride("t2", line: Fx.ic, headsign: "Z", from: m2, to: z)]))))
        XCTAssertTrue(url.absoluteString.contains("stops=A_I8501000%7EZ_I8503000"))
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
        XCTAssertEqual(StationModels.model(for: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "7"), in: index), "bern")
        XCTAssertNil(StationModels.model(for: Fx.call(1, "Thun", id: "st:Parentch:1:sloid:7100", label: "7"), in: index))
    }

    @MainActor func testTheSharedJourneyIsWhatTheEngineKeeps() {
        let j = journey
        let from = AppPlace(id: "a", name: "Home", subtitle: "Bern", coordinate: .init(latitude: 46.95, longitude: 7.44), kind: .address)
        let to = AppPlace(id: "st:Parentch:1:sloid:3000", name: "Zürich HB", coordinate: .init(latitude: 47.378, longitude: 8.54), kind: .stop, kanteID: "st:Parentch:1:sloid:3000")
        var options = Kante_V1_PlanOptions(); options.walkSpeed = 1.3
        let r = ShareJourney.record(for: j, from: from, to: to, arriveBy: false, options: options)
        XCTAssertEqual(r.from.title, "Home")
        XCTAssertEqual(r.from.subtitle, "Bern")
        XCTAssertFalse(r.from.hasKanteID)
        XCTAssertEqual(r.to.kanteID, "st:Parentch:1:sloid:3000")
        XCTAssertEqual(r.mode, .depart)
        XCTAssertEqual(r.at, j.dep)
        XCTAssertEqual(r.rides, "trip-j|2026-12-08|1|2")
        XCTAssertEqual(r.options.walkSpeed, 1.3)
        XCTAssertTrue(r.description_p.hasPrefix("12:02 – 13:01 · IC 8\n12:09 Bern → 13:05 Zürich HB · IC 8"), r.description_p)
        XCTAssertEqual(ShareJourney.record(for: j, from: from, to: to, arriveBy: true, options: options).at, j.arr)
        XCTAssertEqual(ShareJourney.url(id: "Ab3dE6fG9h").absoluteString, "https://kante.omniroute.app/s/Ab3dE6fG9h")
    }
}
