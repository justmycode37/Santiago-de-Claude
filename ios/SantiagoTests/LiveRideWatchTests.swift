// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// On another vehicle than planned: which is looked for, when the way on from it is offered, and what that says.
final class LiveRideWatchTests: XCTestCase {
    private typealias T = Town
    private func at(_ e: Double, _ n: Double) -> CLLocationCoordinate2D { Town.at(e, n) }
    private let dep = Town.noon + 600

    /// Planned: the 10 to the east. They are on the 12 to the north.
    private func town() -> Traveller {
        var m = Traveller([
            T.ride("10", T.stop(1, "q", "Bern, Bahnhof", at(0, 0), at: dep), T.stop(3, "r", "Bern, Ostring", at(3000, 0), at: dep + 400)),
            T.walk(.egress, [at(3000, 0), at(3000, 200)], dep: dep + 400, seconds: 150),
        ], to: "Park", pin: at(3000, 200))
        m.answer = { _ in .none }
        return m
    }
    private func other(_ name: String = "12", id: String = "trip-12", east: Double = 0, leaves: Double = 0) -> Kante_V1_Trip {
        var t = Kante_V1_Trip()
        (t.tripID, t.serviceDate, t.line, t.headsign) = (id, "2026-12-08", Fx.line(name, category: "B", mode: .bus), "Länggasse")
        t.calls = [(1, 0.0, 0.0), (2, 1200, 120), (3, 2400, 240), (4, 3600, 360)].map { T.stop(UInt32($0.0), "n\($0.0)", "Nord \($0.0)", at(east, $0.1), at: dep + leaves + $0.2, live: true) }
        t.liveInfo.state = .predicted
        return t
    }
    private func onward(arrives: Double, name: String = "12", back: Bool = false) -> Journey {
        let a = T.ride(name, T.stop(1, "n1", "Nord 1", at(0, 0), at: dep), T.stop(2, "n2", "Nord 2", at(0, 1200), at: dep + 120))
        let b = T.ride("20", T.stop(1, "n2", "Nord 2", at(0, 1210), at: dep + 300), T.stop(2, "p", back ? "Bern, Bahnhof" : "Park", back ? at(20, 0) : at(3000, 200), at: arrives))
        return Journey(Fx.journey("on", [a, b]))
    }

    private struct Run { var looks: [RideWatch.Look] = [], plans: [RideWatch.Proposal] = [], firstPlanAt: Double? }
    /// Rides north at 10 m/s from the departure on, fixes every 2 s.
    private func ride(_ m: inout Traveller, _ w: inout RideWatch, from: Int = 0, to: Int, found: [Kante_V1_Trip], crowded: Bool = false, journey: Journey?) -> Run {
        var out = Run()
        for k in from..<to {
            let t = dep + Double(k) * 2
            m.fix(0, Double(k) * 20, t, acc: 8, speed: 10)
            switch w.check(m.f, isHidden: false, now: t) {
            case .look(let l):
                out.looks.append(l)
                w.looked((found.map { .init(trip: $0, at: t) }, crowded, 0), now: t)
            case .plan(let p):
                out.plans.append(p)
                out.firstPlanAt = out.firstPlanAt ?? t
                w.planned(p, journey, on: m.f, now: t)
            case nil: break
            }
        }
        return out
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
        XCTAssertTrue(ride(&m, &w, from: 45, to: 100, found: [other()], journey: onward(arrives: dep + 900)).plans.isEmpty)
        XCTAssertNil(w.offer)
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
        XCTAssertTrue(ride(&m, &w, to: 60, found: [other(), other("11", id: "trip-11", east: 5)], journey: onward(arrives: dep + 900)).plans.isEmpty)
        (m, w) = (town(), RideWatch())
        XCTAssertTrue(ride(&m, &w, to: 60, found: [other()], crowded: true, journey: onward(arrives: dep + 900)).plans.isEmpty)
    }

    func testOnThePlannedRideNothingIsLookedFor() {
        var m = town(), w = RideWatch(), looks = 0
        for k in 0..<60 {
            let t = dep + Double(k) * 2
            m.fix(Double(k) * 15, 0, t, acc: 8, speed: 7.5)
            if w.check(m.f, isHidden: false, now: t) != nil { looks += 1 }
        }
        XCTAssertEqual(looks, 0)
        XCTAssertNil(w.offer)
    }

    func testAnotherRunOfTheSameLine() {
        let m = town(), again = Journey(Fx.journey("again", [
            T.ride("10", T.stop(1, "q", "Bern, Bahnhof", at(0, 0), at: dep + 300), T.stop(3, "r", "Bern, Ostring", at(3000, 0), at: dep + 700)),
        ]))
        var trip = other("10", id: "trip-10b")
        trip.calls = [T.stop(1, "q", "Bern, Bahnhof", at(0, 0), at: dep + 300), T.stop(3, "r", "Bern, Ostring", at(3000, 0), at: dep + 700)]
        let words = RideOfferText(again, trip: trip, on: m.f, now: dep)
        XCTAssertEqual(words.title, "Looks like you’re on a later 10")
        XCTAssertEqual(words.accept, "Update times")
        trip.tripID = "trip-10"
        XCTAssertEqual(RideOfferText(again, trip: trip, on: m.f, now: dep).title, "Still on the 10?")
    }
}
