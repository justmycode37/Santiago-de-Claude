// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// The notice at their stop itself: on every ride, once, by where the vehicle is as far as anybody knows, and always before "You have arrived".
final class GetOffNowTests: XCTestCase {
    private typealias T = Town
    override func setUpWithError() throws {
        try RulesDoor.open()
    }
    private let t0 = Town.noon

    /// The tram 3 at minute 10, by a stop between, there at 20.
    private func trip(isLive: Bool = false) -> Traveller {
        var m = Traveller([T.ride(
            "3",
            T.stop(1, "a", "Bern", T.at(0, 0), at: t0 + 600, live: isLive),
            T.stop(3, "c", "Wabern", T.at(4000, 0), at: t0 + 1200, live: isLive),
            via: [T.stop(2, "b", "Zytglogge", T.at(2000, 0), at: t0 + 900, live: isLive)]
        )], to: "Wabern")
        m.now = t0
        return m
    }
    private func off(_ m: Traveller) -> OwnTracker.GotOff {
        .init(id: "a", seq: 3, t: m.now, place: nil, sigma: 20)
    }
    private func say(_ o: [NoticeOrder]) -> [String] {
        o.map { switch $0 {
        case .book(let n): "\(n.id.hasPrefix(GetOffNow.prefix) ? "now" : "next") \(n.at.map { String(Int($0 - t0)) } ?? "at once")"
        case .cancel(let id): "-\(id.hasPrefix(GetOffNow.prefix) ? "now" : "next")"
        } }
    }
    /// Both, as the app does it with each look.
    private func look(_ r: inout TripReminders, _ m: Traveller, stands: (String, Int)? = nil) -> [String] {
        say(r.syncStops(m.f, wanted: true, now: m.now) + r.syncOffs(m.f, wanted: true, stands: stands, now: m.now))
    }
    /// Along the line to a metre of it, at so many m/s.
    private func ride(_ m: inout Traveller, _ r: inout TripReminders, from: Double, to: Double,
                      _ v: Double) -> [String]
    {
        var out: [String] = [], at = from
        while at < to { at = min(to, at + v); m.fix(at, 0, m.now + 1, speed: v, course: 90); out += look(&r, m) }
        return out
    }

    func testBothComeOnARide() {
        var m = trip(), r = TripReminders()
        XCTAssertEqual(look(&r, m), ["next 1110", "now 1192"])
        XCTAssertEqual(look(&r, m), [], "booked")
        m.now = t0 + 1130
        var said = ride(&m, &r, from: 3500, to: 3990, 12)
        // (the first has come by its time; the second is put right as the tram goes, a few times, and comes as it brakes for the stop)
        XCTAssertEqual(said.suffix(2), ["now at once", "-next"])
        let moved = said.dropLast(2).compactMap { Double($0.dropFirst(4)) }
        XCTAssertEqual(moved.count, said.count - 2, "\(said)")
        XCTAssertLessThan(moved.count, 5, "\(said)")
        XCTAssertTrue(moved.allSatisfy { $0 > 1140 && $0 < 1200 }, "\(said)")
        said = ride(&m, &r, from: 3990, to: 4000, 1)
        XCTAssertEqual(said, [], "not again")
        XCTAssertEqual(look(&r, m), [], "once")
    }

    /// Five minutes late, and nobody says so: not by the clock, but where it halts.
    func testALateOneIsNotSaidByTheClock() {
        var m = trip(), r = TripReminders()
        _ = look(&r, m)
        m.now = t0 + 1100
        _ = ride(&m, &r, from: 1500, to: 1900, 5)
        m.now = t0 + 1195
        let on = ride(&m, &r, from: 1900, to: 2600, 8)
        XCTAssertFalse(on.contains("now at once"), "\(on)")
        XCTAssertNil(r.offs.rides.values.first?.came)
        XCTAssertTrue(ride(&m, &r, from: 2600, to: 3990, 12).contains("now at once"))
    }

