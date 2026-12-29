// LOGIC_TEST
import XCTest
@testable import Santiago

/// The speed measured on the runs and trails, against the web's cases (apps/web/tests/test_extensions.mts).
final class OutdoorsSkiTrackingTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    typealias R = OutdoorsSkiRouterTests
    let day = "2026-12-12"

    private func ski(_ fixes: [LiveFix], _ area: SportArea = R.area(), simulated: Bool = false) -> SportHistory
        .Day
    {
        Out.track(
            .ski,
            fixes,
            area,
            simulated: simulated
        ).tally()
    }
    private func run(side: Double = 0, jitter: Double = 0, accuracy: Double = 5, phone: Double? = nil) -> [LiveFix] {
        Out.fixes(R.east(0.05), R.east(0.65), 10, side: side, jitter: jitter, accuracy: accuracy, phone: phone)
    }

    func testARunDown() throws {
        let sums = ski(run(side: 12)), t = try XCTUnwrap(sums["intermediate"])
        XCTAssertEqual(sums.count, 1)
        XCTAssertEqual(t.m, 1200, accuracy: 15)
        XCTAssertEqual(t.s, 120, accuracy: 2)
        XCTAssertEqual(t.m / t.s * 3.6, 36, accuracy: 1)
        XCTAssertLessThan(t.top, 60)
        XCTAssertEqual(try XCTUnwrap(ski(run(side: 12, phone: 11))["intermediate"]).top, 39.6, accuracy: 0.5)
        for odd in [0.0, 60, 25] { XCTAssertEqual(
            try XCTUnwrap(ski(run(phone: odd))["intermediate"]).top,
            36,
            accuracy: 0.5,
            "a speed that cannot be"
        ) }
        let noisy = try XCTUnwrap(ski(run(jitter: 4))["intermediate"])
        XCTAssertEqual(noisy.m / noisy.s * 3.6, 36, accuracy: 1)
        XCTAssertLessThan(noisy.top, 45)
        let twice = run().flatMap { [$0, $0] }
        XCTAssertEqual(ski(twice)["intermediate"]?.s, 120)
    }

    func testWhatIsNotSkiing() {
        XCTAssertTrue(ski(Out.fixes(Out.p(8, 46), Out.p(8, 46.0175), 5)).isEmpty, "on the lift")
        XCTAssertTrue(ski(Out.fixes(R.west(1), R.west(0), 5)).isEmpty, "up a run")
        XCTAssertTrue(ski(run(accuracy: 40)).isEmpty)
        XCTAssertTrue(ski(run(), simulated: true).isEmpty)
        XCTAssertTrue(
            ski(Out.fixes(R.east(0.3), R.east(0.3), 1) + Out.fixes(R.east(0.3), R.east(0.31), 0.5)).isEmpty,
            "standing"
        )
        let a = R.area("gondola"), under = Out.run("Under", .easy, [Out.p(8.0002, 46.0178), Out.p(8.0002, 46.001)])
        let cabin = Out.area(lifts: a.lifts, ways: a.ways + [under])
        XCTAssertTrue(ski(Out.fixes(Out.p(8, 46.0175), Out.p(8, 46.001), 7), cabin).isEmpty, "in the cabin above a run")
        XCTAssertNotNil(ski(Out.fixes(Out.p(8.0004, 46.0175), Out.p(8.0004, 46.001), 7), cabin)["easy"])
        var both = a.ways
        both[0].twoWay = true
        XCTAssertNil(
            ski(run(), Out.area(lifts: a.lifts, ways: both))["intermediate"],
            "a run skied both ways has no way down"
        )
    }

    func testFixesThatJump() throws {
        let far = Out.p(8.02, 46.01)
        func moved(_ at: [Int: SportPoint]) -> [LiveFix] {
            run().enumerated().map { i, f in at[i].map { Out.fix(
                $0,
                seconds: Double(i)
            ) } ?? f }
        }
        let one = try XCTUnwrap(ski(moved([40: far]))["intermediate"])
        XCTAssertEqual(one.m, 1200, accuracy: 15)
        XCTAssertLessThan(one.top, 40)
        let two = try XCTUnwrap(ski(moved([40: far, 41: Out.p(8.02, 46.0101)]))["intermediate"])
        XCTAssertTrue(two.m > 1100 && two.m < 1215)
        XCTAssertLessThan(two.top, 40)
        XCTAssertEqual(
            ski(run().enumerated().filter { $0.offset < 30 || $0.offset > 60 }.map(\.element))["intermediate"]?.s,
            88,
            "a gap is not measured"
        )
        XCTAssertEqual(try XCTUnwrap(ski([Out.fix(far, seconds: -1)] + run())["intermediate"]).m, 1200, accuracy: 25)
    }

    func testTwoRunsInARow() throws {
        let a = Out.area(ways: [
            Out.run("Upper", .intermediate, [Out.p(8.05, 46.02), Out.p(8.05, 46.01)]),
            Out.run("Lower", .easy, [Out.p(8.05, 46.01), Out.p(8.05, 46)])
        ])
        let t = ski(Out.fixes(Out.p(8.05, 46.019), Out.p(8.05, 46.001), 10), a)
        XCTAssertEqual(try XCTUnwrap(t["intermediate"]).m + XCTUnwrap(t["easy"]).m, 2000, accuracy: 15)
    }

    func testAcrossAHairpin() {
        let e = Out.east, d = Out.degree
        let a = Out.area(ways: [Out.run(
            "H",
            .advanced,
            [
                Out.p(8.1, 46.02),
                Out.p(8.1, 46.02 - 500 * d),
                Out.p(8.1 + 40 * e, 46.02 - 500 * d),
                Out.p(8.1 + 40 * e, 46.02)
            ]
        )])
        func fix(_ east: Double, _ south: Double, _ t: Double) -> LiveFix {
            Out.fix(
                Out.p(8.1 + east * e, 46.02 - south * d),
                seconds: t
            )
        }
        var t = SportTracker(.ski)
        XCTAssertNil(t.step(a, fix(15, 400, 0)))
        XCTAssertNotNil(t.step(a, fix(15, 450, 5)))
        XCTAssertNil(t.step(a, fix(28, 470, 10)), "over to the other side is no way along it")
    }

    private let straight = Out.area(ways: [Out.run("L", .easy, [Out.p(8.2, 46.05), Out.p(8.2, 46)])])

    func testNoisyFixes() {
        func measured(_ speed: Double, _ sigma: Double, _ hz: Int, stop: Int = 0) -> (kmh: Double, s: Double) {
            var rnd = Out.Random(), e = 0.0, at = 0.0
            let fixes = (0 ..< 400 * hz).map { i in
                e = 0.7 * e + (-2 * log(rnd.next())).squareRoot() * cos(2 * .pi * rnd.next()) * sigma * (1 - 0.49)
                    .squareRoot()
                if i > 0,
                   (Double(i) / Double(hz))
                       .truncatingRemainder(dividingBy: 40) < Double(40 - stop) { at += speed / Double(hz) }
                return Out.fix(Out.p(8.2, 46.05 - (at + e) * Out.degree), seconds: Double(i) / Double(hz))
            }
            let t = ski(fixes, straight)["easy"] ?? SportTally()
            return (t.s > 0 ? t.m / t.s * 3.6 : 0, t.s)
        }
        for (speed, sigma, hz, lo, hi) in [
            (3.0, 3.0, 1, 10.3, 11.3),
            (2, 4, 1, 7.2, 10.5),
            (10, 2, 5, 35.5, 36.5),
            (2, 2, 5, 7, 8),
            (25, 3, 5, 88.5, 91.5)
        ] {
            let kmh = measured(speed, sigma, hz).kmh
            XCTAssertTrue(kmh >= lo && kmh <= hi, "\(speed) m/s, ±\(sigma) m, \(hz) Hz: \(kmh)")
        }
        for (sigma, hz) in [(1.0, 1), (2, 5)] {
            let m = measured(8, sigma, hz, stop: 15)
            XCTAssertTrue(m.kmh > 23 && m.kmh < 30 && m.s < 305, "with stops: \(m)")
        }
        for (sigma, hz) in [(3.0, 1), (2, 5)] { XCTAssertLessThan(measured(0, sigma, hz).s, 100, "standing") }
    }

    func testStopsAndStarts() {
        func along(_ at: [(Double, Double)]) -> SportTally? {
            ski(
                at.map { Out.fix(Out.p(8.2, 46.05 - $0.1 * Out.degree), seconds: $0.0) },
                straight
            )["easy"]
        }
        XCTAssertNil(along([(0, 100), (1, 100), (2, 100), (3, 100), (4, 100), (5, 250), (6, 100), (7, 100)]))
        XCTAssertEqual(along([(0, 100), (1, 100), (2, 100), (3, 100), (4, 100), (21, 270)])?.m ?? 0, 170, accuracy: 0.5)
        XCTAssertNil(along([(0, 100), (0.2, 85), (0.4, 85), (0.6, 100), (0.9, 100)]))
    }

    func testHistory() {
        func history(_ json: String) -> SportHistory {
            SportHistory(.ski, data: Data(json.utf8))
        }
        for odd in ["null", "[]", "\"x\"", "5", ""] { XCTAssertTrue(history(odd).isEmpty) }
        let bad = history(#"""
        {"2026-12-12":{"easy":null,"bogus":{"s":1,"m":1,"top":1},"intermediate":{"s":0,"m":1,"top":1},"advanced":{"s":10,"m":"x","top":1},
          "expert":{"s":10,"m":5,"top":-1},"novice":{"s":10,"m":50,"top":20}},"garbage":{"easy":{"s":1,"m":1,"top":1}},"2026-12-11":{"easy":{"s":10}},"2026-12-10":[]}
        """#)
        XCTAssertEqual(bad.days, [day: ["novice": SportTally(s: 10, m: 50, dz: 0, top: 20)]])
        XCTAssertNil(bad.kmh)
        XCTAssertTrue(history(
            #"{"2026-12-12":{"easy":{"s":5e-324,"m":1,"top":1},"novice":{"s":1e300,"m":1,"top":1},"expert":{"s":1,"m":1e300,"top":1},"advanced":{"s":1,"m":1,"top":1e300}}}"#
        )
        .isEmpty)
        XCTAssertEqual(SportHistory(.ski, data: bad.data ?? Data()), bad)
        var days = SportHistory(.ski)
        for i in 0 ..< SportHistory.maxDays + 5 { days.add(
            SportStretch(grade: 1, seconds: 1, metres: 5, top: 18),
            on: Out.day("2026-01-01", plus: i)
        ) }
        XCTAssertEqual(days.days.count, SportHistory.maxDays)
        XCTAssertNil(days.days["2026-01-01"])
        XCTAssertEqual(days.tally()["easy"]?.s, Double(SportHistory.maxDays))
        XCTAssertNil(days.kmh)
        XCTAssertEqual(history(#"{"2026-12-12":{"intermediate":{"s":600,"m":6000,"top":50}}}"#).kmh, 40)
        XCTAssertEqual(
            history(
                #"{"2026-12-12":{"easy":{"s":300,"m":3000,"top":40}},"2026-12-13":{"advanced":{"s":300,"m":2250,"top":30}}}"#
            )
            .kmh,
            36
        )
        XCTAssertEqual(history(#"{"2026-12-12":{"easy":{"s":600,"m":24000,"top":0}}}"#).kmh, 80)
        XCTAssertEqual(history(#"{"2026-12-12":{"easy":{"s":600,"m":300,"top":0}}}"#).kmh, 5)
    }
}

final class OutdoorsBikeTrackingTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private func line(
        _ name: String,
        _ lon: Double,
        _ z0: Double,
        _ z1: Double,
        kind: String = "path",
        grade: Int? = nil,
        oneWay: Bool = false
    ) -> SportWay {
        Out.trail(
            name,
            kind,
            (0 ... 50).map { (lon, 46.05 - Double($0) * 0.001, z0 + (z1 - z0) * Double($0) / 50) },
            grade: grade,
            oneWay: oneWay
        )
    }
    private lazy var area = Out.area(
        box: SportBox(8.2, 46, 8.24, 46.05),
        lifts: [Out.lift("Chair", "chair_lift", [Out.p(8.23, 46), Out.p(8.23, 46.05)])],
        ways: [
            line("Down", 8.2, 1500, 1000, grade: 2), line("Steep", 8.21, 1500, 1000, grade: 3), line(
                "Flat",
                8.22,
                1010,
                1000,
                grade: 1,
                oneWay: true
            ),
            line("Under", 8.2302, 1000, 1000, kind: "track"), line("Gentle", 8.24, 1000, 1111, grade: 4), line(
                "Level",
                8.25,
                1000,
                1000,
                kind: "track"
            )
        ]
    )

    private func ride(_ fixes: [LiveFix], _ a: SportArea? = nil, simulated: Bool = false) -> SportHistory
        .Day
    {
        Out.track(
            .mtb,
            fixes,
            a ?? area,
            simulated: simulated
        ).tally()
    }
    private func fixes(
        _ y0: Double,
        _ y1: Double,
        _ speed: Double,
        lon: Double = 8.2,
        accuracy: Double = 5,
        phone: Double? = nil
    ) -> [LiveFix] {
        Out.fixes(Out.p(lon, y0), Out.p(lon, y1), speed, accuracy: accuracy, phone: phone)
    }

    func testDownAndUp() throws {
        let down = try XCTUnwrap(ride(fixes(46.045, 46.005, 5))["down2"]), up = ride(fixes(46.005, 46.045, 2)),
            u = try XCTUnwrap(up["up2"])
        XCTAssertTrue(Out.near(down.m, 4448, 0.01) && Out.near(down.dz, -400, 0.01) && Out.near(
            down.m / down.s * 3.6,
            18,
            0.01
        ))
        XCTAssertEqual(up.count, 1)
        XCTAssertTrue(Out.near(u.dz, 400, 0.01) && Out.near(u.dz / u.s * 3600, 648, 0.01))
        XCTAssertTrue(Out.near(try XCTUnwrap(ride(fixes(46.005, 46.045, 1.4))["up2"]).m, 4448, 0.02))
        XCTAssertEqual(try XCTUnwrap(ride(fixes(46.045, 46.005, 5, phone: 5.5))["down2"]).top, 19.8, accuracy: 0.5)
    }

    func testWhatCounts() {
        for (lon, y0, y1, speed, accuracy, want) in [
            (8.2, 46.005, 46.045, 6.0, 5.0, ""), (8.21, 46.005, 46.045, 2, 5, ""),
            (8.21, 46.045, 46.005, 4, 5, "down3"),
            (
                8.22,
                46.045,
                46.005,
                5,
                5,
                "flat1"
            ),
            (8.22, 46.005, 46.045, 5, 5, ""), (8.23, 46.005, 46.045, 3, 5, ""), (8.2302, 46.005, 46.045, 5, 5, "flat0"),
            (
                8.2,
                46.045,
                46.005,
                5,
                40,
                ""
            ),
            (8.24, 46.045, 46.005, 2, 5, ""), (8.24, 46.005, 46.045, 4, 5, "flat4"),
        ] { XCTAssertEqual(
            ride(fixes(y0, y1, speed, lon: lon, accuracy: accuracy)).keys.sorted().joined(separator: ","),
            want,
            "\(lon) from \(y0) at \(speed) m/s"
        ) }
        XCTAssertTrue(ride(fixes(46.045, 46.005, 5), simulated: true).isEmpty)
        for speed in [0, nil] as [Double?] {
            XCTAssertTrue(ride((0 ..< 600).map { Out.fix(
                Out.p(8.2, 46.02 + ($0 % 2 == 1 ? 2 : -2) * Out.degree),
                seconds: Double($0),
                speed: speed
            ) }).isEmpty)
        }
    }

    func testNoisyFixes() throws {
        var rnd = Out.Random()
        func wander(_ f: [LiveFix], _ sigma: Double, _ accuracy: Double) -> [LiveFix] {
            var x = 0.0, y = 0.0
            return f.map { f in
                x = 0.9 * x + (rnd.next() * 2 - 1) * sigma * 0.75
                y = 0.9 * y + (rnd.next() * 2 - 1) * sigma * 0.75
                return LiveFix(
                    coordinate: Out.p(f.coordinate.longitude + x * Out.east, f.coordinate.latitude + y * Out.degree)
                        .coordinate,
                    accuracy: accuracy,
                    time: f.time,
                    speed: f.speed
                )
            }
        }
        let e = Out.east, d = Out.degree
        let hairpin = Out.area(ways: [Out.trail(
            "Hairpin",
            "path",
            [
                (8.1, 46.02, 1500),
                (8.1, 46.02 - 500 * d, 1450),
                (8.1 + 40 * e, 46.02 - 500 * d, 1446),
                (8.1 + 40 * e, 46.02, 1396)
            ],
            grade: 2
        )])
        func at(_ east: Double, _ south: Double, _ t: Double, _ accuracy: Double = 5) -> LiveFix {
            Out.fix(
                Out.p(8.1 + east * e, 46.02 - south * d),
                seconds: t,
                accuracy: accuracy
            )
        }
        var t = SportTracker(.mtb)
        XCTAssertNil(t.step(hairpin, at(15, 400, 0)))
        XCTAssertNotNil(t.step(hairpin, at(15, 450, 5)))
        XCTAssertNil(t.step(hairpin, at(28, 470, 10)))
        var round: [LiveFix] = [], a = 300.0
        while a < 740 {
            round.append(at(
                a < 500 ? 0 : a < 540 ? a - 500 : 40,
                a < 500 ? a : a < 540 ? 500 : 1040 - a,
                Double(round.count),
                20
            ))
            a += 1.39
        }
        XCTAssertGreaterThan(ride(round, hairpin).values.reduce(0) { $0 + $1.m }, 440 * 0.75)
        let climb = try XCTUnwrap(ride(wander(fixes(46.005, 46.045, 1.39), 8, 20))["up2"])
        XCTAssertTrue(climb.m > 4448 * 0.8 && Out.near(climb.m / climb.s * 3.6, 5, 0.15))
        let level = try XCTUnwrap(ride(wander(fixes(46.005, 46.045, 5, lon: 8.25), 6, 15))["flat0"])
        XCTAssertTrue(level.m > 4448 * 0.9 && Out.near(level.m / level.s * 3.6, 18, 0.1))
        let idle = wander((0 ..< 600).map { Out.fix(Out.p(8.2, 46.02), seconds: Double($0), accuracy: 15) }, 8, 15)
        XCTAssertLessThan(ride(idle).values.reduce(0) { $0 + $1.m }, 30)
    }

    func testGapsAndJumps() throws {
        let full = fixes(46.045, 46.035, 5), jumpy = full.enumerated().map { i, f in i == 40 ? Out.fix(
            Out.p(8.25, 46.04),
            seconds: 40
        ) : f }
        let j = try XCTUnwrap(ride(jumpy)["down2"]), f = try XCTUnwrap(ride(full)["down2"])
        let gap =
            try XCTUnwrap(ride(full.enumerated().filter { $0.offset < 30 || $0.offset > 60 }.map(\.element))["down2"])
        XCTAssertTrue(Out.near(j.m, f.m, 0.01) && j.top < 25)
        XCTAssertEqual(f.s - gap.s, 32, accuracy: 2)
    }

    // MARK: History

    private func history(_ kinds: [String: [Double]]) -> SportHistory {
        SportHistory(.mtb, days: ["2026-12-12": kinds.mapValues { SportTally(s: $0[0], m: $0[1], dz: $0[2], top: 0) }])
    }

    func testKept() {
        let t = #"{"s":10,"m":50,"dz":-5,"top":20}"#
        let h = SportHistory(
            .mtb,
            data: Data(#"{"2026-99-99":{"down2:-10":\#(t)},"2026-02-30":{"down2:-10":\#(t)},"2026-02-28":{"down2:-10":\#(t),"down2:x":\#(t),"up4:+2":\#(t),"down2":\#(t),"up0:6":\#(t)},"2026-02-27":{"flat0:-0":{"s":10,"m":0,"dz":0,"top":0}}}"#
                .utf8)
        )
        XCTAssertEqual(h.days, ["2026-02-28": ["down2:-10": SportTally(s: 10, m: 50, dz: -5, top: 20)]])
        XCTAssertEqual(SportHistory(.mtb, data: h.data ?? Data()), h)
        XCTAssertNil(h.kmh)
        XCTAssertEqual(h.tally()["down2"]?.m, 50)
        var signs = SportHistory(.mtb)
        signs.add(
            SportStretch(direction: .flat, grade: 0, seconds: 60, metres: 300, rise: -3, top: 18),
            on: "2026-12-12"
        )
        signs.add(
            SportStretch(direction: .flat, grade: 0, seconds: 60.04, metres: 300.04, rise: 5.004, top: 18.04),
            on: "2026-12-12"
        )
        XCTAssertEqual(signs.days["2026-12-12"]?.keys.sorted(), ["flat0:+2", "flat0:-2"])
        XCTAssertEqual(signs.days["2026-12-12"]?["flat0:+2"], SportTally(s: 60, m: 300, dz: 5, top: 18))
    }

    func testMeasuredSpeedAndClimb() {
        func measure(_ kmh: Double, _ climb: Double,
                     _ xs: [(SportStretch.Direction, Int, Double, Double)]) -> SportHistory
        {
            var h = SportHistory(.mtb)
            for (i, x) in xs.enumerated() {
                h.add(
                    SportStretch(direction: x.0, grade: x.1, seconds: BikeRouter.seconds(
                        x.2,
                        rising: x.3,
                        grade: x.1,
                        kmh: kmh,
                        climb: climb
                    ), metres: x.2, rise: x.3, top: 30),
                    on: Out.day("2026-12-01", plus: i % 3)
                )
            }
            return h
        }
        let mixed: [(SportStretch.Direction, Int, Double, Double)] = [
            (.down, 0, 5000, -400),
            (.down, 2, 3000, -300),
            (.down, 5, 1000, -200),
            (.flat, 1, 2000, -20),
            (.flat, 0, 2000, 40),
            (.up, 0, 4000, 320),
            (.up, 1, 2000, 200),
            (.up, 2, 1000, 100)
        ]
        for (kmh, climb) in [(20.0, 750.0), (32, 600), (9, 300)] {
            let h = measure(kmh, climb, mixed)
            XCTAssertEqual(h.kmh, kmh)
            XCTAssertEqual(h.climb(at: kmh), climb)
        }
        for (kmh, climb) in [(24.0, 900.0), (12, 450)] {
            XCTAssertEqual(
                measure(kmh, climb, [(.flat, 0, 5000, 149), (.flat, 1, 2000, 50), (.flat, 2, 1000, 20)]).kmh,
                kmh
            )
        }
        XCTAssertEqual(
            measure(16, 600, [
                (.down, 2, 1000, -40),
                (.down, 2, 1000, -300),
                (.down, 2, 1000, -40),
                (.down, 2, 1000, -300)
            ]).kmh,
            16
        )
        var gentle = SportHistory(.mtb)
        for _ in 0 ..< 40 { gentle.add(
            SportStretch(direction: .flat, grade: 0, seconds: 30, metres: 120, rise: 2.4, top: 16),
            on: "2026-12-12"
        ) }
        XCTAssertNil(gentle.climb(at: 16))
        XCTAssertNotNil(gentle.kmh)
        XCTAssertNil(history(["up0:+8": [599, 2000, 150]]).climb(at: 16))
        XCTAssertEqual(history(["down0:-6": [600, 30000, -2000]]).kmh, 40)
        XCTAssertEqual(history(["down0:-6": [600, 300, -20]]).kmh, 6)
        XCTAssertEqual(history(["up0:+10": [600, 100, 10]]).climb(at: 16), 100)
        XCTAssertEqual(history(["up0:+10": [600, 10000, 1000]]).climb(at: 16), 2000)
    }
}

/// When a day is measured with the phone in a pocket, and when that ends.
final class OutdoorsWatchTests: XCTestCase {
    private let hut = Out.p(8, 46)
    private func after(_ minutes: Double, _ p: SportPoint? = nil, accuracy: Double = 10) -> LiveFix {
        Out.fix(
            p ?? hut,
            seconds: minutes * 60,
            accuracy: accuracy
        )
    }
    private func north(_ m: Double) -> SportPoint {
        Out.p(8, 46 + m * Out.degree)
    }

    func testLunch() {
        var w = SportWatch()
        w.step(isNear: true, fix: after(0), measured: true)
        XCTAssertEqual(w.level, .measure)
        w.step(isNear: true, fix: after(9))
        XCTAssertEqual(w.level, .measure)
        w.step(isNear: true, fix: after(11, north(100)))
        XCTAssertEqual(w.level, .rest)
        w.step(isNear: true, fix: after(40, north(400), accuracy: 900))
        XCTAssertEqual(w.level, .rest, "a rough fix is no way gone")
        w.step(isNear: true)
        XCTAssertEqual(w.level, .rest, "nothing new")
        w.step(isNear: true, fix: after(60, north(400)))
        XCTAssertEqual(w.level, .measure, "on you go")
    }

    func testItEndsByItself() {
        var w = SportWatch()
        // up and down the village street for hours, with one run in between
        for m in stride(from: 0.0, through: 180, by: 5) { w.step(
            isNear: true,
            fix: after(m, north(m.truncatingRemainder(dividingBy: 10) * 100)),
            measured: m == 5
        ) }
        XCTAssertEqual(w.level, .measure, "less than three hours since the run")
        w.step(isNear: true, fix: after(186))
        XCTAssertEqual(w.level, .off)
        w.step(isNear: true)
        w.step(isNear: true, fix: after(190, north(900)))
        XCTAssertEqual(w.level, .off, "until the app is opened")
        w.begin()
        w.step(isNear: true)
        XCTAssertEqual(w.level, .measure)
        w.step(isNear: true, fix: after(300))
        XCTAssertEqual(w.level, .measure)
    }

    /// You live beside a trail, and only looked something up.
    func testWithoutAFirstRunItEndsSooner() {
        var w = SportWatch()
        for m in 0 ..< 60 { w.step(
            isNear: true,
            fix: after(Double(m), north(Double(m % 2) * 400)),
            height: 540,
            isInside: true
        ) }
        XCTAssertEqual(w.level, .measure)
        w.step(isNear: true, fix: after(61))
        XCTAssertTrue(w.level == .off && w.isTired)
        w.step(isNear: true, fix: after(62, north(400)), measured: true)
        XCTAssertTrue(w.level == .measure && !w.isTired, "a run after all")
    }

    /// The Gornergrat railway is not among Zermatt's lifts: 50 minutes for the skis and the queue, 33 up, and a coffee.
    func testTheRailwayBeforeTheFirstRun() {
        func up(height: Double?, isInside: Bool = true) -> SportWatch {
            var w = SportWatch()
            for m in 0 ... 130 {
                let way = min(1, max(0, Double(m - 50) / 33))
                w.step(
                    isNear: true,
                    fix: after(Double(m), north(way * 8000)),
                    height: height.map { $0 + way * 1470 },
                    isInside: isInside
                )
            }
            return w
        }
        XCTAssertNotEqual(up(height: nil).level, .off, "8 km across the area")
        XCTAssertNotEqual(up(height: 1620).level, .off)
        XCTAssertEqual(up(height: 1620, isInside: false).level, .off, "past the area, not in it")
        // a steep one goes hardly anywhere on the map
        var steep = SportWatch(), flat = SportWatch()
        for m in 0 ... 100 {
            steep.step(isNear: true, fix: after(Double(m)), height: m < 50 ? 1600 : 1800, isInside: true)
            flat.step(isNear: true, fix: after(Double(m)), height: 1600 + Double(m % 2) * 60, isInside: true)
        }
        XCTAssertNotEqual(steep.level, .off)
        XCTAssertEqual(flat.level, .off)
    }

    /// The app opened on the sofa beside a trail; and skis put on at the front door.
    func testAtHome() {
        var sofa = SportWatch(), door = SportWatch(), after = SportWatch()
        sofa.step(isNear: true, isHome: true)
        XCTAssertEqual(sofa.leftS, 1200, "without a fix too")
        for m in 0 ... 70 {
            let way = min(1, max(0, Double(m - 10) / 10))
            sofa.step(isNear: true, fix: self.after(Double(m)), isInside: true, isHome: true)
            door.step(isNear: true, fix: self.after(Double(m), north(way * 1500)), isInside: true, isHome: way == 0)
            after.step(isNear: true, fix: self.after(Double(m)), isInside: true, isHome: true, measured: m == 0)
            if m == 19 { XCTAssertNotEqual(sofa.level, .off) }
            if m == 21 { XCTAssertTrue(sofa.level == .off && sofa.isTired) }
        }
        XCTAssertNotEqual(door.level, .off, "on the way: the hour runs")
        XCTAssertNotEqual(after.level, .off, "home for lunch, between two runs")
        sofa.begin()
        sofa.step(isNear: true)
        XCTAssertEqual(sofa.leftS, 3600, "opened elsewhere")
    }

    /// Going about after the last run does not put off the end.
    func testThreeHoursAfterTheLastRun() {
        var w = SportWatch()
        for m in 0 ... 179 { w.step(
            isNear: true,
            fix: after(Double(m), north(Double(m) * 200)),
            height: Double(m) * 20,
            isInside: true,
            measured: m == 0
        ) }
        XCTAssertEqual(w.level, .measure)
        w.begin()
        w.step(isNear: true, fix: after(185))
        XCTAssertEqual(w.level, .measure, "an hour from opening the app")
        w.step(isNear: true, fix: after(246))
        XCTAssertEqual(w.level, .off)
    }

    /// Moved or mobile Wi-Fi: one fix kilometres off that claims to be good.
    func testOneWrongGoodFix() {
        var w = SportWatch()
        w.step(isNear: true, fix: after(0), measured: true)
        w.step(isNear: false, fix: after(5, north(9000)))
        w.step(isNear: false, fix: after(5.5, north(9000)))
        XCTAssertEqual(w.level, .measure)
        w.step(isNear: true, fix: after(6))
        w.step(isNear: false, fix: after(7, north(9000)))
        XCTAssertEqual(w.level, .measure, "you were here in between")
        w.step(isNear: nil, fix: after(7.5, accuracy: 900))
        w.step(isNear: false, fix: after(8, north(9000)))
        XCTAssertEqual(w.level, .off)
        XCTAssertFalse(w.isTired, "you left")
    }

    func testNothingBeginsAtTheWrongTime() {
        var w = SportWatch()
        w.step(isNear: true, mayBegin: false)
        w.step(isNear: true, fix: after(0), mayBegin: false)
        XCTAssertEqual(w.level, .off)
        w.step(isNear: true, fix: after(1))
        w.step(isNear: true, fix: after(2), mayBegin: false)
        XCTAssertEqual(w.level, .measure, "what goes on goes on")
    }

    /// Asleep in the hotel no fix comes: it is known when it ends, whoever keeps the time ends it.
    func testTheNightWithoutAFix() {
        var w = SportWatch()
        XCTAssertNil(w.leftS)
        w.step(isNear: true)
        XCTAssertEqual(w.leftS, 3600, "not even a first fix")
        w.step(isNear: true, fix: after(0), measured: true)
        XCTAssertEqual(w.leftS, 10800)
        w.step(isNear: true, fix: after(11))
        XCTAssertEqual(w.level, .rest)
        XCTAssertEqual(w.leftS, 10800 - 660)
        w.end()
        XCTAssertEqual(w.level, .off)
        XCTAssertNil(w.leftS)
        w.step(isNear: true)
        w.step(isNear: true, fix: after(600))
        XCTAssertEqual(w.level, .off, "until the app is opened")
    }

    /// In a hut the phone may only know its mast, kilometres off.
    func testARoughFixDoesNotEndTheDay() {
        var w = SportWatch()
        XCTAssertNil(w.reachM(accuracy: 900))
        XCTAssertEqual(w.reachM(accuracy: 300), SportWatch.nearM, "it begins no further away")
        w.step(isNear: nil, fix: after(0, accuracy: 900))
        XCTAssertEqual(w.level, .off)
        w.step(isNear: true, fix: after(1), measured: true)
        XCTAssertEqual(w.reachM(accuracy: 300), SportWatch.leaveM + 300)
        XCTAssertNil(w.reachM(accuracy: 900))
        w.step(isNear: nil, fix: after(20, north(5000), accuracy: 900))
        XCTAssertNotEqual(w.level, .off)
    }

    func testLeaving() {
        var w = SportWatch()
        XCTAssertEqual(w.reachM(), SportWatch.nearM)
        w.step(isNear: true, fix: after(0))
        XCTAssertEqual(w.reachM(), SportWatch.leaveM)
        w.step(isNear: false, fix: after(1))
        w.step(isNear: false, fix: after(2))
        XCTAssertEqual(w.level, .off)
        w.step(isNear: true, fix: after(500))
        XCTAssertEqual(w.level, .measure, "the hours away do not count")
    }

    /// One pass over an area's lines answers all that a fix is asked about.
    func testWhatIsNearAPlace() throws {
        let lift = Out.lift("L", "chair_lift", [hut, north(1000)]), cabin = Out.lift(
            "C",
            "gondola",
            [Out.p(8.002, 46), Out.p(8.002, 46.01)]
        )
        func run(_ lon: Double, _ grade: SkiGrade?, twoWay: Bool = false) -> SportWay {
            Out.run(
                nil,
                grade,
                [Out.p(lon, 46.01), Out.p(lon, 46)],
                twoWay: twoWay
            )
        }
        let area = Out.area(
            lifts: [lift, cabin],
            ways: [run(8.0001, nil), run(8.0001, .easy, twoWay: true), run(8.0003, .easy), run(8.0004, .advanced)]
        )
        let p = Out.p(8.00015, 46.005), ski = area.sight(p, .ski), bike = area.sight(p, .mtb)
        XCTAssertEqual(ski.nearest, 0.00005 / Out.east, accuracy: 0.1)
        XCTAssertEqual(ski.way?.index, 2, "a run of a known difficulty, skied one way")
        XCTAssertEqual(ski.lift, 0.00185 / Out.east, accuracy: 1, "nobody skis down a chair lift")
        XCTAssertEqual(bike.way?.index, 0)
        XCTAssertEqual(bike.lift, 0.00015 / Out.east, accuracy: 0.1)
        XCTAssertNil(area.sight(Out.p(8.0012, 46.005), .ski).way, "too far from all of them")

        let around = SportAround([area.info], loaded: ["test": area], Out.p(8.02, 46.005), margin: 2000 / 111_195, .ski)
        XCTAssertEqual(around.at(margin: 0).count, 0)
        XCTAssertEqual(around.at(margin: 1000 / 111_195).count, 1)
        XCTAssertTrue(around.isNear(within: 1400) && !around.isNear(within: 1300), "1390 m to the cabin")
        XCTAssertFalse(
            SportAround([area.info], loaded: [:], p, margin: 0, .ski).isNear(within: 1000),
            "its file is not there yet"
        )
    }

    func testNearARunOrLift() {
        let a = Out.area(
            lifts: [Out.lift("L", "gondola", [hut, north(1000)])],
            ways: [Out.run("R", .easy, [Out.p(8.1, 46.01), Out.p(8.1, 46)])]
        )
        func isNear(_ p: SportPoint) -> Bool {
            a.sight(p, .ski).nearest <= SportWatch.nearM
        }
        XCTAssertTrue(isNear(north(-900)) && !isNear(north(-1100)))
        XCTAssertTrue(isNear(Out.p(8.105, 46.005)) && !isNear(Out.p(8.05, 46.005)))
    }
}
