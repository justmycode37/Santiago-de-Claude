// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Which vehicle they are on, to plan on from it (group 28 of apps/web/tests/test_via_plan.mts).
final class LiveAboardTests: XCTestCase {
    private typealias T = Town
    private let t0 = Town.noon
    private var dep: Double { t0 + 420 }

    /// To the bus at (400, -100), and with it by Rosengarten to Ostring.
    private func traveller() -> Traveller {
        let q = T.stop(1, "q", "Kornhausplatz", T.at(400, -100), at: dep), r = T.stop(
            2,
            "r",
            "Rosengarten",
            T.at(400, -800),
            at: dep + 140
        ),
            u = T.stop(3, "u", "Ostring", T.at(400, -1600), at: dep + 300)
        var m = Traveller(
            [
                T.walk(.access, [T.at(0, 0), T.at(400, 0), T.at(400, -100)], dep: t0, seconds: 385, to: q),
                T.ride("11", q, u, via: [r]),
                T.walk(.egress, [T.at(400, -1600), T.at(400, -1800)], dep: dep + 300, seconds: 154, from: u)
            ],
            to: "Home",
            pin: T.at(400, -1800)
        )
        m.answer = { _ in .down }
        return m
    }
    /// So many metres past the stop they boarded at.
    private func board(_ metres: Double) -> Traveller {
        var m = traveller()
        for k in 0 ... 30 { m.fix(400 * Double(k) / 30, 0, t0 + 10 * Double(k)) }
        m.fix(400, -100, dep - 5)
        for d in stride(from: 0, through: metres, by: 50) { m.fix(400, -100 - d, dep + d / 5) }
        return m
    }
    private func seqs(_ m: Traveller) -> [Int]? {
        m.f.aboard(now: m.now).map { [$0.lastSeq, $0.nextSeq] }
    }

    func testOnAVehicleByPosition() {
        XCTAssertNil(seqs(board(50)), "still at the stop")
        let m = board(250)
        XCTAssertEqual(seqs(m), [1, 2])
        XCTAssertEqual(m.f.aboard(now: m.now)?.last.stopName, "Kornhausplatz")
        XCTAssertEqual(m.f.aboard(now: m.now)?.leg.tripID, "trip-11")
        XCTAssertEqual(seqs(board(900)), [2, 3])
        XCTAssertNil(seqs(board(1500)), "where they get off")
        XCTAssertNil(m.f.gotOff(now: m.now), "there is a position")
    }

    /// They have changed the trip on board, and change it again while the tram still stands at that stop, or has only just left.
    func testAJourneyFromOnBoardStartsOnTheVehicle() {
        let q = T.stop(1, "q", "Kornhausplatz", T.at(400, -100), at: dep), r = T.stop(
            2,
            "r",
            "Rosengarten",
            T.at(400, -800),
            at: dep + 140
        ),
            u = T.stop(3, "u", "Ostring", T.at(400, -1600), at: dep + 300)
        var on = T.ride("11", q, u, via: [r])
        on.ride.onboard = true
        var m = Traveller(
            [on, T.walk(.egress, [T.at(400, -1600), T.at(400, -1800)], dep: dep + 300, seconds: 154, from: u)],
            to: "Home",
            pin: T.at(400, -1800)
        )
        m.answer = { _ in .down }
        for d in stride(from: 0.0, through: 30, by: 10) { m.fix(400, -100 - d, dep + d / 5) }
        XCTAssertEqual(seqs(m), [1, 2])
    }

    func testWithoutAPositionByTheLiveTimes() {
        var m = board(250)
        m.wait(until: dep + 200)
        XCTAssertEqual(seqs(m), [2, 3])
        for _ in 0 ..< 4 { m.fix(900, -300, m.now + 5, acc: 300) }
        XCTAssertEqual(seqs(m), [2, 3], "GPS too coarse to tell: by the live times")
        m.wait(until: dep + 700)
        XCTAssertNil(seqs(m))
        XCTAssertEqual(m.f.gotOff(now: m.now)?.stopName, "Ostring")
        var before = traveller()
        before.wait(until: t0 + 60)
        XCTAssertNil(seqs(before))
        XCTAssertNil(before.f.gotOff(now: before.now), "on no vehicle yet")
    }