    /// A train at 20 m/s, held for minutes five kilometres before their stop: iOS may end the app there, so it is booked for when it can be there and not for when it would crawl there.
    func testAHaltFarBeforeTheStopDoesNotPutItOff() {
        var m = Traveller([T.ride(
            "1",
            T.stop(1, "a", "Bern", T.at(0, 0), at: t0 + 600),
            T.stop(2, "b", "Thun", T.at(12000, 0), at: t0 + 1200),
            category: "S",
            mode: .rail
        )], to: "Thun"), r = TripReminders()
        m.now = t0
        _ = look(&r, m)
        m.now = t0 + 950
        _ = ride(&m, &r, from: 6800, to: 7000, 20)
        var times = 0
        for _ in 0 ..< 240 {
            m.fix(7000, 0, m.now + 1, speed: 0)
            times += look(&r, m).count { $0.hasPrefix("now") }
            let fire = r.offs.rides.values.first?.fire ?? 0
            XCTAssertGreaterThan(fire, m.now + 180, "not before it can be there")
            XCTAssertLessThan(fire, m.now + 290, "nor long after")
        }
        XCTAssertLessThan(times, 30, "not every few seconds")
        let said = ride(&m, &r, from: 7000, to: 11990, 20), there = m.now + 0.5
        // (it comes by the second it is booked for, or is said at once: either way it is there, some seconds before the train is, and once)
        let came = r.offs.rides.values.first?.came
        XCTAssertLessThanOrEqual(said.count { $0 == "now at once" }, 1)
        XCTAssertGreaterThan(there - (came ?? there), 3)
        XCTAssertLessThan(there - (came ?? 0), 15)
        XCTAssertFalse(ride(&m, &r, from: 11990, to: 12000, 2).contains { $0.hasPrefix("now") }, "not again")
        XCTAssertEqual(r.offs.rides.values.first?.came ?? came, came)
    }

    /// Held at the lights 300 m before the stop, past its time: not there, and once where it halts.
    func testItIsNotSaidAtTheLightsBeforeTheStop() {
        var m = trip(), r = TripReminders()
        m.now = t0 + 1100
        var said = ride(&m, &r, from: 3000, to: 3700, 10)
        for _ in 0 ..< 120 { m.fix(3700, 0, m.now + 1, speed: 0); said += look(&r, m) }
        XCTAssertFalse(said.contains("now at once"), "\(said)")
        XCTAssertNil(r.offs.rides.values.first?.came)
        said = ride(&m, &r, from: 3700, to: 3990, 8)
        XCTAssertEqual(said.filter { $0 == "now at once" }.count, 1)
    }

    /// Off one stop early, and home on foot from there: nobody tells them to get off now.
    func testWhoGotOffEarlyIsNotTold() {
        var m = Traveller([
            T.ride(
                "3",
                T.stop(1, "a", "Bern", T.at(0, 0), at: t0 + 600),
                T.stop(3, "c", "Wabern", T.at(4000, 0), at: t0 + 1200),
                via: [T.stop(2, "b", "Zytglogge", T.at(3400, 0), at: t0 + 1100)]
            ),
            T.walk(.egress, [T.at(4000, 0), T.at(4000, 400), T.at(3400, 400)], dep: t0 + 1200, seconds: 700)
        ], to: "Home"), r = TripReminders()
        m.now = t0 + 1050
        var said = ride(&m, &r, from: 2900, to: 3400, 10)
        for k in 1 ... 40 { m.fix(3400, 10 * Double(k), m.now + 1.5, speed: 1.4); said += look(&r, m) }
        // (they walk home to the door itself: they have arrived)
        XCTAssertEqual(m.says?.action, .arrived)
        XCTAssertFalse(said.contains("now at once"), "\(said)")
        XCTAssertNil(r.offs.rides.values.first?.came)
    }

    /// The tram has left without them. With the fixes gone after that, it still has.
    func testAMissedOneStaysAwayWithoutFixes() {
        var m = trip(), r = TripReminders()
        for k in 0 ... 30 { m.fix(-80, 0, t0 + 400 + 10 * Double(k), speed: 0) }
        m.now = t0 + 700
        m.live(state: .observed, observed: 1)
        m.fix(-80, 0, t0 + 705, speed: 0)
        // (80 m from its line they may be off their way: it is gone for them all the same)
        XCTAssertNotNil(m.f.track?.missed)
        XCTAssertTrue(m.f.hasLeftWithout(0))
        _ = look(&r, m)
        XCTAssertTrue(r.offs.ids.isEmpty)
        for t in stride(from: 710.0, to: 1300, by: 10) {
            m.wait(until: t0 + t)
            XCTAssertEqual(look(&r, m).filter { !$0.hasPrefix("-") }, [], "\(Int(t) - 705) s after the last fix")
        }
    }

