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
    private func trip() -> Traveller {
        var m = Traveller([T.ride(
            "3",
            T.stop(1, "a", "Bern", T.at(0, 0), at: t0 + 600),
            T.stop(3, "c", "Wabern", T.at(4000, 0), at: t0 + 1200),
            via: [T.stop(2, "b", "Zytglogge", T.at(2000, 0), at: t0 + 900)]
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
        // (the first has come by its time; the second comes as the tram brakes for the stop)
        said.removeAll { $0.hasPrefix("now 1") }
        XCTAssertEqual(said, ["now at once", "-next"])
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
