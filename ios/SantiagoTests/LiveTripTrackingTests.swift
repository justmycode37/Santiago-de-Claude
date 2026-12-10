// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Following a journey: the plan laid out with live times, a GPS fix snapped onto it, off the route, a ride missed, arrival.
final class LiveTripTrackingTests: XCTestCase {
    // Bern 46.960,7.44 → Zürich 46.970,7.44 (the ride), a walk of ~220 m before it and one of ~110 m after it.
    let bern = CLLocationCoordinate2D(latitude: 46.96, longitude: 7.44)
    let zurich = CLLocationCoordinate2D(latitude: 46.97, longitude: 7.44)

    func journey(dep: Int = 10, mins: Int = 20) -> Journey {
        let a = Fx.call(1, "Bern", label: "7", dep: Fx.at(dep), pos: bern)
        let b = Fx.call(2, "Zürich HB", id: "st:Parentch:1:sloid:3000", label: "31", arr: Fx.at(dep + mins), pos: zurich)
        return Journey(Fx.journey("j", [
            Fx.walk(.access, dep: Fx.at(dep - 3), arr: Fx.at(dep - 1), metres: 220, from: .init(latitude: 46.958, longitude: 7.44), to: bern),
            Fx.ride("trip-j", line: Fx.ic, headsign: "Zürich HB", from: a, to: b),
            Fx.walk(.egress, dep: Fx.at(dep + mins), arr: Fx.at(dep + mins + 2), metres: 110, from: zurich, to: .init(latitude: 46.971, longitude: 7.44)),
        ]))
    }