    /// So many fixes of 250 m, ten seconds apart.
    private func coarse(_ m: inout Traveller, _ n: Int, _ e: Double, _ north: Double) {
        for _ in 0 ..< n
        { m.fix(
            e,
            north,
            m.now + 10,
            acc: 250
        ) }
    }

    /// The bus has left without them and they walk away from its line, or they wait on at the stop: a coarse position since is no reason to plan on
    /// from that bus.
    func testACoarsePositionDoesNotPutThemOnABusTheyMissed() {
        var away = traveller()
        for k in 0 ... 30 { away.fix(400 * Double(k) / 30, 0, t0 + 10 * Double(k)) }
        for k in 1 ... 12 { away.fix(400 + 50 * Double(k), 0, dep + 10 * Double(k)) }
        XCTAssertEqual(away.f.track?.off, true)
        coarse(&away, 1, 1000, 0)
        XCTAssertNil(away.f.ridesOn(now: away.now))
        coarse(&away, 4, 1000, 0)
        XCTAssertLessThan(away.now, dep + 300, "the bus is still under way")
        XCTAssertNil(away.f.ridesOn(now: away.now))

        var waiting = traveller()
        for k in 0 ... 30 { waiting.fix(400 * Double(k) / 30, 0, t0 + 10 * Double(k)) }
        waiting.fix(400, -100, dep - 5)
        waiting.now = dep + 100
        waiting.live(state: .observed, observed: 1)
        waiting.fix(400, -100, dep + 100)
        XCTAssertNotNil(waiting.f.track?.missed)
        coarse(&waiting, 6, 1000, -100)
        XCTAssertLessThan(waiting.now, dep + 300)
        XCTAssertNil(waiting.f.ridesOn(now: waiting.now))
    }

    func testACoarsePositionDoesNotPutThemBackOnABusTheyLeft() {
        var m = board(250)
        XCTAssertNotNil(m.f.ridesOn(now: m.now))
        for k in 1 ... 10 { m.fix(400 + 50 * Double(k), -350, dep + 50 + 10 * Double(k)) }
        XCTAssertEqual(m.f.track?.off, true)
        coarse(&m, 5, 900, -350)
        XCTAssertLessThan(m.now, dep + 300)
        XCTAssertNil(m.f.ridesOn(now: m.now))
    }

    /// Left behind at the stop, and then only coarse positions come, along its line: on the way again, as far as they tell.
    func testCoarsePositionsAlongItsLineDoNotPutThemOnABusTheyMissed() {
        var m = traveller()
        for k in 0 ... 30 { m.fix(400 * Double(k) / 30, 0, t0 + 10 * Double(k)) }
        m.fix(400, -100, dep - 5)
        m.now = dep + 100
        m.live(state: .observed, observed: 1)
        m.fix(400, -100, dep + 100)
        XCTAssertNotNil(m.f.track?.missed)
        for k in 1 ... 4 { m.fix(400, -400, dep + 100 + 10 * Double(k), acc: 200) }
        XCTAssertEqual(m.f.track?.off, false)
        XCTAssertNil(m.f.track?.missed)
        XCTAssertNil(m.f.aboard(now: m.now))
        // on it, and it is cancelled: coarse ones do not keep them on it either
        var on = board(250)
        for k in 1 ... 4 { on.fix(400, -400, dep + 60 + 10 * Double(k), acc: 200) }
        XCTAssertEqual(seqs(on), [1, 2])
        on.live { $0.cancelled = true }
        XCTAssertNil(on.f.aboard(now: on.now))
    }

    /// Where another way begins, metres east and north of the start.
    private func again(_ m: Traveller) -> [Double]? {
        m.f.startAgain(now: m.now).map { s in let p = s.from.coordinate, o = T.at(0, 0), e = T.at(100, 0), n = T.at(
            0,
            100
        )
        return [
            ((p.longitude - o.longitude) / (e.longitude - o.longitude) * 100).rounded(),
            ((p.latitude - o.latitude) / (n.latitude - o.latitude) * 100).rounded()
        ]
        }
    }

