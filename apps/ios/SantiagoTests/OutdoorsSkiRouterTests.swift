// LOGIC_TEST
import XCTest
@testable import Santiago

/// The ski router, against the web's cases (apps/web/tests/test_extensions.mts).
final class OutdoorsSkiRouterTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    let V = Out.p(8, 46), S = Out.p(8, 46.018), H = Out.p(8.012, 46.009), M = Out.p(8, 46.009), top = Out.p(8, 46.0178)
    static func east(_ t: Double) -> SportPoint {
        Out.p(8.012, 46.018 - t * 0.018)
    }
    static func west(_ t: Double) -> SportPoint {
        Out.p(7.999, 46.018 - t * 0.018)
    }

    static func area(_ kind: String = "chair_lift", lifts: [SportLift]? = nil) -> SportArea {
        Out.area(lifts: lifts ?? [Out.lift("Lift", kind, [Out.p(8, 46), Out.p(8, 46.009), Out.p(8, 46.0178)])], ways: [
            Out.run(
                "Red",
                .intermediate,
                [Out.p(8.0003, 46.018)] + [0, 0.25, 0.5, 0.75].map { east($0) } + [Out.p(8.0003, 46.0001)]
            ),
            Out.run("Black", .advanced, [Out.p(7.9997, 46.018)] + [0, 0.5].map { west($0) } + [Out.p(7.9997, 46.0001)]),
        ], places: [SportPlace(name: "Hut", kind: "restaurant", point: Out.p(8.012, 46.009))])
    }

    func halves(_ kind: String, goesOn: Bool) -> SportArea {
        Self.area(lifts: [Out.lift("Lift", kind, [V, M]), Out.lift("Lift", kind, [M, top], goesOn: goesOn)])
    }

    func way(_ a: SportArea, _ x: SportPoint, _ y: SportPoint, _ change: (inout SkiPrefs) -> Void = { _ in
    }) -> SportRoute? {
        var prefs = SkiPrefs()
        change(&prefs)
        return SkiRouter.route(a, from: x, to: y, prefs)
    }

    func testTakesTheRunsAndLiftsAllowed() {
        let a = Self.area(), g = Self.area("gondola")
        XCTAssertEqual(Out.kinds(way(a, S, V)), "way:Black")
        XCTAssertEqual(Out.kinds(way(a, S, V) { $0.max = .intermediate }), "way:Red")
        XCTAssertEqual(Out.kinds(way(a, S, V) { $0.max = .easy }), "none", "a chair lift is not ridden down")
        XCTAssertEqual(Out.kinds(way(a, S, Out.p(8, 46.0005)) { $0.max = .easy }), "none")
        XCTAssertEqual(Out.kinds(way(g, S, V) { $0.max = .easy }), "lift:Lift")
        XCTAssertEqual(Out.kinds(way(g, S, V) { $0.max = .easy; $0.skisDown = true }), "none")
        XCTAssertEqual(Out.kinds(way(a, Out.p(9, 47), H)), "none")
        let r = way(a, V, H)
        XCTAssertEqual(Out.kinds(r), "lift:Lift way:Red")
        XCTAssertEqual(r?.legs.last?.path.last?.lat, H.lat)
        XCTAssertTrue((120 ... 1800).contains(r?.seconds ?? 0))
        XCTAssertEqual(r?.metres ?? 0, r?.legs.reduce(0) { $0 + $1.metres } ?? -1, accuracy: 1e-6)
    }

    func testOptionsOnlyWhereAHarderWayIsQuicker() {
        let o = SkiRouter.options(Self.area(), from: S, to: V, kmh: 25)
        XCTAssertEqual(o.map(\.hardest), [SkiGrade.intermediate.rawValue, SkiGrade.advanced.rawValue])
        XCTAssertLessThan(o[1].seconds, o[0].seconds)
        XCTAssertEqual(SkiRouter.options(Self.area(), from: V, to: S, kmh: 25).count, 1)
        XCTAssertEqual(
            Out.kinds(SkiRouter.options(Self.area("gondola"), from: S, to: V, kmh: 25, skisDown: true).first),
            "way:Red"
        )
    }

    func testSpeedAndWaits() throws {
        let a = Self.area(), up = try XCTUnwrap(way(a, V, S)).seconds
        XCTAssertGreaterThan(
            try XCTUnwrap(way(a, S, V) { $0.kmh = 12 }).seconds,
            try XCTUnwrap(way(a, S, V) { $0.kmh = 40 }).seconds * 2
        )
        XCTAssertEqual(try XCTUnwrap(way(a, V, S) { $0.waits = [600] }).seconds - up, 480, accuracy: 1e-6)
        XCTAssertNil(way(a, V, S) { $0.waits = [.infinity] }, "closed")
        let old = Self.area(lifts: [Out.lift("Lift (stillgelegt)", "gondola", [V, M, top])])
        XCTAssertNil(way(old, V, S), "it does not run any more")
        XCTAssertTrue(SkiRouter.stations(old, to: H, SkiPrefs()).isEmpty)
    }

    func testALiftInPiecesHasOneWait() throws {
        let up = try XCTUnwrap(way(Self.area(), V, S)).seconds
        func s(_ kind: String, _ on: Bool, _ x: SportPoint, _ y: SportPoint) throws -> Double {
            try XCTUnwrap(way(
                halves(kind, goesOn: on),
                x,
                y
            ) { $0.max = .novice }).seconds
        }
        XCTAssertEqual(try s("chair_lift", true, V, S), up, accuracy: 1)
        XCTAssertEqual(try s("chair_lift", false, V, S) - up, 120, accuracy: 0.5)
        XCTAssertNotNil(way(halves("chair_lift", goesOn: true), M, S))
        XCTAssertEqual(try s("gondola", true, top, M), try s("gondola", false, top, M), accuracy: 1)
        XCTAssertEqual(
            try s("gondola", true, top, V),
            try XCTUnwrap(way(Self.area("gondola"), top, V) { $0.max = .novice }).seconds,
            accuracy: 1
        )
    }

    func testTimesFromManyPlacesAreTheRoutes() {
        let a = Self.area("gondola"), starts = [S, V, H, M, Out.p(9, 47)]
        for (s, from) in zip(SkiRouter.times(a, from: starts, to: H, SkiPrefs()), starts) {
            let one = way(a, from, H)?.seconds ?? .infinity
            XCTAssertTrue(s == one || abs(s - one) < 1e-6, "\(from)")
        }
    }

    func testStationsToSkiFrom() throws {
        let one = Self.area("gondola").lifts
        let a = Self.area(lifts: one + [Out.lift(nil, "cable_car", [Out.p(7.9996, 46), Out.p(7.9996, 46.0179)]),
                                        Out.lift(nil, "chair_lift", [Out.p(8.012, 46), Self.east(0.02)]), Out.lift(
                                            nil,
                                            "gondola",
                                            [V, M]
                                        )])
        let s = SkiRouter.stations(a, to: H, SkiPrefs())
        XCTAssertEqual(s.map(\.point), [top, M])
        XCTAssertEqual(s[0].seconds, try XCTUnwrap(way(a, s[0].point, H)).seconds, accuracy: 1e-6)
    }

    func testUnratedRuns() {
        XCTAssertEqual(SkiRouter.grade(Out.run(nil, nil, [V, S])), .intermediate)
        XCTAssertEqual(SkiRouter.grade(Out.run(nil, nil, [V, S], twoWay: true)), .easy)
    }
}

