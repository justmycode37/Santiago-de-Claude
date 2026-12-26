// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Which vehicle they are on, to plan on from it (group 28 of tools/test_via_plan.mts).
final class LiveAboardTests: XCTestCase {
    private typealias T = Town
    private let t0 = Town.noon
    private var dep: Double { t0 + 420 }

    /// To the bus at (400, -100), and with it by Rosengarten to Ostring.
    private func traveller() -> Traveller {
        let q = T.stop(1, "q", "Kornhausplatz", T.at(400, -100), at: dep), r = T.stop(2, "r", "Rosengarten", T.at(400, -800), at: dep + 140),
            u = T.stop(3, "u", "Ostring", T.at(400, -1600), at: dep + 300)
        var m = Traveller([T.walk(.access, [T.at(0, 0), T.at(400, 0), T.at(400, -100)], dep: t0, seconds: 385, to: q), T.ride("11", q, u, via: [r]),
                           T.walk(.egress, [T.at(400, -1600), T.at(400, -1800)], dep: dep + 300, seconds: 154, from: u)], to: "Home", pin: T.at(400, -1800))
        m.answer = { _ in .down }
        return m
    }
    /// So many metres past the stop they boarded at.
    private func board(_ metres: Double) -> Traveller {
        var m = traveller()
        for k in 0...30 { m.fix(400 * Double(k) / 30, 0, t0 + 10 * Double(k)) }
        m.fix(400, -100, dep - 5)
        for d in stride(from: 0, through: metres, by: 50) { m.fix(400, -100 - d, dep + d / 5) }
        return m
    }
    private func seqs(_ m: Traveller) -> [Int]? { m.f.aboard(now: m.now).map { [$0.lastSeq, $0.nextSeq] } }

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
        let q = T.stop(1, "q", "Kornhausplatz", T.at(400, -100), at: dep), r = T.stop(2, "r", "Rosengarten", T.at(400, -800), at: dep + 140),
            u = T.stop(3, "u", "Ostring", T.at(400, -1600), at: dep + 300)
        var on = T.ride("11", q, u, via: [r])
        on.ride.onboard = true
        var m = Traveller([on, T.walk(.egress, [T.at(400, -1600), T.at(400, -1800)], dep: dep + 300, seconds: 154, from: u)], to: "Home", pin: T.at(400, -1800))
        m.answer = { _ in .down }
        for d in stride(from: 0.0, through: 30, by: 10) { m.fix(400, -100 - d, dep + d / 5) }
        XCTAssertEqual(seqs(m), [1, 2])
    }

    func testWithoutAPositionByTheLiveTimes() {
        var m = board(250)
        m.wait(until: dep + 200)
        XCTAssertEqual(seqs(m), [2, 3])
        for _ in 0..<4 { m.fix(900, -300, m.now + 5, acc: 300) }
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
    private func coarse(_ m: inout Traveller, _ n: Int, _ e: Double, _ north: Double) { for _ in 0..<n { m.fix(e, north, m.now + 10, acc: 250) } }

    /// The bus has left without them and they walk away from its line, or they wait on at the stop: a coarse position since is no reason to plan on
    /// from that bus.
    func testACoarsePositionDoesNotPutThemOnABusTheyMissed() {
        var away = traveller()
        for k in 0...30 { away.fix(400 * Double(k) / 30, 0, t0 + 10 * Double(k)) }
        for k in 1...12 { away.fix(400 + 50 * Double(k), 0, dep + 10 * Double(k)) }
        XCTAssertEqual(away.f.track?.off, true)
        coarse(&away, 1, 1000, 0)
        XCTAssertNil(away.f.ridesOn(now: away.now))
        coarse(&away, 4, 1000, 0)
        XCTAssertLessThan(away.now, dep + 300, "the bus is still under way")
        XCTAssertNil(away.f.ridesOn(now: away.now))

        var waiting = traveller()
        for k in 0...30 { waiting.fix(400 * Double(k) / 30, 0, t0 + 10 * Double(k)) }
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
        for k in 1...10 { m.fix(400 + 50 * Double(k), -350, dep + 50 + 10 * Double(k)) }
        XCTAssertEqual(m.f.track?.off, true)
        coarse(&m, 5, 900, -350)
        XCTAssertLessThan(m.now, dep + 300)
        XCTAssertNil(m.f.ridesOn(now: m.now))
    }

    /// Below ground from the start: nothing ever said that they are not on it.
    func testOnTheBusWithCoarsePositionsAlone() {
        var m = traveller()
        for k in 0...30 { m.fix(400 * Double(k) / 30, 0, t0 + 10 * Double(k)) }
        m.fix(400, -100, dep - 5)
        m.now = dep + 30
        coarse(&m, 6, 900, -300)
        XCTAssertEqual(m.f.ridesOn(now: m.now).map { [$0.lastSeq, $0.nextSeq] }, [1, 2])
    }

    /// "Replan" goes on from the vehicle they are on, unless they cannot be on it.
    func testAnotherWayStartsOnTheVehicle() {
        func on(_ m: Traveller) -> [Int]? { m.f.ridesOn(now: m.now).map { [$0.lastSeq, $0.nextSeq] } }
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
