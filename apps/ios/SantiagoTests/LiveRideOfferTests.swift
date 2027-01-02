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

}
