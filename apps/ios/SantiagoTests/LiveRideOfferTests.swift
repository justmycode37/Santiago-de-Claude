// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// On another vehicle than planned: what the rules are told of it, and what the offer says. When it is offered is tested in ride.rs.
final class LiveRideOfferTests: XCTestCase {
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

    /// How the vehicle that a ride goes by now went to the one planned.
    private var which: FollowWire.Which?
    /// Rides north at 10 m/s from the departure on, fixes every 2 s, and answers what the rules ask for with `found` and `journey`.
    private func ride(_ m: inout Traveller, to: Int, found: Kante_V1_Trip, journey: Journey?) -> [String] {
        var taken: [String] = []
        m.f.host.offers = true
        for k in 0 ..< to {
            m.now = dep + Double(k) * 2
            let fix = LiveFix(coordinate: at(0, Double(k) * 20), accuracy: 8, time: m.now * 1000, speed: 10)
            var next = m.f.tell(fixes: [fix], now: m.now)
            while let reply = next {
                next = nil
                if let r = reply.replace, let n = m.f.trip.steps[r.step].ride {
                    taken.append(r.key)
                    which = r.which
                    m.f.ride(n, with: found, at: m.now, now: m.now)
                }
                if let look = reply.look {
                    next = m.f.tell(.init(trips: .init(id: look.id, trips: [.init(found)])), now: m.now)
                } else if let plan = reply.plan {
                    next = m.f.tell(.init(way: .init(id: plan.id, way: journey.map(FollowWire.Way.init))), now: m.now)
                }
            }
        }
        return taken
    }

    /// Planned: the 12 to the north, ten minutes later than the one they are on, and there either the walk to the end or a change to the 20.
    private func townOfThe12(_ late: Double = 600, change: Bool = false) -> Traveller {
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
        var m = town()
        let way = onward(arrives: dep + 900)
        XCTAssertEqual(ride(&m, to: 50, found: other(), journey: way), [])
        XCTAssertEqual(try XCTUnwrap(m.f.view?.offer).key, "trip-12|2026-12-08")
        let words = RideOfferText(way, trip: other(), which: .another, on: m.f, now: m.now)
        XCTAssertEqual(words.title, "Looks like you’re on the 12 to Länggasse")
        XCTAssertEqual(words.body, "Update the route? Arrive \(Guidance.clock(dep + 900)) (6 min later)")
        XCTAssertEqual(words.accept, "Update route")
        m.f.tell(.init(dismiss: true), now: m.now)
        XCTAssertNil(m.f.view?.offer)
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
        let words = RideOfferText(again, trip: trip, which: .later, on: m.f, now: dep)
        XCTAssertEqual(words.title, "Looks like you’re on a later 10")
        XCTAssertEqual(words.accept, "Update times")
        trip.tripID = "trip-10"
        XCTAssertEqual(RideOfferText(again, trip: trip, which: .another, on: m.f, now: dep).title, "Still on the 10?")
    }

    /// What was said with a message that the rules refused is said again where that is possible, and else has an end that they tell of.
    func testWhatTheRulesRefuseIsNotLostInSilence() throws {
        var m = town()
        _ = ride(&m, to: 50, found: other(), journey: onward(arrives: dep + 900))
        let id = try XCTUnwrap(m.f.view?.offer).id, pin = m.f.destination
        XCTAssertEqual(m.f.tell(.init(accept: .init(id: id)), now: m.now)?.accepted, true)
        let fix = LiveFix(coordinate: at(0, 1000), accuracy: 8, time: (m.now + 2) * 1000, speed: 10)
        m.f.destination = .init(latitude: .nan, longitude: 7)
        XCTAssertNil(m.f.tell(.init(refresh: .init(id: id)), fixes: [fix], now: m.now + 2))
        XCTAssertNotEqual(m.f.taken, fix)
        m.f.destination = pin
        let next = try XCTUnwrap(m.f.tell(now: m.now + 3))
        XCTAssertTrue(next.lost)
        XCTAssertEqual(m.f.taken, fix)
        XCTAssertEqual(m.f.tell(now: m.now + 4)?.lost, false, "once")
    }

    // MARK: Another vehicle of the planned line

    func testAnEarlierOneOfThePlannedLineGivesItsOwnTimes() throws {
        var m = townOfThe12()
        let asked = m.f.trip.journey.asked(), before = m.f.trip.rides[0]
        let planned = try XCTUnwrap(before.to.live(arrival: true)), end = m.f.trip.end
        XCTAssertEqual(planned, dep + 960)
        XCTAssertEqual(ride(&m, to: 50, found: other(id: "trip-12b"), journey: nil), ["trip-12b|2026-12-08"], "once")
        let r = m.f.trip.rides[0]
        XCTAssertNil(m.f.view?.offer, "nothing comes after it")
        XCTAssertEqual(
            RideOfferText.title(before.line, try XCTUnwrap(which)),
            "Looks like you’re on an earlier 12"
        )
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

    func testTheWayOnAfterAnotherOneOfTheirLineIsOffered() {
        var m = townOfThe12(change: true)
        let way = onward(arrives: dep + 700)
        XCTAssertEqual(ride(&m, to: 60, found: other(id: "trip-12b"), journey: way), ["trip-12b|2026-12-08"])
        XCTAssertEqual(m.f.view?.offer?.taken, true)
        let trip = other(id: "trip-12b")
        let words = RideOfferText(way, trip: trip, which: .earlier, isTaken: true, on: m.f, now: m.now)
        XCTAssertEqual(words.title, "Looks like you’re on an earlier 12")
        XCTAssertEqual(words.body, "Update the route? Arrive \(Guidance.clock(dep + 700)) (17 min earlier)")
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
