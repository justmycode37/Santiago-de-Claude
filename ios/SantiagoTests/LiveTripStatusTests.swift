// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// What the tracking says, a walk asked again from where you are, where the ridden vehicle is, and which way the map turns.
final class LiveTripStatusTests: XCTestCase {
    let bern = CLLocationCoordinate2D(latitude: 46.96, longitude: 7.44)
    let zurich = CLLocationCoordinate2D(latitude: 46.97, longitude: 7.44)

    func journey() -> Journey {
        let a = Fx.call(1, "Bern", label: "7", dep: Fx.at(10), pos: bern)
        let b = Fx.call(2, "Zürich HB", id: "st:Parentch:1:sloid:3000", label: "31", arr: Fx.at(30), pos: zurich)
        return Journey(Fx.journey("j", [
            Fx.walk(.access, dep: Fx.at(7), arr: Fx.at(9), metres: 220, from: .init(latitude: 46.958, longitude: 7.44), to: bern),
            Fx.ride("trip-j", line: Fx.ic, headsign: "Zürich HB", from: a, to: b),
            Fx.walk(.egress, dep: Fx.at(30), arr: Fx.at(32), metres: 110, from: zurich, to: .init(latitude: 46.971, longitude: 7.44)),
        ]))
    }

    func plan() -> TripPlan { TripPlan(journey: journey(), destinationName: "Zürich HB") }
    func t(_ minutes: Int, _ seconds: Int = 0) -> Double { Double(Fx.at(minutes, seconds)) }
    func snap(i: Int, kmIn: Double, d: Double = 3, in p: TripPlan) -> TripSnap { TripSnap(cost: d, d: d, i: i, kmIn: kmIn, km: p.km0[i] + kmIn) }
    func track(_ s: TripSnap, off: Bool = false, missed: Int? = nil, arrived: Bool = false) -> TrackState {
        var x = TrackState(snap: s, version: 0)
        x.off = off
        x.missed = missed
        x.arrived = arrived
        x.onRoute = true
        return x
    }
    func status(_ p: TripPlan, _ tr: TrackState?, now: Double, gone: Set<Int> = [], cancelled: Set<Int> = []) -> TripStatus? {
        TripStatusBuilder.status(plan: p, track: tr, now: now, rideGone: { gone.contains($0) }, cancelled: { cancelled.contains($0) }, walkKmh: 4.8)
    }

    // MARK: Words

    func testDistancesAreRoundedAndNeverUnderTenMetres() {
        XCTAssertEqual(TripStatusBuilder.distance(3), "10 m")
        XCTAssertEqual(TripStatusBuilder.distance(84), "80 m")
        XCTAssertEqual(TripStatusBuilder.distance(1234), "1.2 km")
    }

    func testAPlatformIsItsNumber() {
        XCTAssertEqual(TripStatusBuilder.platformNumber("7A-D"), "7")
        XCTAssertEqual(TripStatusBuilder.platformNumber("H"), "H")
    }

    func testWhenARideLeavesOrLeft() {
        XCTAssertEqual(TripStatusBuilder.leaves(1240, now: 1000), "in 4 min")
        XCTAssertEqual(TripStatusBuilder.leaves(1000, now: 1000), "leaving now")
        XCTAssertEqual(TripStatusBuilder.leaves(880, now: 1000, measuredGone: true), "left 2 min ago")
        XCTAssertTrue(TripStatusBuilder.leaves(880, now: 1000, measuredGone: false).contains("no departure reported yet"))
    }

    // MARK: Status

    func testWithoutGPSTheTimetableSaysWhenTheNextRideLeaves() throws {
        let s = try XCTUnwrap(status(plan(), nil, now: t(5)))
        XCTAssertEqual(s.kind, .estimated)
        XCTAssertEqual(s.rideStep, 1)
        XCTAssertTrue(s.text.contains("Platform 7") && s.text.contains("in 5 min"), s.text)
        XCTAssertNil(status(plan(), nil, now: t(-120)), "nothing to say far ahead")
    }

    func testOnAWalkToARideItSaysTheWayToThePlatformAndWhetherToHurry() throws {
        let p = plan()
        let s = try XCTUnwrap(status(p, track(snap(i: 0, kmIn: 0.111, in: p)), now: t(8)))
        XCTAssertEqual(s.kind, .gps)
        XCTAssertEqual(s.lead, "110 m to Platform 7 · ")
        XCTAssertEqual(s.rideStep, 1)
        XCTAssertEqual(s.hurry?.level, .tight)
    }