    func plan(dep: Int = 10) -> TripPlan { TripPlan(journey: journey(dep: dep), destinationName: "Zürich HB") }
    func t(_ minutes: Int, _ seconds: Int = 0) -> Double { Double(Fx.at(minutes, seconds)) }
    func fix(_ c: CLLocationCoordinate2D, at now: Double, acc: Double = 10) -> LiveFix { LiveFix(coordinate: c, accuracy: acc, time: now * 1000) }
    func ll(_ lat: Double, _ lon: Double = 7.44) -> CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }

    /// One fix through the tracker, as the store does it (the position as the filter gives it is the fix itself here).
    @discardableResult
    func step(_ tr: inout TripTracker, _ p: CLLocationCoordinate2D, plan: TripPlan, now: Double, acc: Double = 10, ctx: ((inout TrackContext) -> Void)? = nil) -> TrackState? {
        var c = TrackContext(now: now)
        ctx?(&c)
        return tr.update(p, acc: acc, taken: fix(p, at: now, acc: acc), fixAt: now * 1000, plan: plan, version: 0, ctx: c)
    }

    // MARK: The plan

    func testThePlanHasAStepForEachPartWithTheRidesStopsAlongItsLine() throws {
        let p = plan()
        XCTAssertEqual(p.steps.map(\.kind), [.walk, .ride, .walk])
        XCTAssertTrue(p.steps[2].isFinal)
        let ride = p.steps[1]
        XCTAssertEqual(ride.stops.count, 2)
        XCTAssertEqual(ride.stops[0].km, 0, accuracy: 0.01)
        XCTAssertEqual(ride.stops[1].km, ride.line.lengthKm, accuracy: 0.02)
        XCTAssertEqual(p.total, p.lens.reduce(0, +), accuracy: 1e-9)
        XCTAssertEqual(p.km0[1], p.lens[0], accuracy: 1e-9)
    }

    func testAWalkToARideLastsUntilItLeavesAndTheFinalWalkStartsWhenItArrives() {
        let p = plan()
        XCTAssertEqual(p.steps[0].t1, t(10))
        XCTAssertEqual(p.steps[1].t0, t(10))
        XCTAssertEqual(p.steps[1].t1, t(30))
        XCTAssertEqual(p.steps[2].t0, t(30))
    }

    func testTheTripIsLiveFromHalfAnHourBeforeToHalfAnHourAfter() {
        let p = plan()
        XCTAssertFalse(p.isLive(now: t(-40)))
        XCTAssertTrue(p.isLive(now: t(-15)))
        XCTAssertTrue(p.isLive(now: t(60)))
        XCTAssertFalse(p.isLive(now: t(90)))
    }

    func testLiveTimesAndAPlatformChangeFromTheTripAreTakenIn() {
        let p = plan()
        var trip = Kante_V1_Trip()
        trip.calls = [
            Fx.call(1, "Bern", label: "9", dep: Fx.at(13), aimedDep: Fx.at(10), live: true, planned: "7", pos: bern),
            Fx.call(2, "Zürich HB", id: "st:Parentch:1:sloid:3000", label: "31", arr: Fx.at(33), aimedArr: Fx.at(30), live: true, pos: zurich),
        ]
        let q = p.applying(["trip-j|2026-12-08": trip])
        XCTAssertEqual(q.steps[1].t0, t(13))
        XCTAssertEqual(q.steps[1].t1, t(33))
        XCTAssertEqual(q.steps[1].stops[0].delayDepMin, 3)
        XCTAssertEqual(q.steps[1].stops[1].delayArrMin, 3)
        XCTAssertEqual(q.steps[1].stops[0].plannedPlatform, "7")
        XCTAssertTrue(q.steps[1].stops[0].live)
        XCTAssertEqual(q.steps[2].t0, t(33), "the final walk follows the ride")
        XCTAssertFalse(q.steps[1].cancelled)
        trip.cancelled = true
        XCTAssertTrue(p.applying(["trip-j|2026-12-08": trip]).steps[1].cancelled)
    }

    func testTheClockPlacesYouOnTheTrip() throws {
        let p = plan()
        XCTAssertNil(p.timeProgress(now: t(5)))
        let mid = try XCTUnwrap(p.timeProgress(now: t(20)))
        XCTAssertEqual(mid.i, 1)
        XCTAssertEqual(mid.kmIn / p.lens[1], 0.5, accuracy: 0.05)
        let wait = try XCTUnwrap(p.timeProgress(now: t(9, 30)))
        XCTAssertEqual(wait.i, 0, "waiting in the walk until the ride leaves")
        let end = try XCTUnwrap(p.timeProgress(now: t(60)))
        XCTAssertTrue(end.ended)
    }

    func testAVehicleByItsStopTimesAloneStandsThenDrivesAndStopsAtTheEnd() throws {
        let p = plan()
        let ride = p.steps[1]
        XCTAssertNil(p.timedVehicle(ride, now: t(9)))
        let at = try XCTUnwrap(p.timedVehicle(ride, now: t(10)))
        XCTAssertEqual(at.at, "Bern")
        let between = try XCTUnwrap(p.timedVehicle(ride, now: t(20)))
        XCTAssertNil(between.at)
        XCTAssertEqual(between.km, ride.stops[1].km / 2, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(p.timedVehicle(ride, now: t(30))).at, "Zürich HB")
    }

    // MARK: Snapping and following

    func testAFixOnTheWalkIsOnTheWalkAndOneAlongTheRideOnTheRide() throws {
        let p = plan()
        var tr = TripTracker()
        let a = try XCTUnwrap(step(&tr, ll(46.959), plan: p, now: t(8)))
        XCTAssertEqual(a.i, 0)
        XCTAssertLessThan(a.d, 5)
        XCTAssertFalse(a.off)
        step(&tr, bern, plan: p, now: t(9, 50))
        let r = try XCTUnwrap(step(&tr, ll(46.965), plan: p, now: t(20)))
        XCTAssertEqual(r.i, 1)
        XCTAssertEqual(r.kmIn, 0.55, accuracy: 0.1)
        XCTAssertTrue(tr.boarded(r, plan: p, now: t(20)))
    }

    func testBeforeTheTripIsLiveThereIsNothingToSay() {
        var tr = TripTracker()
        XCTAssertNil(step(&tr, ll(46.959), plan: plan(), now: t(-90)))
        XCTAssertNil(tr.track)
    }

    func testAStrayFixDoesNotMoveYouFarAlongTheTripButThreeAgreeingFixesDo() throws {
        let p = plan()
        var tr = TripTracker()
        step(&tr, ll(46.959), plan: p, now: t(8))
        // one fix at the far end of the ride in the next second
        let one = try XCTUnwrap(step(&tr, ll(46.9695), plan: p, now: t(8, 1)))
        XCTAssertLessThan(one.km, 0.6, "not taken from one fix")
        step(&tr, ll(46.9695), plan: p, now: t(8, 10))
        let three = try XCTUnwrap(step(&tr, ll(46.9695), plan: p, now: t(8, 20)))
        XCTAssertGreaterThan(three.km, 1.0, "believed once three agree")
    }

    // MARK: Off the route

    func testOffTheRouteTakesTwoFixesInARowAndOneBackOnEndsIt() throws {
        let p = plan()
        var tr = TripTracker()
        step(&tr, ll(46.959), plan: p, now: t(8))
        let one = try XCTUnwrap(step(&tr, ll(46.959, 7.4440), plan: p, now: t(8, 5)))
        XCTAssertFalse(one.off)
        XCTAssertEqual(one.offCount, 1)
        let two = try XCTUnwrap(step(&tr, ll(46.959, 7.4440), plan: p, now: t(8, 10)))
        XCTAssertTrue(two.off)
        XCTAssertGreaterThan(two.d, 200)
        let back = try XCTUnwrap(step(&tr, ll(46.959), plan: p, now: t(8, 15)))
        XCTAssertFalse(back.off)
    }

    func testOneFixOffTheRouteBetweenFixesOnItIsForgotten() throws {
        let p = plan()
        var tr = TripTracker()
        step(&tr, ll(46.959), plan: p, now: t(8))
        step(&tr, ll(46.959, 7.4440), plan: p, now: t(8, 5))
        let back = try XCTUnwrap(step(&tr, ll(46.9595), plan: p, now: t(8, 10)))
        XCTAssertEqual(back.offCount, 0)
        XCTAssertFalse(back.off)
    }

    func testPoorGPSNeedsThreeFixesAndTimeBeforeItSaysOffTheRoute() throws {
        let p = plan()
        var tr = TripTracker()
        step(&tr, ll(46.959), plan: p, now: t(8), acc: 80)
        let a = try XCTUnwrap(step(&tr, ll(46.959, 7.4440), plan: p, now: t(8, 2), acc: 80))
        let b = try XCTUnwrap(step(&tr, ll(46.959, 7.4440), plan: p, now: t(8, 4), acc: 80))
        let c = try XCTUnwrap(step(&tr, ll(46.959, 7.4440), plan: p, now: t(8, 6), acc: 80))
        XCTAssertFalse(a.off || b.off || c.off, "three fixes but not eight seconds")
        let d = try XCTUnwrap(step(&tr, ll(46.959, 7.4440), plan: p, now: t(8, 12), acc: 80))
        XCTAssertTrue(d.off)
    }

    func testAnotherPlaceThanTheTripStartsIsNotOffTheRouteBeforeYouAreOnIt() {
        let p = plan()
        var tr = TripTracker()
        let far = ll(46.9, 7.5)
        XCTAssertNil(step(&tr, far, plan: p, now: t(8)) { $0.startsElsewhere = true })
        XCTAssertNotNil(step(&tr, ll(46.959), plan: p, now: t(8, 10)) { $0.startsElsewhere = true })
    }

    func testTheRerouteHoldsBackOffTheRoute() throws {
        let p = plan()
        var tr = TripTracker()
        step(&tr, ll(46.959), plan: p, now: t(8))
        step(&tr, ll(46.959, 7.4440), plan: p, now: t(8, 5)) { $0.reroute = { _, _, _, _ in true } }
        let held = try XCTUnwrap(step(&tr, ll(46.959, 7.4440), plan: p, now: t(8, 10)) { $0.reroute = { _, _, _, _ in true } })
        XCTAssertFalse(held.off)
    }

    // MARK: A ride missed

    func testARideThatHasLeftWithoutYouIsMissedOnceMeasuredGone() throws {
        let p = plan()
        var tr = TripTracker()
        step(&tr, ll(46.9585), plan: p, now: t(8))
        // still 170 m from the stop; the ride was measured leaving 2 minutes ago
        let s = try XCTUnwrap(step(&tr, ll(46.9585), plan: p, now: t(12)) { $0.rideGone = { $0 == 1 } })
        XCTAssertEqual(s.missed, 1)
    }

    func testARideNotMeasuredGoneIsNotMissedAtOnceButAfterTheTimetableGraceWhenYouAreNotAtItsStop() throws {
        let p = plan()
        var tr = TripTracker()
        step(&tr, ll(46.9585), plan: p, now: t(8))
        let soon = try XCTUnwrap(step(&tr, ll(46.9585), plan: p, now: t(12)))
        XCTAssertNil(soon.missed)
        let late = try XCTUnwrap(step(&tr, ll(46.9585), plan: p, now: t(19)))
        XCTAssertEqual(late.missed, 1)
        // a forecast shortens that grace to three minutes
        var tr2 = TripTracker()
        step(&tr2, ll(46.9585), plan: p, now: t(8))
        let forecast = try XCTUnwrap(step(&tr2, ll(46.9585), plan: p, now: t(14)) { $0.hasForecast = { $0 == 1 } })
        XCTAssertEqual(forecast.missed, 1)
    }

    func testWaitingAtTheStopIsNeverMissedUntilItIsMeasuredGone() throws {
        let p = plan()
        var tr = TripTracker()
        step(&tr, bern, plan: p, now: t(9))
        let waiting = try XCTUnwrap(step(&tr, bern, plan: p, now: t(25)))
        XCTAssertNil(waiting.missed)
    }

    // MARK: Arriving

    func testArrivingAtTheDestinationStaysArrived() throws {
        let p = plan()
        var tr = TripTracker()
        let end = ll(46.971)
        step(&tr, zurich, plan: p, now: t(31))
        let a = try XCTUnwrap(step(&tr, end, plan: p, now: t(32)))
        XCTAssertTrue(a.arrived)
        XCTAssertNil(a.missed)
        // GPS straying afterwards does not undo it
        let later = try XCTUnwrap(step(&tr, ll(46.9715, 7.4420), plan: p, now: t(34)))
        XCTAssertTrue(later.arrived)
        XCTAssertTrue(tr.arrivedForGood)
    }

    func testBeingAtTheDestinationBeforeTheRideHasBeenRiddenIsNotArriving() throws {
        let p = plan()
        var tr = TripTracker()
        // standing at the far end of the line at noon, 10 min before it leaves: not arrived
        let s = step(&tr, zurich, plan: p, now: t(2))
        XCTAssertNotEqual(s?.arrived, true)
    }

    func testRidingPlaceFollowsTheVehicleWhenGPSIsLostOnBoard() throws {
        let p = plan()
        var tr = TripTracker()
        step(&tr, bern, plan: p, now: t(9, 50))
        let r = try XCTUnwrap(step(&tr, ll(46.964), plan: p, now: t(14)))
        XCTAssertTrue(tr.boarded(r, plan: p, now: t(14)))
        var c = TrackContext(now: t(20))
        c.fixAgeMs = 40_000
        c.vehicleKm = { _ in 0.8 }
        let place = tr.ridingPlace(r, plan: p, ctx: c)
        XCTAssertEqual(place.kmIn, 0.8, accuracy: 1e-9)
        c.fixAgeMs = 5000
        XCTAssertEqual(tr.ridingPlace(r, plan: p, ctx: c).kmIn, r.kmIn, accuracy: 1e-9)
    }

    func testTheWeightOfMetresOffTheLineFallsWithCoarserGPS() {
        XCTAssertEqual(TripTracker.offWeight(10), 1)
        XCTAssertEqual(TripTracker.offWeight(60), 0.5, accuracy: 1e-9)
        XCTAssertEqual(TripTracker.offWeight(500), 0.3, accuracy: 1e-9)
    }
}
