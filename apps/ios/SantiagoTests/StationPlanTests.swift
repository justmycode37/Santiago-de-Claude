// LOGIC_TEST
import XCTest
@testable import Santiago

/// The station view's geometry: what is shown of a station, walls with doorways, the smoothed way and following it.
final class StationPlanTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private typealias XY = Station3D.XY
    private typealias XYL = Station3D.XYL

    /// Two halls of 20 × 20 m side by side with a wall between them that the way goes through at (20, 4), and a shop.
    private static func model() -> (Station3D.Model, Station3D.Solid) {
        let nodes = [XYL(4, 4, 0), XYL(20, 4, 0), XYL(36, 4, 0), XYL(36, 16, 0)]
        let m = Station3D.Model(
            key: "t",
            name: "T",
            levels: [.init(id: 0, z: 0, name: "Street"), .init(id: 1, z: 4, name: "Up")],
            graph: .init(nodes: nodes, edges: [.init(a: 0, b: 1), .init(a: 1, b: 2), .init(a: 2, b: 3)]),
            bbox: SIMD4(0, 0, 40, 20)
        )
        var s = Station3D.Solid(key: "t", name: "T", levels: m.levels)
        s.slabs = [
            .init(level: 0, z: 0, rings: [[XY(0, 0), XY(40, 0), XY(40, 20), XY(0, 20)]]),
            .init(level: 1, z: 4, rings: [[XY(0, 0), XY(40, 0), XY(40, 20), XY(0, 20)]])
        ]
        s.walls = [.init(level: 0, z: 0, line: [XY(20, 0), XY(20, 20)], kind: "wall")]
        s.rooms = [.init(
            level: 0,
            z: 0,
            ring: [XY(24, 10), XY(30, 10), XY(30, 18), XY(24, 18)],
            name: "Shop",
            kind: "shop",
            height: 2.6
        )]
        return (m, s)
    }
    private func route(_ m: Station3D.Model) throws -> StationRouter.Route {
        try XCTUnwrap(StationRouter.route(
            m,
            from: .node(0),
            to: .node(3),
            prefs: .init(day: "2026-12-08")
        ))
    }

    func testDoorwayWhereTheWayGoes() throws {
        let (m, s) = Self.model(), plan = StationPlan(model: m, solid: s, route: try route(m), firstPerson: true)
        XCTAssertEqual(plan.stretch, 1)
        XCTAssertFalse(plan.wallBetween(XY(15, 4), XY(25, 4), level: 0, whole: true), "one walks through here")
        XCTAssertTrue(plan.wallBetween(XY(15, 8), XY(25, 8), level: 0, whole: true))
        XCTAssertEqual(plan.room(at: XY(27, 14), 0), 0)
        XCTAssertGreaterThan(Plane.length(plan.clearOfWalls(XY(20.1, 14), level: 0, 0.65), XY(20, 14)), 0.6)
        XCTAssertEqual(plan.levelOver(0)?.id, 1)
        XCTAssertEqual(plan.roomHeight(0), 3.4, accuracy: 1e-9)
    }

    /// A line is held in every cell of its box: one across all that a station may be is far more in memory than in its file.
    func testLinesThatFillTheGridsAreNoStation() {
        var (m, s) = Self.model()
        XCTAssertTrue(StationScriptPayload.accepts(m) && StationScriptPayload.accepts(s))
        s.walls.append(.init(level: 0, z: 0, line: [XY(-4000, 0), XY(4000, 0)], kind: "wall"))
        XCTAssertTrue(StationScriptPayload.accepts(s), "long, and in few cells")
        s.walls.append(.init(level: 0, z: 0, line: [XY(-4000, -4000), XY(4000, 4000)], kind: "wall"))
        XCTAssertFalse(StationScriptPayload.accepts(s))
        m.graph.nodes += [XYL(-4000, -4000, 0), XYL(4000, 4000, 0)]
        m.graph.edges.append(.init(a: 4, b: 5))
        XCTAssertFalse(StationScriptPayload.accepts(m))
    }

    func testAnEdgeToNoNodeOpensNoWall() throws {
        let (whole, s) = Self.model()
        var m = whole
        m.graph.edges += [.init(a: -1, b: 1), .init(a: 0, b: 99)]
        let plan = StationPlan(model: m, solid: s, route: try route(m), firstPerson: true)
        XCTAssertFalse(plan.wallBetween(XY(15, 4), XY(25, 4), level: 0, whole: true), "one still walks through here")
        XCTAssertTrue(plan.wallBetween(XY(15, 8), XY(25, 8), level: 0, whole: true))
    }

    func testSmoothWay() throws {
        let (m, s) = Self.model(), r = try route(m), plan = StationPlan(model: m, solid: s, route: r),
            sw = try XCTUnwrap(plan.smooth)
        XCTAssertEqual(sw.along.last!, r.dists.last!, accuracy: 1e-6)
        // the corner is cut, the door is met in its middle, and no point is in the shop or off the floor
        let corner = try XCTUnwrap(sw.at(32))
        XCTAssertGreaterThan(Plane.length(corner.xy, XY(36, 4)), 0.4)
        XCTAssertEqual(try XCTUnwrap(sw.at(16)).y, 4, accuracy: 0.6)
        for p in sw.xy { XCTAssertTrue(plan.isWalkable(0, p), "\(p)") }
        for (a, b) in zip(sw.xy, sw.xy.dropFirst()) { XCTAssertLessThan(Plane.length(a, b), 1.2) }
        XCTAssertEqual(plan.points(of: r.steps[0]).first?.x ?? 0, 4, accuracy: 1.5)
    }

    func testFocusShowsTheFloorsOfTheWay() throws {
        let (m, s) = Self.model(), r = try route(m)
        let plan = StationPlan(model: m, solid: s, route: r)
        XCTAssertTrue(plan.onLevel(0)); XCTAssertFalse(plan.onLevel(1)); XCTAssertTrue(plan.isShown(XY(
            -20,
            0
        ))); XCTAssertFalse(plan.isShown(XY(200, 0)))
        XCTAssertTrue(StationPlan(model: m, solid: s, route: r, showAll: true).onLevel(1))
        XCTAssertEqual(plan.distanceToWay(XY(10, 10)), 6, accuracy: 1e-9)
    }

    func testFollowing() throws {
        let m = try StationScriptPayload.decode(Station3D.Model.self, from: Data(Station3DFixture.script.utf8))
        let r = try XCTUnwrap(StationRouter.route(
            m,
            from: .entrance("Station square"),
            to: .stop(.init(uic: "0000001", ref: "1")),
            prefs: .init(day: "2026-12-08")
        ))
        var f = StationFollower()
        func fix(_ i: Int, _ dx: Double = 0) -> StationFollower.Fix {
            .init(
                xy: r.points[i].xy + XY(dx, 0),
                level: r.points[i].level,
                sure: true,
                accuracy: 5
            )
        }
        XCTAssertNil(f.take(fix(0), model: m, route: r, step: 0, playing: false, now: 0))
        XCTAssertTrue(f.state.onWay)
        // further on: turned to after two fixes, or at once 3 m into the step
        let k = 2, mid = (r.points[r.steps[k].from].xy + r.points[r.steps[k].to].xy) / 2
        let far = StationFollower.Fix(
            xy: mid,
            level: r.steps[k].level == r.steps[k].toLevel ? r.steps[k].level : nil,
            sure: r.steps[k].level == r.steps[k].toLevel,
            accuracy: 5
        )
        var turned = f.take(far, model: m, route: r, step: 0, playing: false, now: 1)
        if turned == nil { turned = f.take(far, model: m, route: r, step: 0, playing: false, now: 2) }
        XCTAssertEqual(turned, f.state.step)
        // turned to by hand: it stays there for 20 s
        f.manualAt = 2
        XCTAssertNil(f.take(fix(0), model: m, route: r, step: 2, playing: false, now: 10))
        XCTAssertNil(f.take(fix(0), model: m, route: r, step: 2, playing: false, now: 21))
        // far off the way, and away from the station
        _ = f.take(
            .init(xy: r.points[0].xy + XY(0, -60), accuracy: 5),
            model: m,
            route: r,
            step: 2,
            playing: false,
            now: 40
        )
        XCTAssertFalse(f.state.onWay)
        _ = f.take(.init(xy: XY(m.bbox.z + 400, 0), accuracy: 5), model: m, route: r, step: 2, playing: false, now: 41)
        XCTAssertFalse(f.state.visible); XCTAssertNotNil(f.state.away); XCTAssertNil(f.along)
    }
}