    func testAtTheStopItSaysWhenItLeaves() throws {
        let p = plan()
        let s = try XCTUnwrap(status(p, track(snap(i: 1, kmIn: 0, in: p)), now: t(8)))
        XCTAssertEqual(s.lead, "At Platform 7 · ")
        XCTAssertTrue(s.text.contains("in 2 min"), s.text)
    }

    func testOnTheRideTheNextStopIsTheOneToGetOffAt() throws {
        let p = plan()
        let s = try XCTUnwrap(status(p, track(snap(i: 1, kmIn: 0.4, in: p)), now: t(15)))
        XCTAssertEqual(s.kind, .gps)
        XCTAssertTrue(s.alight)
        XCTAssertEqual(s.text, " Next stop: Zürich HB · get off")
    }

    func testOffTheRouteSaysHowFarAndOffersReplan() throws {
        let p = plan()
        let s = try XCTUnwrap(status(p, track(snap(i: 0, kmIn: 0.1, d: 84, in: p), off: true), now: t(8)))
        XCTAssertEqual(s.kind, .off)
        XCTAssertEqual(s.text, "Off the route · 80 m away")
        XCTAssertTrue(s.replan)
    }

    func testAMissedRideSaysWhetherItWasMeasuredLeaving() throws {
        let p = plan()
        let tr = track(snap(i: 0, kmIn: 0.1, in: p), missed: 1)
        let gone = try XCTUnwrap(status(p, tr, now: t(14), gone: [1]))
        XCTAssertEqual(gone.lead, "Missed ")
        XCTAssertTrue(gone.text.hasPrefix("? It left at"), gone.text)
        let due = try XCTUnwrap(status(p, tr, now: t(14)))
        XCTAssertTrue(due.text.hasPrefix("? It was due at"), due.text)
    }

    func testACancelledRideAheadIsSaid() throws {
        let p = plan()
        let s = try XCTUnwrap(status(p, nil, now: t(5), cancelled: [1]))
        XCTAssertEqual(s.rideStep, 1)
        XCTAssertEqual(s.text, " is cancelled")
        XCTAssertTrue(s.replan)
    }

    func testArrivalIsSaid() throws {
        let p = plan()
        let s = try XCTUnwrap(status(p, track(snap(i: 2, kmIn: 0.1, in: p), arrived: true), now: t(33)))
        XCTAssertEqual(s.text, "You have arrived")
    }

    func testAPlatformChangeIsShownAsPlannedAndNow() throws {
        var trip = Kante_V1_Trip()
        trip.calls = [Fx.call(1, "Bern", label: "9", dep: Fx.at(10), live: true, planned: "7", pos: bern),
                      Fx.call(2, "Zürich HB", id: "st:Parentch:1:sloid:3000", label: "31", arr: Fx.at(30), live: true, pos: zurich)]
        let p = plan().applying(["trip-j|2026-12-08": trip])
        let change = try XCTUnwrap(TripStatusBuilder.platformChange(p.steps[1]))
        XCTAssertEqual(change.planned, "7")
        XCTAssertEqual(change.now, "9")
        XCTAssertEqual(try XCTUnwrap(status(p, nil, now: t(5))).platformChange?.now, "9")
    }

    func testAChangeLiveTimesMakeImpossibleIsTold() throws {
        let a = Fx.call(1, "A", dep: Fx.at(10))
        let b = Fx.call(2, "B", id: "st:b", arr: Fx.at(20), live: true)
        let b2 = Fx.call(1, "B2", id: "st:b2", dep: Fx.at(22), live: true)
        let c = Fx.call(2, "C", id: "st:c", arr: Fx.at(40))
        let p = TripPlan(journey: Journey(Fx.journey("c", [
            Fx.ride("t1", line: Fx.ic, headsign: "B", from: a, to: b),
            Fx.walk(.transfer, dep: Fx.at(20), arr: Fx.at(25), metres: 300),
            Fx.ride("t2", line: Fx.s3, headsign: "C", from: b2, to: c),
        ])), destinationName: "C")
        XCTAssertEqual(TripStatusBuilder.brokenChange(p, from: 0, now: t(15), extraChangeS: 0)?.index, 1)
        let s = try XCTUnwrap(status(p, nil, now: t(15)))
        XCTAssertEqual(s.kind, .off)
        XCTAssertTrue(s.lead.hasPrefix("Not enough time to change at B2"), s.lead)
    }

