// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// What must not go wrong when the journey followed is another one, or the app was ended.
final class LiveKeptTripTests: XCTestCase {
    private typealias T = Town
    private let start = Town.noon

    private func traveller(_ line: String) -> Traveller {
        let q = T.stop(1, "q", "Bern", T.at(300, 0), at: start + 360), r = T.stop(
            3,
            "r",
            "Ostring",
            T.at(4300, 0),
            at: start + 760
        )
        return Traveller(
            [T.walk(.access, [T.at(0, 0), T.at(300, 0)], dep: start + 60, seconds: 230, to: q), T.ride(line, q, r),
             T.walk(.egress, [T.at(4300, 0), T.at(4300, 200)], dep: start + 760, seconds: 154, from: r)],
            to: "Home",
            pin: T.at(4300, 200)
        )
    }

    /// The bus leaves from another stop, the walk goes there, and then it is the first one again: the app ended before that walk was there does not go on
    /// with the one to the other stop.
    func testAWalkToAPlatformThatIsNoMoreIsNotKept() throws {
        var m = traveller("10")
        func moved(_ x: Double) {
            m.live { $0.calls[0].quay.pos = Kante_V1_Coord(T.at(x, 0)); $0.calls[0].quay.label = x == 300 ? "" : "B" }
        }
        func end(_ t: JourneyTimeline?) -> Double? {
            t?.steps[0].lines.last?.last.map { T.en($0).e }
        }
        moved(400)
        XCTAssertTrue(m.f.trip.steps[0].routed)
        XCTAssertEqual(
            try XCTUnwrap(end(KeptJourney(m.f.trip, withLive: true)?.timeline(to: "Home"))),
            400,
            accuracy: 1
        )
        // (no walk comes for the way back)
        let leg = m.f.trip.rides[0].legs[0]
        _ = m.f.took([(ask: .init(ride: 0, leg: 0, trip: leg.tripID, date: leg.serviceDate), trip: .with {
            ($0.tripID, $0.serviceDate, $0.line, $0.calls) = (leg.tripID, leg.serviceDate, leg.line, [leg.from, leg.to])
        })], now: m.now)
        XCTAssertNil(m.f.trip.steps[0].parts)
        let kept = try XCTUnwrap(KeptJourney(m.f.trip, withLive: true)?.timeline(to: "Home"))
        XCTAssertEqual(try XCTUnwrap(end(kept)), 300, accuracy: 1)
        XCTAssertEqual(kept.steps[0].walkS, 230)
    }

    /// One fix far from the trip may be wrong: only two good ones that agree, some seconds apart, say that they are somewhere else.
    func testOneWrongFixDoesNotSayTheyAreElsewhere() throws {
        func fix(_ n: Double, _ s: Double, accuracy: Double = 20) -> CLLocation {
            CLLocation(
                coordinate: T.at(0, n),
                altitude: 0,
                horizontalAccuracy: accuracy,
                verticalAccuracy: 5,
                timestamp: Date(timeIntervalSince1970: start + s)
            )
        }
        let t = traveller("10").f.trip
        let kept = KeptTrip(
            journey: SharedJourney(from: JourneyEnd(
                title: "a",
                latitude: T.at(0, 0).latitude,
                longitude: T.at(0, 0).longitude
            ), to: JourneyEnd(title: "Home", latitude: T.at(4300, 200).latitude, longitude: T.at(4300, 200).longitude),
            arriveBy: false, at: Int(start), rides: "x"),
            end: t.end,
            plan: KeptJourney(t, withLive: true)
        )
        func take(_ fixes: CLLocation...) -> KeptTrip.Check.Answer {
            var check = KeptTrip.Check(kept), last = KeptTrip.Check.Answer.open
            for f in fixes where last == .open && KeptTrip.isGood(f, at: f.timestamp) { last = check.take(
                f,
                isAway: kept.elsewhere(f, at: f.timestamp)
            ) }
            return last
        }
        XCTAssertEqual(take(fix(20_000, 0)), .open, "one alone")
        XCTAssertEqual(take(fix(20_000, 0), fix(20_000, 0), fix(20_005, 2)), .open, "the same once more")
        XCTAssertEqual(take(fix(20_000, 0, accuracy: 80), fix(20_000, 10, accuracy: 80)), .open, "both rough")
        XCTAssertEqual(take(fix(20_000, 0), fix(5, 8)), .onIt, "the first was wrong")
        XCTAssertEqual(take(fix(20_000, 0), fix(60_000, 8)), .open, "they do not agree")
        XCTAssertEqual(take(fix(20_000, 0), fix(20_010, 8)), .elsewhere)
        XCTAssertEqual(take(fix(20_000, 0), fix(20_250, 8)), .elsewhere, "in a car")
    }

