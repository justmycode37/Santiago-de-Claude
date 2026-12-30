// LOGIC_TEST
import XCTest
@testable import Santiago

/// The bike router, against the web's cases (apps/web/tests/test_extensions.mts).
final class OutdoorsBikeRouterTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    let V = Out.p(8, 46), S = Out.p(8, 46.018), H = Out.p(8.004, 46.009), M = Out.p(8, 46.009), top = Out.p(8, 46.0178)
    let east = Out.east, degree = Out.degree

    func testBatchedPathsKeepTheOriginalParallelEdgeAndSkipUnreachableGrades() {
        let tracks = [3, 1, 1].map { d in
            Out.trail("Line", "track", [(8, 46, 1000), (8, 46.018, 1000)], grade: d, oneWay: true)
        }
        let a = area(nil, ways: tracks)
        let paths = SportGraph.paths(a, from: V, to: S, levels: [0, 1, 3], kmh: 16, climb: 600, noDown: false)
        XCTAssertEqual(paths.map { $0.edges.filter { $0.f >= 0 }.map(\.f) }, [[1], [1]])
    }

    func area(
        _ lift: String? = "chair_lift",
        seconds: Double? = nil,
        flowBothWays: Bool = false,
        lifts: [SportLift]? = nil,
        ways: [SportWay]? = nil
    ) -> SportArea {
        Out.area(
            box: SportBox(7.99, 46, 8.04, 46.02),
            lifts: lifts ?? lift.map { [Out.lift("Lift", $0, [V, top], seconds: seconds)] } ?? [],
            ways: ways ?? [
                Out.trail("Road", "track", [(8, 46, 1000), (8.03, 46, 1140), (8.03, 46.018, 1260), (8, 46.018, 1400)]),
                Out.trail(
                    "Flow",
                    "path",
                    [(8, 46.018, 1400), (8.004, 46.009, 1200), (8, 46, 1000)],
                    grade: 2,
                    oneWay: !flowBothWays
                ),
                Out.trail("Steep", "path", [(8, 46.018, 1400), (7.998, 46.009, 1200), (8, 46, 1000)], grade: 4),
            ]
        )
    }

    func way(_ a: SportArea, _ x: SportPoint, _ y: SportPoint, max: Int = 2, noLiftDown: Bool = false) -> SportRoute? {
        BikeRouter.route(a, from: x, to: y, BikePrefs(max: max, noLiftDown: noLiftDown))
    }

    func testSpeedModel() {
        func min(_ m: Double, _ dz: Double, _ d: Int, _ kmh: Double, _ climb: Double) -> Double {
            BikeRouter.seconds(
                m,
                rising: dz,
                grade: d,
                kmh: kmh,
                climb: climb
            ) / 60
        }
        for (m, dz, d, kmh, climb, want) in [
            (5000.0, 400.0, 0, 16.0, 600.0, 44.2), (5000, 400, 0, 12, 400, 65), (5000, 400, 0, 22, 900, 30), (
                3000,
                -360,
                2,
                16,
                600,
                12.5
            ), (3000, -360, 2, 12, 400, 16.7),
            (3000, -360, 2, 22, 900, 9.1), (1000, 150, 3, 16, 600, 31.1), (10_000, -500, 0, 16, 600, 22.5), (
                10_000,
                0,
                0,
                16,
                600,
                37.5
            ),
        ] { XCTAssertTrue(
            Out.near(min(m, dz, d, kmh, climb), want),
            "\(m) \(dz) S\(d): \(min(m, dz, d, kmh, climb)), not \(want)"
        ) }
        func s(_ m: Double, _ dz: Double, _ d: Int, _ kmh: Double = 16, _ climb: Double = 600) -> Double {
            min(
                m,
                dz,
                d,
                kmh,
                climb
            ) * 60
        }
        XCTAssertLessThan(s(1000, 40, 3), s(1000, 60, 3))
        XCTAssertTrue(Out.near(s(1000, 60, 3), hypot(1000 / 0.9, 60 / 0.1), 0.001), "pushed")
        XCTAssertTrue(Out.near(s(1000, 10, 4), hypot(1000 / 0.9, 10 / 0.1)))
        XCTAssertTrue(Out.near(s(1000, -100, 5), 1000 / 0.9, 0.001))
        XCTAssertTrue(Out.near(s(1000, -100, 5, 22, 900), 1000 / (22 * 0.2 / 3.6), 0.001))
        XCTAssertEqual(s(0, 5, 0), 0)
        XCTAssertEqual(s(1000, 900, 0), s(1000, 400, 0), accuracy: 1e-9)
    }

    func testHeightsAreEvenedOut() {
        var rnd = Out.Random(), along = [0.0]
        while along.last! < 1000 { along.append(along.last! + 3 + 6 * rnd.next()) }
        let noisy = Out.trail(
            nil,
            "path",
            along.map { a in (8.3, 46 + a * degree, (1000 + a / 10 + rnd.next() - 0.5).rounded()) }
        )
        func climb(_ z: [Double]) -> Double {
            zip(z.dropFirst(), z).reduce(0) { $0 + max(0, $1.0 - $1.1) }
        }
        let z = BikeRouter.profile(noisy)
        func slope(_ i: Int) -> Double {
            (z[i] - z[i - 1]) / (along[i] - along[i - 1])
        }
        let slopes: [Double] = (11 ..< z.count - 10).map(slope).sorted()
        XCTAssertGreaterThan(climb(noisy.heights), 105)
        XCTAssertEqual(climb(z), 100, accuracy: 3)
        XCTAssertEqual(slopes[slopes.count / 2], 0.1, accuracy: 0.005)
        XCTAssertTrue(slopes.first! > 0.08 && slopes.last! < 0.12)
        let ends = BikeRouter.profile(Out.trail(nil, "track", [(8, 46, 1000), (8, 46.001, 1011), (8, 46.002, 1022)]))
        XCTAssertEqual(ends[0], 1000)
        XCTAssertEqual(ends[1], 1011, accuracy: 1e-9)
        XCTAssertEqual(ends[2], 1022)
        let peak = BikeRouter.profile(Out.trail(nil, "track", [(8, 46, 1000), (8, 46.001, 1013), (8, 46.002, 1001)]))[1]
        XCTAssertTrue(peak < 1013 && peak > 1010)
    }

    func testTrailsAndLifts() throws {
        XCTAssertEqual(Out.kinds(way(area(), V, S)), "lift:Lift")
        XCTAssertEqual(Out.kinds(way(area(seconds: 3000), V, S)), "way:Road", "a slow lift is not worth it")
        XCTAssertEqual(Out.kinds(way(area(), S, V, max: 0)), "way:Road")
        XCTAssertEqual(Out.kinds(way(area("gondola"), S, V, max: 0)), "lift:Lift")
        XCTAssertEqual(Out.kinds(way(area("gondola"), S, V, max: 0, noLiftDown: true)), "way:Road")
        XCTAssertEqual(Out.kinds(way(area("gondola"), V, S, noLiftDown: true)), "lift:Lift")
        XCTAssertEqual(Out.kinds(way(area(), Out.p(9, 47), H)), "none")
        XCTAssertEqual(Out.kinds(way(area(nil), V, H)), "way:Road way:Flow", "Flow is one-way, down")
        XCTAssertEqual(Out.kinds(way(area(nil, flowBothWays: true), V, H)), "way:Flow")
        XCTAssertEqual(Out.kinds(way(area(), S, V, max: 1)), "way:Road")
        XCTAssertEqual(Out.kinds(way(area(), S, V)), "way:Flow")
        XCTAssertEqual(Out.kinds(way(area(), S, V, max: 5)), "way:Flow")
        let r = try XCTUnwrap(way(area(), V, H))
        XCTAssertEqual(Out.kinds(r), "lift:Lift way:Flow")
        XCTAssertEqual(r.legs.last?.path.last?.lat, H.lat)
        XCTAssertEqual(r.up, 0)
        XCTAssertEqual(r.down, 200, accuracy: 0.5)
        XCTAssertTrue(r.seconds > 600 && r.seconds < 1800)
        let climb = try XCTUnwrap(way(area(nil), V, S, max: 5))
        XCTAssertEqual(Out.kinds(climb), "way:Road")
        XCTAssertEqual(climb.up, 400, accuracy: 0.5)
        XCTAssertTrue(Out.near(climb.seconds, 2825, 0.01))
        let slow = BikeRouter.route(area(nil), from: V, to: S, BikePrefs(kmh: 12, climb: 400))!,
            fast = BikeRouter.route(
                area(nil),
                from: V,
                to: S,
                BikePrefs(kmh: 22, climb: 900)
            )!
        XCTAssertGreaterThan(slow.seconds, fast.seconds * 2)
        XCTAssertTrue(
            Out.near(try XCTUnwrap(way(area("gondola", seconds: -1000), V, S, max: 0)).seconds, 240 + SportGeo.distM(
                V,
                top
            ) / 5.5 + 22 / 0.9, 0.02),
            "a time that is none"
        )
    }

    func testOptions() {
        let o = BikeRouter.options(area(), from: S, to: V, kmh: 16, climb: 600)
        XCTAssertEqual(o.map(\.hardest), [0, 2])
        XCTAssertLessThan(o[1].seconds, o[0].seconds - 60)
        XCTAssertEqual(BikeRouter.options(area(), from: V, to: S, kmh: 16, climb: 600).count, 1)
        XCTAssertEqual(
            Out.kinds(BikeRouter.options(area("gondola"), from: S, to: V, kmh: 16, climb: 600, noLiftDown: true).last),
            "way:Flow"
        )
    }

    func testStartsAndEndsBetweenATrailsPoints() throws {
        func road(oneWay: Bool = false) -> SportArea {
            area(
                lifts: [],
                ways: [Out.trail("Long", "track", [(8.1, 46, 1000), (8.1, 46.02, 1100)], oneWay: oneWay)]
            )
        }
        let mid = Out.p(8.1007, 46.01), north = Out.p(8.1, 46.0195), south = Out.p(8.1, 46.0005)
        let r = try XCTUnwrap(way(road(), mid, north))
        XCTAssertEqual(Out.kinds(r), "way:Long")
        XCTAssertTrue(Out.near(r.legs[0].metres, 54, 0.05))
        XCTAssertEqual(r.up, 48, accuracy: 0.5)
        XCTAssertEqual(Out.kinds(way(road(), Out.p(8.1007, 46.005), mid)), "way:Long")
        XCTAssertEqual(Out.kinds(way(road(oneWay: true), mid, south)), "none")
        XCTAssertEqual(Out.kinds(way(road(oneWay: true), south, mid)), "way:Long")
        let on = try XCTUnwrap(BikeRouter.nearest(road(), mid))
        XCTAssertTrue(Out.near(on.metres, 54, 0.05))
        XCTAssertEqual(on.point.lon, 8.1, accuracy: 1e-9)
        XCTAssertEqual(on.point.lat, 46.01, accuracy: 1e-6)
        XCTAssertNil(BikeRouter.nearest(road(), Out.p(8.11, 46.01)))
        let across = area(
            lifts: [],
            ways: [Out.trail("Long", "path", [(8.1, 46, 1000), (8.1, 46.02, 1000)]), Out.trail("Round", "track", [
                (8.1 - 230 * east, 46.01, 1000), (8.1 - 230 * east, 46.025, 1000), (8.1 + 230 * east, 46.025, 1000), (
                    8.1 + 230 * east,
                    46.01,
                    1000
                )
            ])]
        )
        XCTAssertEqual(
            Out.kinds(way(across, Out.p(8.1 - 230 * east, 46.01), Out.p(8.1 + 230 * east, 46.01))),
            "way:Round",
            "a trail is no stepping stone"
        )
    }

    func testPushingUpAHillCostsItsClimb() throws {
        let low = Out.p(8.2, 46.2), high = Out.p(8.2 + 520 * east, 46.2), north = 46.2 + 700 * degree
        let hill = Out.area(box: SportBox(8.2, 46.2, 8.21, 46.21), ways: [
            Out.trail(
                "Switchback",
                "track",
                [(low.lon, low.lat, 1000), (8.2, north, 1075), (high.lon, north, 1075), (high.lon, high.lat, 1150)]
            ),
            Out.trail("Stub", "track", [(8.2 + 256 * east, 46.2, 1075), (8.2 + 264 * east, 46.2, 1075)])
        ])
        let up = try XCTUnwrap(way(hill, low, high))
        XCTAssertEqual(Out.kinds(up), "way:Switchback")
        XCTAssertTrue(Out.near(up.seconds, 1071, 0.02))
        XCTAssertEqual(Out.kinds(way(hill, high, low)), "way:Switchback")
    }

    func testSteppingStones() throws {
        let F = Out.p(8, 46.1), G = Out.p(8, 46.1045)
        func round(_ w: Double) -> [(Double, Double, Double)] {
            [
                (8, 46.1, 1000),
                (8 + w * east, 46.1, 1000),
                (8 + w * east, 46.1045, 1000),
                (8, 46.1045, 1000)
            ]
        }
        let ways = [
            Out.trail("Round", "track", round(1350)),
            Out.trail("Loop", "path", round(600), grade: 2),
            Out.trail("Spur", "path", [(8, 46.10225, 1000), (8.01, 46.10225, 1000)], grade: 3)
        ]
        func stones(_ w: [SportWay]) -> SportArea {
            Out.area(box: SportBox(8, 46.1, 8.02, 46.105), ways: w)
        }
        XCTAssertEqual(Out.kinds(way(stones(ways), F, G, max: 3)), "way:Loop")
        XCTAssertEqual(
            Out.kinds(way(
                stones([ways[0], Out.trail("Dot", "track", [(8, 46.10225, 1000), (8, 46.10225, 1000)])]),
                F,
                G
            )),
            "way:Round"
        )
        XCTAssertEqual(BikeRouter.options(stones(ways), from: F, to: G, kmh: 16, climb: 600).map(\.hardest), [0, 2])
        XCTAssertTrue(try XCTUnwrap(way(stones([ways[2]]), F, G, max: 3)).legs
            .contains { $0.kind == .way && $0.metres > 0 })
    }

    func testALiftInPiecesHasOneWait() throws {
        func pieces(_ goesOn: Bool, name: String? = "G") -> SportArea {
            area(lifts: [
                Out.lift(name, "gondola", [V, M]),
                Out.lift(name, "gondola", [M, top], goesOn: goesOn)
            ])
        }
        let ride1 = SportGeo.distM(V, M) / 5.5, ride2 = SportGeo.distM(M, top) / 5.5
        for (on, x, y, want) in [
            (true, V, top, 240 + ride1 + ride2),
            (true, M, top, 240 + ride2),
            (false, M, top, 240 + ride2),
            (true, top, V, 240 + ride1 + ride2),
            (true, M, V, 240 + ride1),
            (false, V, top, 480 + ride1 + ride2)
        ] {
            XCTAssertEqual(try XCTUnwrap(way(pieces(on), x, y, max: 0)).seconds, want, accuracy: want * 0.001)
        }
        func lifts(_ on: Bool, _ x: SportPoint,
                   _ y: SportPoint) -> Int?
        {
            way(pieces(on, name: nil), x, y, max: 0)?.liftCount
        }
        XCTAssertEqual(lifts(true, V, top), 1)
        XCTAssertEqual(lifts(true, top, V), 1)
        XCTAssertEqual(lifts(false, V, top), 2)
    }

    func testStationsThatCarryBikes() {
        let T1 = Out.p(8.01, 46.01), T2 = Out.p(8.01 + 60 * east, 46.01), T3 = Out.p(8.02, 46.01), T4 = Out.p(
            8.03,
            46.01
        )
        XCTAssertEqual(BikeRouter.stations(area(lifts: [
            Out.lift(nil, "gondola", [V, T1]), Out.lift(nil, "cable_car", [V, T2]), Out.lift(
                nil,
                "funicular",
                [V, T3],
                unconfirmed: true
            ),
            Out.lift(nil, "chair_lift", [V, T4]), Out.lift(nil, "gondola", [T1, S], goesOn: true)
        ])), [T1, S])
    }
}
