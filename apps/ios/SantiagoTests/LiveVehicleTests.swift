// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Where a ridden vehicle is, which vehicles are near, what a vehicle's card says, and which way the map turns.
final class LiveVehicleTests: XCTestCase {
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
        let place = try XCTUnwrap(TripVehicle.rideKm(a, ride: ride(), leg: 0, kms: kms))
        XCTAssertEqual(place.km, 0.5, accuracy: 0.02)
        XCTAssertEqual([place.from, place.to], ["Bern, Bahnhof", "Bern, Zytglogge"])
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

    func testWithoutAPositionItsStopTimesPlaceIt() throws {
        let r = ride(), a = try XCTUnwrap(TripVehicle.place(r, kms: kms, now: t0 + 150))
        XCTAssertNil(a.position)
        XCTAssertEqual(a.place.km, 0.5, accuracy: 0.01)
        XCTAssertNil(TripVehicle.place(r, kms: kms, now: t0 - 5))
        XCTAssertNil(TripVehicle.place(r, kms: kms, now: t0 + 700))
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
    private func ids(_ p: NearVehicles.Picks) -> [String] {
        p.vehicles.map(\.tripID)
    }

    func testOnlyVehiclesOnWhoseWayTheyAreAndThatGoTheirWay() {
        let all = [
            vehicle("east", at(-500, 20), at(500, 20)),
            vehicle("west", at(500, 10), at(-500, 10)),
            vehicle("far", at(-500, 700), at(500, 700)),
            vehicle("extra", at(-500, 0), at(500, 0), extra: true)
        ]
        XCTAssertEqual(ids(NearVehicles.pick(all, near: at(0, 0), heading: 90)), ["east"])
        XCTAssertEqual(
            ids(NearVehicles.pick(all, near: at(0, 0), heading: nil)),
            ["west", "east"],
            "the nearer way first"
        )
        XCTAssertEqual(
            ids(NearVehicles.pick(all, near: at(0, 0), heading: 90, onboard: true)),
            ["east", "west", "far"],
            "wider, those going elsewhere later"
        )
        XCTAssertEqual(
            ids(NearVehicles.pick(all, near: at(0, 0), heading: nil, onboard: true, toward: at(-3000, 0))).first,
            "west",
            "by where they are going"
        )
        let crowd = (0 ..< 8).map { vehicle("v\($0)", at(-500, Double($0)), at(500, Double($0))) }
        XCTAssertTrue(NearVehicles.pick(crowd, near: at(0, 0), heading: 90).crowded)
        XCTAssertEqual(ids(NearVehicles.pick(crowd, near: at(0, 0), heading: 90)).count, 6)
        XCTAssertEqual(
            [NearVehicles.half(speed: 0), NearVehicles.half(speed: 10), NearVehicles.half(speed: 60)],
            [900, 1200, 3000]
        )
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

    // MARK: The map following

    func testOnARideTheFixesDecideOnFootTheCompassDrawnTowardsThem() throws {
        let k = LiveCourse(degrees: 90, spread: 10, at: 0)
        XCTAssertEqual(FollowCam.heading(onRide: true, course: k, compass: .init(deg: 0, spread: 5))?.deg, 90)
        XCTAssertNil(FollowCam.heading(onRide: true, course: nil, compass: .init(deg: 0, spread: 5)))
        XCTAssertEqual(
            try XCTUnwrap(FollowCam.heading(onRide: false, course: k, compass: .init(deg: 70, spread: 10))).deg,
            80,
            accuracy: 0.01
        )
        XCTAssertEqual(
            FollowCam.heading(onRide: false, course: k, compass: .init(deg: 200, spread: 10))?.deg,
            200,
            "looking elsewhere than they go"
        )
        XCTAssertEqual(FollowCam.heading(onRide: false, course: k, compass: nil)?.deg, 90)
    }

    func testTheMapTurnsOnceTheDirectionHasClearlyChanged() throws {
        let t = try XCTUnwrap(FollowCam.target(onRide: false, lineBearing: 10, heading: .init(deg: 90, spread: 30)))
        XCTAssertTrue(t.deg == 90 && t.deadband == 10)
        XCTAssertEqual(FollowCam.target(onRide: true, lineBearing: 10, heading: .init(deg: 90, spread: 30))?.deg, 10)
        XCTAssertNil(FollowCam.target(onRide: false, lineBearing: nil, heading: nil))
        XCTAssertFalse(FollowCam.shouldTurn(current: 358, target: 2, deadband: 5))
        XCTAssertTrue(FollowCam.shouldTurn(current: 350, target: 2, deadband: 5))
        XCTAssertEqual(
            try XCTUnwrap(FollowCam.lineBearing(LiveLine([at(0, 0), at(0, 500)]), atKm: 0.3)),
            0,
            accuracy: 1
        )
        XCTAssertNil(FollowCam.lineBearing(LiveLine([at(0, 0)]), atKm: 0))
    }

    func testHowCloseTheCameraIs() {
        XCTAssertEqual(FollowCam.zoom(onRide: false, width: 400), 17.6)
        XCTAssertEqual(FollowCam.zoom(onRide: true, spanM: 5000, stops: 3, width: 400), 14)
        XCTAssertEqual(FollowCam.zoom(onRide: true, spanM: 400, stops: 5, width: 400), 14)
        XCTAssertEqual(FollowCam.zoom(onRide: true, spanM: 400, stops: 3, width: 400), 15, accuracy: 1e-9)
        XCTAssertEqual(FollowCam.zoom(onRide: true, spanM: 1600, stops: 2, width: 400), 13.45, accuracy: 1e-9)
    }

    func testTheNextBendIsSeenFromWhereTheyAre() throws {
        let line = LiveLine([at(0, 0), at(0, 150), at(200, 150)])
        XCTAssertEqual(try XCTUnwrap(FollowCam.bend(line, fromKm: 0)), 150, accuracy: 15)
        XCTAssertNil(FollowCam.bend(LiveLine([at(0, 0), at(0, 900)]), fromKm: 0), "straight on")
        XCTAssertEqual(FollowCam.walkZoom(bend: nil, seen: 120), 17.6)
        XCTAssertEqual(FollowCam.walkZoom(bend: 100, seen: 120), 17.6, "seen already")
        XCTAssertEqual(FollowCam.walkZoom(bend: 170, seen: 120), 17.6 - log2(170 / 120), accuracy: 1e-9)
        XCTAssertEqual(FollowCam.walkZoom(bend: 390, seen: 120), 17.6, "too far to be near them as well")
        let flat = FollowCam.ahead(below: 100, above: 200, height: 800, zoom: 17, latitude: 47, pitch: 0)
        XCTAssertEqual(flat, 300 * MapZoom.metresPerPoint(zoom: 17, latitude: 47), accuracy: 0.5)
        XCTAssertGreaterThan(
            FollowCam.ahead(below: 100, above: 200, height: 800, zoom: 17, latitude: 47, pitch: 45),
            flat * 1.3,
            "tilted, more ground"
        )
    }

    func testADisturbedCompassLeavesItToTheWay() {
        XCTAssertTrue(FollowCam.trusts(spread: 25, before: false))
        XCTAssertFalse(FollowCam.trusts(spread: 60, before: true))
        XCTAssertTrue(
            FollowCam.trusts(spread: 45, before: true) && !FollowCam.trusts(spread: 45, before: false),
            "not to and fro"
        )
    }

    func testTheCameraStaysForAFixThatOnlyJitters() {
        func aim(_ e: Double, zoom: Double = 17.6, bearing: Double = 0) -> FollowCam.Aim {
            .init(
                center: at(e, 0),
                zoom: zoom,
                bearing: bearing,
                pitch: 45
            )
        }
        XCTAssertTrue(FollowCam.shouldMove(from: nil, to: aim(0)))
        XCTAssertFalse(FollowCam.shouldMove(from: aim(0), to: aim(0.8)), "under four points")
        XCTAssertTrue(FollowCam.shouldMove(from: aim(0), to: aim(3)))
        XCTAssertFalse(FollowCam.shouldMove(from: aim(0, zoom: 14), to: aim(6, zoom: 14)))
        XCTAssertTrue(FollowCam.shouldMove(from: aim(0), to: aim(0, bearing: 20)) && FollowCam.shouldMove(
            from: aim(0),
            to: aim(0, zoom: 14)
        ))
    }

    func testTheyAreShownLowOnTheMapWithTheWayAheadAbove() {
        let flat = FollowCam.center(for: at(0, 0), below: 100, height: 800, zoom: 17, bearing: 90, pitch: 0),
            m = MapZoom.metresPerPoint(
                zoom: 17,
                latitude: T.origin.latitude
            )
        XCTAssertEqual(T.en(flat).e, 100 * m, accuracy: 0.5)
        XCTAssertEqual(T.en(flat).n, 0, accuracy: 0.5)
        XCTAssertGreaterThan(
            T.en(FollowCam.center(for: at(0, 0), below: 100, height: 800, zoom: 17, bearing: 90, pitch: 45)).e,
            120 * m,
            "tilted, more ground"
        )
    }

    func testTheCourseOfTheFixesIsKeptUntilTheyStand() throws {
        var c = CourseTracker()
        func fix(_ n: Double, _ s: Double, speed: Double? = nil) -> LiveFix {
            LiveFix(
                coordinate: at(0, n),
                accuracy: 10,
                time: s * 1000,
                speed: speed
            )
        }
        c.note(fix(0, 0))
        XCTAssertNil(c.course)
        c.note(fix(30, 3))
        XCTAssertEqual(try XCTUnwrap(c.course).degrees, 0, accuracy: 1)
        XCTAssertNotNil(c.fresh(now: 10_000))
        XCTAssertNil(c.fresh(now: 60_000))
        XCTAssertNil(c.walkCourse(fixAt: 60_000))
        c.note(fix(20, 5, speed: 0.1))
        XCTAssertNil(c.course)
    }
}
