// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// On another vehicle than planned: which is looked for, when the way on from it is offered, and what that says.
final class LiveRideWatchTests: XCTestCase {
    private typealias T = Town
    private func at(_ e: Double, _ n: Double) -> CLLocationCoordinate2D {
        Town.at(e, n)
    }
    private let dep = Town.noon + 600

    /// Planned: the 10 to the east. They are on the 12 to the north.
    private func town() -> Traveller {
        var m = Traveller([
            T.ride(
                "10",
                T.stop(1, "q", "Bern, Bahnhof", at(0, 0), at: dep),
                T.stop(3, "r", "Bern, Ostring", at(3000, 0), at: dep + 400)
            ),
            T.walk(.egress, [at(3000, 0), at(3000, 200)], dep: dep + 400, seconds: 150),
        ], to: "Park", pin: at(3000, 200))
        m.answer = { _ in .none }
        return m
    }
    private func other(_ name: String = "12", id: String = "trip-12", east: Double = 0,
                       leaves: Double = 0) -> Kante_V1_Trip
    {
        var t = Kante_V1_Trip()
        (t.tripID, t.serviceDate, t.line, t.headsign) = (
            id,
            "2026-12-08",
            Fx.line(name, category: "B", mode: .bus),
            "Länggasse"
        )
        t.calls = [(1, 0.0, 0.0), (2, 1200, 120), (3, 2400, 240), (4, 3600, 360)].map { T.stop(
            UInt32($0.0),
            "n\($0.0)",
            "Nord \($0.0)",
            at(east, $0.1),
            at: dep + leaves + $0.2,
            live: true
        ) }
        t.liveInfo.state = .predicted
        return t
    }
    private func onward(arrives: Double, name: String = "12", back: Bool = false) -> Journey {
        let a = T.ride(
            name,
            T.stop(1, "n1", "Nord 1", at(0, 0), at: dep),
            T.stop(2, "n2", "Nord 2", at(0, 1200), at: dep + 120)
        )
        let b = T.ride(
            "20",
            T.stop(1, "n2", "Nord 2", at(0, 1210), at: dep + 300),
            T.stop(2, "p", back ? "Bern, Bahnhof" : "Park", back ? at(20, 0) : at(3000, 200), at: arrives)
        )
        return Journey(Fx.journey("on", [a, b]))
    }

    private struct Run { var looks: [RideWatch.Look] = [], plans: [RideWatch.Proposal] = [], firstPlanAt: Double?,
                             taken: [String] = []
    }
    /// Rides north at 10 m/s from the departure on, fixes every 2 s. `clock`: how far the phone's was put forward since.
    private func ride(
        _ m: inout Traveller,
        _ w: inout RideWatch,
        from: Int = 0,
        to: Int,
        found: [Kante_V1_Trip],
        crowded: Bool = false,
        journey: Journey?,
        clock: Double = 0
    ) -> Run {
        var out = Run()
        for k in from ..< to {
            let t = dep + Double(k) * 2 + clock
            m.fix(0, Double(k) * 20, t, acc: 8, speed: 10)
            switch w.check(m.f, isHidden: false, now: t) {
            case .look(let l):
                out.looks.append(l)
                w.looked((found.map { .init(trip: $0, at: t) }, crowded, 0), now: t)
            case .plan(let p):
                out.plans.append(p)
                out.firstPlanAt = out.firstPlanAt ?? t
                w.planned(p, journey, on: m.f, now: t)
            case .ride(let n, let p, let plansOn):
                m.f.ride(n, with: p.trip, at: p.at, now: t)
                m.f.follow(now: t)
                out.taken.append(p.key)
                if plansOn {
                    out.plans.append(p)
                    w.planned(p, journey, on: m.f, now: t)
                }
            case nil: break
            }
        }
        return out
    }