    /// What was heard live is kept without its line, and says the same: the stops, their times, and the way the train takes. With a stop the plan has not,
    /// the line is kept, for only that says where the stop is on it.
    func testWhatWasHeardIsKeptWithoutItsLine() throws {
        let t = UInt32(start), at = (0 ..< 7).map { T.at(Double($0) * 1000, 0) }
        func call(_ i: Int) -> Kante_V1_StopCall {
            Fx.call(
                UInt32(i),
                "S\(i)",
                label: "1",
                arr: t + UInt32(i) * 300,
                dep: t + UInt32(i) * 300 + 60,
                pos: at[i]
            )
        }
        var leg = Fx.ride("ic", line: Fx.ic, headsign: "S6", from: call(2), to: call(4))
        leg.ride.path = Polyline.encode([at[2], at[3], at[4]])
        leg.ride.pathAt = [0, 2]
        var said = Kante_V1_Trip.with {
            ($0.tripID, $0.serviceDate, $0.line) = ("ic", leg.ride.serviceDate, leg.ride.line)
            ($0.path, $0.pathAt, $0.geometry) = (Polyline.encode(at), (0 ..< 7).map(UInt32.init), Polyline.encode(at))
            $0.calls = (0 ..< 7).map { i in var c = call(i); c.arr += 120; c.dep += 120; c.live = true; return c }
            $0.liveInfo.state = .predicted
        }
        for hasMoreStops in [false, true] {
            said.calls[3].skipped = !hasMoreStops
            var plain = JourneyTimeline(Journey(Fx.journey("a", [leg])), destination: "S4")
            plain.take(plain.toAsk(now: start).map { ($0, said) }, at: Date(timeIntervalSince1970: start))
            XCTAssertEqual(plain.rides[0].stops.map(\.seq), hasMoreStops ? [2, 3, 4] : [2, 4])
            let small = try XCTUnwrap(plain.rides[0].live[0].trip).kept(for: leg.ride)
            XCTAssertEqual(small.calls.map(\.seq), [2, 3, 4, 5], "with the one after they get off")
            XCTAssertEqual(small.geometry, "")
            XCTAssertEqual(small.path.isEmpty, !hasMoreStops)
            let kept = try XCTUnwrap(try XCTUnwrap(KeptJourney(plain, withLive: true)).timeline(to: "S4"))
            XCTAssertEqual(kept.rides[0].stops, plain.rides[0].stops)
            XCTAssertEqual(kept.end, plain.end)
            let ways = [plain, kept].compactMap { $0.rides[0].way() }
            XCTAssertEqual(ways.count, 2)
            XCTAssertEqual(ways.first?.stopAt, ways.last?.stopAt)
            XCTAssertEqual(ways.first?.path.count, ways.last?.path.count)
        }
    }

