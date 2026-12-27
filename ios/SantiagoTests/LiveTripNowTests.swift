// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// What the Live Activity says of the followed journey: its step, the clock that runs by itself, a look at the steps to come.
final class LiveTripNowTests: XCTestCase {
    private typealias T = Town
    private let start = Town.noon
    /// 300 m to the bus, 4 km with it in 400 s, 200 m on foot.
    private func traveller() -> Traveller {
        let q = T.stop(1, "q", "Bern, Zytglogge", T.at(300, 0), at: start + 360, live: true, label: "B"), r = T.stop(3, "r", "Bern, Ostring", T.at(4300, 0), at: start + 760, live: true)
        return Traveller([T.walk(.access, [T.at(0, 0), T.at(300, 0)], dep: start + 60, seconds: 230, to: q), T.ride("10", q, r),
                          T.walk(.egress, [T.at(4300, 0), T.at(4300, 200)], dep: start + 760, seconds: 154, from: r)], to: "Home", pin: T.at(4300, 200))
    }
    private func now(_ m: Traveller) throws -> TripNow {
        TripNow(m.f, try XCTUnwrap(m.f.guidance(now: m.now)), now: m.now)
    }

    /// In a tunnel the lock screen says it as well, before what may be cut off.
    func testOldLiveTimesAreSaidFirst() throws {
        var m = traveller()
        for s in stride(from: 0.0, through: 100, by: 10) { m.fix(300 * s / 230, 0, start + 60 + s) }
        let g = try XCTUnwrap(m.f.guidance(now: m.now)), fresh = TripNow(m.f, g, now: m.now).detail, old = TripNow(m.f, g, stale: "Live times unavailable", now: m.now).detail
        XCTAssertEqual(old, ["Live times unavailable", fresh].compactMap { $0 }.joined(separator: " · "))
    }

    func testTheClockRunsDownToTheDepartureThenToTheArrival() throws {
        var m = traveller()
        for s in stride(from: 0.0, through: 100, by: 10) { m.fix(300 * s / 230, 0, start + 60 + s) }
        let walk = try now(m)
        XCTAssertEqual(walk.tone, .walk)
        XCTAssertEqual(walk.symbol, "figure.walk")
        XCTAssertEqual(walk.until, Date(timeIntervalSince1970: start + 360))
        XCTAssertNotNil(walk.distance)
        for s in stride(from: 110.0, through: 230, by: 10) { m.fix(300 * s / 230, 0, start + 60 + s) }
        for s in stride(from: 0.0, through: 60, by: 10) { m.fix(300 + 10 * s, 0, start + 360 + s) }
        let ride = try now(m)
        XCTAssertEqual(ride.badge?.label, "10")
        XCTAssertEqual(ride.until, Date(timeIntervalSince1970: start + 760))
        let looked = Date(timeIntervalSince1970: m.now)
        XCTAssertEqual(ride.countdown(now: looked)?.lowerBound, looked)
        XCTAssertEqual(ride.countdown(now: looked)?.upperBound, ride.until)
        XCTAssertNil(ride.countdown(now: Date(timeIntervalSince1970: start + 761)))
        XCTAssertNil(ride.countdown(now: try XCTUnwrap(ride.until)))
        for s in stride(from: 70.0, through: 400, by: 10) { m.fix(300 + 10 * s, 0, start + 360 + s) }
        for s in stride(from: 0.0, through: 150, by: 10) { m.fix(4300, 200 * s / 150, start + 760 + s) }
        let there = try now(m)
        XCTAssertEqual(there.tone, .arrived)
        XCTAssertNil(there.until)
    }

    func testNoClockRunsInTheWayOfWhatIsWrong() throws {
        var m = traveller()
        m.fix(0, 0, start + 60)
        m.live { $0.cancelled = true }
        m.wait(until: start + 70)
        let n = try now(m)
        XCTAssertEqual(n.tone, .trouble)
        XCTAssertNil(n.until)
        XCTAssertNil(TripNow.until(m.f, now: m.now))
    }

    func testAStepToComeIsShownWithItsTimeAndPlatform() throws {
        let m = traveller()
        let ride = try XCTUnwrap(TripNow(ahead: 1, of: m.f))
        XCTAssertTrue(ride.isAhead)
        XCTAssertNil(ride.until)
        XCTAssertEqual(ride.badge?.label, "10")
        XCTAssertTrue(try XCTUnwrap(ride.detail).contains(Guidance.clock(start + 360)))
        XCTAssertEqual(ride.next, "Get off at Bern, Ostring")
        XCTAssertEqual(TripNow(ahead: 2, of: m.f)?.title, "Walk to Home")
        XCTAssertNil(TripNow(ahead: 9, of: m.f))
    }