    /// …nor does the timetable bring it back, on the screen or after a restart of the app.
    func testAMissedOneIsKept() throws {
        var m = trip(), r = TripReminders()
        for k in 0 ... 30 { m.fix(0, 0, t0 + 400 + 10 * Double(k), speed: 0) }
        m.now = t0 + 700
        m.live(state: .observed, observed: 1)
        m.fix(0, 0, t0 + 705, speed: 0)
        XCTAssertEqual(m.says?.action, .missed)
        _ = look(&r, m)
        for t in [720.0, 760, 850, 1000, 1190] {
            m.wait(until: t0 + t)
            XCTAssertEqual(m.says?.action, .missed, "\(t)")
        }
        let kept = try JSONDecoder().decode(TripOutcome.self, from: JSONEncoder().encode(m.f.outcome))
        XCTAssertNotNil(kept.gone)
        var again = trip()
        again.f.restore(kept)
        again.now = t0 + 1000
        XCTAssertTrue(again.f.hasLeftWithout(0))
        XCTAssertEqual(look(&r, again).filter { !$0.hasPrefix("-") }, [])
        XCTAssertEqual(again.f.outcome, kept)
    }

    /// Off the last ride a stop too soon: that is said until they are at their stop on foot, and then they have arrived.
    func testOffTheLastRideEarlyArrivesOnFoot() throws {
        var m = trip()
        m.f.restore(.init(early: m.f.trip.rides[0].legs[0].vehicle))
        for k in 0 ... 20 { m.fix(2000 + 10 * Double(k), 60, t0 + 910 + 8 * Double(k), speed: 1.3) }
        XCTAssertEqual(m.says?.action, .offRoute)
        m.wait(until: m.now + 100)
        XCTAssertEqual(m.says?.action, .offRoute, "without a position as well")
        m.fix(3700, 20, t0 + 1900, speed: 1.3)
        XCTAssertEqual(m.says?.action, .offRoute)
        m.fix(4000, 8, t0 + 2150, speed: 1.3)
        XCTAssertEqual(m.says?.action, .arrived)
        XCTAssertTrue(m.f.arrivedForGood)
    }

    /// A forecast that is wrong: by it the tram is well on its way, and they stand at the stop. Two minutes of that take no notice back.
    func testAForecastAloneTakesNothingBack() {
        var m = trip(isLive: true), r = TripReminders()
        m.f.isWatched = true
        for k in 0 ... 30 { m.fix(0, 0, t0 + 400 + 10 * Double(k), speed: 0) }
        _ = look(&r, m)
        m.now = t0 + 710
        m.live()
        for k in 0 ... 5 { m.fix(0, 0, t0 + 720 + 5 * Double(k), speed: 0) }
        XCTAssertNil(m.f.track?.missed)
        XCTAssertFalse(m.f.hasLeftWithout(0))
        XCTAssertFalse(look(&r, m).contains { $0.hasPrefix("-") })
    }

