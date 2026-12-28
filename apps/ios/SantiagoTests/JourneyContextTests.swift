// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// The AR context built from a planned journey, and the Kante board mapping.
final class JourneyContextTests: XCTestCase {
    private func call(
        _ name: String,
        _ station: String,
        _ lat: Double,
        _ lon: Double,
        label: String = "",
        dep: UInt32? = nil,
        arr: UInt32? = nil
    ) -> Kante_V1_StopCall {
        var c = Kante_V1_StopCall()
        c.quay.stationName = name
        c.quay.stationID = station
        c.quay.id = station + ":q"
        c.quay.label = label
        c.quay.pos = Kante_V1_Coord(CLLocationCoordinate2D(latitude: lat, longitude: lon))
        if let dep { c.dep = dep }
        if let arr { c.arr = arr }
        return c
    }

    private func journey() -> Kante_V1_Journey {
        var walk = Kante_V1_Walk()
        walk.to.name = "Bern, Zytglogge"
        var ride1 = Kante_V1_RideLeg()
        ride1.line.name = "9"
        ride1.line.mode = .tram
        ride1.headsign = "Wabern, Tram-Endstation"
        ride1.tripID = "T9"
        ride1.serviceDate = "2026-12-08"
        ride1.from = call("Bern, Zytglogge", "st:1", 46.9478, 7.4475, label: "B", dep: 1_000)
        ride1.to = call("Bern, Kirchenfeld", "st:2", 46.9420, 7.4480, arr: 1_300)
        ride1.intermediate = [call("Bern, Helvetiaplatz", "st:3", 46.944, 7.448)]
        var ride2 = Kante_V1_RideLeg() // the same vehicle goes on as another trip
        ride2.line.name = "9"
        ride2.stayOnBoard = true
        ride2.from = call("Bern, Kirchenfeld", "st:2", 46.9420, 7.4480, dep: 1_310)
        ride2.to = call("Wabern, Gurtenbahn", "st:4", 46.9310, 7.4520, arr: 1_600)
        var last = Kante_V1_Walk()
        last.to.name = "Gurten Park"
        last.to.pos = Kante_V1_Coord(CLLocationCoordinate2D(latitude: 46.93, longitude: 7.45))
        var j = Kante_V1_Journey()
        j.legs = [
            Kante_V1_Leg.with { $0.walk = walk },
            Kante_V1_Leg.with { $0.ride = ride1 },
            Kante_V1_Leg.with { $0.ride = ride2 },
            Kante_V1_Leg.with { $0.walk = last }
        ]
        return j
    }

    func testRidesFromAJourney() {
        let c = ARGuidanceContext(journey: journey(), now: Date(kante: 500))
        XCTAssertEqual(c.rides.count, 1, "staying on board continues the ride")
        let r = c.rides[0]
        XCTAssertEqual(r.line, "9")
        XCTAssertEqual(r.mode, "tram")
        XCTAssertEqual(r.boardingPointName, "Bay B")
        XCTAssertEqual(r.boardingStopID, "st:1")
        XCTAssertEqual(r.alightStopName, "Wabern, Gurtenbahn")
        XCTAssertEqual(r.stopsBetween, ["Bern, Helvetiaplatz", "Bern, Kirchenfeld"])
        XCTAssertEqual(r.departure, Date(kante: 1_000))
        XCTAssertEqual(r.arrival, Date(kante: 1_600))
        XCTAssertEqual(c.destinationName, "Gurten Park")
        XCTAssertEqual(c.destinationLatitude!, 46.93, accuracy: 1e-6)
    }

    func testEndedRidesAreLeftOut() {
        XCTAssertTrue(ARGuidanceContext(journey: journey(), now: Date(kante: 2_000)).rides.isEmpty)
    }

    func testDueBecomesABoard() {
        var due = Kante_V1_DueResponse()
        due.complete = true
        var d = Kante_V1_Due()
        d.tripID = "T9"
        d.line.name = "9"
        d.headsign = "Wabern"
        d.state = .atStop
        d.etaS = 12
        d.dep = 1_000
        d.pickup = true
        d.servesTo = true
        d.delayS = 30
        var blank = Kante_V1_Due() // no line: nothing to compare a display with
        blank.headsign = "Nowhere"
        due.due = [d, blank]
        let b = VehicleBoard(due: due, at: 5)
        XCTAssertTrue(b.complete)
        XCTAssertEqual(b.entries.count, 1)
        let e = b.entries[0]
        XCTAssertEqual(e.state, .atStop)
        XCTAssertEqual(e.dep, 1_000)
        XCTAssertEqual(e.servesTo, true)
        XCTAssertTrue(e.live)
        var setsDown = d
        setsDown.clearDep()
        setsDown.clearServesTo()
        let e2 = BoardEntry(due: setsDown)
        XCTAssertNil(e2.dep, "only sets down here")
        XCTAssertNil(e2.servesTo, "not told")
    }
}
