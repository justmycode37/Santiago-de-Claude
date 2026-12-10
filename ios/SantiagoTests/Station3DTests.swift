import XCTest
@testable import Santiago

/// The station model, its router (checked against the web app's router on the same made-up station), the train
/// formation, the coach choice and the play-through's clock.
final class Station3DTests: XCTestCase {
    private static let day = "2026-12-08"
    private static let model: Station3D.Model = {
        try! StationScriptPayload.decode(Station3D.Model.self, from: Data(Station3DFixture.script.utf8))
    }()
    private var F: Station3D.Model { Self.model }
    private let prefs = StationRouter.Prefs(day: Station3DTests.day)
    private let p1 = StationRouter.Endpoint.stop(.init(uic: "0000001", ref: "1"))
    private let p3 = StationRouter.Endpoint.stop(.init(uic: "0000001", ref: "3"))
    private let entrance = StationRouter.Endpoint.entrance("Station square")

    private func route(_ a: StationRouter.Endpoint, _ b: StationRouter.Endpoint, _ p: StationRouter.Prefs? = nil) throws -> StationRouter.Route {
        try XCTUnwrap(StationRouter.route(F, from: a, to: b, prefs: p ?? prefs))
    }

    // MARK: - Scripts and the model

    func testPayloadOfAnAssignmentScript() throws {
        let js = "// comment = {not this}\n// another\n(window.X = window.X || {})[\"k\"] = {\"a\":\"} = {\",\"b\":[1,{\"c\":\"\\\"}\"}]};\n"
        let data = try StationScriptPayload.payload(of: Data(js.utf8))
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["a"] as? String, "} = {")
        XCTAssertEqual((obj?["b"] as? [Any])?.count, 2)
    }

    func testPayloadOfAnIndexScript() throws {
        let js = "// Generated\nwindow.STATION3D_INDEX = {\"8507000\":\"bern\"};"
        let obj = try JSONSerialization.jsonObject(with: StationScriptPayload.payload(of: Data(js.utf8))) as? [String: String]
        XCTAssertEqual(obj, ["8507000": "bern"])
        XCTAssertThrowsError(try StationScriptPayload.payload(of: Data("var x = 3;".utf8)))
        XCTAssertThrowsError(try StationScriptPayload.payload(of: Data("x = {\"a\": 1".utf8)))
    }

    func testModelDecodes() {
        XCTAssertEqual(F.key, "_fixture")
        XCTAssertEqual(F.levels.map(\.id), [-1, 0, 1])
        XCTAssertEqual(F.graph.nodes.count, 21)
        XCTAssertEqual(F.stops.count, 5)
        XCTAssertEqual(F.platformRefs, ["1", "2", "3", "4"])
        XCTAssertEqual(F.z(-0.5), -2.5, accuracy: 1e-9)
        XCTAssertEqual(F.z(0.5), 3, accuracy: 1e-9)
        // the local frame round-trips
        let c = F.toCoordinate(Station3D.XY(100, -50))
        let back = F.toLocal(c)
        XCTAssertEqual(back.x, 100, accuracy: 1e-6)
        XCTAssertEqual(back.y, -50, accuracy: 1e-6)
    }

    func testClosureDays() {
        let c = Station3D.Closure(from: "2026-12-01", until: "2026-12-14")
        XCTAssertFalse(c.active(on: "2026-11-30"))
        XCTAssertTrue(c.active(on: "2026-12-01"))
        XCTAssertTrue(c.active(on: "2026-12-13"))
        XCTAssertFalse(c.active(on: "2026-12-14"))
        XCTAssertTrue(Station3D.Closure().active(on: "2030-01-01"))
    }

    // MARK: - The catalogue

    func testCatalogMapsStationIDs() {
        XCTAssertEqual(Station3DCatalog.uic(of: "st:Parentch:1:sloid:7000"), "8507000")
        XCTAssertEqual(Station3DCatalog.modelKey(for: "st:Parentch:1:sloid:7000"), "bern")
        XCTAssertEqual(Station3DCatalog.modelKey(for: "8503000"), "zurich")
        XCTAssertEqual(Station3DCatalog.modelKey(for: "8587349"), "zurich")
        XCTAssertEqual(Station3DCatalog.modelKey(for: "Zürich HB"), "zurich")
        XCTAssertEqual(Station3DCatalog.modelKey(for: "Genève"), "geneve")
        XCTAssertEqual(Station3DCatalog.modelKey(for: "Bern Brünnen Westside"), "bruennen")
        XCTAssertEqual(Station3DCatalog.modelKey(for: "luzern"), "luzern")
        XCTAssertTrue(Station3DCatalog.hasModel(stationID: "8500010"))
        XCTAssertFalse(Station3DCatalog.hasModel(stationID: "8509000"))   // Chur
        XCTAssertFalse(Station3DCatalog.hasModel(stationID: "Olten"))
        XCTAssertEqual(Station3DCatalog.entries.count, 10)
        XCTAssertEqual(Set(Station3DCatalog.index.values), Set(Station3DCatalog.entries.map(\.key)))
    }

    // MARK: - Platform names

    func testPlatformKey() {
        XCTAssertEqual(StationRouter.platformKey("7A-D"), "7")
        XCTAssertEqual(StationRouter.platformKey("Gleis 7"), "7")
        XCTAssertEqual(StationRouter.platformKey("12 Sektor B"), "12")
        XCTAssertEqual(StationRouter.platformKey("Kante H"), "H")
        XCTAssertEqual(StationRouter.platformKey("K 1"), "K1")
        XCTAssertEqual(StationRouter.platformKey("Steg"), "STEG")
        XCTAssertEqual(StationRouter.platformKey("–"), "")
    }

    func testRefSectors() {
        XCTAssertEqual(StationRouter.refSectors("7A-D"), .range("A", "D"))
        XCTAssertEqual(StationRouter.refSectors("7 B"), .list(["B"]))
        XCTAssertEqual(StationRouter.refSectors("7BC"), .list(["B", "C"]))
        XCTAssertNil(StationRouter.refSectors("7"))
        XCTAssertNil(StationRouter.refSectors("K1"))
    }

    // MARK: - Routes (expected values from the web app's router on the same station)

    func testEntranceToPlatform() throws {
        let r = try route(entrance, p1)
        XCTAssertEqual(r.nodes, [0, 2, 3, 4, 5, 6, 10])
        XCTAssertEqual(r.steps.map(\.text), ["Take the stairs down to the underpass", "Walk 40 m through the underpass",
                                             "Turn right and take the stairs up to platform 1", "Platform 1"])
        XCTAssertEqual(r.steps.map(\.kind), [.stairs, .walk, .stairs, .arrive])
        XCTAssertEqual(r.seconds, 59)
        XCTAssertEqual(r.length, 61)
        XCTAssertTrue(r.relaxed.isEmpty)
        XCTAssertEqual(r.points.count, r.dists.count)
        XCTAssertEqual(r.edges.count, r.points.count - 1)
    }

    func testPlatformToPlatformBothWays() throws {
        let a = try route(p3, p1), b = try route(p1, p3)
        XCTAssertEqual(a.nodes, [7, 4, 5, 6, 10])
        XCTAssertEqual(b.nodes, [10, 6, 5, 4, 7])
        XCTAssertEqual(a.steps[1].turn, .right)
        XCTAssertEqual(b.steps[1].turn, .left)
        XCTAssertEqual(a.length, b.length)
        XCTAssertEqual(a.seconds, 50)
        XCTAssertEqual(a.fromAssumed?.text, "from the stairs")
    }

    func testForgivingRefsAndUnknownEnds() throws {
        for ref in ["Gleis 1", "1A-C", "1 "] {
            XCTAssertEqual(StationRouter.route(F, from: entrance, to: .stop(.init(uic: "0000001", ref: ref)), prefs: prefs)?.nodes.last, 10, ref)
        }
        for ref in ["Kante A", "a", "A"] {
            let r = try route(p3, .stop(.init(uic: "0000002", ref: ref)))
            XCTAssertEqual(r.nodes.last, 1)
            XCTAssertEqual(r.steps.last?.text, "Bay A")
        }
        XCTAssertNil(StationRouter.route(F, from: entrance, to: .stop(.init(uic: "0000001", ref: "99")), prefs: prefs))
        XCTAssertNil(StationRouter.route(F, from: .entrance("Nowhere"), to: p1, prefs: prefs))
        XCTAssertNil(StationRouter.route(F, from: .node(999), to: p1, prefs: prefs))
        let same = try route(.node(5), .node(5))
        XCTAssertTrue(same.same)
        XCTAssertEqual(same.steps.map(\.kind), [.arrive])
        XCTAssertEqual(same.length, 0)
    }

    func testOneWayEscalator() throws {
        let up = try route(.node(14), .node(18))
        XCTAssertEqual(up.steps.map(\.kind), [.escalator, .walk, .arrive])
        XCTAssertEqual(up.steps[0].text, "Take the escalator up to the overpass")
        XCTAssertEqual(up.seconds, 49)
        let down = try route(.node(18), .node(14))
        XCTAssertEqual(down.nodes, [18, 17, 20, 19, 14])
        XCTAssertEqual(down.steps[1].text, "Take the lift down to platform 1/2")
        XCTAssertFalse(down.steps.contains { $0.kind == .escalator })
    }

    func testNoEscalatorsTakesTheLift() throws {
        var p = prefs
        p.noEscalators = true
        let r = try route(.node(14), .node(18), p)
        XCTAssertFalse(r.steps.contains { $0.kind == .escalator })
        XCTAssertTrue(r.steps.contains { $0.kind == .elevator })
        XCTAssertTrue(r.relaxed.isEmpty)
    }

    func testStepFreeAndWheelchair() throws {
        var p = prefs
        p.stepFree = true
        let r = try route(p3, p1, p)
        XCTAssertEqual(r.nodes, [9, 8, 4, 5, 6, 11, 12])
        XCTAssertEqual(r.steps.map(\.text), ["Take the lift down to the underpass", "Walk 30 m through the underpass",
                                             "Turn left and take the ramp up to platform 1", "Platform 1"])
        XCTAssertEqual(r.seconds, 102)
        XCTAssertTrue(r.relaxed.isEmpty)
        XCTAssertEqual(r.fromAssumed?.text, "from the lift")
        var w = prefs
        w.wheelchair = true
        let rw = try route(p3, p1, w)
        XCTAssertEqual(rw.relaxed, [.wheelchair])
        XCTAssertEqual(rw.notice, "No wheelchair-accessible way here: this route has a steep slope.")
    }

    func testSectorAim() throws {
        let b = try route(p3, .stop(.init(uic: "0000001", ref: "1B")))
        XCTAssertEqual(b.toSectors, ["B"])
        XCTAssertEqual(b.steps.last?.text, "Platform 1, sector B")
        XCTAssertEqual(b.seconds, 57)
        let c = try route(p3, .stop(.init(uic: "0000001", ref: "1", sector: "C")))
        XCTAssertEqual(c.steps[3].text, "Walk 30 m along platform 1 to sector C")
        XCTAssertEqual(c.seconds, 73)
    }

    func testSectorTimes() throws {
        let st = try XCTUnwrap(StationRouter.sectorTimes(F, from: p1, to: entrance, prefs: prefs))
        XCTAssertEqual(st.best, "B")
        XCTAssertEqual(st.sectors.map(\.name), ["A", "B", "C"])
        XCTAssertEqual(st.sectors.map(\.seconds), [84, 67, 82])
        XCTAssertEqual(st.sectors.map(\.via), ["ramp", "stairs", "stairs"])
        XCTAssertEqual(st.spreadSeconds, 17)
    }

    func testClosedStairsAreAvoided() throws {
        var m = F
        let i = try XCTUnwrap(m.graph.edges.firstIndex { $0.a == 6 && $0.b == 10 })
        m.key = "_fixture_closed"
        m.graph.edges[i].closed = Station3D.Closure(until: "2027-01-10", note: nil)
        let r = try XCTUnwrap(StationRouter.route(m, from: p3, to: p1, prefs: prefs))
        XCTAssertFalse(r.nodes.contains(10) && r.nodes.contains(6) && r.nodes.firstIndex(of: 6)! + 1 == r.nodes.firstIndex(of: 10))
        XCTAssertEqual(r.closed.first?.kind, "stairs")
        XCTAssertTrue(r.notice?.contains("reopens on 10 Jan") ?? false, r.notice ?? "")
        // after the closure, the stairs again
        let later = try XCTUnwrap(StationRouter.route(m, from: p3, to: p1, prefs: StationRouter.Prefs(day: "2027-02-01")))
        XCTAssertEqual(later.nodes, [7, 4, 5, 6, 10])
    }

    func testPointAlongTheRoute() throws {
        let r = try route(entrance, p1)
        let start = r.point(at: 0), end = r.point(at: 1e6)
        XCTAssertEqual(start, r.points.first)
        XCTAssertEqual(end, r.points.last)
        let mid = r.point(at: Double(r.length) / 2)
        XCTAssertEqual(mid.level, -1, accuracy: 0.01)   // half way it is in the underpass
    }

    // MARK: - The play-through

    func testTimeline() throws {
        let r = try route(p3, p1, StationRouter.Prefs(stepFree: true, day: Self.day))
        let tl = Station3DTimeline(r)
        XCTAssertEqual(tl.step(at: 0), 0)
        XCTAssertEqual(tl.position(at: 0).level, r.points[0].level, accuracy: 1e-9)
        // half way through the lift ride: between the floors
        let lift = try XCTUnwrap(r.steps.firstIndex { $0.kind == .elevator })
        let t = (tl.time(ofStep: lift) + tl.time(ofStep: lift + 1)) / 2
        let p = tl.position(at: t)
        XCTAssertGreaterThan(p.level, -1)
        XCTAssertLessThan(p.level, 0)
        XCTAssertEqual(tl.position(at: tl.total + 10), r.points.last)
        XCTAssertEqual(tl.step(at: tl.time(ofStep: 2) + 0.1), 2)
    }

    // MARK: - Formation

    private func vehicle(_ pos: UInt32, first: UInt32 = 0, second: UInt32 = 60, type: String = "B", sectors: [(String, String)],
                         from: String = "0000001", to: String = "9999999", evn: String = "") -> Kante_V1_FormationVehicle {
        var v = Kante_V1_FormationVehicle()
        v.position = pos
        v.number = pos
        v.typeCode = type
        v.evn = evn.isEmpty ? "EVN\(pos)" : evn
        v.seatsFirst = first
        v.seatsSecond = second
        v.lengthM = 26.8
        v.fromUic = from
        v.toUic = to
        v.stops = sectors.map { var a = Kante_V1_FormationVehicleAt(); a.uic = $0.0; a.sectors = $0.1; return a }
        return v
    }

    private func formation() -> Kante_V1_Formation {
        var f = Kante_V1_Formation()
        f.vehicles = [
            vehicle(1, second: 0, type: "Re 460", sectors: [("0000001", "A"), ("9999999", "D")]),
            vehicle(2, first: 50, second: 0, sectors: [("0000001", "A"), ("9999999", "C")]),
            vehicle(3, sectors: [("0000001", "B"), ("9999999", "B")]),
            vehicle(4, sectors: [("0000001", "C"), ("9999999", "A")]),
        ]
        return f
    }

    func testSectorList() {
        XCTAssertEqual(TrainFormation.sectorList("A-D"), ["A", "B", "C", "D"])
        XCTAssertEqual(TrainFormation.sectorList("D-A"), ["A", "B", "C", "D"])
        XCTAssertEqual(TrainFormation.sectorList("B,A"), ["A", "B"])
        XCTAssertEqual(TrainFormation.sectorList(""), [])
    }

    func testOperatorCodes() {
        XCTAssertEqual(TrainFormation.evu(of: "Schweizerische Bundesbahnen SBB"), "SBBP")
        XCTAssertEqual(TrainFormation.evu(of: "BLS AG (bls)"), "BLSP")
        XCTAssertEqual(TrainFormation.evu(of: "Österreichische Bundesbahnen"), "OeBB")
        XCTAssertNil(TrainFormation.evu(of: "Bernmobil"))
    }

    func testFormationParsing() throws {
        let cs = try XCTUnwrap(TrainFormation.coaches(formation(), at: "0000001", toUic: "9999999"))
        XCTAssertEqual(cs.map(\.kind), [.loco, .coach, .coach, .coach])
        XCTAssertEqual(cs.map(\.classes), [nil, .first, .second, .second])
        XCTAssertEqual(cs.map(\.sectors), [["A"], ["A"], ["B"], ["C"]])
        XCTAssertEqual(cs[0].length, 26.8, accuracy: 1e-4)
        XCTAssertTrue(cs.allSatisfy { $0.reaches == true })
        XCTAssertNil(TrainFormation.coaches(formation(), at: "1234567"))
        XCTAssertNil(TrainFormation.coaches(nil, at: "0000001"))
    }

    func testCoachesThatSuit() throws {
        var cs = try XCTUnwrap(TrainFormation.coaches(formation(), at: "0000001", toUic: "9999999"))
        XCTAssertEqual(TrainFormation.coachesFor(cs, travelClass: 2, wheelchair: false).picks, [2, 3])
        XCTAssertEqual(TrainFormation.coachesFor(cs, travelClass: 1, wheelchair: false).picks, [1])
        XCTAssertEqual(TrainFormation.coachesFor(cs, travelClass: 2, wheelchair: true).missing, .wheelchair)
        cs[1].closed = true
        XCTAssertEqual(TrainFormation.coachesFor(cs, travelClass: 1, wheelchair: false).missing, .travelClass)
        cs[1].closed = false
        cs[1].declassed = true
        XCTAssertEqual(TrainFormation.coachesFor(cs, travelClass: 2, wheelchair: false).picks, [1, 2, 3])
    }

    func testPickCoach() {
        typealias C = CoachPlan.Candidate
        XCTAssertEqual(CoachPlan.pick([C(id: "a", inS: 90, outS: 30), C(id: "b", inS: 60, outS: 40)]), "b")
        // a side weighed for some rules out those it has no way for
        XCTAssertEqual(CoachPlan.pick([C(id: "a", inS: 10, outS: .infinity), C(id: "b", inS: 60, outS: 40)]), "b")
        // a side weighed for none does not count; ties: the shorter walk in
        XCTAssertEqual(CoachPlan.pick([C(id: "a", inS: 50, outS: nil), C(id: "b", inS: 40, outS: nil)]), "b")
        XCTAssertEqual(CoachPlan.pick([C(id: "a", inS: 50, outS: 10), C(id: "b", inS: 40, outS: 20)]), "b")
        XCTAssertNil(CoachPlan.pick([C(id: "a", inS: .infinity, outS: nil)]))
        XCTAssertEqual(CoachPlan.pick([C(id: "a", inS: nil, outS: nil)]), "a")
    }

    func testTrainLayoutAndCoachChoiceOnTheFixture() throws {
        // platform 1 has sectors A (west), B, C (east); the way from the square comes up the stairs at x = 10 (B)
        let cs = try XCTUnwrap(TrainFormation.coaches(formation(), at: "0000001", toUic: "9999999"))
        let layout = try XCTUnwrap(TrainLayout.layout(F, ref: "1", coaches: cs))
        XCTAssertEqual(layout.cars.count, 4)
        XCTAssertTrue(layout.doors(of: 0).isEmpty, "a locomotive has no doors")
        XCTAssertEqual(layout.doors(of: 2).count, 2)
        var ride = CoachPlan.Ride(board: .init(uic: "0000001", ref: "1", walk: entrance), alight: .init(uic: "9999999", ref: "3"))
        ride.through = true
        let plan = try XCTUnwrap(CoachPlan.plan(ride, formation: formation(), boardModel: F, alightModel: nil, travelClass: 2, prefs: prefs))
        XCTAssertNotNil(plan.coachID)
        XCTAssertEqual(plan.weighed, ["in"])
        let chosen = try XCTUnwrap(plan.board)
        XCTAssertTrue([2, 3].contains(chosen.idx))
        XCTAssertNotNil(chosen.door)
        XCTAssertNotNil(chosen.seconds)
        // the chosen coach's walk is the shortest of the 2nd class ones
        let side = try XCTUnwrap(CoachPlan.side(model: F, end: ride.board, coaches: cs, indices: [2, 3], into: true, anchor: entrance, prefs: prefs))
        let best = try XCTUnwrap([2, 3].min { (side.best[$0]?.seconds ?? .max) < (side.best[$1]?.seconds ?? .max) })
        XCTAssertEqual(chosen.idx, best)
    }

    func testTheWalkIsAimedAtTheChosenDoorAtEitherEnd() throws {
        let cs = try XCTUnwrap(TrainFormation.coaches(formation(), at: "0000001", toUic: "9999999"))
        let layout = try XCTUnwrap(TrainLayout.layout(F, ref: "1", coaches: cs))
        let door = try XCTUnwrap(layout.doors(of: 3).first)
        let platform = Station3DPoint.platform(uic: "0000001", ref: "1"), square = Station3DPoint.entrance("Station square")
        // boarding: the way leads to the door
        let board = try XCTUnwrap(Station3DTrain.aimedEnds(from: square, to: platform, role: .board, door: door, model: F))
        let rb = try route(board.0, board.1)
        XCTAssertTrue(rb.toAt)
        XCTAssertLessThan(hypot(rb.points.last!.x - door.xy.x, rb.points.last!.y - door.xy.y), 9)
        // getting off: the way starts at the door
        let alight = try XCTUnwrap(Station3DTrain.aimedEnds(from: platform, to: square, role: .alight, door: door, model: F))
        let ra = try route(alight.0, alight.1)
        XCTAssertTrue(ra.fromAt)
        XCTAssertLessThan(hypot(ra.points[0].x - door.xy.x, ra.points[0].y - door.xy.y), 9)
        // no coach that suits: the platform as asked for
        let whole = try XCTUnwrap(Station3DTrain.aimedEnds(from: square, to: platform, role: .board, door: nil, model: F))
        let rw = try route(whole.0, whole.1)
        XCTAssertFalse(rw.toAt)
        XCTAssertEqual(rw.nodes.last, 10)
        // a walk that does not end at the platform is not aimed
        XCTAssertNil(Station3DTrain.aimedEnds(from: platform, to: square, role: .board, door: door, model: F))
    }
}