    /// By the forecast alone the tram has left without them, and they are still on the way to where it is boarded: the notices stay booked, but none tells them to get off a tram they are not in. They get into it after all, and are told at their stop.
    func testNobodyIsToldToGetOffWhatTheyWaitFor() {
        var m = Traveller([T.walk(.access, [T.at(0, -300), T.at(0, 0)], dep: t0 + 300, seconds: 240), T.ride(
            "3",
            T.stop(1, "a", "Bern", T.at(0, 0), at: t0 + 600, live: true),
            T.stop(3, "c", "Wabern", T.at(4000, 0), at: t0 + 940, live: true),
            via: [T.stop(2, "b", "Zytglogge", T.at(2000, 0), at: t0 + 770, live: true)]
        )], to: "Wabern"), r = TripReminders()
        m.now = t0 + 400
        m.f.isWatched = true
        var isMissed = false
        while m.now < t0 + 1060 {
            m.fix(0, -150, m.now + 5, speed: 0)
            if Int(m.now - t0) % 60 == 0 { m.live() }
            _ = look(&r, m)
            guard m.f.track?.missed == 1 else { continue }
            isMissed = true
            XCTAssertFalse(m.f.hasLeftWithout(1))
            XCTAssertNil(r.offs.rides.values.first?.came, "\(m.now - t0)")
            XCTAssertGreaterThan(r.offs.rides.values.first?.fire ?? 0, m.now + 10)
            XCTAssertEqual(r.offs.rides.values.first?.isOff, false)
        }
        XCTAssertTrue(isMissed)
        for k in 1 ... 15 { m.fix(0, 10 * Double(k) - 150, m.now + 5, speed: 1.4) }
        _ = ride(&m, &r, from: 0, to: 3990, 12)
        XCTAssertNil(m.f.track?.missed)
        // (by the second it is booked for or at once: as it comes in)
        XCTAssertEqual(r.offs.rides.values.first?.came ?? 0, m.now, accuracy: 15)
    }

    /// Measured leaving without them, and then no more news: it is gone for as long as they stand there. Put off after that, or with them in it, it is not.
    func testASureMissOutlivesItsNews() {
        func missed() -> Traveller {
            var m = trip()
            for k in 0 ... 30 { m.fix(0, 0, t0 + 400 + 10 * Double(k), speed: 0) }
            m.now = t0 + 700
            m.live(state: .observed, observed: 1)
            m.fix(0, 0, t0 + 705, speed: 0)
            XCTAssertTrue(m.f.hasLeftWithout(0))
            return m
        }
        var m = missed(), r = TripReminders()
        _ = look(&r, m)
        while m.now < t0 + 1060 {
            m.fix(0, 0, m.now + 5, speed: 0)
            XCTAssertTrue(m.f.hasLeftWithout(0), "\(m.now - t0)")
            XCTAssertEqual(look(&r, m), [], "\(m.now - t0)")
        }
        // (they were in it all the same)
        m = missed()
        _ = ride(&m, &r, from: 0, to: 1000, 10)
        XCTAssertFalse(m.f.hasLeftWithout(0))
        // (and it comes back: it leaves six minutes later)
        m = missed()
        for _ in 0 ..< 25 { m.fix(0, 0, m.now + 5, speed: 0) }
        m.live {
            for k in $0.calls.indices { $0.calls[k].arr += 360; $0.calls[k].dep += 360 }
        }
        m.fix(0, 0, m.now + 5, speed: 0)
        XCTAssertFalse(m.f.hasLeftWithout(0))
    }

    /// In the tram as the news comes that it leaves out the stop where they got on: both notices stay.
    func testTheBoardingStopIsLeftOutBehindThem() {
        var m = trip(), r = TripReminders()
        m.now = t0 + 640
        _ = ride(&m, &r, from: 100, to: 1500, 10)
        XCTAssertTrue(m.f.riding.contains(0))
        m.live { $0.calls[0].skipped = true }
        XCTAssertFalse(look(&r, m).contains { $0.hasPrefix("-") })
        XCTAssertFalse(r.offs.ids.isEmpty)
    }

    /// Held before the stop, one fix had them on the walk after it: it rolls on, and they are in it again, not on foot.
    func testATrainThatGoesOnHasThemAgain() {
        var m = Traveller([
            T.ride(
                "3",
                T.stop(1, "a", "Bern", T.at(0, 0), at: t0 + 600),
                T.stop(3, "c", "Wabern", T.at(4000, 0), at: t0 + 1200)
            ),
            T.walk(.transfer, [T.at(4000, 0), T.at(3900, 0), T.at(3900, 200)], dep: t0 + 1200, seconds: 240),
            T.ride(
                "9",
                T.stop(1, "d", "Wabern", T.at(3900, 200), at: t0 + 1800),
                T.stop(2, "e", "Thun", T.at(9000, 200), at: t0 + 2400)
            )
        ], to: "Thun"), r = TripReminders()
        m.now = t0 + 1130
        _ = ride(&m, &r, from: 3000, to: 3900, 12)
        XCTAssertEqual(m.f.track?.i, 0)
        for k in 0 ... 40 { m.fix(3900, 2 + 1.3 * Double(k), m.now + 1, speed: 1.3, course: 0) }
        XCTAssertEqual(m.f.track?.i, 1)
        m.f.carriedOn = 0
        m.fix(3930, 0, m.now + 5, speed: 10, course: 90)
        XCTAssertEqual(m.f.track?.i, 0)
    }

