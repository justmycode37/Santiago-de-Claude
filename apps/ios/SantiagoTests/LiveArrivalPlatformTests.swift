// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Off a long train in Zürich HB: the IC 1's line ends in the middle of platform 33, the way through the 3D station starts there and goes
/// down to platform 43/44 (metres from that point, as the engine and the station's model have them).
final class LiveArrivalPlatformTests: XCTestCase {
    private typealias T = Town
    private let ARR = Town.noon + 3600
    private var DEP: Double { ARR + 600 }
    private static let track = [(-2000.0, 800.0), (-691, 282), (-555, 229), (-411, 164), (-1, -2)]
    private static let down = [
        (-5.0, 9.0),
        (-20, 14),
        (-17, 20),
        (-11, 36),
        (-5, 53),
        (8, 84),
        (17, 103),
        (20, 111),
        (39, 103)
    ]
    /// `m` metres along the platform from where the line ends, `side` metres to its left.
    private func along(_ m: Double, side: Double = 0) -> (e: Double, n: Double) {
        let l = hypot(410.0, 166.0)
        return (-1 + (m * 410 + side * 166) / l, -2 + (-m * 166 + side * 410) / l)
    }

    private func journey(
        mode: Kante_V1_Mode = .rail,
        change: Bool = true,
        answer: @escaping (WalkAsk) -> Traveller.Answer = { _ in .refused }
    ) -> Traveller {
        let bern = T.stop(1, "b", "Bern", T.at(-2000, 800), at: ARR - 120, label: "6"), hb = T.stop(
            2,
            "z33",
            "Zürich HB",
            T.at(-1, -2),
            at: ARR,
            label: "33"
        )
        let on = T.stop(1, "z43", "Zürich HB", T.at(161, 58), at: DEP, label: "43/44"), end = T.stop(
            3,
            "w",
            "Winterthur",
            T.at(14_000, 13_500),
            at: DEP + 1200,
            label: "5"
        )
        let ic = T.ride(
            "1",
            bern,
            hb,
            category: mode == .rail ? "IC" : "B",
            mode: mode,
            path: Self.track.map { T.at($0.0, $0.1) },
            pathAt: [0, 4]
        )
        var m = Traveller(
            change ? [ic, T.walk(
                .transfer,
                Self.down.map { T.at($0.0, $0.1) },
                dep: ARR,
                seconds: 141,
                from: hb,
                to: on
            ), T.ride("11", on, end, category: "S", mode: .rail)] : [ic],
            to: change ? "Winterthur" : "Zürich HB"
        )
        m.answer = answer
        return m
    }
    /// With the train, in a coach that stops `m` metres past the end of its line.
    @discardableResult
    private func arrive(_ t: inout Traveller, at m: Double) -> [Traveller.Shown] {
        stride(from: -30.0, through: 0, by: 2).map { s in
            let p = along(m + s * 12)
            return t.fix(p.e, p.n, ARR + s)
        }
    }

    func testWhoGetsOffFurtherAlongThePlatformIsOnTheWay() throws {
        for m in [50.0, 75, 120, 190] {
            var t = journey()
            XCTAssertEqual(t.f.trip.steps.map(\.kind).prefix(3), [.ride, .change, .ride])
            let came = arrive(&t, at: m), p = along(m)
            let stands = (1 ... 60).map { t.fix(p.e, p.n, ARR + 2 * Double($0)) }
            XCTAssertFalse((came + stands).contains { $0.off || $0.isOff }, "\(m) m")
            let g = try XCTUnwrap(stands.last?.says)
            XCTAssertEqual([g.title, g.line?.label], ["Walk to Platform 43/44", "S11"])
            XCTAssertEqual(
                g.metres ?? 0,
                147 + LiveGeo.distM(T.at(p.e, p.n), T.at(-5, 9)),
                accuracy: 12,
                "along the platform, and the walk"
            )
            XCTAssertLessThan(
                LiveGeo.distM(CLLocationCoordinate2D(try XCTUnwrap(t.f.trackingView(now: t.now)?.dot)), T.at(p.e, p.n)),
                1,
                "the dot stays where they are"
            )
            XCTAssertEqual(t.f.riding, [0])
        }
    }

