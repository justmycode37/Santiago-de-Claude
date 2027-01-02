// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Where a ridden vehicle is, which vehicles are near, what a vehicle's card says, and which way the map turns.
final class LiveVehicleTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private typealias T = Town
    private func at(_ e: Double, _ n: Double) -> CLLocationCoordinate2D {
        Town.at(e, n)
    }
    private let t0 = Town.noon

    private func ride() -> JourneyRide {
        let leg = T.ride(
            "10",
            T.stop(1, "a", "Bern, Bahnhof", at(0, 0), at: t0),
            T.stop(3, "c", "Bern, Guisanplatz", at(2000, 0), at: t0 + 600),
            via: [T.stop(2, "b", "Bern, Zytglogge", at(1000, 0), at: t0 + 300)]
        )
        return Journey(Fx.journey("j", [leg])).rides[0]
    }
    private func trip(_ r: JourneyRide) -> Kante_V1_Trip {
        var t = Kante_V1_Trip()
        (t.tripID, t.serviceDate, t.line, t.headsign, t.calls) = (
            r.legs[0].tripID,
            r.legs[0].serviceDate,
            r.legs[0].line,
            "Guisanplatz",
            r.stops
        )
        t.liveInfo.state = .predicted
        return t
    }
    private let kms = [0.0, 1.0, 2.0]

    // MARK: The vehicle of a ride

    func testBetweenTwoStopsItGoesOnAtThePaceOfItsHop() throws {
        var p = Kante_V1_Position()
        (p.state, p.seq, p.nextSeq, p.frac, p.dep, p.arr, p.t) = (
            .between,
            1,
            2,
            0.25,
            UInt32(t0),
            UInt32(t0 + 300),
            UInt32(t0 + 75)
        )
        let a = try XCTUnwrap(TripVehicle.advance(p, calls: ride().stops, tNow: t0 + 150))
        XCTAssertEqual(a.frac, 0.5, accuracy: 1e-6)
        XCTAssertFalse(a.stepped)
        XCTAssertEqual(
            try XCTUnwrap(TripVehicle.advance(p, calls: ride().stops, tNow: t0 + 900)).frac,
            1,
            "never past the next stop"
        )
    }

    func testStillAtItsStopPastTheDepartureItIsMovedOn() throws {
        var p = Kante_V1_Position()
        (p.state, p.seq, p.dep) = (.at, 1, UInt32(t0))
        XCTAssertEqual(TripVehicle.advance(p, calls: ride().stops, tNow: t0 - 10)?.state, .at)
        let left = try XCTUnwrap(TripVehicle.advance(p, calls: ride().stops, tNow: t0 + 150))
        XCTAssertTrue(left.stepped && left.state == .between)
        XCTAssertEqual(left.frac, 0.5, accuracy: 1e-6)
        p.state = .ended
        XCTAssertNil(TripVehicle.advance(p, calls: ride().stops, tNow: t0))
    }

    // MARK: Near the traveller

    private func vehicle(
        _ id: String,
        _ from: CLLocationCoordinate2D,
        _ to: CLLocationCoordinate2D,
        at p: CLLocationCoordinate2D? = nil,
        heading: Float? = nil,
        extra: Bool = false
    ) -> Kante_V1_Vehicle {
        var v = Kante_V1_Vehicle()
        (v.tripID, v.serviceDate, v.from, v.to, v.extra, v.nextStop) = (
            id,
            "2026-12-08",
            Kante_V1_Coord(from),
            Kante_V1_Coord(to),
            extra,
            "Next"
        )
        if let p { v.point = Kante_V1_Coord(p) }
        if let heading { v.heading = heading }
        return v
    }
    func testTheNearestOfALineThatComesTheirWay() throws {
        let gone = vehicle("gone", at(-200, 0), at(-900, 0), at: at(-250, 0)), coming = vehicle(
            "coming",
            at(1200, 0),
            at(300, 0),
            at: at(900, 0)
        )
        let a = try XCTUnwrap(NearVehicles.nearest([gone, coming], to: at(0, 0), known: true))
        XCTAssertTrue(a.vehicle.tripID == "coming" && a.coming)
        let b = try XCTUnwrap(NearVehicles.nearest([gone, coming], to: at(0, 0), known: false))
        XCTAssertTrue(b.vehicle.tripID == "gone" && !b.coming)
        XCTAssertNil(NearVehicles.nearest([], to: at(0, 0), known: true))
    }

    // MARK: Its card

    func testWhatACardSaysOfAVehicle() {
        var v = vehicle("a", at(0, 0), at(1000, 0))
        v.liveInfo.state = .predicted
        v.basis = .forecast
        func said(_ change: (inout VehicleStatus.Known) -> Void) -> VehicleStatus.Said {
            var k = VehicleStatus.Known()
            change(&k)
            return VehicleStatus.said(k, now: t0 + 150)
        }
        XCTAssertEqual(said { $0.vehicle = v }.text, "Next stop: Next")
        XCTAssertEqual(said { $0.vehicle = v; $0.age = 60 }.text, "Live updates paused · Next stop: Next")
        XCTAssertEqual(said { $0.isNew = true }.text, "Looking for it…")
        XCTAssertEqual(said { $0.failure = .refused }.text, "No live data for this trip")
        XCTAssertEqual(said { $0.failure = .down }.text, "The live data isn’t answering")

        var t = trip(ride())
        XCTAssertEqual(
            said { $0.trip = t; $0.tripAt = t0 + 140; $0.board = 2 }.text,
            "No position for it in the live data; at Bern, Zytglogge \(Guidance.clock(t0 + 300))"
        )
        (t.position.state, t.position.seq, t.position.nextSeq, t.position.frac, t.position.basis) = (
            .between,
            1,
            2,
            0.5,
            .forecast
        )
        let here = said { $0.trip = t; $0.tripAt = t0 + 140 }
        XCTAssertEqual(here.text, "Approximate position")
        XCTAssertEqual(here.place.map { T.en($0).e } ?? -1, 500, accuracy: 2)
        XCTAssertEqual(said { $0.trip = t; $0.tripAt = t0 - 100 }.text, "Live updates paused")
        t.position.state = .ended
        XCTAssertEqual(said { $0.trip = t; $0.tripAt = t0 + 140 }.text, "This trip has ended")
        t.position.state = .beforeStart
        XCTAssertEqual(
            said { $0.trip = t; $0.tripAt = t0 + 140 }.text,
            "Not on its way yet: starts from Bern, Bahnhof at \(Guidance.clock(t0))"
        )
        t.cancelled = true
        XCTAssertEqual(said { $0.trip = t; $0.tripAt = t0 + 140 }.text, "Cancelled today")
    }

    /// Opened from a list, a train under way is not looked for at the station it started from.
    func testTheCameraWaitsAtAStationOnlyForWhatIsNotUnderWay() {
        var t = trip(ride())
        t.position.state = .between
        XCTAssertNil(VehicleStatus.stand(t, age: 40, isNew: true))
        XCTAssertEqual(VehicleStatus.stand(t, age: 40, isNew: false)?.latitude, t.calls[0].quay.pos.coordinate.latitude)
        t.cancelled = true
        XCTAssertNotNil(VehicleStatus.stand(t, age: 40, isNew: true))
        t.cancelled = false
        t.position.state = .beforeStart
        XCTAssertEqual(
            VehicleStatus.stand(t, age: 40, isNew: true)?.longitude,
            t.calls[0].quay.pos.coordinate.longitude
        )
        t.position.state = .ended
        XCTAssertEqual(
            VehicleStatus.stand(t, age: 40, isNew: true)?.longitude,
            t.calls.last?.quay.pos.coordinate.longitude
        )
        // the phone was away for longer than an answer counts: it may be anywhere by now
        for state in [Kante_V1_PositionState.between, .at, .beforeStart, .ended] {
            t.position.state = state
            XCTAssertNil(VehicleStatus.stand(t, age: VehicleStatus.pausedS, isNew: false))
        }
    }

    func testHowFullItIsWhereItCallsNext() {
        var t = trip(ride())
        XCTAssertNil(VehicleStatus.occupancy(t, from: 1))
        t.calls[0].occupancy.second = .high
        t.calls[1].occupancy.second = .low
        XCTAssertEqual(VehicleStatus.occupancy(t, from: 2)?.second, .low)
    }

}