    /// The bus has left without them, or they have got off it early, and then there is no position at all: by the live times they would be on it still, and
    /// after its end where it went to.
    func testWithoutAPositionTheyAreOnNoBusThatWentWithoutThem() {
        var waiting = traveller()
        for k in 0 ... 30 { waiting.fix(400 * Double(k) / 30, 0, t0 + 10 * Double(k)) }
        waiting.fix(400, -100, dep - 5)
        waiting.now = dep + 100
        waiting.live(state: .observed, observed: 1)
        waiting.fix(400, -100, dep + 100)
        XCTAssertNotNil(waiting.f.track?.missed)
        var away = traveller()
        for k in 0 ... 30 { away.fix(400 * Double(k) / 30, 0, t0 + 10 * Double(k)) }
        for k in 1 ... 12 { away.fix(400 + 50 * Double(k), 0, dep + 10 * Double(k)) }
        var early = board(250)
        for k in 1 ... 8 { early.fix(400 + 50 * Double(k), -350, dep + 50 + 10 * Double(k)) }
        for (m, place) in [(waiting, [400.0, -100]), (away, [1000, 0]), (early, [800, -350])] {
            var m = m
            XCTAssertNil(m.f.startAgain(now: m.now), "GPS says where they are")
            m.wait(until: dep + 235)
            XCTAssertFalse(m.f.hasPosition(now: m.now))
            XCTAssertNil(m.f.aboard(now: m.now), "\(place)")
            for t in [dep + 235, dep + 700] {
                m.wait(until: t)
                XCTAssertNil(m.f.gotOff(now: t), "\(place)")
                XCTAssertEqual(again(m), place)
                XCTAssertEqual(m.f.startAgain(now: t)?.isByPosition, true)
            }
        }
    }

    /// Off the way before the bus has left, and then no position: into an underground station, say. On it by its live times, where they can have walked to it.
    private func offBefore(_ e: Double, _ n: Double, at last: Double, _ m: Traveller? = nil) -> Traveller {
        var m = m ?? traveller()
        for k in 0 ... 10 { m.fix(400 * Double(k) / 30, 0, t0 + 10 * Double(k)) }
        for k in (0 ..< 4).reversed() { m.fix(e, n, last - 10 * Double(k)) }
        XCTAssertEqual(m.f.track?.off, true)
        return m
    }
    func testOffTheWayTheyMayStillHaveBoardedALaterBus() {
        // (283 m from the stop, 1.3 m/s)
        var m = offBefore(600, 100, at: dep - 180)
        m.wait(until: dep + 60)
        XCTAssertEqual(seqs(m), [1, 2])
        m.wait(until: dep + 700)
        XCTAssertEqual(m.f.startAgain(now: m.now)?.from.title, "Ostring", "and got off it there")
        XCTAssertEqual(m.f.startAgain(now: m.now)?.isByPosition, false)
        m = offBefore(600, 100, at: dep - 180)
        m.f.options.plan.walkSpeed = 0.6
        m.wait(until: dep + 60)
        XCTAssertNil(seqs(m), "not at their pace")
        XCTAssertEqual(again(m), [600, 100])
        // (a little room: they would be there 40 s after it has left, or 80 s)
        for (before, isOn) in [(170.0, true), (130, false)] {
            m = offBefore(600, 100, at: dep - before)
            m.wait(until: dep + 60)
            XCTAssertEqual(seqs(m) != nil, isOn, "\(before) s")
        }
        m = offBefore(1600, 100, at: dep - 180)
        m.wait(until: dep + 60)
        XCTAssertNil(seqs(m), "too far")
    }