    // MARK: Alerts

    func testGetOffIsToldWhenTheStatusLineSaysItAndNotAStopEarly() throws {
        // three stops: Bern, a stop halfway (46.965), Zürich: the next stop is the one to get off at only after the middle one
        let a = Fx.call(1, "Bern", label: "7", dep: Fx.at(10), pos: bern)
        let m = Fx.call(2, "Mitte", id: "st:m", arr: Fx.at(20), dep: Fx.at(20), pos: CLLocationCoordinate2D(latitude: 46.965, longitude: 7.44))
        let z = Fx.call(3, "Zürich HB", id: "st:Parentch:1:sloid:3000", label: "31", arr: Fx.at(30), pos: zurich)
        let p = TripPlan(journey: Journey(Fx.journey("j3", [Fx.ride("trip-j3", line: Fx.ic, headsign: "Zürich HB", from: a, to: z, via: [m])])), destinationName: "Zürich HB")
        let early = track(snap(i: 0, kmIn: 0.3, in: p))
        let s1 = status(p, early, now: t(15))
        XCTAssertNil(TrackAlert.next(track: early, status: s1, plan: p), "two stops to go: \(String(describing: s1?.text))")
        let late = track(snap(i: 0, kmIn: 0.8, in: p))
        let alert = try XCTUnwrap(TrackAlert.next(track: late, status: status(p, late, now: t(26)), plan: p))
        XCTAssertEqual(alert.key, "alight0")
        XCTAssertEqual(alert.title, "Get off at Zürich HB")
        XCTAssertEqual(alert.kind, .success)
    }

    func testOffMissedAndArrivedAreTold() throws {
        let p = plan()
        let off = track(snap(i: 0, kmIn: 0.1, d: 84, in: p), off: true)
        XCTAssertEqual(TrackAlert.next(track: off, status: status(p, off, now: t(8)), plan: p)?.title, "Off the route")
        let missed = track(snap(i: 0, kmIn: 0.1, in: p), missed: 1)
        XCTAssertEqual(try XCTUnwrap(TrackAlert.next(track: missed, status: nil, plan: p)).key, "missed1")
        let done = track(snap(i: 2, kmIn: 0.1, in: p), arrived: true)
        XCTAssertEqual(try XCTUnwrap(TrackAlert.next(track: done, status: nil, plan: p)).title, "You have arrived")
        XCTAssertNil(TrackAlert.next(track: track(snap(i: 0, kmIn: 0.1, in: p)), status: nil, plan: p))
    }

    // MARK: The vehicle you ride

    func calls() -> [Kante_V1_StopCall] {
        [Fx.call(1, "Bern", dep: Fx.at(10), live: true, pos: bern), Fx.call(2, "Zürich HB", id: "st:Parentch:1:sloid:3000", arr: Fx.at(30), live: true, pos: zurich)]
    }

    func testAVehicleBetweenStopsGoesOnAtThePaceOfItsHop() throws {
        var pos = Kante_V1_Position()
        pos.state = .between
        pos.seq = 1
        pos.nextSeq = 2
        pos.frac = 0.25
        pos.dep = Fx.at(10)
        pos.arr = Fx.at(30)
        pos.t = Fx.at(15)
        let a = try XCTUnwrap(TripVehicle.advance(pos, calls: calls(), tNow: t(20)))
        XCTAssertEqual(a.frac, 0.5, accuracy: 1e-6)
        XCTAssertFalse(a.stepped)
        let end = try XCTUnwrap(TripVehicle.advance(pos, calls: calls(), tNow: t(60)))
        XCTAssertEqual(end.frac, 1, accuracy: 1e-9, "never past the next stop")
    }

    func testAVehicleStillAtAStopPastItsDepartureIsMovedOnAndMarkedStepped() throws {
        var pos = Kante_V1_Position()
        pos.state = .at
        pos.seq = 1
        pos.dep = Fx.at(10)
        let waiting = try XCTUnwrap(TripVehicle.advance(pos, calls: calls(), tNow: t(9)))
        XCTAssertEqual(waiting.state, .at)
        let left = try XCTUnwrap(TripVehicle.advance(pos, calls: calls(), tNow: t(20)))
        XCTAssertEqual(left.state, .between)
        XCTAssertTrue(left.stepped)
        XCTAssertEqual(left.frac, 0.5, accuracy: 1e-6)
        pos.state = .ended
        XCTAssertNil(TripVehicle.advance(pos, calls: calls(), tNow: t(20)))
    }

