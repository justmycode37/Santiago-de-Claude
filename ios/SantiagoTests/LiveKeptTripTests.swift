// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// What must not go wrong when the journey followed is another one, or the app was ended.
final class LiveKeptTripTests: XCTestCase {
    private typealias T = Town
    private let start = Town.noon

    private func traveller(_ line: String) -> Traveller {
        let q = T.stop(1, "q", "Bern", T.at(300, 0), at: start + 360), r = T.stop(3, "r", "Ostring", T.at(4300, 0), at: start + 760)
        return Traveller([T.walk(.access, [T.at(0, 0), T.at(300, 0)], dep: start + 60, seconds: 230, to: q), T.ride(line, q, r),
                          T.walk(.egress, [T.at(4300, 0), T.at(4300, 200)], dep: start + 760, seconds: 154, from: r)], to: "Home", pin: T.at(4300, 200))
    }

    func testTheKeptTripIsFoundAgainUntilItIsOver() throws {
        let suite = "live-kept-trip-tests", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(KeptTrip(defaults))
        let end = JourneyEnd(title: "Home", latitude: 47, longitude: 7.5)
        let k = KeptTrip(journey: SharedJourney(from: end, to: end, arriveBy: false, at: Int(start), rides: "a@b"), end: start + 900)
        k.keep(defaults)
        XCTAssertEqual(KeptTrip(defaults), k)
        XCTAssertTrue(k.isUnderWay(now: start))
        XCTAssertFalse(k.isUnderWay(now: start + 900))
        KeptTrip.forget(defaults)
        XCTAssertNil(KeptTrip(defaults))
    }

    func testTheTripIsKeptWithItsVia() throws {
        let home = JourneyEnd(title: "Home", latitude: 47, longitude: 7.5), pin = JourneyEnd(title: "Pin", latitude: 46.9, longitude: 7.4)
        let trip = FollowedTrip(from: pin, startsHere: true, to: home, vias: [JourneyVia(place: pin, stayS: 900)])
        let journey = SharedJourney(from: pin, to: home, arriveBy: false, at: Int(start), rides: "a@b")
        let k = KeptTrip(journey: journey, end: start + 900, trip: trip), data = try JSONEncoder().encode(k)
        XCTAssertEqual(try JSONDecoder().decode(KeptTrip.self, from: data), k)
        var old = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        // one kept when a trip had one via
        var single = try XCTUnwrap(old["trip"] as? [String: Any])
        single["via"] = try XCTUnwrap((single["via"] as? [Any])?.first)
        old["trip"] = single
        XCTAssertEqual(try JSONDecoder().decode(KeptTrip.self, from: JSONSerialization.data(withJSONObject: old)), k)
        // one kept by the app before there was the trip with it
        old["trip"] = nil
        XCTAssertEqual(try JSONDecoder().decode(KeptTrip.self, from: JSONSerialization.data(withJSONObject: old)), KeptTrip(journey: journey, end: start + 900))
    }

    func testTheWayAheadStartsWhereTheyAre() {
        let m = traveller("10"), home = JourneyEnd(title: "Home", latitude: 47, longitude: 7.5), pin = JourneyVia(place: home, stayS: 600)
        let trip = FollowedTrip(from: home, to: home, vias: [pin])
        // without a position it starts where it did
        XCTAssertEqual(trip.ahead(on: m.f.trip, place: nil, here: nil, been: 0, now: m.now), trip)
        let on = trip.ahead(on: m.f.trip, place: StepPlace(i: 0, kmIn: 0), here: T.at(100, 0), been: 1, now: m.now)
        XCTAssertTrue(on.startsHere)
        XCTAssertEqual(on.from?.latitude, T.at(100, 0).latitude)
        XCTAssertEqual(on.to, home)
        XCTAssertEqual(on.vias, [], "they have been there")
    }

    func testLiveTimesOfAnotherJourneyAreNotTaken() {
        var m = traveller("10")
        let other = traveller("99").f.trip.rides[0].legs[0]
        var t = Kante_V1_Trip()
        (t.tripID, t.serviceDate, t.line, t.calls, t.cancelled) = (other.tripID, other.serviceDate, other.line, [other.from, other.to], true)
        let before = m.f.trip
        _ = m.f.took([(ask: .init(ride: 0, leg: 0, trip: other.tripID, date: other.serviceDate), trip: t),
                      (ask: .init(ride: 7, leg: 0, trip: other.tripID, date: other.serviceDate), trip: t),
                      (ask: .init(ride: 0, leg: 3, trip: other.tripID, date: other.serviceDate), trip: nil)], now: m.now)
        XCTAssertNil(m.f.trip.rides[0].trouble())
        XCTAssertEqual(m.f.trip.steps.count, before.steps.count)
        m.live { $0.cancelled = true }
        XCTAssertEqual(m.f.trip.rides[0].trouble(), .cancelled, "its own are")
    }

    func testAWalkForAStepThatIsNotThereIsLeft() {
        var m = traveller("10")
        let ways = m.f.trip.steps.map(\.lines.count), w = T.walk(.direct, [T.at(0, 0), T.at(300, 0)], dep: start, seconds: 200).walk
        m.f.rewalked([(step: 40, walk: w), (step: 1, walk: w)], watch: &m.watch, now: m.now)
        XCTAssertEqual(m.f.trip.steps.map(\.lines.count), ways)
    }
}