    /// They could have reached it, but it does not run, or not from where they get on: they are where a position last had them, not where it would have gone.
    func testABusThatDoesNotRunTookThemNowhere() {
        for change in [{ $0.cancelled = true }, { $0.calls[0].skipped = true }] as [(inout Kante_V1_Trip) -> Void] {
            var m = offBefore(600, 100, at: dep - 180)
            m.live(0, change)
            for t in [dep + 60, dep + 700] {
                m.wait(until: t)
                XCTAssertNil(seqs(m))
                XCTAssertNil(m.f.gotOff(now: t))
                XCTAssertEqual(again(m), [600, 100])
            }
            // (nor where nobody ever saw them off the way)
            var unseen = traveller()
            unseen.live(0, change)
            unseen.wait(until: dep + 700)
            XCTAssertNil(unseen.f.startAgain(now: unseen.now))
        }
        // cancelled with them on it: it ended where they were
        var on = board(250)
        on.live { $0.cancelled = true }
        on.wait(until: dep + 700)
        XCTAssertEqual(again(on), [400, -350])
        // it does not stop where they get off: the last stop before
        var past = board(250)
        past.live { $0.calls[2].skipped = true }
        past.wait(until: dep + 700)
        XCTAssertEqual(past.f.startAgain(now: past.now)?.from.title, "Rosengarten")
    }

    /// Bus 11 to Rosengarten could be reached, and from there bus 12 to Ostring: each counts only where it runs itself.
    func testOfTwoBusesOnlyThoseThatRunTookThemOn() {
        let q = T.stop(1, "q", "Kornhausplatz", T.at(400, -100), at: dep), r = T.stop(
            2,
            "r",
            "Rosengarten",
            T.at(400, -800),
            at: dep + 140
        ),
            on = T.stop(1, "r", "Rosengarten", T.at(400, -800), at: dep + 300), u = T.stop(
                2,
                "u",
                "Ostring",
                T.at(400, -1600),
                at: dep + 500
            )
        func off() -> Traveller {
            var m = Traveller(
                [T.walk(.access, [T.at(0, 0), T.at(400, 0), T.at(400, -100)], dep: t0, seconds: 385, to: q), T.ride(
                    "11",
                    q,
                    r
                ), T.ride("12", on, u)],
                to: "Ostring",
                pin: T.at(400, -1600)
            )
            m.answer = { _ in .down }
            return offBefore(600, 100, at: dep - 180, m)
        }
        func line(_ m: Traveller) -> String? {
            m.f.aboard(now: m.now)?.leg.tripID
        }
        for isSeen in [false, true] {
            for (cancelled, onIt, end) in [(nil, "trip-12", "Ostring"), (1, nil, "Rosengarten"), (
                0,
                nil,
                nil
            )] as [(Int?, String?, String?)] {
                var m = off()
                if isSeen { m.fix(400, -100, dep - 20); m.fix(400, -100, dep - 5); for d in stride(
                    from: 0.0,
                    through: 250,
                    by: 50
                ) { m.fix(400, -100 - d, dep + d / 5) } }
                if let cancelled { m.live(cancelled) { $0.cancelled = true } }
                m.wait(until: dep + 400)
                // (seen on bus 11 they may be on bus 12 after it, also where the feed calls bus 11 off since)
                XCTAssertEqual(line(m), isSeen && cancelled == 0 ? "trip-12" : onIt, "\(isSeen) \(cancelled ?? -1)")
                m.wait(until: dep + 700)
                XCTAssertEqual(
                    m.f.gotOff(now: m.now)?.stopName,
                    isSeen && cancelled == 0 ? "Ostring" : end,
                    "\(isSeen) \(cancelled ?? -1)"
                )
            }
        }
    }