    /// The vehicle's tracker knows nothing, and they are in the last coach, 90 m behind the stop's point: it comes as the train stands there from its time on.
    func testTheLastCoachIsToldWithoutATracker() {
        var m = Traveller([T.ride(
            "1",
            T.stop(1, "a", "Bern", T.at(0, 0), at: t0 + 600),
            T.stop(2, "b", "Thun", T.at(12000, 0), at: t0 + 1200),
            category: "S",
            mode: .rail
        )], to: "Thun"), r = TripReminders()
        m.now = t0
        _ = look(&r, m)
        m.now = t0 + 950
        _ = ride(&m, &r, from: 7000, to: 11600, 20)
        // (slowly up to there, or it is told as it comes in)
        _ = ride(&m, &r, from: 11600, to: 11910, 6)
        m.now = max(m.now, t0 + 1200)
        // (the booked one comes by its time as well: what counts is that by its place it is there, and from when on)
        for k in 0 ..< 15 {
            m.fix(11910, 0, m.now + 1, speed: 0)
            _ = look(&r, m)
            XCTAssertEqual(isThere(m), k >= 8, "\(k) s")
            XCTAssertEqual(r.offs.rides.values.first?.isRight == true, k >= 8, "\(k) s")
        }
        XCTAssertNotNil(r.offs.rides.values.first?.came)
    }
    private func isThere(_ m: Traveller) -> Bool? {
        m.f.getOffs(wanted: true, now: m.now).last?.isThere
    }

    /// Two fixes at a stand are none that lasted: the first may be from the stop before, and between them it has gone on.
    func testOnlyFixesInARowSayThatItStands() {
        for gap in [100.0, 20] {
            var m = Traveller([T.ride(
                "1",
                T.stop(1, "a", "Bern", T.at(0, 0), at: t0 + 600),
                T.stop(2, "b", "Thun", T.at(12000, 0), at: t0 + 1200),
                category: "S",
                mode: .rail
            )], to: "Thun"), r = TripReminders()
            m.now = t0 + 950
            _ = ride(&m, &r, from: 7000, to: 9000, 20)
            // (100 s: at rest 2 km further back; 20 s: at the same place, and nothing between)
            m.fix(gap == 100 ? 9900 : 11910, 0, t0 + 1201, speed: 0)
            m.fix(11910, 0, t0 + 1201 + gap, speed: 0)
            XCTAssertEqual(isThere(m), false, "\(gap)")
            for _ in 0 ..< 9 { m.fix(11910, 0, m.now + 1, speed: 0) }
            XCTAssertEqual(isThere(m), true, "\(gap)")
        }
    }

    /// No fix for minutes, and the steps say that they are off the last ride: they have arrived, and the notice has come.
    func testOffTheLastRideBelowGroundIsArrived() {
        var m = trip(), r = TripReminders()
        m.now = t0 + 1000
        _ = ride(&m, &r, from: 2600, to: 2800, 10)
        m.wait(until: t0 + 1215)
        _ = look(&r, m)
        XCTAssertNil(m.f.track)
        m.f.gotOff(0, off(m), now: m.now)
        XCTAssertEqual(m.says?.action, .arrived)
        XCTAssertTrue(m.f.arrivedForGood)
        _ = look(&r, m)
        XCTAssertNotNil(r.offs.rides.values.first?.came)
        m.wait(until: t0 + 1400)
        XCTAssertEqual(m.says?.action, .arrived)
    }