    func testTheVehicleIsLaidOntoTheRidesLineByItsStops() throws {
        let p = plan()
        let ride = p.steps[1]
        var pos = Kante_V1_Position()
        pos.state = .between
        pos.seq = 1
        pos.nextSeq = 2
        pos.frac = 0.5
        pos.dep = Fx.at(10)
        pos.arr = Fx.at(30)
        let a = try XCTUnwrap(TripVehicle.advance(pos, calls: calls(), tNow: t(20)))
        let place = try XCTUnwrap(TripVehicle.rideKm(a, step: ride, trip: "trip-j|2026-12-08"))
        XCTAssertEqual(place.km, ride.line.lengthKm * 0.5, accuracy: 0.03)
        XCTAssertEqual(place.from, "Bern")
        XCTAssertEqual(place.to, "Zürich HB")
        XCTAssertNil(TripVehicle.rideKm(a, step: ride, trip: "another|2026-12-08"))
    }

    func testWithoutTheEnginesPositionTheLiveStopTimesPlaceIt() throws {
        let p = plan()
        let r = try XCTUnwrap(TripVehicle.place(p.steps[1], plan: p, trips: [:], now: t(20), engineNow: t(20)))
        XCTAssertNil(r.position)
        XCTAssertEqual(r.place.km, p.steps[1].line.lengthKm * 0.5, accuracy: 0.03)
    }

    func testAnAnswerIsFreshForAboutAMinuteAndAHalf() {
        let f = FetchedTrip(trip: Kante_V1_Trip(), at: 1000)
        XCTAssertNil(TripVehicle.fresh(f, now: 1000), "no live data in it")
        XCTAssertNotNil(TripVehicle.fresh(f, now: 1050, anyState: true))
        XCTAssertNil(TripVehicle.fresh(f, now: 1101, anyState: true))
    }

    func testARideIsGoneWhenTheVehicleWasMeasuredAtALaterStop() {
        let p = plan()
        var trip = Kante_V1_Trip()
        let f = { FetchedTrip(trip: trip, at: 1000) }
        let key = p.steps[1].trips[0]
        XCTAssertFalse(TripVehicle.gone(p.steps[1], trips: [key: f()], now: 1010))
        trip.liveInfo.observedSeq = 2
        XCTAssertTrue(TripVehicle.gone(p.steps[1], trips: [key: f()], now: 1010))
        XCTAssertFalse(TripVehicle.gone(p.steps[1], trips: [key: f()], now: 1200), "an old answer says nothing")
    }

    // MARK: Walk rerouting

    func input(_ n: Int, nearD: Double = 80, acc: Double = 10, eligible: WalkReroute.Eligible = .yes, off: Bool = false, step: Int = 0) -> WalkReroute.Input {
        let at = 100_000 + Double(n) * 1000
        return WalkReroute.Input(step: step, version: 0, p: .init(latitude: 46.959, longitude: 7.4414), acc: acc, fixAt: at, fresh: true, nowMs: at,
                                 nearD: nearD, nearKm: 0.1, tol: 45, eligible: eligible, offAlready: off)
    }

    func testAWalkIsAskedAgainOnceTwoFarFixesTwoSecondsApartAgree() {
        var w = WalkReroute()
        let a = w.noteFix(input(0))
        XCTAssertNil(a.ask)
        XCTAssertTrue(a.hold, "the off-route message waits while it is being made sure of")
        XCTAssertNil(w.noteFix(input(1)).ask)
        let c = w.noteFix(input(2))
        XCTAssertNotNil(c.ask)
        XCTAssertEqual(c.ask?.fromKm ?? -1, 0.1, accuracy: 1e-9)
        // the request is on its way: held, and not asked twice
        let d = w.noteFix(input(3))
        XCTAssertNil(d.ask)
        XCTAssertTrue(d.hold)
    }