    func testNotMuchTimeIsANoticeAndTooLateAnAlarm() throws {
        var m = traveller()
        m.fix(0, 0, start + 60)
        m.fix(0, 0, start + 115)
        let tight = try now(m)
        XCTAssertNotNil(tight.warning)
        XCTAssertEqual(tight.warningLevel, .tight)
        m.fix(0, 0, start + 200)
        let late = try now(m)
        XCTAssertNotNil(late.warning)
        XCTAssertEqual(late.warningLevel, .late)
    }

    /// Planned when the bus was eight minutes late already: that is said, and five once it catches up; the same everywhere.
    func testTheDelayIsAgainstTheTimetable() throws {
        func arriving(_ late: Double) throws -> (line: Int, activity: String?) {
            let q = T.stop(1, "q", "Bern", T.at(0, 0), at: start + 360, live: true), r = T.stop(3, "r", "Ostring", T.at(4000, 0), at: start + 760 + late * 60, live: true, late: late * 60)
            let m = Traveller([T.ride("10", q, r)], to: "Ostring")
            XCTAssertEqual(m.f.trip.arrivesLate, Int(late))
            return (TripLine(m.f.trip).late, try now(m).late)
        }
        var got = try arriving(8)
        XCTAssertEqual(got.line, 8)
        XCTAssertEqual(got.activity, "+8 min")
        got = try arriving(1)
        XCTAssertEqual(got.line, 1)
        XCTAssertEqual(got.activity, "+1 min")
        got = try arriving(-2)
        XCTAssertEqual(got.line, 0)
        XCTAssertNil(got.activity)
        var m = Traveller([T.ride("10", T.stop(1, "q", "Bern", T.at(0, 0), at: start + 360, live: true), T.stop(3, "r", "Ostring", T.at(4000, 0), at: start + 1240, live: true, late: 480))], to: "Ostring")
        m.live(0) { $0.calls[$0.calls.count - 1].arr -= 180 }
        XCTAssertEqual(m.f.trip.arrivesLate, 5)
    }

    func testTheLiveActivityIsToldWhatIsNewAtOnceAndTheRestNowAndThen() throws {
        var m = traveller(), pace = ActivityPace()
        m.fix(0, 0, start + 60)
        let a = try now(m)
        var nearer = a, other = a
        nearer.distance = "10 m"
        other.title = "Get off"
        XCTAssertTrue(pace.isDue(a, now: 0))
        pace.told(a, now: 0)
        XCTAssertFalse(pace.isDue(a, now: 60))
        XCTAssertFalse(pace.isDue(nearer, now: 4))
        XCTAssertTrue(pace.isDue(nearer, now: 5))
        XCTAssertTrue(pace.isDue(other, now: 1))
        XCTAssertTrue(pace.isDue(a, now: 120), "before it counts as old")
        XCTAssertLessThan(ActivityPace.againS, ActivityPace.staleS)
        pace.reset()
        XCTAssertTrue(pace.isDue(a, now: 1))
    }

    /// iOS refuses a Live Activity: it is asked again after a pause, longer each time, and at once with the app back in front or on another journey.
    func testAfterARefusalItWaitsBeforeItAsksAgain() throws {
        var asks = ActivityAsks(), at = 1000.0, pauses: [Double] = []
        for _ in 0..<9 {
            let n = try XCTUnwrap(asks.ask(now: at))
            XCTAssertNil(asks.ask(now: at + 1), "one at a time")
            at += 3 // (so long it takes)
            XCTAssertTrue(asks.answered(n, isThere: false, now: at))
            var pause = 1.0
            while pause < 3600 {
                var later = asks
                if later.ask(now: at + pause) != nil { break }
                pause += 1
            }
            pauses.append(pause)
            at += pause
        }
        XCTAssertEqual(pauses, [10, 20, 40, 80, 160, 320, 600, 600, 600])

        // back in front
        let n = try XCTUnwrap(asks.ask(now: at))
        XCTAssertTrue(asks.answered(n, isThere: false, now: at))
        XCTAssertNil(asks.ask(now: at))
        asks.reset()
        let again = try XCTUnwrap(asks.ask(now: at))
        asks.reset()
        XCTAssertNil(asks.ask(now: at), "it is still being asked")
        XCTAssertTrue(asks.answered(again, isThere: false, now: at))
        XCTAssertNil(asks.ask(now: at + 9))
        // one that was there and has ended is no refusal
        let third = try XCTUnwrap(asks.ask(now: at + 10))
        XCTAssertTrue(asks.answered(third, isThere: true, now: at + 10))
        XCTAssertNotNil(asks.ask(now: at + 10))
    }