    /// …and with a walk after it they are at its beginning, until a fix says more or the clock has them further.
    func testOffBelowGroundIsAtTheWalk() {
        var m = Traveller([
            T.ride(
                "1",
                T.stop(1, "a", "Bern", T.at(0, 0), at: t0 + 600),
                T.stop(2, "b", "Thun", T.at(4000, 0), at: t0 + 1200),
                category: "S",
                mode: .rail
            ),
            T.walk(.egress, [T.at(4000, 0), T.at(4000, 300)], dep: t0 + 1200, seconds: 240)
        ], to: "Home")
        m.now = t0 + 1000
        m.fix(2700, 0, m.now, speed: 15)
        for t in [1030.0, 1150] {
            // (the last fix is still counted, and too old)
            var a = m
            a.wait(until: t0 + t)
            a.f.gotOff(0, off(a), now: a.now)
            for _ in 0 ..< 3 {
                XCTAssertEqual(a.f.progress(now: a.now)?.i, 1, "\(t)")
                XCTAssertEqual(a.says?.step, 1)
                a.wait(until: a.now + 40)
            }
            a.fix(4000, 100, a.now + 5, speed: 1.3)
            XCTAssertEqual(a.f.track?.i, 1)
            XCTAssertGreaterThan(a.f.track?.kmIn ?? 0, 0.05)
        }
    }

    /// No fix since the stop before: it is booked for the arrival, and comes although the app sleeps.
    func testInATunnelItComesByItsTime() {
        var m = trip(), r = TripReminders()
        m.now = t0 + 880
        _ = ride(&m, &r, from: 1800, to: 2300, 10)
        m.now = t0 + 1100
        _ = look(&r, m)
        let fire = r.offs.rides.values.first?.fire ?? 0
        XCTAssertEqual(fire, t0 + 1192, accuracy: 10)
        m.now = t0 + 1230
        XCTAssertFalse(look(&r, m).contains { $0.hasPrefix("now") }, "it has come")
        // out of the tunnel the stop is far off still: it comes again there
        m.now = t0 + 1240
        XCTAssertFalse(ride(&m, &r, from: 2600, to: 2700, 10).contains("now at once"))
        XCTAssertTrue(ride(&m, &r, from: 2700, to: 3990, 12).contains("now at once"))
    }

    /// The vehicle stands there by its own place: underground no fix of the journey says so.
    func testItComesWhereTheVehicleStands() {
        var m = trip(), r = TripReminders()
        m.now = t0 + 880
        _ = ride(&m, &r, from: 1800, to: 2300, 10)
        m.now = t0 + 1100
        let leg = m.f.trip.rides[0].legs[0], id = "\(leg.tripID)|\(leg.serviceDate)"
        XCTAssertFalse(look(&r, m, stands: (id, 2)).contains("now at once"), "the stop before")
        XCTAssertFalse(look(&r, m, stands: ("another|2026-12-08", 3)).contains("now at once"))
        XCTAssertTrue(look(&r, m, stands: (id, 3)).contains("now at once"))
    }

    /// The vehicle still rolls 50 m before the stop: they have not arrived. Once they have, that stays without a fix, and the notice came first.
    func testArrivedIsNotSaidWhileItRolls() {
        var m = trip(), r = TripReminders()
        m.now = t0 + 1140
        let said = ride(&m, &r, from: 3700, to: 3985, 4)
        XCTAssertNotEqual(m.says?.action, .arrived)
        XCTAssertNotNil(r.offs.rides.values.first?.came, "it came before that, booked or at once: \(said)")
        for _ in 0 ..< 3 { m.fix(3992, 0, m.now + 1, speed: 0) }
        XCTAssertEqual(m.says?.action, .arrived)
        m.now += 200
        m.f.follow(now: m.now)
        XCTAssertEqual(m.says?.action, .arrived, "no fix for minutes")
    }

    /// It creeps the last stretch behind another one: the trip ends where it stands, not on the way there, and both notices have come.
    func testOneThatCreepsInEndsWhereItStands() {
        var m = trip(), r = TripReminders()
        let first = look(&r, m)
        m.now = t0 + 1140
        var said = ride(&m, &r, from: 3500, to: 3920, 9)
        var at = 3920.0
        while at < 3990 {
            at += 3.5
            m.fix(at, 0, m.now + 1, speed: 3.5, course: 90)
            said += look(&r, m)
            XCTAssertNotEqual(m.says?.action, .arrived, "\(Int(4000 - at)) m before")
        }
        XCTAssertTrue(first.contains { $0.hasPrefix("next") })
        XCTAssertNotNil(r.offs.rides.values.first?.came, "before it stands: \(said)")
        for _ in 0 ..< 4 { m.fix(3992, 0, m.now + 1, speed: 0); said += look(&r, m) }
        XCTAssertEqual(m.says?.action, .arrived)
        XCTAssertLessThan(said.filter { $0 == "now at once" }.count, 2)
    }