    func testTheEngineIsAskedForTheWayFromWhereTheyStand() throws {
        let p = along(75), ways = [(p.e, p.n), (87, -34), (150, 60), (161, 58)].map { Town.at($0.0, $0.1) }
        var t = journey { a in .walk(Town.walk(.direct, ways, dep: Double(a.request.time), seconds: 178).walk) }
        arrive(&t, at: 75)
        let s = (1 ... 10).map { t.fix(p.e, p.n, ARR + 2 * Double($0)) }
        XCTAssertEqual(t.asked.count, 1)
        let r = try XCTUnwrap(t.asked.first).ask.request
        XCTAssertLessThan(LiveGeo.distM(r.from.pos.coordinate, T.at(p.e, p.n)), 1)
        XCTAssertEqual(r.to.quay, "z43")
        XCTAssertFalse(s.contains { $0.off || $0.isOff })
        XCTAssertEqual(
            s.last?.says?.metres ?? 0,
            LiveGeo.lengthKm(ways) * 1000,
            accuracy: 2,
            "nothing is added to that one"
        )
        XCTAssertFalse(t.fix(150, 60, ARR + 120).off)
    }

    func testAlongThePlatformAndDownTheStairs() throws {
        var t = journey()
        arrive(&t, at: 120)
        var said: [Double] = [], when = ARR
        for m in stride(from: 120.0, through: 0, by: -4) {
            when += 3
            let p = along(m), s = t.fix(p.e, p.n, when)
            XCTAssertFalse(s.off, "\(m) m")
            XCTAssertEqual(s.says?.title, "Walk to Platform 43/44", "\(m) m")
            said.append(try XCTUnwrap(s.says?.metres))
        }
        XCTAssertGreaterThan(said[0], 250)
        XCTAssertEqual(try XCTUnwrap(said.last), 147, accuracy: 20)
        XCTAssertTrue(zip(said, said.dropFirst()).allSatisfy { $1 < $0 + 1 }, "\(said)")
        for (e, n) in Self.down.dropFirst(2) { when += 12; XCTAssertFalse(t.fix(e, n, when).off) }
        // (they have been on their way: back up at the far end it is said)
        when += 60
        let p = along(120)
        let back = (1 ... 4).map { t.fix(p.e, p.n, when + 3 * Double($0)) }
        XCTAssertEqual(back.last?.isOff, true)
    }

    func testWhoWalksAwayFromThePlatformIsToldAsBefore() {
        // across the tracks, the other way from the stairs
        var t = journey()
        arrive(&t, at: 75)
        var when = ARR, out: [Traveller.Shown] = []
        for side in stride(from: 0.0, through: -100, by: -2) {
            when += 2; let p = along(75, side: side); out.append(t.fix(
                p.e,
                p.n,
                when
            ))
        }
        XCTAssertFalse(out[...15].contains { $0.off })
        XCTAssertTrue(out[35...].allSatisfy(\.isOff))
        // on and on past the platform's end
        t = journey()
        arrive(&t, at: 150)
        when = ARR
        out = []
        for m in stride(from: 150.0, through: 300, by: 3) { when += 2; let p = along(m); out.append(t.fix(
            p.e,
            p.n,
            when
        )) }
        XCTAssertFalse(out[...16].contains { $0.off })
        XCTAssertEqual(out.last?.isOff, true)
    }

    func testOnlyForTheFirstMinutesAndOnlyOffATrain() {
        var t = journey()
        arrive(&t, at: 75)
        let p = along(75), s = (1 ... 40).map { t.fix(p.e, p.n, ARR + 10 * Double($0)) }
        XCTAssertFalse(s[..<29].contains { $0.off })
        XCTAssertEqual(s.last?.isOff, true)
        var bus = journey(mode: .bus)
        arrive(&bus, at: 75)
        XCTAssertEqual((1 ... 5).map { bus.fix(p.e, p.n, ARR + 3 * Double($0)) }.last?.isOff, true)
    }

    func testAheadOfTimeTheyAreStillOnTheTrain() {
        var t = journey()
        t.fix(-411, 164, ARR - 100)
        let p = along(75), s = (0 ..< 10).map { t.fix(p.e, p.n, ARR - 80 + 3 * Double($0)) }
        XCTAssertFalse(s.contains { $0.off })
        XCTAssertEqual(s.last?.says?.title, "Get off at Zürich HB")
    }

