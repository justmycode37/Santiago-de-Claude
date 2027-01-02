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
        let leg = m.f.trip.journey.planned[1].ride
        m.hear(.with {
            ($0.tripID, $0.serviceDate, $0.line, $0.calls) = (leg.tripID, leg.serviceDate, leg.line, [leg.from, leg.to])
        }, ride: 0)
        XCTAssertEqual(m.f.trip.steps[0].walkS, 230, "the one that was planned")
        let kept = try XCTUnwrap(KeptJourney(m.f.trip, withLive: true)?.timeline(to: "Home"))
        XCTAssertEqual(try XCTUnwrap(end(kept)), 300, accuracy: 1)
        XCTAssertEqual(kept.steps[0].walkS, 230)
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
            plain.hear([said], at: start)
            XCTAssertEqual(plain.rides[0].stops.map(\.seq), hasMoreStops ? [2, 3, 4] : [2, 4])
            let kept = try XCTUnwrap(try XCTUnwrap(KeptJourney(plain, withLive: true)).timeline(to: "S4"))
            let small = try XCTUnwrap(kept.rides[0].live[0].trip)
            XCTAssertEqual(small.calls.map(\.seq), [2, 3, 4, 5], "with the one after they get off")
            XCTAssertEqual(small.geometry, "")
            XCTAssertEqual(small.path.isEmpty, !hasMoreStops)
            XCTAssertEqual(kept.rides[0].stops, plain.rides[0].stops)
            XCTAssertEqual(kept.end, plain.end)
            XCTAssertEqual(kept.steps[0].stopAt, plain.steps[0].stopAt)
            XCTAssertEqual(kept.steps[0].line.count, plain.steps[0].line.count)
            XCTAssertTrue(kept.steps[0].line.count > 2, "along its own way")
        }
    }

    /// Written by the version of December 2026: the 10 two minutes late, and another 10, five minutes later, in its place.
    private static let earlier = (late: #"""
    {"at":818420400,"extraMin":0,"heard":[{"at":818420460,"leg":0,"ride":0,"trip":"Cgd0cmlwLTEwEgoyMDI2LTEyL\#
    TA4Gg4KAjEwEgFCGAMiA1NCQjIvCAESHQoBcRoEc3Q6cSIEQmVybkIKDcjF+xsV6u5vBEgDIJDK39gGMJjJ39gGUAEyMggDEiAKAXIaB\#
    HN0OnIiB09zdHJpbmdCCg3IxfsbFVX5dwRIAxigzd/YBiiozN/YBlABcgIIAg=="}],"held":"ChASDggBEOzG39gGGOYBIKsCCicKJ\#
    QoHdHJpcC0xMBIKMjAyNi0xMi0wOBgBIAMomMnf2AYwqMzf2AYKEBIOCAMQqMzf2AYYmgEgxwE=","record":"CgFqEOzG39gGGMLN3\#
    9gGINYGQmUSYwgBEgwSCg3IxfsbFYhUbwQaKxIKDcjF+xsV6u5vBBodCgFxGgRzdDpxIgRCZXJuQgoNyMX7GxXq7m8ESAMg7Mbf2AYo0\#
    sjf2AYw5gE4qwKqARFve2FuflpvZ2l8bEM/Y2VsQUKSAQqPAQoOCgIxMBIBQhgDIgNTQkISB09zdHJpbmciB3RyaXAtMTAqCjIwMjYtM\#
    TItMDgyLQgBEh0KAXEaBHN0OnEiBEJlcm5CCg3IxfsbFerubwRIAyCYyd/YBjCYyd/YBjowCAMSIAoBchoEc3Q6ciIHT3N0cmluZ0IKD\#
    cjF+xsVVfl3BEgDGKjM39gGKKjM39gGQmgSZggDEi4SCg3IxfsbFVX5dwQaIAoBchoEc3Q6ciIHT3N0cmluZ0IKDcjF+xsVVfl3BEgDG\#
    gwSCg0KDPwbFVX5dwQgqMzf2AYows3f2AYwmgE4xwGqARFve2FuflppdHt+bUNjY2JAP1ooCOTH39gGEMrJ39gGGKzO39gGIKDN39gGK\#
    AIyDAgBEAEiAhACKgIQAg==","rides":"st:q|1796727960|st:r|10","ways":[]}
    """#, other: #"""
    {"at":818420400,"extraMin":0,"heard":[{"at":818420400,"leg":0,"ride":0,"trip":"CgVidXMtMhIKMjAyNi0xMi0wO\#
    BoOCgIxMBIBQhgDIgNTQkIyLwgLEh0KAXEaBHN0OnEiBEJlcm5CCg3IxfsbFerubwRIAyDEy9/YBjCYyd/YBlABMjIIDRIgCgFyGgRzd\#
    DpyIgdPc3RyaW5nQgoNyMX7GxVV+XcESAMY1M7f2AYoqMzf2AZQAXICCAI="}],"held":"ChASDggBEOzG39gGGOYBIKsCCicKJQoHd\#
    HJpcC0xMBIKMjAyNi0xMi0wOBgBIAMomMnf2AYwqMzf2AYKEBIOCAMQqMzf2AYYmgEgxwE=","record":"CgFqEOzG39gGGMLN39gGI\#
    NYGQmUSYwgBEgwSCg3IxfsbFYhUbwQaKxIKDcjF+xsV6u5vBBodCgFxGgRzdDpxIgRCZXJuQgoNyMX7GxXq7m8ESAMg7Mbf2AYo0sjf2\#
    AYw5gE4qwKqARFve2FuflpvZ2l8bEM/Y2VsQUKlAQqiAQoOCgIxMBIBQhgDIgNTQkIiBWJ1cy0yKgoyMDI2LTEyLTA4Mi8ICxIdCgFxG\#
    gRzdDpxIgRCZXJuQgoNyMX7GxXq7m8ESAMgxMvf2AYwmMnf2AZQAToyCA0SIAoBchoEc3Q6ciIHT3N0cmluZ0IKDcjF+xsVVfl3BEgDG\#
    NTO39gGKKjM39gGUAFKEm97YW5+WnNtdn5sQz91ZWRfQJ0BAAC0QkJoEmYIAxIuEgoNyMX7GxVV+XcEGiAKAXIaBHN0OnIiB09zdHJpb\#
    mdCCg3IxfsbFVX5dwRIAxoMEgoNCgz8GxVV+XcEIKjM39gGKMLN39gGMJoBOMcBqgERb3thbn5aaXR7fm1DY2NiQD9aGAjsxt/YBhDSy\#
    N/YBhi0zd/YBiCozN/YBg==","rides":"st:q|1796727960|st:r|10","ways":[]}
    """#)
    func testAJourneyKeptByTheVersionBeforeStillOpens() throws {
        func open(_ kept: String, trip: String, by late: Double, end: Double) throws {
            let k = try JSONDecoder().decode(KeptJourney.self, from: Data(kept.utf8))
            XCTAssertTrue(k.isWithLive)
            // (and as it is written from now on)
            for k in [k, try JSONDecoder().decode(KeptJourney.self, from: JSONEncoder().encode(k))] {
                let t = try XCTUnwrap(k.timeline(to: "Home", expected: traveller("10").f.trip.journey.ridesKey)),
                    ride = t.rides[0]
                XCTAssertEqual(ride.legs[0].tripID, trip)
                XCTAssertEqual(ride.from.expectedDep, UInt32(start + 360 + late))
                XCTAssertEqual(ride.to.expectedArr, UInt32(start + 760 + late))
                XCTAssertEqual(t.end, start + end)
                let asked = try XCTUnwrap(t.asked.legs.compactMap { if case .ride(let r)? = $0.kind { r } else { nil } }
                    .first)
                XCTAssertEqual([asked.tripID, "\(asked.lastDep)"], [trip, "\(Int(start + 360 + late))"])
                XCTAssertEqual(asked.dep, UInt32(start + 360), "as it was planned")
            }
        }
        try open(Self.earlier.late, trip: "trip-10", by: 120, end: 1020)
        try open(Self.earlier.other, trip: "bus-2", by: 300, end: 1200)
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
            journey: SharedJourney(from: end, to: end, arriveBy: false, at: Int(start), rides: "st:a|1|st:b|1"),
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
            journey: SharedJourney(from: end, to: end, arriveBy: false, at: Int(start), rides: "st:a|1|st:b|1"),
            end: start + 900
        )
        k.keep(defaults)
        XCTAssertEqual(KeptTrip(defaults), k)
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
        let journey = SharedJourney(from: pin, to: home, arriveBy: false, at: Int(start), rides: "st:a|1|st:b|1")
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
        m.f.trip.take(answer: SaidStandIn.refresh([m.f.trip.asked], [t]), at: m.now)
        m.f.tell(now: m.now)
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
        for i in [40, 1] { m.f.trip.answer(i, w, asked: m.f.trip) }
        m.f.tell(now: m.now)
        XCTAssertEqual(m.f.trip.steps.map(\.lines.count), ways)
    }
}