    /// Planned: the 12 to the north, ten minutes later than the one they are on, and there either the walk to the end or a change to the 20.
    private func townOfThe12(_ late: Double = 600, change: Bool = false, cancelled: Bool = false) -> Traveller {
        func n(_ k: Double, id: String? = nil) -> Kante_V1_StopCall {
            T.stop(
                UInt32(k) + 10,
                id ?? "n\(Int(k))",
                "Nord \(Int(k))",
                at(0, (k - 1) * 1200),
                at: dep + late + (k - 1) * 120
            )
        }
        let last = change ? 3.0 : 4.0, north = (last - 1) * 1200, end = dep + late + (last - 1) * 120
        var legs = [T.ride("12", n(1), n(last), via: last == 4 ? [n(2), n(3)] : [n(2)])]
        legs[0].ride.cancelled = cancelled
        if change {
            legs.append(T.walk(.transfer, [at(0, north), at(20, north)], dep: end, seconds: 30))
            legs.append(T.ride(
                "20",
                T.stop(1, "x", "Nord 3", at(20, north), at: end + 300),
                T.stop(2, "p", "Park", at(3000, north), at: end + 900)
            ))
        } else { legs.append(T.walk(.egress, [at(0, north), at(0, north + 200)], dep: end, seconds: 150)) }
        var m = Traveller(legs, to: "Park", pin: change ? at(3000, north) : at(0, north + 200))
        m.answer = { _ in .none }
        return m
    }