    /// The first of two or three buses that follow each other does not run, or one between them: by the live times they would be on the last one, but nothing took them to it.
    func testABusAfterOneThatDoesNotRunIsNotReached() {
        let q = T.stop(1, "q", "Kornhausplatz", T.at(400, -100), at: dep), r = T.stop(
            2,
            "r",
            "Rosengarten",
            T.at(400, -800),
            at: dep + 140
        ),
            r2 = T.stop(1, "r", "Rosengarten", T.at(400, -800), at: dep + 300), u = T.stop(
                2,
                "u",
                "Ostring",
                T.at(400, -1600),
                at: dep + 500
            ),
            u2 = T.stop(1, "u", "Ostring", T.at(400, -1600), at: dep + 600), w = T.stop(
                2,
                "w",
                "Saali",
                T.at(400, -2400),
                at: dep + 800
            )
        func way(isAtStop: Bool = true) -> Traveller {
            var m = Traveller(
                [
                    T.walk(.access, [T.at(0, 0), T.at(400, 0), T.at(400, -100)], dep: t0, seconds: 385, to: q),
                    T.ride("11", q, r),
                    T.ride("12", r2, u),
                    T.ride("13", u2, w)
                ],
                to: "Saali",
                pin: T.at(400, -2400)
            )
            m.answer = { _ in .down }
            guard isAtStop else { return m }
            for k in 0 ... 30 { m.fix(400 * Double(k) / 30, 0, t0 + 10 * Double(k)) }
            m.fix(400, -100, dep - 20)
            return m
        }
        // the first: they are at its stop still, whatever a rough guess says since
        var m = way()
        m.live(0) { $0.cancelled = true }
        m.fix(3000, 3000, dep - 5, acc: 2000)
        for t in [dep + 400, dep + 700, dep + 900] {
            m.wait(until: t)
            XCTAssertNil(m.f.aboard(now: t))
            XCTAssertNil(m.f.gotOff(now: t))
            XCTAssertEqual(again(m), [400, -100])
        }
        // the second: where the first one ends, also when they were off the way before it left
        for isOff in [false, true] {
            m = isOff ? offBefore(600, 100, at: dep - 180, way(isAtStop: false)) : way()
            m.live(1) { $0.cancelled = true }
            for t in [dep + 700, dep + 900] {
                m.wait(until: t)
                XCTAssertNil(m.f.aboard(now: t), "\(isOff)")
                XCTAssertEqual(m.f.gotOff(now: t)?.stopName, "Rosengarten", "\(isOff)")
            }
        }
        // (they were seen on the third all the same)
        m = way()
        m.live(1) { $0.cancelled = true }
        for d in stride(from: 0.0, through: 250, by: 50) { m.fix(400, -1600 - d, dep + 600 + d / 5) }
        m.wait(until: dep + 750)
        XCTAssertEqual(m.f.aboard(now: m.now)?.leg.tripID, "trip-13")
    }

    /// It is late: by its timetable it had left when they were seen, by its live times it had not.
    func testABusThatIsLateHasNotLeftYet() {
        var m = offBefore(600, 100, at: dep + 20)
        XCTAssertNil(m.f.startAgain(now: m.now))
        var late = m
        late.live { t in for k in t.calls.indices { if k > 0 { t.calls[k].arr += 240 }; t.calls[k].dep += 240 } }
        late.f.trip.applyLiveTimes(now: late.now)
        for (f, on) in [(m, false), (late, true)] {
            m = f
            m.wait(until: dep + 280)
            XCTAssertEqual(seqs(m) != nil, on)
        }
    }

    /// Below ground from the start: nothing ever said that they are not on it.
    func testOnTheBusWithCoarsePositionsAlone() {
        var m = traveller()
        for k in 0 ... 30 { m.fix(400 * Double(k) / 30, 0, t0 + 10 * Double(k)) }
        m.fix(400, -100, dep - 5)
        m.now = dep + 30
        coarse(&m, 6, 900, -300)
        XCTAssertEqual(m.f.ridesOn(now: m.now).map { [$0.lastSeq, $0.nextSeq] }, [1, 2])
    }

    /// "Replan" goes on from the vehicle they are on, unless they cannot be on it.
    func testAnotherWayStartsOnTheVehicle() {
        func on(_ m: Traveller) -> [Int]? {
            m.f.ridesOn(now: m.now).map { [$0.lastSeq, $0.nextSeq] }
        }
        var m = board(250)
        XCTAssertEqual(on(m), [1, 2])
        m.live { $0.calls[0].skipped = true }
        XCTAssertEqual(on(m), [1, 2], "they are seen on it")
        m.wait(until: dep + 200)
        XCTAssertEqual(on(m), [2, 3], "and were, before the signal went")
        var unseen = traveller()
        unseen.wait(until: dep + 60)
        XCTAssertNotNil(on(unseen), "by the live times")
        unseen.live { $0.calls[0].skipped = true }
        XCTAssertNil(on(unseen), "it did not stop for them")
        var off = board(250)
        off.live { $0.cancelled = true }
        XCTAssertNil(on(off))
    }

    func testAStopItDoesNotServeTodayIsNotTheNext() {
        var m = board(250)
        m.live { $0.calls[1].skipped = true }
        XCTAssertEqual(seqs(m), [1, 3])
    }
}
