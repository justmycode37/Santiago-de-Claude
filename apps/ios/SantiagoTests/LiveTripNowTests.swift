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
        let q = T.stop(1, "q", "Bern, Zytglogge", T.at(300, 0), at: start + 360, live: true, label: "B"), r = T.stop(
            3,
            "r",
            "Bern, Ostring",
            T.at(4300, 0),
            at: start + 760,
            live: true
        )
        return Traveller(
            [T.walk(.access, [T.at(0, 0), T.at(300, 0)], dep: start + 60, seconds: 230, to: q), T.ride("10", q, r),
             T.walk(.egress, [T.at(4300, 0), T.at(4300, 200)], dep: start + 760, seconds: 154, from: r)],
            to: "Home",
            pin: T.at(4300, 200)
        )
    }
    private func now(_ m: Traveller) throws -> TripNow {
        TripNow(m.f, try XCTUnwrap(m.f.guidance(now: m.now)), now: m.now)
    }

    /// In a tunnel the lock screen says it as well, in place of where the line goes. The line itself stays.
    func testOldLiveTimesAreSaid() throws {
        var m = traveller()
        for s in stride(from: 0.0, through: 100, by: 10) { m.fix(300 * s / 230, 0, start + 60 + s) }
        let g = try XCTUnwrap(m.f.guidance(now: m.now)), old = TripNow(
            m.f,
            g,
            stale: "Live times unavailable",
            now: m.now
        )
        XCTAssertEqual(old.detail, "Live times unavailable")
        XCTAssertEqual([old.badge?.label, old.sign], ["10", "B"])
    }

    func testTheClockRunsDownToTheDepartureThenToTheArrival() throws {
        var m = traveller()
        for s in stride(from: 0.0, through: 100, by: 10) { m.fix(300 * s / 230, 0, start + 60 + s) }
        let walk = try now(m)
        XCTAssertEqual(walk.tone, .walk)
        XCTAssertEqual(walk.symbol, "figure.walk")
        XCTAssertEqual(walk.until, Date(timeIntervalSince1970: start + 360))
        XCTAssertEqual(
            [walk.verb, walk.how, walk.place, walk.sign, walk.untilText],
            ["Walk", "170 m", "Bay", "B", Guidance.clock(start + 360)]
        )
        XCTAssertEqual(walk.clock, .departure)
        for s in stride(from: 110.0, through: 230, by: 10) { m.fix(300 * s / 230, 0, start + 60 + s) }
        for s in stride(from: 0.0, through: 60, by: 10) { m.fix(300 + 10 * s, 0, start + 360 + s) }
        let ride = try now(m)
        XCTAssertNil(ride.badge, "on foot after it")
        XCTAssertEqual(ride.isThen, true)
        XCTAssertEqual(ride.detail, "200 m")
        XCTAssertEqual(ride.until, Date(timeIntervalSince1970: start + 760))
        XCTAssertEqual([ride.verb, ride.place, ride.sign], ["Get off", "Ostring", nil])
        XCTAssertEqual(ride.clock, .arrival)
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
        XCTAssertEqual(n.left(now: .now), .none)
        XCTAssertEqual(n.title, "Bus 10 is cancelled")
    }

    func testAStepToComeIsShownWithItsTimeAndPlatform() throws {
        let m = traveller()
        let ride = try XCTUnwrap(TripNow(ahead: 1, of: m.f))
        XCTAssertTrue(ride.isAhead)
        XCTAssertNil(ride.until)
        XCTAssertEqual(ride.badge?.label, "10")
        XCTAssertEqual(
            [ride.verb, ride.place, ride.sign, ride.untilText],
            ["Get on", "Bay", "B", Guidance.clock(start + 360)]
        )
        XCTAssertEqual(
            ride.left(now: Date(timeIntervalSince1970: start)),
            .time(Guidance.clock(start + 360)),
            "a time, not a clock that runs"
        )
        let walk = try XCTUnwrap(TripNow(ahead: 2, of: m.f))
        XCTAssertEqual([walk.title, walk.place, walk.how], ["Walk to Home", "Home", "200 m"])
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
            let q = T.stop(1, "q", "Bern", T.at(0, 0), at: start + 360, live: true), r = T.stop(
                3,
                "r",
                "Ostring",
                T.at(4000, 0),
                at: start + 760 + late * 60,
                live: true,
                late: late * 60
            )
            let m = Traveller([T.ride("10", q, r)], to: "Ostring")
            XCTAssertEqual(m.f.trip.arrivesLate, Int(late))
            return (TripLine(m.f.trip).late, try now(m).late)
        }
        var got = try arriving(8)
        XCTAssertEqual(got.line, 8)
        XCTAssertEqual(got.activity, "+8")
        got = try arriving(1)
        XCTAssertEqual(got.line, 1)
        XCTAssertEqual(got.activity, "+1")
        got = try arriving(-2)
        XCTAssertEqual(got.line, 0)
        XCTAssertNil(got.activity)
        var m = Traveller(
            [T.ride(
                "10",
                T.stop(1, "q", "Bern", T.at(0, 0), at: start + 360, live: true),
                T.stop(3, "r", "Ostring", T.at(4000, 0), at: start + 1240, live: true, late: 480)
            )],
            to: "Ostring"
        )
        m.live(0) { $0.calls[$0.calls.count - 1].arr -= 180 }
        XCTAssertEqual(m.f.trip.arrivesLate, 5)
    }

    func testTheLiveActivityIsToldWhatIsNewAtOnceAndTheRestNowAndThen() throws {
        var m = traveller(), pace = ActivityPace()
        m.fix(0, 0, start + 60)
        let a = try now(m)
        var nearer = a, other = a
        nearer.how = "10 m"
        other.sign = "C"
        XCTAssertTrue(pace.isDue(a, now: 0))
        pace.told(a, now: 0)
        XCTAssertFalse(pace.isDue(a, now: 19))
        XCTAssertTrue(pace.isDue(a, now: 21), "a short trip moves on its line")
        var long = a
        long.end = a.start.addingTimeInterval(9000)
        pace.told(long, now: 0)
        XCTAssertFalse(pace.isDue(long, now: 119))
        XCTAssertTrue(pace.isDue(long, now: 120), "before it counts as old")
        pace.told(a, now: 0)
        XCTAssertFalse(pace.isDue(nearer, now: 4))
        XCTAssertTrue(pace.isDue(nearer, now: 5))
        XCTAssertTrue(pace.isDue(other, now: 1))
        XCTAssertLessThan(ActivityPace.againS, ActivityPace.staleS)
        pace.reset()
        XCTAssertTrue(pace.isDue(a, now: 1))
    }

    /// iOS refuses a Live Activity: it is asked again after a pause, longer each time, and at once with the app back in front or on another journey.
    func testAfterARefusalItWaitsBeforeItAsksAgain() throws {
        var asks = ActivityAsks(), at = 1000.0, pauses: [Double] = []
        for _ in 0 ..< 9 {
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
        for none in [0, -0.5, -1e300, .nan, -.infinity] as [Double] {
            XCTAssertEqual(Guidance.clock(none), "", "\(none)")
        }
        for late in [Double(UInt32.max), 1e300, .infinity] { XCTAssertEqual(
            Guidance.clock(late),
            SwissTime.clock(.max),
            "\(late)"
        ) }
    }

    /// The Live Activity's clocks run by the phone's, which may be wrong.
    func testTheTimesAreGivenInThePhonesClock() throws {
        var shift = ClockShift()
        XCTAssertEqual(shift.ahead(trip: 1000.8, phone: 1000), 0, "right enough")
        XCTAssertEqual(shift.ahead(trip: 1060, phone: 1000), 60)
        XCTAssertEqual(shift.ahead(trip: 1101.3, phone: 1040), 60, "the same from one update to the next")
        XCTAssertEqual(shift.ahead(trip: 1200, phone: 1200), 0, "set right on the way")
        let now = Date(timeIntervalSince1970: 1_796_569_200)
        let s = TripNow(
            tone: .ride,
            symbol: "tram.fill",
            title: "Get off at Olten",
            until: now.addingTimeInterval(120),
            untilText: "15:02",
            start: now.addingTimeInterval(-600),
            end: now.addingTimeInterval(900),
            arrival: "15:15"
        )
        XCTAssertEqual(s.onPhone(ahead: 0), s)
        // the phone is a minute behind: by its clock there are two minutes left all the same
        let phone = now.addingTimeInterval(-60), p = s.onPhone(ahead: 60)
        XCTAssertEqual(p.left(now: phone), .seconds(phone ... phone.addingTimeInterval(120)))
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
        var words = TripNowWords(
            destination: "Zug",
            next: "التالي",
            end: "إنهاء",
            stale: "",
            arrival: "الوصول",
            isRightToLeft: true
        )
        XCTAssertEqual(words.line("IC 1 · منصة 7"), "\u{200F}\u{2068}IC 1\u{2069} · \u{2068}منصة 7\u{2069}")
        words.isRightToLeft = nil
        XCTAssertEqual(words.line("IC 1 · Platform 7"), "IC 1 · Platform 7")
        XCTAssertEqual(
            try JSONDecoder().decode(
                TripNowWords.self,
                from: Data(#"{"destination":"Zug","next":"التالي","end":"إنهاء","stale":"","arrival":"الوصول"}"#.utf8)
            ),
            words
        )
    }

    func testItAllFitsInWhatALiveActivityMayHold() throws {
        var m = traveller()
        m.fix(0, 0, start + 60)
        var n = try now(m)
        XCTAssertLessThan(try JSONEncoder().encode(n).count, 1500) // (4 KB with the attributes)
        // eight rides with their changes, and long names
        n.legs = (1 ... 17).map { .init(
            color: $0 % 2 == 0 ? 0xFFFFFF : nil,
            dark: $0 % 2 == 0 ? 0xFFFFFF : nil,
            to: $0 * 58,
            ends: $0 * 5000
        ) }
        (n.title, n.place, n.detail) = (
            String(repeating: "Unterführung ", count: 12),
            String(repeating: "Unterführung ", count: 10),
            String(repeating: "Unterführung ", count: 14)
        )
        XCTAssertLessThan(try JSONEncoder().encode(n).count, 3000)
    }

    /// One begun by an earlier version of the app is still read, and says what it said.
    func testAnOlderActivityIsRead() throws {
        let old = #"{"tone":"ride","symbol":"tram.fill","title":"Get off at Olten","distance":"120 m","badge":{"label":"IC 1","symbol":"tram.fill","word":"Train","background":1,"foreground":2},"detail":"3 stops","warningLevel":"late","next":"Change","start":1,"end":2,"arrival":"13:27","isAhead":false}"#
        let n = try JSONDecoder().decode(TripNow.self, from: Data(old.utf8))
        XCTAssertEqual([n.title, n.badge?.label, n.verb, n.place], ["Get off at Olten", "IC 1", nil, nil])
        XCTAssertNil(n.place(now: Date(timeIntervalSinceReferenceDate: 1.5)))
    }

    // MARK: What is said in which state

    /// Münchenbuchsee to Uster in small: a walk, a train, a change deep under the station, a train.
    /// - Parameter from: the platform the first was planned from, where it is another now
    private func train(late: Double = 0, from planned: String? = nil, isCancelled: Bool = false) -> Traveller {
        var a = T.stop(1, "a", "Münchenbuchsee", T.at(300, 0), at: start + 1200, live: true, label: "2", late: late)
        if let planned { a.plannedLabel = planned }
        let b = T.stop(4, "b", "Zürich HB", T.at(20300, 0), at: start + 3000, live: true, label: "11", late: late)
        var c = T.stop(1, "c", "Zürich HB", T.at(20300, 200), at: start + 3900, live: true, label: "41/42"), d = T.stop(
            5,
            "d",
            "Uster",
            T.at(30300, 200),
            at: start + 5000,
            live: true,
            label: "1"
        )
        (c.quay.stationID, d.quay.stationID) = ("st:b", "st:d")
        c.quay.level = -3
        var first = T.ride("8", a, b, category: "IC", mode: .rail)
        first.ride.cancelled = isCancelled
        return Traveller([
            T.walk(.access, [T.at(0, 0), T.at(300, 0)], dep: start + 900, seconds: 230, to: a),
            first,
            T.walk(.transfer, [T.at(20300, 0), T.at(20300, 200)], dep: start + 3000, seconds: 180, from: b, to: c),
            T.ride("15", c, d, category: "S", mode: .rail)
        ], to: "Uster")
    }

    /// Hours before what counts is when to set out; the train's own time comes with its line.
    func testBeforeTheTripItSaysWhenToSetOut() throws {
        var m = train()
        m.wait(until: start - 3600 * 5)
        let n = try now(m)
        XCTAssertEqual(n.clock, .leave)
        XCTAssertEqual(n.until, Date(timeIntervalSince1970: m.f.trip.start))
        XCTAssertEqual([n.verb, n.place, n.sign, n.how], ["Walk", "Münchenbuchsee", nil, "300 m"])
        XCTAssertEqual(n.detail, "\(Guidance.clock(start + 1200)) · Platform 2 · to Zürich HB")
        XCTAssertEqual(n.left(now: Date(timeIntervalSince1970: m.now)), .time(Guidance.clock(m.f.trip.start)))
        XCTAssertNil(n.place(now: Date(timeIntervalSince1970: m.now)), "nobody is on the line yet")
    }

    func testOnBoardItSaysWhatComesThen() throws {
        var m = train()
        m.wait(until: start + 1500)
        var n = try now(m)
        XCTAssertEqual(
            [n.verb, n.place, n.badge?.label, n.untilText],
            ["Get off", "Zürich HB", "S15", Guidance.clock(start + 3000)]
        )
        XCTAssertEqual(n.isThen, true)
        XCTAssertEqual(try XCTUnwrap(n.detail), "Platform 41/42 · \(Guidance.clock(start + 3900)) · level −3")
        XCTAssertNil(n.isNow)
        // in the last minutes still what comes, without a hurry
        m.wait(until: start + 2800)
        n = try now(m)
        XCTAssertEqual(n.tone, .ride)
        XCTAssertNil(n.isNow)
        XCTAssertEqual([n.verb, n.how], ["Get off", "Next stop"])
        XCTAssertEqual(n.untilText, Guidance.clock(start + 3000))
        // 90 seconds before, as the first notice comes: the same words as that, and from which platform to which
        m.wait(until: start + 2911)
        n = try now(m)
        XCTAssertEqual(n.tone, .ride)
        XCTAssertNil(n.isNow)
        XCTAssertEqual([n.verb, n.how, n.place], ["Next stop", nil, "Zürich HB"])
        XCTAssertEqual(n.title, "Next stop: Zürich HB")
        XCTAssertTrue(try XCTUnwrap(n.detail).hasPrefix("Platform 11 → 41/42 · "))
        // and with the second one all at once: the card is petrol, "now"
        var g = try XCTUnwrap(m.says)
        g.isGetOff = true
        n = TripNow(m.f, g, now: m.now)
        XCTAssertEqual(n.title, "Get off now: Zürich HB")
        XCTAssertEqual(n.tone, .getOff)
        XCTAssertEqual(n.isNow, true)
        XCTAssertTrue(try XCTUnwrap(n.detail).hasPrefix("Platform 11 → 41/42 · "))
        XCTAssertEqual([n.verb, n.how], ["Get off now", nil])
        XCTAssertEqual(n.verbShort, "Get off", "beside the island's camera")
    }

    /// The Live Activity (`TripNow`) says "Next stop" from the second of the buzz and the first notice, and it, the island and the strip (`Guidance.symbol`) "Get off now" from the second of the notice that says so; by the clock as by position, on a train
    /// that is on time, that is late without a word, and that is early; and the Live Activity is told at once.
    func testAllOfThemSayTheSameAtTheSameMoment() throws {
        for (what, hasFix, late) in [
            ("by the clock", false, 0.0),
            ("by position", true, 0),
            ("late", true, 300),
            ("early", true, -120)
        ] {
            var m = train(), p = Pocket(), pace = ActivityPace(), soon: Double?, card: Double?, strip: Double?,
                told: Double?, off: Double?, booked: Double?
            m.f.host.alight = true
            // (the notice comes some 8 s before the train is there)
            // (each second only where it is said)
            for k in 0 ..< (1797 + Int(late)) where k % 10 == 0 || k > 1400 + Int(late) {
                let t = start + 1200 + Double(k)
                if hasFix { m.fix(300 + 20_000 * Double(k) / (1800 + late), 0, t, speed: 11) } else { m.wait(until: t) }
                p.look(m)
                for a in m.takeAlarms() where a.kind == .off || a.step == 1 {
                    booked = a.kind == .off ? nil : a.at.map { $0 / 1000 } ?? t
                }
                if off == nil, let booked, booked <= t { off = booked }
                var g = try XCTUnwrap(m.says)
                g.isGetOff = TripReminders.isGetOff(m.f, g, now: t)
                let n = TripNow(m.f, g, now: t)
                if n.verb == "Next stop", soon == nil { soon = t }
                XCTAssertEqual(n.isNow == true, n.tone == .getOff, what)
                if n.isNow == true, card == nil { card = t }
                if g.symbol() == "figure.walk.departure", strip == nil { strip = t }
                if pace.isDue(n, now: t) { pace.told(n, now: t); if n.isNow == true, told == nil { told = t } }
            }
            let rung = p.rung.filter { $0.stop == "Zürich HB" }.map(\.at)
            XCTAssertEqual(rung.count, 1, "\(what): \(rung)")
            XCTAssertEqual(start + 3000 + late - (rung.first ?? 0), 90, accuracy: late == 0 ? 3 : 16, what)
            XCTAssertEqual(soon ?? 0, rung.first ?? 1, accuracy: 1, what)
            XCTAssertEqual(card ?? 0, off ?? 1, accuracy: 1, what)
            XCTAssertEqual(start + 3000 + late - (card ?? 0), 8, accuracy: late == 0 ? 3 : 10, what)
            XCTAssertEqual([strip, told], [card, card], what)
        }
    }

    func testAChangeSaysThePlatformAndItsLevel() throws {
        var m = train()
        for s in stride(from: 0.0, through: 1800, by: 60) { m.fix(300 + 20000 * s / 1800, 0, start + 1200 + s) }
        for s in stride(from: 10.0, through: 80, by: 10) { m.fix(20300, 100 * s / 80, start + 3000 + s) }
        let n = try now(m)
        XCTAssertEqual(
            [n.verb, n.place, n.sign, n.badge?.label, n.detail],
            ["Transfer", "Platform", "41/42", "S15", "to Uster"]
        )
        XCTAssertTrue(try XCTUnwrap(n.how).hasPrefix("level −3 · "), n.how ?? "")
        XCTAssertEqual(
            n.untilLabel,
            "Leaves \(Guidance.clock(start + 3900))",
            "13 min beside a way is else how long it takes"
        )
        XCTAssertEqual(n.until, Date(timeIntervalSince1970: start + 3900))
    }

    func testADelayStandsBesideItsTime() throws {
        var m = train(late: 180)
        m.fix(290, 0, start + 1100)
        let n = try now(m)
        XCTAssertEqual([n.verb, n.untilText, n.untilLate], ["Get on", Guidance.clock(start + 1380), "+3"])
        XCTAssertNil(n.late, "they are there as planned")
    }

    /// A train that should have left and has not been heard of: its time stands still, and it is said.
    func testADepartureThatIsOverdueIsSaid() throws {
        var m = train()
        m.fix(300, 0, start + 1190)
        m.fix(300, 0, start + 1260)
        let n = try now(m), at = Date(timeIntervalSince1970: m.now)
        guard n.verb == "Get on" else { return XCTFail("\(n.verb ?? "") \(n.title)") }
        XCTAssertEqual(n.left(now: at), .time(Guidance.clock(start + 1200)))
        XCTAssertTrue(try XCTUnwrap(n.detail).hasPrefix("due "), n.detail ?? "")
    }

    /// The sign has the new platform already: what is said is which one it is no longer. ("41 → 43" would be a way from one to the other.)
    func testAChangedPlatformIsSaidOnce() throws {
        var m = train(from: "1")
        m.fix(290, 0, start + 1100)
        let n = try now(m)
        XCTAssertEqual([n.sign, n.warning], ["2", "Changed, was 1"])
        XCTAssertEqual(n.warningLevel, .late)
        XCTAssertNil(n.haste)
    }

    func testLittleTimeHasTheClockInItsColour() throws {
        var m = train()
        m.fix(0, 0, start + 940)
        let n = try now(m)
        XCTAssertEqual(n.haste, .tight)
        XCTAssertEqual(n.warning, "Less than 1 min to spare")
        XCTAssertEqual(TripNow.afterColon("Se dépêcher\u{a0}: moins de 1 min de marge"), "Moins de 1 min de marge")
        XCTAssertEqual(TripNow.afterColon("No colon"), "No colon")
    }

    /// The line that no longer goes, from where and when, and the island beside the camera says which.
    func testACancelledRideIsNamed() throws {
        var m = train(isCancelled: true)
        m.wait(until: start)
        let n = try now(m)
        XCTAssertEqual(n.tone, .trouble)
        XCTAssertEqual(
            [n.title, n.badge?.label, n.detail],
            ["IC 8 is cancelled", "IC 8", "\(Guidance.clock(start + 1200)) · Münchenbuchsee"]
        )
    }

    /// When the app looked last goes along with it, but is no news.
    func testItSaysOfWhenItIs() throws {
        var m = train(), pace = ActivityPace()
        m.wait(until: start + 1500)
        let a = try now(m)
        XCTAssertEqual(a.asOf, Date(timeIntervalSince1970: start + 1500))
        XCTAssertEqual(a.asOfText, "As of \(Guidance.clock(start + 1500))")
        var b = a
        (b.asOf, b.asOfText) = (a.asOf!.addingTimeInterval(60), "As of 12:00")
        pace.told(a, now: 0)
        XCTAssertFalse(pace.isDue(b, now: 10))
        XCTAssertEqual(a.onPhone(ahead: 60).asOf, a.asOf!.addingTimeInterval(-60))
    }

    // MARK: Clock, line and room

    /// "24 min" and not "24:10", which beside 21:14 is a time of day; "4:12" where every second counts.
    func testHowTheTimeLeftIsShown() {
        let now = Date(timeIntervalSince1970: 1_796_569_200)
        func left(_ s: Double?) -> TripNow.Left {
            TripNow(
                tone: .ride,
                symbol: "",
                title: "",
                until: s.map(now.addingTimeInterval),
                untilText: s == nil ? nil : "15:02",
                start: now,
                end: now,
                arrival: ""
            ).left(now: now)
        }
        XCTAssertEqual(left(3600), .time("15:02"))
        XCTAssertEqual(left(3599), .minutes(now ... now.addingTimeInterval(3599)))
        XCTAssertEqual(left(300), .minutes(now ... now.addingTimeInterval(300)))
        XCTAssertEqual(left(299), .seconds(now ... now.addingTimeInterval(299)))
        XCTAssertEqual(left(0), .time("15:02"), "gone: no clock at 0:00")
        XCTAssertEqual(left(-5), .time("15:02"))
        XCTAssertEqual(left(nil), .none)
    }

    func testThePlaceOnTheLineGoesOnWithTheClock() throws {
        var m = train()
        m.wait(until: start + 1500)
        let n = try now(m), legs = try XCTUnwrap(n.legs), begin = n.start
        XCTAssertEqual(legs.map { $0.color == nil }, [true, false, true, false])
        XCTAssertEqual(legs.last?.to, 1000)
        XCTAssertEqual(legs.last.map { Double($0.ends) }, n.end.timeIntervalSince(begin))
        XCTAssertNil(n.place(now: begin.addingTimeInterval(-1)))
        XCTAssertEqual(n.place(now: begin), 0)
        let places = stride(from: 0, to: n.end.timeIntervalSince(begin), by: 30)
            .compactMap { n.place(now: begin.addingTimeInterval($0)) }
        XCTAssertEqual(places, places.sorted())
        XCTAssertGreaterThan(places.last ?? 0, 0.98)
        XCTAssertEqual(
            try XCTUnwrap(n.place(now: Date(timeIntervalSince1970: start + 1200))),
            Double(legs[0].to) / 1000,
            accuracy: 0.01,
            "the train leaves where its colour begins"
        )
        XCTAssertNil(n.place(now: n.end))
    }

    func testWhatHasNoRoomGoesByWhatItMeans() {
        XCTAssertEqual(TripNow.shorter("Platform 11 → 41/42 · 21:14 · level −3"),
                       [
                           "Platform 11 → 41/42 · 21:14 · level −3",
                           "Platform 41/42 · 21:14 · level −3",
                           "Platform 11 → 41/42 · 21:14",
                           "Platform 41/42 · 21:14",
                           "Platform 11 → 41/42",
                           "Platform 41/42"
                       ])
        XCTAssertEqual(TripNow.shorter("Thun"), ["Thun"])
    }
}