    /// The trip has ended before iOS has answered: what comes of it is not theirs, nor the next trip's.
    func testAnActivityThatComesAfterTheTripIsNotWanted() throws {
        var asks = ActivityAsks()
        let old = try XCTUnwrap(asks.ask(now: 0))
        asks.end()
        let new = try XCTUnwrap(asks.ask(now: 1), "the next trip does not wait for it")
        XCTAssertFalse(asks.answered(old, isThere: true, now: 2))
        XCTAssertNil(asks.ask(now: 2))
        XCTAssertTrue(asks.answered(new, isThere: true, now: 3))
        let late = try XCTUnwrap(asks.ask(now: 4))
        asks.end()
        XCTAssertFalse(asks.answered(late, isThere: false, now: 5))
        XCTAssertNotNil(asks.ask(now: 5), "its refusal is none of the next trip's")
    }

    func testEveryTimeHasItsWords() {
        XCTAssertEqual(Guidance.clock(1_796_569_200), SwissTime.clock(1_796_569_200))
        XCTAssertEqual(Guidance.clock(1_796_569_259.9), SwissTime.clock(1_796_569_200), "the minute it is in")
        for none in [0, -0.5, -1e300, .nan, -.infinity] as [Double] { XCTAssertEqual(Guidance.clock(none), "", "\(none)") }
        for late in [Double(UInt32.max), 1e300, .infinity] { XCTAssertEqual(Guidance.clock(late), SwissTime.clock(.max), "\(late)") }
    }

    /// The Live Activity's clocks run by the phone's, which may be wrong.
    func testTheTimesAreGivenInThePhonesClock() throws {
        var shift = ClockShift()
        XCTAssertEqual(shift.ahead(trip: 1000.8, phone: 1000), 0, "right enough")
        XCTAssertEqual(shift.ahead(trip: 1060, phone: 1000), 60)
        XCTAssertEqual(shift.ahead(trip: 1101.3, phone: 1040), 60, "the same from one update to the next")
        XCTAssertEqual(shift.ahead(trip: 1200, phone: 1200), 0, "set right on the way")
        let now = Date(timeIntervalSince1970: 1_796_569_200)
        let s = TripNow(tone: .ride, symbol: "tram.fill", title: "Get off at Olten", until: now.addingTimeInterval(120), untilText: "15:02", start: now.addingTimeInterval(-600), end: now.addingTimeInterval(900), arrival: "15:15")
        XCTAssertEqual(s.onPhone(ahead: 0), s)
        // the phone is a minute behind: by its clock there are two minutes left all the same
        let phone = now.addingTimeInterval(-60), p = s.onPhone(ahead: 60), left = try XCTUnwrap(p.countdown(now: phone))
        XCTAssertEqual(left.upperBound.timeIntervalSince(left.lowerBound), 120)
        XCTAssertEqual([p.start, p.end], [phone.addingTimeInterval(-600), phone.addingTimeInterval(900)])
        // what is written is the timetable's: nothing but the three dates has moved
        XCTAssertEqual([p.untilText, p.arrival], ["15:02", "15:15"])
        var back = p
        (back.until, back.start, back.end) = (s.until, s.start, s.end)
        XCTAssertEqual(back, s)
    }

    func testDistancesChangeInStepsWorthAnUpdate() {
        XCTAssertEqual([4, 87, 212, 233, 1449].map(TripNow.rounded), [0, 90, 200, 250, 1400])
    }

    /// The Lock Screen's lines keep their order in Arabic too, and an activity begun by an earlier version is still read.
    func testItsLinesRunAsTheLanguageDoes() throws {
        var words = TripNowWords(destination: "Zug", next: "التالي", end: "إنهاء", stale: "", arrival: "الوصول", isRightToLeft: true)
        XCTAssertEqual(words.line("IC 1 · منصة 7"), "\u{200F}\u{2068}IC 1\u{2069} · \u{2068}منصة 7\u{2069}")
        words.isRightToLeft = nil
        XCTAssertEqual(words.line("IC 1 · Platform 7"), "IC 1 · Platform 7")
        XCTAssertEqual(try JSONDecoder().decode(TripNowWords.self, from: Data(#"{"destination":"Zug","next":"التالي","end":"إنهاء","stale":"","arrival":"الوصول"}"#.utf8)), words)
    }

    func testItAllFitsInWhatALiveActivityMayHold() throws {
        var m = traveller()
        m.fix(0, 0, start + 60)
        XCTAssertLessThan(try JSONEncoder().encode(now(m)).count, 2000) // (4 KB with the attributes)
    }
}