    func testBackOnTheWayForgetsIt() {
        var w = WalkReroute()
        _ = w.noteFix(input(0))
        _ = w.noteFix(input(1))
        let back = w.noteFix(input(2, nearD: 5))
        XCTAssertNil(back.ask)
        XCTAssertFalse(back.hold)
        XCTAssertNil(w.cand)
    }

    func testNothingIsAskedWhereTheWalkMayNotBeRerouted() {
        var w = WalkReroute()
        for n in 0..<5 { XCTAssertNil(w.noteFix(input(n, eligible: .no)).ask) }
        XCTAssertNil(w.cand)
    }

    func testCoarseGPSNeedsMoreFixesAndTime() {
        var w = WalkReroute()
        var asked = false
        for n in 0..<4 { asked = asked || w.noteFix(input(n, nearD: 120, acc: 45)).ask != nil }
        XCTAssertFalse(asked)
        for n in 4..<8 { asked = asked || w.noteFix(input(n, nearD: 120, acc: 45)).ask != nil }
        XCTAssertTrue(asked)
    }

    func testAfterAnAnswerItIsNotAskedForAWhile() {
        var w = WalkReroute()
        for n in 0...2 { _ = w.noteFix(input(n)) }
        w.taken(nowMs: 102_000, fixAt: 102_000, step: 0, kmIn: 0.1, version: 1)
        var asked = false
        for n in 3..<10 { asked = asked || w.noteFix(input(n)).ask != nil }
        XCTAssertFalse(asked, "ten seconds of quiet after a reroute")
        w.refused(at: .init(latitude: 46.959, longitude: 7.4414), nowMs: 111_000)
        for n in 11..<25 { asked = asked || w.noteFix(input(n)).ask != nil }
        XCTAssertFalse(asked, "twenty after the engine found no way")
    }

    func testOnlyAWalkOnARealWayIsEligible() throws {
        let p = plan()
        var walk = p.steps[0]
        let len = p.lens[0]
        XCTAssertTrue(walk.approximate, "no way found for it: a straight line")
        XCTAssertEqual(WalkReroute.eligible(step: walk, kmIn: 0.1, len: len, p: bern, acc: 10, fixAgeMs: 1000, arrivedOrMissed: false), .no)
        walk.approximate = false
        let mid = CLLocationCoordinate2D(latitude: 46.959, longitude: 7.4414)
        XCTAssertEqual(WalkReroute.eligible(step: walk, kmIn: 0.1, len: len, p: mid, acc: 10, fixAgeMs: 1000, arrivedOrMissed: false), .yes)
        XCTAssertEqual(WalkReroute.eligible(step: walk, kmIn: 0.1, len: len, p: mid, acc: 90, fixAgeMs: 1000, arrivedOrMissed: false), .coarse)
        XCTAssertEqual(WalkReroute.eligible(step: walk, kmIn: 0.1, len: len, p: mid, acc: 10, fixAgeMs: 30_000, arrivedOrMissed: false), .no)
        XCTAssertEqual(WalkReroute.eligible(step: walk, kmIn: 0.1, len: len, p: mid, acc: 10, fixAgeMs: 1000, arrivedOrMissed: true), .no)
        XCTAssertEqual(WalkReroute.eligible(step: walk, kmIn: len - 0.01, len: len, p: bern, acc: 10, fixAgeMs: 1000, arrivedOrMissed: false), .no, "about at its end")
        XCTAssertEqual(WalkReroute.eligible(step: p.steps[1], kmIn: 0.1, len: len, p: mid, acc: 10, fixAgeMs: 1000, arrivedOrMissed: false), .no, "a ride")
        XCTAssertTrue(WalkReroute.routeIsTaken(approximate: false, approxStart: nil))
        XCTAssertFalse(WalkReroute.routeIsTaken(approximate: true, approxStart: nil))
        XCTAssertFalse(WalkReroute.routeIsTaken(approximate: false, approxStart: 25))
    }

    // MARK: The map following

    func testOnARideTheGPSCourseDecidesOnFootTheCompassDrawnTowardsIt() throws {
        let k = LiveCourse(degrees: 90, spread: 10, at: 0)
        XCTAssertEqual(FollowCam.heading(onRide: true, course: k, compass: .init(deg: 0, spread: 5))?.deg, 90)
        XCTAssertNil(FollowCam.heading(onRide: true, course: nil, compass: .init(deg: 0, spread: 5)))
        let blend = try XCTUnwrap(FollowCam.heading(onRide: false, course: k, compass: .init(deg: 70, spread: 10)))
        XCTAssertEqual(blend.deg, 80, accuracy: 0.01)
        XCTAssertEqual(blend.spread, 10)
        XCTAssertEqual(FollowCam.heading(onRide: false, course: k, compass: .init(deg: 200, spread: 10))?.deg, 200, "looking elsewhere than you go")
        XCTAssertEqual(FollowCam.heading(onRide: false, course: k, compass: nil)?.deg, 90)
    }