    func testTheWayOnFromTheOtherVehicleIsOffered() throws {
        var m = town(), w = RideWatch()
        let run = ride(&m, &w, to: 50, found: [other()], journey: onward(arrives: dep + 900))
        let look = try XCTUnwrap(run.looks.first)
        XCTAssertEqual(look.half, 1200, accuracy: 30)
        XCTAssertEqual(try XCTUnwrap(look.heading), 0, accuracy: 3)
        XCTAssertEqual(run.plans.count, 1)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(run.firstPlanAt), dep + 40 + 15, "two answers 15 s apart")
        let o = try XCTUnwrap(w.offer), arr = Guidance.clock(dep + 900)
        XCTAssertEqual(o.words.title, "Looks like you’re on the 12 to Länggasse")
        XCTAssertEqual(o.words.body, "Update the route? Arrive \(arr) (6 min later)")
        XCTAssertEqual(o.words.accept, "Update route")
        XCTAssertGreaterThan(o.heldAt, dep + 90)
        w.expire(now: o.heldAt + 61)
        XCTAssertNil(w.offer)
    }

    func testItIsNotAskedAgainOnceDismissed() {
        var m = town(), w = RideWatch()
        _ = ride(&m, &w, to: 45, found: [other()], journey: onward(arrives: dep + 900))
        XCTAssertNotNil(w.offer)
        w.dismiss()
        XCTAssertTrue(ride(&m, &w, from: 45, to: 100, found: [other()], journey: onward(arrives: dep + 900)).plans
            .isEmpty)
        XCTAssertNil(w.offer)
    }

    func testAnAcceptedOfferIsPlannedAfreshAndTakenOnce() throws {
        var m = town(), w = RideWatch()
        let way = onward(arrives: dep + 900)
        _ = ride(&m, &w, to: 45, found: [other()], journey: way)
        let now = dep + 90, o = try XCTUnwrap(w.take(now: now))
        XCTAssertNil(w.offer)
        XCTAssertNil(w.take(now: now))
        let fresh = try XCTUnwrap(w.refresh(o, now: now))
        XCTAssertNil(w.refresh(o, now: now))
        XCTAssertNil(w.planned(o.proposal, way, on: m.f, now: now), "an earlier answer")
        XCTAssertEqual(w.planned(fresh, way, on: m.f, now: now), true)
        XCTAssertNil(w.planned(fresh, way, on: m.f, now: now))
    }

    /// They have accepted it: that the answer no longer counts has to be told.
    func testWhatEndsAnAcceptedOfferIsCounted() throws {
        let changes: [(inout RideWatch) -> Void] = [{ $0.routingChanged() }, { $0.clockChanged() }]
        for change in changes {
            for isAsked in [false, true] {
                var m = town(), w = RideWatch()
                let way = onward(arrives: dep + 900), now = dep + 90
                _ = ride(&m, &w, to: 45, found: [other()], journey: way)
                let o = try XCTUnwrap(w.take(now: now)), before = w.changes
                let fresh = try isAsked ? XCTUnwrap(w.refresh(o, now: now)) : nil
                XCTAssertEqual(w.changes, before)
                change(&w)
                if let fresh { XCTAssertNil(w.planned(fresh, way, on: m.f, now: now)) }
                else { XCTAssertNil(w.refresh(o, now: now)) }
                XCTAssertNotEqual(w.changes, before)
            }
        }
    }

    func testOtherSettingsDropTheOfferAndPlanItAnew() {
        var m = town(), w = RideWatch()
        let way = onward(arrives: dep + 900)
        _ = ride(&m, &w, to: 45, found: [other()], journey: way)
        XCTAssertNotNil(w.offer)
        w.routingChanged()
        XCTAssertNil(w.offer)
        XCTAssertEqual(ride(&m, &w, from: 45, to: 50, found: [other()], journey: way).plans.count, 1)
        XCTAssertNotNil(w.offer)
    }

    func testOutOfSightALateAnswerIsNotOfferedButAnAcceptedOneIsTaken() throws {
        var m = town(), w = RideWatch()
        let way = onward(arrives: dep + 900)
        let now = dep + 90
        _ = ride(&m, &w, to: 45, found: [other()], journey: way)
        let offer = try XCTUnwrap(w.take(now: now))
        let fresh = try XCTUnwrap(w.refresh(offer, now: now))
        w.suspend()
        XCTAssertEqual(w.planned(fresh, way, on: m.f, now: now), true)
        (m, w) = (town(), RideWatch())
        var late: RideWatch.Proposal?
        for k in 0 ..< 45 where late == nil {
            let t = dep + Double(k) * 2
            m.fix(0, Double(k) * 20, t, acc: 8, speed: 10)
            switch w.check(m.f, isHidden: false, now: t) {
            case .look: w.looked(([.init(trip: other(), at: t)], false, 0), now: t)
            case .plan(let p): late = p
            default: break
            }
        }
        let asked = try XCTUnwrap(late)
        w.suspend()
        w.planned(asked, way, on: m.f, now: now)
        XCTAssertNil(w.offer)
    }

    /// A clock put back must not have the watch wait until it is where it was.
    func testAClockPutRightDropsTheOfferAndTheFixesCountAtOnce() {
        var m = town(), w = RideWatch()
        _ = ride(&m, &w, to: 45, found: [other()], journey: onward(arrives: dep + 900))
        XCTAssertNotNil(w.offer)
        m.f.clockMoved(by: -600)
        w.clockChanged()
        XCTAssertNil(w.offer)
        XCTAssertTrue(m.f.recent.isEmpty)
        func goOn(_ from: Int, _ to: Int) -> Run {
            ride(&m, &w, from: from, to: to, found: [other(leaves: -600)], journey: onward(arrives: dep + 900),
                 clock: -600)
        }
        XCTAssertTrue(goOn(45, 65).looks.isEmpty, "38 s of fixes say of nobody that they are in a vehicle")
        XCTAssertEqual(goOn(65, 66).looks.count, 1, "40 s do")
        XCTAssertEqual(goOn(66, 90).plans.count, 1)
        XCTAssertEqual(w.offer?.key, "trip-12|2026-12-08")
    }

    func testTheFixesFromBeforeTheTripDoNotCount() {
        var m = town(), old = RideWatch()
        _ = ride(&m, &old, to: 30, found: [other()], journey: nil)
        var w = RideWatch(after: m.f.recent)
        XCTAssertNil(w.check(m.f, isHidden: false, now: dep + 58))
    }

    func testNothingIsOfferedThatMakesNoSense() {
        for j in [nil, onward(arrives: dep + 5000), onward(arrives: dep + 900, back: true)] {
            var m = town(), w = RideWatch()
            let run = ride(&m, &w, to: 80, found: [other()], journey: j)
            XCTAssertEqual(run.plans.count, 1, "and it is not planned again within two minutes")
            XCTAssertNil(w.offer)
        }
    }

    func testTwoVehiclesTheyMayBeOnAreNone() {
        var m = town(), w = RideWatch()
        XCTAssertTrue(ride(
            &m,
            &w,
            to: 60,
            found: [other(), other("11", id: "trip-11", east: 5)],
            journey: onward(arrives: dep + 900)
        ).plans.isEmpty)
        (m, w) = (town(), RideWatch())
        XCTAssertTrue(ride(&m, &w, to: 60, found: [other()], crowded: true, journey: onward(arrives: dep + 900)).plans
            .isEmpty)
    }

    func testOnThePlannedRideNothingIsLookedFor() {
        var m = town(), w = RideWatch(), looks = 0
        for k in 0 ..< 60 {
            let t = dep + Double(k) * 2
            m.fix(Double(k) * 15, 0, t, acc: 8, speed: 7.5)
            if w.check(m.f, isHidden: false, now: t) != nil { looks += 1 }
        }
        XCTAssertEqual(looks, 0)
        XCTAssertNil(w.offer)
    }

    func testAnotherRunOfTheSameLine() {
        let m = town(), again = Journey(Fx.journey("again", [
            T.ride(
                "10",
                T.stop(1, "q", "Bern, Bahnhof", at(0, 0), at: dep + 300),
                T.stop(3, "r", "Bern, Ostring", at(3000, 0), at: dep + 700)
            ),
        ]))
        var trip = other("10", id: "trip-10b")
        trip.calls = [
            T.stop(1, "q", "Bern, Bahnhof", at(0, 0), at: dep + 300),
            T.stop(3, "r", "Bern, Ostring", at(3000, 0), at: dep + 700)
        ]
        let words = RideOfferText(again, trip: trip, on: m.f, now: dep)
        XCTAssertEqual(words.title, "Looks like you’re on a later 10")
        XCTAssertEqual(words.accept, "Update times")
        trip.tripID = "trip-10"
        XCTAssertEqual(RideOfferText(again, trip: trip, on: m.f, now: dep).title, "Still on the 10?")
    }

    // MARK: Another vehicle of the planned line

    func testAnEarlierOneOfThePlannedLineGivesItsOwnTimes() throws {
        var m = townOfThe12(), w = RideWatch()
        let asked = m.f.trip.journey.asked()
        let planned = try XCTUnwrap(m.f.trip.rides[0].to.live(arrival: true)), end = m.f.trip.end
        XCTAssertEqual(planned, dep + 960)
        let run = ride(&m, &w, to: 50, found: [other(id: "trip-12b")], journey: nil), r = m.f.trip.rides[0]
        XCTAssertEqual(run.taken, ["trip-12b|2026-12-08"], "once")
        XCTAssertTrue(run.plans.isEmpty, "nothing comes after it")
        XCTAssertNil(w.offer)
        XCTAssertEqual(w.taken?.title, "Looks like you’re on an earlier 12")
        XCTAssertEqual(r.to.live(arrival: true), dep + 360)
        XCTAssertEqual(m.f.trip.steps.first { $0.kind == .ride }?.t1, dep + 360)
        XCTAssertEqual(m.f.trip.end, end - 600, accuracy: 1)
        XCTAssertEqual(m.f.guidance(now: dep + 98)?.arrivesAt, dep + 360)
        XCTAssertEqual(m.f.aboard(now: dep + 98)?.leg.tripID, "trip-12b", "Replan goes on from the vehicle they are on")
        XCTAssertEqual(
            m.f.trip.toAsk(now: dep + 98).map(\.trip),
            ["trip-12b"],
            "and it is asked for in place of the other"
        )
        // the alarm goes by it, and so does the journey that is kept
        var rules = TripReminders()
        let stop = rules.syncStops(m.f, wanted: true, now: dep + 98)
            .compactMap { if case .book(let n) = $0 { n } else { nil } }
        XCTAssertEqual(stop.map(\.body), ["Get off the 12 at Nord 4 (\(Guidance.clock(dep + 360)))"])
        let kept = try XCTUnwrap(KeptJourney(m.f.trip, withLive: true)?.timeline(to: "Park"))
        XCTAssertEqual(kept.rides[0].to.live(arrival: true), dep + 360)
        XCTAssertEqual(kept.rides[0].legs[0].tripID, "trip-12b")
        // what comes for the planned one is not this ride's any more
        var late = other(id: "trip-12")
        for k in late.calls.indices { late.calls[k].arr += 3000 }
        late.cancelled = true
        _ = m.f.took(
            SaidStandIn.refresh([asked], [late]),
            to: .init(journey: asked, asks: [.init(ride: 0, leg: 0, trip: "trip-12", date: "2026-12-08")]),
            now: dep + 98
        )
        XCTAssertEqual(m.f.trip.rides[0].to.live(arrival: true), dep + 360)
        XCTAssertNil(m.f.trip.rides[0].trouble())
    }

    func testALaterOneOfThePlannedLineGivesItsOwnTimes() {
        var m = townOfThe12(-300), w = RideWatch()
        _ = ride(&m, &w, to: 50, found: [other(id: "trip-12b")], journey: nil)
        XCTAssertEqual(w.taken?.title, "Looks like you’re on a later 12")
        XCTAssertEqual(m.f.trip.rides[0].to.live(arrival: true), dep + 360)
        XCTAssertNil(m.f.track?.missed)
    }

    /// Cancelled, it is not the one they sit in: the one that comes in its place at its time is found. What is heard live counts, else the plan.
    func testTheOneInPlaceOfACancelledOneIsFound() {
        let cases: [(plan: Bool, live: Bool?, isOff: Bool)] = [
            (false, nil, false), (true, nil, true), (false, true, true), (true, false, false),
        ]
        for c in cases {
            var m = townOfThe12(0, cancelled: c.plan), w = RideWatch()
            if let live = c.live {
                let asked = m.f.trip.journey.asked()
                var trip = other(id: "trip-12")
                trip.calls = m.f.trip.rides[0].legs[0].calls
                trip.cancelled = live
                _ = m.f.took(
                    SaidStandIn.refresh([asked], [trip]),
                    to: .init(journey: asked, asks: [.init(ride: 0, leg: 0, trip: "trip-12", date: "2026-12-08")]),
                    now: dep
                )
                XCTAssertEqual(m.f.trip.rides[0].live[0].trip?.cancelled, live, "\(c)")
            }
            XCTAssertEqual(RideWatch.planned(m.f, now: dep).map(\.cancelled), [c.isOff], "\(c)")
            let run = ride(&m, &w, to: 50, found: [other(id: "trip-12b")], journey: nil)
            XCTAssertEqual(run.taken, c.isOff ? ["trip-12b|2026-12-08"] : [], "\(c)")
            XCTAssertEqual(m.f.trip.rides[0].legs[0].tripID, c.isOff ? "trip-12b" : "trip-12", "\(c)")
        }
    }

    func testAnEarlierConnectionFromItIsStillOffered() throws {
        for (arrives, isOffered) in [(dep + 700, true), (dep + 1740, false)] {
            var m = townOfThe12(change: true), w = RideWatch()
            let run = ride(&m, &w, to: 60, found: [other(id: "trip-12b")], journey: onward(arrives: arrives))
            XCTAssertEqual(run.taken.count, 1)
            XCTAssertEqual(run.plans.count, 1)
            XCTAssertEqual(m.f.trip.rides[0].to.live(arrival: true), dep + 240)
            XCTAssertEqual(w.offer != nil, isOffered)
            guard isOffered else { continue }
            let o = try XCTUnwrap(w.offer)
            XCTAssertEqual(o.words.title, "Looks like you’re on an earlier 12")
            XCTAssertEqual(o.words.body, "Update the route? Arrive \(Guidance.clock(arrives)) (17 min earlier)")
            XCTAssertGreaterThan(o.heldAt, dep + 100, "it stays while they are on it")
            w.dismiss()
            XCTAssertTrue(ride(
                &m,
                &w,
                from: 60,
                to: 100,
                found: [other(id: "trip-12b")],
                journey: onward(arrives: arrives)
            ).plans.isEmpty)
            XCTAssertEqual(m.f.trip.rides[0].to.live(arrival: true), dep + 240, "the times stay its own")
        }
    }

    func testPastTheirStopOnItTheWayOnIsOffered() throws {
        var m = townOfThe12(change: true), w = RideWatch()
        let run = ride(&m, &w, to: 160, found: [other(id: "trip-12b")], journey: onward(arrives: dep + 1900))
        XCTAssertEqual([run.taken.count, run.plans.count], [1, 2])
        XCTAssertEqual(try XCTUnwrap(w.offer).words.title, "Still on the 12?", "also where it gets there later")
    }

    func testOtherStopsOrAnotherLineAreNotTheRide() throws {
        let r = townOfThe12().f.trip.rides[0]
        XCTAssertEqual(r.on(other(id: "b"))?.legs[0].from.seq, 1)
        XCTAssertNil(r.on(other("11", id: "b")), "another line")
        XCTAssertNil(r.on(other(id: "trip-12")), "the planned one itself")
        var express = other(id: "b"), short = other(id: "b"), off = other(id: "b")
        express.calls[1].skipped = true
        short.calls.removeLast()
        off.cancelled = true
        for t in [express, short, off] { XCTAssertNil(r.on(t)) }
    }
}