    /// SwiftUI hears of each change of the defaults on the thread that makes it, and waits there for a lock the main thread holds while the app goes to the background:
    /// a trip written on another thread, and waited for by the main one, stood still for ever (version 15).
    func testAFollowedTripIsKeptWithoutTheMainThreadWaitingForWhoeverHearsOfIt() async throws {
        let suite = "live-kept-trip-lock-tests", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        nonisolated final class Screen: @unchecked Sendable {
            let lock = NSRecursiveLock()
            var stood = 0, heard = 0
            func hears() {
                guard lock.lock(before: Date() + 1) else { return stood += 1 } // (SwiftUI would wait for ever)
                heard += 1
                lock.unlock()
            }
        }
        let screen = Screen(), centre = NotificationCenter.default
        let watch = centre
            .addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: nil) { _ in
                screen.hears()
            }
        defer { centre.removeObserver(watch) }
        let end = JourneyEnd(title: "Home", latitude: 47, longitude: 7.5)
        let k = KeptTrip(
            journey: SharedJourney(from: end, to: end, arriveBy: false, at: Int(start), rides: "a@b"),
            end: start + 900
        )
        // the app goes to the background
        screen.lock.withLock {
            k.keep(defaults)
            KeptTrip.settle()
        }
        XCTAssertEqual(screen.stood, 0)
        XCTAssertEqual(screen.heard, 1)
        XCTAssertNotNil(defaults.data(forKey: KeptTrip.key), "written before the app may be ended")
        // followed on, it is written by itself
        defaults.removeObject(forKey: KeptTrip.key)
        k.keep(defaults)
        for _ in 0 ..< 200
            where defaults.data(forKey: KeptTrip.key) == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(defaults.data(forKey: KeptTrip.key))
        XCTAssertEqual(screen.stood, 0)
        // and what is forgotten does not come back
        k.keep(defaults)
        KeptTrip.forget(defaults)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(defaults.data(forKey: KeptTrip.key))
    }

    func testTheKeptTripIsFoundAgainUntilItIsOver() throws {
        let suite = "live-kept-trip-tests", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(KeptTrip(defaults))
        let end = JourneyEnd(title: "Home", latitude: 47, longitude: 7.5)
        let k = KeptTrip(
            journey: SharedJourney(from: end, to: end, arriveBy: false, at: Int(start), rides: "a@b"),
            end: start + 900
        )
        k.keep(defaults)
        XCTAssertEqual(KeptTrip(defaults), k)
        XCTAssertTrue(k.isUnderWay(now: start))
        XCTAssertFalse(k.isUnderWay(now: start + 900))
        KeptTrip.forget(defaults)
        XCTAssertNil(KeptTrip(defaults))
        // made away from the main thread, one after the other, and read or forgotten only then
        nonisolated final class Seen: @unchecked Sendable { var isMain: [Bool] = [] }
        let seen = Seen()
        for i in 1 ... 20 {
            KeptTrip.keep(defaults) {
                seen.isMain.append(Thread.isMainThread)
                var later = k
                later.end = Double(i)
                return later
            }
        }
        XCTAssertEqual(KeptTrip(defaults)?.end, 20)
        XCTAssertEqual(seen.isMain, Array(repeating: false, count: 20))
        k.keep(defaults)
        KeptTrip.forget(defaults)
        XCTAssertNil(KeptTrip(defaults))
    }

    func testTheTripIsKeptWithItsVia() throws {
        let home = JourneyEnd(title: "Home", latitude: 47, longitude: 7.5), pin = JourneyEnd(
            title: "Pin",
            latitude: 46.9,
            longitude: 7.4
        )
        let trip = FollowedTrip(from: pin, startsHere: true, to: home, via: JourneyVia(place: pin, stayS: 900))
        let journey = SharedJourney(from: pin, to: home, arriveBy: false, at: Int(start), rides: "a@b")
        let k = KeptTrip(journey: journey, end: start + 900, trip: trip), data = try JSONEncoder().encode(k)
        XCTAssertEqual(try JSONDecoder().decode(KeptTrip.self, from: data), k)
        for asked in [JourneyTimeQuery(), JourneyTimeQuery(arriveBy: true, date: Date(timeIntervalSince1970: start))] {
            var timed = k
            timed.asked = asked
            XCTAssertEqual(try JSONDecoder().decode(KeptTrip.self, from: JSONEncoder().encode(timed)).asked, asked)
        }
        // one kept by the app before there was the trip with it
        var old = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["trip"] = nil
        XCTAssertEqual(
            try JSONDecoder().decode(KeptTrip.self, from: JSONSerialization.data(withJSONObject: old)),
            KeptTrip(journey: journey, end: start + 900)
        )
    }

    func testTheWayAheadStartsWhereTheyAre() {
        let m = traveller("10"), home = JourneyEnd(title: "Home", latitude: 47, longitude: 7.5), pin = JourneyVia(
            place: home,
            stayS: 600
        )
        let trip = FollowedTrip(from: home, to: home, via: pin)
        // without a position it starts where it did
        XCTAssertEqual(trip.ahead(on: m.f.trip, place: nil, here: nil, now: m.now), trip)
        let on = trip.ahead(on: m.f.trip, place: StepPlace(i: 0, kmIn: 0), here: T.at(100, 0), been: 1, now: m.now)
        XCTAssertTrue(on.startsHere)
        XCTAssertEqual(on.from?.latitude, T.at(100, 0).latitude)
        XCTAssertEqual(on.to, home)
        XCTAssertNil(on.via, "they have been there")
    }

    func testLiveTimesOfAnotherJourneyAreNotTaken() {
        var m = traveller("10")
        let other = traveller("99").f.trip.rides[0].legs[0]
        var t = Kante_V1_Trip()
        (t.tripID, t.serviceDate, t.line, t.calls, t.cancelled) = (
            other.tripID,
            other.serviceDate,
            other.line,
            [other.from, other.to],
            true
        )
        let before = m.f.trip
        _ = m.f.took([(ask: .init(ride: 0, leg: 0, trip: other.tripID, date: other.serviceDate), trip: t),
                      (ask: .init(ride: 7, leg: 0, trip: other.tripID, date: other.serviceDate), trip: t),
                      (ask: .init(ride: 0, leg: 3, trip: other.tripID, date: other.serviceDate), trip: nil)],
                     now: m.now)
        XCTAssertNil(m.f.trip.rides[0].trouble())
        XCTAssertEqual(m.f.trip.steps.count, before.steps.count)
        m.live { $0.cancelled = true }
        XCTAssertEqual(m.f.trip.rides[0].trouble(), .cancelled, "its own are")
    }

    func testAWalkForAStepThatIsNotThereIsLeft() {
        var m = traveller("10")
        let ways = m.f.trip.steps.map(\.lines.count), w = T.walk(
            .direct,
            [T.at(0, 0), T.at(300, 0)],
            dep: start,
            seconds: 200
        ).walk
        m.f.rewalked([(step: 40, walk: w), (step: 1, walk: w)], watch: &m.watch, now: m.now)
        XCTAssertEqual(m.f.trip.steps.map(\.lines.count), ways)
    }
}