    func testTheMapTurnsOnlyOnceTheDirectionHasClearlyChanged() throws {
        let t = try XCTUnwrap(FollowCam.target(onRide: false, lineBearing: 10, heading: .init(deg: 90, spread: 30)))
        XCTAssertEqual(t.deg, 90)
        XCTAssertEqual(t.deadband, 10)
        XCTAssertEqual(FollowCam.target(onRide: true, lineBearing: 10, heading: .init(deg: 90, spread: 30))?.deg, 10)
        XCTAssertEqual(FollowCam.target(onRide: false, lineBearing: 10, heading: nil)?.deg, 10)
        XCTAssertNil(FollowCam.target(onRide: false, lineBearing: nil, heading: nil))
        XCTAssertFalse(FollowCam.shouldTurn(current: 358, target: 2, deadband: 5))
        XCTAssertTrue(FollowCam.shouldTurn(current: 350, target: 2, deadband: 5))
    }

    func testTheLineBearingLooksAShortWayOn() throws {
        let p = plan()
        let b = try XCTUnwrap(FollowCam.lineBearing(p.steps[1].line, atKm: 0.3))
        XCTAssertEqual(b, 0, accuracy: 1, "the ride goes north")
        XCTAssertNil(FollowCam.lineBearing(LiveLine([bern]), atKm: 0))
    }

    func testTheCameraStaysPutForAFixThatOnlyJittersAndMovesForARealStep() {
        let a = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44)
        let near = LiveGeo.offset(a, east: 1, north: 0), far = LiveGeo.offset(a, east: 6, north: 0)
        XCTAssertTrue(FollowCam.shouldMove(from: nil, to: a, distance: 380, lastDistance: nil, turns: false), "the first time")
        XCTAssertFalse(FollowCam.shouldMove(from: a, to: near, distance: 380, lastDistance: 380, turns: false), "a metre on foot is under 4 px")
        XCTAssertTrue(FollowCam.shouldMove(from: a, to: far, distance: 380, lastDistance: 380, turns: false))
        XCTAssertFalse(FollowCam.shouldMove(from: a, to: far, distance: 2200, lastDistance: 2200, turns: false), "6 m on a ride is still under 4 px")
        XCTAssertTrue(FollowCam.shouldMove(from: a, to: near, distance: 380, lastDistance: 380, turns: true), "the map is to turn")
        XCTAssertTrue(FollowCam.shouldMove(from: a, to: near, distance: 2200, lastDistance: 380, turns: false), "from a walk to a ride")
    }

    func testTheCameraIsCloserOnFootThanOnARide() {
        XCTAssertLessThan(FollowCam.distance(onRide: false), FollowCam.distance(onRide: true))
        XCTAssertEqual(FollowCam.distance(onRide: false, bias: 1000), 8000)
    }

    func testTheCourseFromFixesIsKeptUntilYouStandStill() throws {
        var c = CourseTracker()
        func fix(_ lat: Double, at s: Double, speed: Double? = nil) -> LiveFix {
            LiveFix(coordinate: .init(latitude: lat, longitude: 7.44), accuracy: 10, time: s * 1000, speed: speed)
        }
        c.note(fix(46.96, at: 0))
        XCTAssertNil(c.course)
        c.note(fix(46.96 + 0.00018, at: 2))
        let k = try XCTUnwrap(c.course)
        XCTAssertEqual(k.degrees, 0, accuracy: 1)
        XCTAssertNotNil(c.fresh(now: 10_000))
        XCTAssertNil(c.fresh(now: 60_000))
        XCTAssertEqual(try XCTUnwrap(c.walkCourse(fixAt: 5000)), 0, accuracy: 1)
        XCTAssertNil(c.walkCourse(fixAt: 60_000))
        c.note(fix(46.96 + 0.00018, at: 5, speed: 0.1))
        XCTAssertNil(c.course, "standing still forgets it")
    }
}