    /// The next train leaves from the same platform, along it or (`away`) not; `stairs`: from the next one, 20 m aside, by an underpass.
    private func near(away: Bool = false, stairs: Bool = false) -> Traveller {
        let p = along(0, side: stairs ? 20 : 10), out = away ? along(0, side: 300) : along(-300, side: 10),
            across = T.at(
                p.e,
                p.n
            )
        let bern = T.stop(1, "b", "Bern", T.at(-2000, 800), at: ARR - 120, label: "6"), hb = T.stop(
            2,
            "z33",
            "Zürich HB",
            T.at(-1, -2),
            at: ARR,
            label: "33"
        )
        let on = T.stop(1, "z34", "Zürich HB", across, at: DEP, label: "34"), end = T.stop(
            3,
            "w",
            "Winterthur",
            T.at(14_000, 13_500),
            at: DEP + 1200,
            label: "5"
        )
        var walk = T.walk(.transfer, [T.at(-1, -2), across], dep: ARR, seconds: 60, from: hb, to: on)
        if stairs { (walk.walk.stairsDown, walk.walk.stairsUp) = (20, 20) }
        var m = Traveller(
            [
                T.ride("1", bern, hb, category: "IC", mode: .rail, path: Self.track.map { T.at($0.0, $0.1) }, pathAt: [
                    0,
                    4
                ]),
                walk,
                T.ride(
                    "11",
                    on,
                    end,
                    category: "S",
                    mode: .rail,
                    path: [across, T.at(out.e, out.n), T.at(14_000, 13_500)],
                    pathAt: [0, 2]
                )
            ],
            to: "Winterthur"
        )
        m.answer = { _ in .refused }
        return m
    }

    func testAChangeAtTheSamePlatformIsAtTheNextTrainAlready() throws {
        for away in [false, true] {
            for m in [50.0, 150] {
                var t = near(away: away)
                arrive(&t, at: m)
                let p = along(m), stands = (1 ... 20).map { t.fix(p.e, p.n, ARR + 2 * Double($0)) }
                XCTAssertFalse(stands.contains { $0.off || $0.isOff })
                XCTAssertEqual(Set(stands.map { $0.says?.title }), ["Platform 34"], "\(m) m, away \(away)")
                XCTAssertNil(stands.last?.says?.metres)
                XCTAssertEqual(t.asked.count, 0)
            }
        }
        var t = near(stairs: true)
        arrive(&t, at: 100)
        let p = along(100), g = try XCTUnwrap((1 ... 5).map { t.fix(p.e, p.n, ARR + 2 * Double($0)) }.last?.says)
        XCTAssertEqual(g.title, "Walk to Platform 34", "the next platform, by the stairs: back to them")
        XCTAssertEqual(g.metres ?? 0, 110, accuracy: 15)
    }

    func testTheyAreNotAtTheDoorYetAtTheFarEndOfThePlatform() {
        let bern = T.stop(1, "b", "Bern", T.at(-2000, 800), at: ARR - 120, label: "6"), hb = T.stop(
            2,
            "z33",
            "Zürich HB",
            T.at(-1, -2),
            at: ARR,
            label: "33"
        )
        var t = Traveller(
            [
                T.ride(
                    "1",
                    bern,
                    hb,
                    category: "IC",
                    mode: .rail,
                    path: Self.track.map { T.at($0.0, $0.1) },
                    pathAt: [0, 4]
                ),
                T.walk(.egress, [T.at(-1, -2), T.at(-1, 18)], dep: ARR, seconds: 20, from: hb)
            ],
            to: "Home",
            pin: T.at(-1, 18)
        )
        t.answer = { _ in .refused }
        arrive(&t, at: 180)
        let far = along(180)
        XCTAssertFalse((1 ... 5).map { t.fix(far.e, far.n, ARR + 3 * Double($0)) }.contains { $0.arrived || $0.off })
        for m in stride(from: 180.0, through: 0, by: -6) {
            let p = along(m); t.fix(p.e, p.n, ARR + 20 + (180 - m) / 1.5)
        }
        XCTAssertEqual(t.shown.arrived, true)
    }

    func testWhereTheTripEndsWithTheTrainTheyHaveArrived() {
        var t = journey(change: false)
        arrive(&t, at: 120)
        let p = along(120), s = (1 ... 5).map { t.fix(p.e, p.n, ARR + 3 * Double($0)) }
        XCTAssertFalse(s.contains { $0.off })
        XCTAssertEqual(s.last?.arrived, true)
    }
}