    /// They are off it before anybody has said so: it is said all the same.
    func testWhoIsOffUnheardIsTold() {
        var m = trip(), r = TripReminders()
        m.now = t0 + 1100
        _ = ride(&m, &r, from: 3000, to: 3300, 10)
        m.now = t0 + 1160
        m.f.gotOff(0, off(m), now: m.now)
        m.fix(3995, 5, m.now + 1, speed: 0)
        XCTAssertEqual(m.says?.action, .arrived)
        XCTAssertTrue(look(&r, m).contains("now at once"))
    }

    /// Where iOS shows no notices the app has to buzz itself: once, as it comes, and not for one that came while it was asleep.
    func testThatItHasComeIsKnownOnce() {
        var m = trip(), r = TripReminders(), times = 0
        _ = look(&r, m)
        XCTAssertFalse(r.offs.hasCome(since: GetOffNow(), now: m.now), "booked")
        let slept = r.offs
        m.now = t0 + 1140
        for at in stride(from: 3600.0, through: 3996, by: 12) {
            let was = r.offs
            m.fix(at, 0, m.now + 1, speed: 12, course: 90)
            _ = look(&r, m)
            if r.offs.hasCome(since: was, now: m.now) { times += 1 }
        }
        XCTAssertEqual(times, 1)
        XCTAssertFalse(r.offs.hasCome(since: slept, now: m.now + 60))
    }

    /// "The 3 is at your stop": which vehicle that is, as nothing stands beside it.
    func testItSaysWhichVehicle() {
        let m = trip()
        XCTAssertEqual(
            m.f.getOffs(wanted: true, now: m.now).map(\.line),
            [LiveNews.name(m.f.trip.rides[0].line)]
        )
        XCTAssertNotEqual(LiveNews.name(m.f.trip.rides[0].line), "3")
    }

    func testItIsTakenBackAndKept() throws {
        let m = trip()
        var r = TripReminders()
        _ = look(&r, m)
        let kept = try JSONDecoder().decode(GetOffNow.self, from: JSONEncoder().encode(r.offs))
        XCTAssertEqual(kept, r.offs)
        XCTAssertEqual(say(r.syncOffs(m.f, wanted: false, now: m.now)), ["-now"])
        XCTAssertEqual(say(r.syncOffs(m.f, wanted: true, now: m.now)), ["now 1192"])
        XCTAssertTrue(say(r.stop()).contains("-now"))
    }

    /// Below ground: a train, and a walk after it. They are on the walk once they have got off, whatever rough fixes say.
    func testOffTheRideStaysOff() {
        var m = Traveller([
            T.ride(
                "1",
                T.stop(1, "a", "Bern", T.at(0, 0), at: t0 + 600),
                T.stop(2, "b", "Thun", T.at(4000, 0), at: t0 + 1200),
                category: "S",
                mode: .rail
            ),
            T.walk(.egress, [T.at(4000, 0), T.at(4000, 300)], dep: t0 + 1200, seconds: 240)
        ], to: "Home")
        m.now = t0 + 1190
        m.fix(3950, 0, m.now, acc: 60)
        m.fix(3990, 0, m.now + 5, acc: 60)
        XCTAssertEqual(m.f.track?.i, 0)
        m.f.gotOff(0, off(m), now: m.now)
        m.fix(3960, 10, m.now + 5, acc: 60)
        XCTAssertEqual(m.f.track?.i, 1)
        m.fix(3900, 0, m.now + 5, acc: 60)
        XCTAssertEqual(m.f.track?.i, 1, "not back into the train")
        m.fix(4000, 80, m.now + 60, acc: 15)
        XCTAssertEqual(m.f.track?.i, 1)
    }
}