/// Which area a place is in, and which one a way is looked for in.
final class OutdoorsAreasTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    let big = SportAreaInfo(id: "big", name: "Big", box: SportBox(7.99, 46, 8.03, 46.03)), small = SportAreaInfo(
        id: "small",
        name: "Small",
        box: SportBox(8, 46, 8.01, 46.01)
    )

    func testTheNearestNetworkFirst() {
        let bigD = Out.area(
            "big",
            box: big.box,
            ways: [Out.run(nil, .easy, [Out.p(8.005, 46.006), Out.p(8.005, 46.004)])]
        )
        let smallD = Out.area(
            "small",
            box: small.box,
            lifts: [Out.lift(nil, "drag_lift", [Out.p(8.009, 46.018), Out.p(8.0095, 46.019)])]
        )
        func at(_ loaded: [SportArea], _ p: SportPoint = Out.p(8.005, 46.005), _ m: Double = 0) -> String {
            SportAreas.at(
                [big, small],
                loaded: Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) }),
                p,
                margin: m
            ).map(\.id).joined(separator: ",")
        }
        XCTAssertEqual(at([bigD, smallD]), "big,small")
        XCTAssertEqual(at([]), "small,big")
        XCTAssertEqual(at([smallD]), "small,big")
        XCTAssertEqual(at([], Out.p(8.0105, 46.005), 0.001), "big,small")
        XCTAssertEqual(at([], Out.p(9, 47)), "")
        XCTAssertEqual(at([], Out.p(8.0312, 46.005), 0.001), "big")
        // a long line beside you counts, not only its points
        let long = Out.area(
            "big",
            box: big.box,
            ways: [Out.trail(nil, "track", [(8.005, 45.99, 0), (8.005, 46.02, 0)])]
        )
        let gondola = Out.area(
            "small",
            box: small.box,
            lifts: [Out.lift(nil, "gondola", [Out.p(8.005, 46.0068), Out.p(8.006, 46.008)])]
        )
        XCTAssertEqual(at([long, gondola]), "big,small")
    }

    func testPicksTheAreaWithAWay() {
        let S = Out.p(8, 46.018), V = Out.p(8, 46), H = Out.p(8.012, 46.009), inB = Out.p(8.025, 46.012)
        let a = Out.area("A", lifts: OutdoorsSkiRouterTests.area().lifts, ways: OutdoorsSkiRouterTests.area().ways)
        let b = Out.area(
            "B",
            box: SportBox(8.005, 46, 8.03, 46.02),
            lifts: [Out.lift(nil, "drag_lift", [Out.p(8.025, 46.005), Out.p(8.026, 46.01)])]
        )
        func pick(_ near: [SportArea], _ lost: [SportArea], _ start: SportPoint?, _ you: SportPoint?) -> String? {
            SportAreas.pick(
                near: near,
                lost: lost.map(\.info),
                start: start.map { .place("top", $0) },
                you: you,
                margin: SportGeo.margin
            ) {
                SkiRouter.options($0, from: $1, to: H, kmh: 25)
            }.map { "\($0.area.id) \($0.from?.title ?? "-") \($0.options.isEmpty ? "none" : "way")" }
        }
        XCTAssertEqual(pick([b, a], [], S, inB), "A top way")
        XCTAssertEqual(pick([b, a], [], inB, V), "B top none")
        XCTAssertNil(pick([a], [b], inB, V), "the area it starts in did not load")
        XCTAssertEqual(pick([a], [b], nil, V), "A your position way")
        XCTAssertNil(pick([], [a, b], nil, V))
        XCTAssertEqual(pick([a], [], nil, nil), "A - none")
        XCTAssertEqual(SportAreas.toTry([b, a], start: S, you: inB, margin: SportGeo.margin).map(\.id), ["A"])
        XCTAssertEqual(SportAreas.toTry([a, b], start: nil, you: inB, margin: SportGeo.margin).map(\.id), ["B", "A"])
    }

    func testReadsTheFiles() throws {
        let areas = try SportParsing
            .areas(
                Data(#"[{"id":"x-1","n":"4 Vallées – Verbier/La Tzoumaz","b":[7,46,7.1,46.1]},{"id":"../x","n":"Bad","b":[7,46,7.1,46.1]},{"id":"y","n":"Bad","b":[7,46]}]"#
                    .utf8)
            )
        XCTAssertEqual(areas.map(\.id), ["x-1"])
        XCTAssertEqual(areas[0].shortName, "4 Vallées – Verbier")
        XCTAssertEqual(SportAreaInfo.short("Zermatt - Breuil-Cervinia/Valtournenche"), "Zermatt – Breuil-Cervinia")
        let ski = try SportParsing.area(Data(#"""
        {"n":"A/B","b":[7,46,7.1,46.1],"lifts":[{"n":"G","k":"gondola","c":[[7,46],[7,46.01]],"s":300,"j":1},{"k":"platter","c":[[7,46]]}],
         "pistes":[{"n":"","r":"5","d":"easy","c":[[7,46.01],[7,46]],"w":1},{"d":"odd","c":[[7,46.01],[7,46]]},{"c":[[7,146],[7,46]]}],"places":[{"n":"Hut","k":"restaurant","c":[7,46]}]}
        """#.utf8), id: "a", sport: .ski)
        XCTAssertEqual(
            ski.lifts,
            [Out.lift("G", "gondola", [Out.p(7, 46), Out.p(7, 46.01)], seconds: 300, goesOn: true)]
        )
        XCTAssertEqual(
            ski.ways.map(\.grade),
            [SkiGrade.easy.rawValue, SkiGrade.freeride.rawValue],
            "a word not known is no red run"
        )
        XCTAssertEqual(ski.ways[0].label, "5")
        XCTAssertTrue(ski.ways[0].twoWay && !ski.ways[1].twoWay)
        XCTAssertEqual(ski.places.map(\.name), ["Hut"])
        let mtb = try SportParsing.area(
            Data(#"{"n":"A","b":[7,46,7.1,46.1],"lifts":[{"k":"gondola","c":[[7,46],[7,46.01]],"u":1}],"trails":[{"d":3,"k":"path","o":1,"c":[[7,46,900],[7,46.01,1000]]},{"k":"track","c":[[7,46],[7,46.01]]}],"places":[]}"#
                .utf8),
            id: "a",
            sport: .mtb
        )
        XCTAssertTrue(mtb.lifts[0].unconfirmed)
        XCTAssertEqual(mtb.ways.map(\.heights), [[900, 1000]], "a trail without heights is left out")
        XCTAssertFalse(mtb.ways[0].twoWay)
        XCTAssertThrowsError(try SportParsing.area(Data("[]".utf8), id: "a", sport: .ski))
        // numbers no place or ride has
        let odd = try SportParsing.area(
            Data(#"{"n":"A","b":[7,46,7.1,46.1],"lifts":[{"k":"gondola","c":[[7,46],[7,46.01]],"s":1e300}],"trails":[{"k":"path","c":[[7,46,1e20],[7,46.01,1000]]},{"k":"path","c":[[7,46,900],[7,46.01,-1e308]]}],"places":[]}"#
                .utf8),
            id: "a",
            sport: .mtb
        )
        let ride = try XCTUnwrap(BikeRouter.route(odd, from: odd.lifts[0].bottom, to: odd.lifts[0].top))
        XCTAssertEqual(ride.seconds, 240 + 1112 / 5.5, accuracy: 1)
        XCTAssertTrue(odd.ways.isEmpty)
        XCTAssertTrue(try SportParsing.areas(Data(#"[{"id":"x","n":"A","b":[-1e300,46,1e300,46.1]}]"#.utf8)).isEmpty)
        let polar = Out.area(box: SportBox(6, 89, 8, 90),
                             lifts: [Out.lift("Polar", "gondola", [Out.p(7, 89.99), Out.p(7, 89.999)])], ways: [])
        XCTAssertNotNil(SkiRouter.route(polar, from: Out.p(7, 90), to: Out.p(7, 89.99)))
    }
}
