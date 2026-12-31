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

    private func plan(_ m: Station3D.Model, _ s: Station3D.Solid, _ r: StationRouter.Route?, showAll: Bool = false,
                      firstPerson: Bool = false) throws -> StationPlan
    {
        try StationPlan.build(m, s, route: r, showAll: showAll, firstPerson: firstPerson, look: .init(dark: false)).plan
    }

    /// Whether walls hide places (with the closed room each is in) from an eye.
    private func hidden(in plan: StationPlan, _ eye: XY, level: Double,
                        _ places: [(XY, Int?)]) throws -> [Bool]
    {
        let floor = Float(plan.z(level)), up = SIMD3<Float>(0, 1.6, 0)
        let items = places.map { at, room in
            StationLabels.Item(
                .init(style: .stops, text: "x", at: plan.scene(at, plan.z(level)) + up, z: plan.z(level),
                      room: room),
                stretch: 1,
                size: SIMD2(1, 1)
            )
        }
        // (from above, 100 m to each side)
        var view = StationLabels.View(matrix: [0.01, 0, 0, 0, 0, 0, 0, 0, 0, -0.01, 0, 0, 0, 0, 0, 1],
                                      size: SIMD2(900, 900))
        view.eye = .init(at: plan.scene(eye, plan.z(level)) + up, floor: floor, station: plan.station,
                         route: plan.way, centre: plan.centre)
        let shown = try StationLabels.place(JSONEncoder().encode(items), in: view).placed.map(\.index)
        return places.indices.map { !shown.contains($0) }
    }

    func testDoorwayWhereTheWayGoes() throws {
        let (m, s) = Self.model(), plan = try plan(m, s, route(m), firstPerson: true)
        XCTAssertEqual(plan.stretch, 1)
        // (one walks through at y 4)
        XCTAssertEqual(try hidden(in: plan, XY(15, 4), level: 0, [(XY(25, 4), nil)]), [false])
        XCTAssertEqual(try hidden(in: plan, XY(15, 8), level: 0, [(XY(25, 8), nil), (XY(16, 8), nil)]), [true, false])
        // what is said of a shop is not hidden by its own walls
        XCTAssertEqual(try hidden(in: plan, XY(27, 6), level: 0, [(XY(27, 14), nil)]), [true])
        XCTAssertEqual(try hidden(in: plan, XY(27, 6), level: 0, [(XY(27, 14), 0)]), [false])
        XCTAssertEqual(try hidden(in: plan, XY(15, 8), level: 1, [(XY(25, 8), nil)]), [false])
    }

    func testLevelMapHasTheSameDoorways() {
        let (m, s) = Self.model(), plan = LevelFloorPlan(m, s)
        XCTAssertEqual(plan.walls[0]?.count, 2)
        XCTAssertTrue(plan.isOnFloor(1, XY(5, 5))); XCTAssertFalse(plan.isOnFloor(1, XY(50, 5)))
        XCTAssertEqual(plan.edgeRuns(0) { $0.y > 19 }.count, 1)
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
        let plan = try plan(m, s, route(m), firstPerson: true)
        let seen = try hidden(in: plan, XY(15, 4), level: 0, [(XY(25, 4), nil), (XY(25, 12), nil)])
        XCTAssertEqual(seen, [false, true], "one still walks through here")
    }

    func testTheWalkIsSmooth() throws {
        let (m, s) = Self.model(), r = try route(m), play = try StationPlay(plan(m, s, r, firstPerson: true))
        XCTAssertEqual(try XCTUnwrap(play.pose(at: play.duration)).along, r.dists.last!, accuracy: 1e-3)
        // the corner is cut, the door is met in its middle, and no point is in the shop
        let corner = try XCTUnwrap(play.pose(at: play.seek(32)))
        XCTAssertGreaterThan(Plane.length(corner.xy, XY(36, 4)), 0.4)
        XCTAssertEqual(try XCTUnwrap(play.pose(at: play.seek(16))).xy.y, 4, accuracy: 0.6)
        var last = try XCTUnwrap(play.pose(at: 0))
        for t in stride(from: 0, through: play.duration, by: 0.1) {
            let p = try XCTUnwrap(play.pose(at: t))
            XCTAssertLessThan(Plane.length(p.xy, last.xy), 1.2)
            XCTAssertFalse(Plane.isInside(p.xy, s.rooms[0].ring), "\(p.xy)")
            XCTAssertGreaterThanOrEqual(p.along, last.along - 1e-3)
            last = p
        }
    }

    func testFocusShowsTheFloorsOfTheWay() throws {
        let (m, s) = Self.model(), r = try route(m)
        XCTAssertEqual(try plan(m, s, r).world.focus?.levels, [0])
        XCTAssertNil(try plan(m, s, r, showAll: true).world.focus)
        XCTAssertEqual(try plan(m, s, r).world.labels.filter { $0.kind == "level" }.map(\.level), [0])
        XCTAssertEqual(try plan(m, s, nil).world.labels.filter { $0.kind == "level" }.map(\.level), [0, 1])
    }

    func testTheStationIsDrawnInItsParts() throws {
        let (m, s) = Self.model(), r = try route(m), look = StationLook(dark: true)
        let over = try StationPlan.build(m, s, route: r, look: look), eye = try StationPlan.build(
            m,
            s,
            route: r,
            firstPerson: true,
            look: look
        )
        XCTAssertEqual(Set(over.meshes.keys), ["body", "lines"])
        XCTAssertTrue(Set(eye.meshes.keys).isSuperset(of: ["floors", "walls", "front:shop"]))
        for (name, mesh) in over.meshes.merging(eye.meshes, uniquingKeysWith: { a, _ in a }) {
            XCTAssertEqual(mesh.indices.count, mesh.positions.count, name)
            XCTAssertTrue(mesh.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }, name)
        }
        XCTAssertEqual(Set(over.plan.wayMeshes(look: look).keys), ["core", "joints", "case", "marks"])
        XCTAssertEqual(Set(over.plan.wayMeshes(step: 0, look: look).keys), ["core", "case"])
        XCTAssertEqual(Set(eye.plan.wayMeshes(look: look).keys), ["line", "marks"])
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
