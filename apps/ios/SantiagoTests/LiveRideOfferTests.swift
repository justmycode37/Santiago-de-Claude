// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// On another vehicle than planned: what the offer says, and the trip by that vehicle. When it is offered is tested in Rust (`ride`, `follow`).
final class LiveRideOfferTests: XCTestCase {
    private typealias T = Town
    private func at(_ e: Double, _ n: Double) -> CLLocationCoordinate2D {
        Town.at(e, n)
    }
    private let dep = Town.noon + 600

    private func other(_ name: String = "12", id: String = "trip-12") -> Kante_V1_Trip {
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
            at(0, $0.1),
            at: dep + $0.2,
            live: true
        ) }
        t.liveInfo.state = .predicted
        return t
    }
    /// Rides north at 10 m/s from the departure on, for so many fixes, one every 2 s.
    private func ride(_ m: inout Traveller, to: Int) {
        for k in 0 ..< to {
            m.now = dep + Double(k) * 2
            m.f.tell(fixes: [fix(k, at: m.now)], now: m.now)
        }
    }
    private func fix(_ k: Int, at t: Double) -> LiveFix {
        LiveFix(coordinate: at(0, Double(k) * 20), accuracy: 8, time: t * 1000, speed: 10)
    }

    /// Planned: the 12 to the north, ten minutes later than the one they are on.
    private func townOfThe12() -> Traveller {
        func n(_ k: Double) -> Kante_V1_StopCall {
            T.stop(UInt32(k) + 10, "n\(Int(k))", "Nord \(Int(k))", at(0, (k - 1) * 1200), at: dep + 600 + (k - 1) * 120)
        }
        var m = Traveller([
            T.ride("12", n(1), n(4), via: [n(2), n(3)]),
            T.walk(.egress, [at(0, 3600), at(0, 3800)], dep: dep + 960, seconds: 150)
        ], to: "Park", pin: at(0, 3800))
        m.answer = { _ in .none }
        return m
    }

    func testWhatAnOfferSays() {
        func words(_ kind: FollowWire.OfferKind, _ which: FollowWire.Which = .another, later: Int = 0,
                   on: Kante_V1_Trip? = nil) -> [String]
        {
            let o = FollowWire.Offer(arrival: dep * 1000, id: 1, key: "", kind: kind, later: later, which: which)
            let t = RideOfferText(o, nil, on ?? other())
            return [t.title, t.body, t.accept]
        }
        let at = Guidance.clock(dep)
        XCTAssertEqual(words(.vehicle, later: 6), [
            "Looks like you’re on the 12 to Länggasse", "Update the route? Arrive \(at) (6 min later)", "Update route"
        ])
        var nowhere = other()
        nowhere.headsign = ""
        XCTAssertEqual(words(.vehicle, on: nowhere)[0], "Looks like you’re on the 12")
        XCTAssertEqual(words(.times, .later), [
            "Looks like you’re on a later 12", "Update the times? Arrive \(at)", "Update times"
        ])
        XCTAssertEqual(words(.taken, .earlier, later: -17), [
            "Looks like you’re on an earlier 12", "Update the route? Arrive \(at) (17 min earlier)", "Update route"
        ])
        XCTAssertEqual(words(.still), ["Still on the 12?", "Update the route from here? Arrive \(at)", "Update route"])
    }

    /// What the rules refused to hear is said again.
    func testWhatTheRulesRefuseIsNotLost() {
        var m = townOfThe12()
        ride(&m, to: 10)
        let pin = m.f.destination, next = fix(11, at: m.now + 2)
        m.f.destination = .init(latitude: .nan, longitude: 7)
        XCTAssertNil(m.f.tell(fixes: [next], now: m.now + 2))
        XCTAssertNotEqual(m.f.taken, next)
        m.f.destination = pin
        XCTAssertNotNil(m.f.tell(now: m.now + 3))
        XCTAssertEqual(m.f.taken, next)
    }

    // MARK: Another vehicle of the planned line

    func testAnEarlierOneOfThePlannedLineGivesItsOwnTimes() throws {
        var m = townOfThe12()
        let asked = m.f.trip.journey.asked(), before = m.f.trip.rides[0]
        let planned = try XCTUnwrap(before.to.live(arrival: true)), end = m.f.trip.end
        XCTAssertEqual(planned, dep + 960)
        ride(&m, to: 50)
        XCTAssertTrue(m.f.trip.ride(0, with: other(id: "trip-12b"), at: Date(timeIntervalSince1970: m.now)))
        m.f.tell(now: m.now)
        let r = m.f.trip.rides[0]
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
        m.f.took(
            SaidStandIn.refresh([asked], [late]),
            to: .init(journey: asked, asks: [.init(ride: 0, leg: 0, trip: "trip-12", date: "2026-12-08")]),
            at: dep + 98
        )
        m.f.tell(now: dep + 98)
        XCTAssertEqual(m.f.trip.rides[0].to.live(arrival: true), dep + 360)
        XCTAssertNil(m.f.trip.rides[0].trouble())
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
