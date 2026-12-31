// LOGIC_TEST
import XCTest
@testable import Santiago

/// The station model, its connection to the shared router, the train
/// formation, the coach choice and the play-through's clock.
final class Station3DTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private static let day = "2026-12-08"
    private static let model: Station3D.Model = {
        try! StationScriptPayload.decode(Station3D.Model.self, from: Data(Station3DFixture.script.utf8))
    }()
    private var F: Station3D.Model { Self.model }
    private let prefs = StationRouter.Prefs(day: Station3DTests.day)
    private let p1 = StationRouter.Endpoint.stop(.init(uic: "0000001", ref: "1"))
    private let p3 = StationRouter.Endpoint.stop(.init(uic: "0000001", ref: "3"))
    private let entrance = StationRouter.Endpoint.entrance("Station square")

    private func route(_ a: StationRouter.Endpoint, _ b: StationRouter.Endpoint,
                       _ p: StationRouter.Prefs? = nil) throws -> StationRouter.Route
    {
        try XCTUnwrap(StationRouter.route(F, from: a, to: b, prefs: p ?? prefs))
    }

    // MARK: - Scripts and the model

    func testPayloadOfAnAssignmentScript() throws {
        let js = "// comment = {not this}\n// another\n(window.X = window.X || {})[\"k\"] = {\"a\":\"} = {\",\"b\":[{\"c\":\"\\\"}\"}]};\n"
        struct Payload: Decodable, Equatable {
            struct Inner: Decodable, Equatable { var c: String }
            var a: String, b: [Inner]
        }
        let read = try StationScriptPayload.decode(Payload.self, from: Data(js.utf8))
        XCTAssertEqual(read, Payload(a: "} = {", b: [.init(c: "\"}")]))
    }

    func testPayloadOfAnIndexScript() throws {
        let js = "// Generated\nwindow.STATION3D_INDEX = {\"8507000\":\"bern\"};"
        func read(_ js: String) throws -> [String: String] {
            try StationScriptPayload.decode([String: String].self, from: Data(js.utf8))
        }
        XCTAssertEqual(try read(js), ["8507000": "bern"])
        XCTAssertThrowsError(try read("var x = 3;"))
        XCTAssertThrowsError(try read("x = {\"a\": 1"))
    }

    func testDrawingRequiresCompletePointAndDistanceIndices() throws {
        let pts = [[0, 0, 0], [1, 0, 0]]
        let line: [String: Any] = ["pts": pts, "segs": [0], "starts": [0, 1], "dists": [0, 1]]
        func decode(_ drawing: Any?) throws -> StationRouter.Walked {
            let segment: [String: Any] = [
                "kind": "walk", "edge": 0, "len": 1, "hlen": 1, "time": 1, "dz": 0,
                "l0": 0, "l1": 0, "outdoor": false, "warn": false
            ]
            var payload: [String: Any] = [
                "length": 1, "seconds": 1, "closures": [], "relaxed": [], "dists": [0, 1],
                "incomplete": false, "through": false, "blocked": false, "pts": pts,
                "segs": [segment], "nodes": [0, 1], "used": 0
            ]
            payload["shape"] = drawing
            let data = try JSONSerialization.data(withJSONObject: payload)
            return try JSONDecoder().decode(StationRouter.Walked.self, from: data)
        }
        XCTAssertNil(try decode(nil).shape)
        for key in line.keys {
            var incomplete = line
            incomplete.removeValue(forKey: key)
            XCTAssertThrowsError(try decode(incomplete))
        }
        XCTAssertThrowsError(try decode("invalid"))
        XCTAssertEqual(try decode(line).shape?.starts, [0, 1])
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

    func testNumbersOfAStation() {
        XCTAssertTrue(StationScriptPayload.accepts(F))
        // far more than any station has
        var large = F
        large.graph.nodes[0] = .init(4000, -4000, 20)
        large.levels.append(.init(id: 1.5, z: 300, name: "Half a floor up", sh: 2))
        large.graph.edges[0].len = 9000
        XCTAssertTrue(StationScriptPayload.accepts(large))
        for bad in [Double.nan, .infinity, -.infinity, 1e19] {
            var a = F, b = F, c = F, d = F
            a.graph.nodes[0].x = bad; b.stops[0].level = bad; c.graph.edges[0].len = bad; d.levels[2].z = bad
            for m in [a, b, c, d] { XCTAssertFalse(StationScriptPayload.accepts(m), "\(bad)") }
        }
        // two floors at one height number have no height between them
        var twice = F
        twice.levels[1].id = -1
        XCTAssertFalse(StationScriptPayload.accepts(twice))
        // lines short in their file and long in the grids they are looked up in: a few from end to end touch more cells than ten of the largest stations
        var across = F
        across.graph.nodes[0] = .init(4000, -4000, 0)
        XCTAssertTrue(StationScriptPayload.accepts(across))
        across.graph.edges += [across.graph.edges[0], across.graph.edges[0]]
        XCTAssertFalse(StationScriptPayload.accepts(across))
    }

    func testASectorAtNoNodeIsNone() throws {
        XCTAssertEqual(StationRouter.sectorsOf(F, "1").map(\.name), ["A", "B", "C"])
        var m = F
        m.key = "_sectors" // (the prepared graph is kept by the key)
        m.sectors = [
            .init(ref: "1", name: "A", xy: nil, node: 999_999),
            .init(ref: "1", name: "B", xy: nil, node: 10),
            .init(ref: "1", name: "C", xy: nil, node: -1)
        ]
        XCTAssertEqual(StationRouter.sectorsOf(m, "1").map(\.name), ["B"])
        let r = try XCTUnwrap(StationRouter.route(
            m,
            from: .stop(.init(uic: "0000001", ref: "1A-C")),
            to: entrance,
            prefs: prefs
        ))
        XCTAssertEqual(r.nodes.first, 10)
    }

    func testClosureDays() {
        var m = F
        m.key = "_closure_days"
        m.stops[0].closed = Station3D.Closure(from: "2026-12-01", until: "2026-12-14")
        m.entrances[0].closed = Station3D.Closure()
        m.notices = [.init(text: "Works", from: "2026-12-01", until: "2026-12-14"), .init(text: "Always")]
        for (day, stops, notices) in [
            ("2026-11-30", Set<Int>(), ["Always"]), ("2026-12-01", [0], ["Works", "Always"]),
            ("2026-12-13", [0], ["Works", "Always"]), ("2026-12-14", [], ["Always"]),
        ] {
            let c = m.opened?.closures(on: day)
            XCTAssertEqual(c?.stops, stops, day)
            XCTAssertEqual(c?.entrances, [0], day)
            XCTAssertEqual(c?.notices.map(\.text), notices, day)
        }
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
        XCTAssertTrue(Station3DCatalog.hasModel(stationID: "Olten"))
        XCTAssertFalse(Station3DCatalog.hasModel(stationID: "Nowhere"))
        XCTAssertGreaterThanOrEqual(Station3DCatalog.entries.count, 235)
        XCTAssertEqual(Station3DCatalog.index.keys, Set(Station3DCatalog.entries.map(\.key)))
        // a station without a model has its layout
        XCTAssertNil(Station3DCatalog.modelKey(for: "8500016"))
        XCTAssertEqual(Station3DCatalog.viewKey(for: "8500016"), "rail-8500016")
        XCTAssertEqual(Station3DCatalog.viewKey(for: "8507000"), "bern")
        XCTAssertNil(Station3DCatalog.viewKey(for: "8599999"))
    }

    /// Read ahead off the main thread, once; whoever only looks whether they are there does not read them.
    func testTheListsAreThereOnceReadAhead() async throws {
        let reads = Reads(), shelf = Station3DCatalog.Shelf {
            reads.add()
            return .init(
                models: [.init(key: "bern", name: "Bern", uic: "8507000")],
                uics: ["8507000": "bern"],
                layouts: []
            )
        }
        XCTAssertNil(shelf.ready)
        XCTAssertEqual(reads.onMain, [])
        await shelf.warm()
        let i = try XCTUnwrap(shelf.ready)
        XCTAssertTrue(i === shelf.index)
        XCTAssertEqual(reads.onMain, [false])
        XCTAssertEqual(Station3DCatalog.entry(for: "8507000", in: i)?.name, "Bern")
        XCTAssertNil(Station3DCatalog.entry(for: "8503000", in: i))
    }
    nonisolated private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Bool] = []
        var onMain: [Bool] { lock.withLock { all } }
        func add() {
            lock.withLock { all.append(Thread.isMainThread) }
        }
    }

    func testNewListsAreChecked() throws {
        let old = Station3DCatalog.Lists(
            models: [.init(key: "bern", name: "Bern", uic: "8507000")],
            uics: ["8507000": "bern"],
            layouts: []
        )
        let l = try XCTUnwrap(Station3DCatalog.merged(
            uics: ["8507000": "bern", "8500001": "new-one", "x": "bern", "8500002": "../../etc"],
            layouts: ["8500016", "zz"],
            into: old
        ))
        XCTAssertEqual(l.uics, ["8507000": "bern", "8500001": "new-one"])
        XCTAssertEqual(l.layouts, ["8500016"])
        XCTAssertEqual(l.models.map(\.name), ["Bern"])
        XCTAssertNil(Station3DCatalog.merged(uics: [:], layouts: [], into: old))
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

    // MARK: - Routes and localized instructions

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
            XCTAssertEqual(
                StationRouter.route(F, from: entrance, to: .stop(.init(uic: "0000001", ref: ref)), prefs: prefs)?.nodes
                    .last,
                10,
                ref
            )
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
        XCTAssertFalse(r.nodes.contains(10) && r.nodes.contains(6) && r.nodes.firstIndex(of: 6)! + 1 == r.nodes
            .firstIndex(of: 10))
        XCTAssertEqual(r.closed.first?.kind, "stairs")
        XCTAssertTrue(r.notice?.contains("reopens on 10 Jan") ?? false, r.notice ?? "")
        // after the closure, the stairs again
        let later = try XCTUnwrap(StationRouter.route(
            m,
            from: p3,
            to: p1,
            prefs: StationRouter.Prefs(day: "2027-02-01")
        ))
        XCTAssertEqual(later.nodes, [7, 4, 5, 6, 10])
    }

    func testPointAlongTheRoute() throws {
        let r = try route(entrance, p1)
        let start = r.point(at: 0), end = r.point(at: 1e6)
        XCTAssertEqual(start, r.points.first)
        XCTAssertEqual(end, r.points.last)
        let mid = r.point(at: Double(r.length) / 2)
        XCTAssertEqual(mid.level, -1, accuracy: 0.01) // half way it is in the underpass
    }

    // MARK: - What is kept

    func testTheValueNotUsedForTheLongestGoesFirst() {
        var kept = RecentValues<Int>(limit: 2)
        kept["a"] = 1; kept["b"] = 2
        XCTAssertEqual(kept["a"], 1)
        kept["c"] = 3
        XCTAssertNil(kept["b"]); XCTAssertEqual(kept["a"], 1); XCTAssertEqual(kept["c"], 3)
        kept["c"] = 4
        XCTAssertEqual(kept.count, 2, "the same name takes no second place")
        kept["a"] = nil
        kept["d"] = 5
        XCTAssertEqual(kept["c"], 4); XCTAssertEqual(kept["d"], 5)
        kept.letGo { $0 == "c" }
        XCTAssertEqual(kept.count, 1); XCTAssertEqual(kept["c"], 4)
        kept.letGo()
        XCTAssertEqual(kept.count, 0)
        kept["e"] = 6; kept["f"] = 7; kept["g"] = 8
        XCTAssertEqual(kept.count, 2); XCTAssertNil(kept["e"])
    }

    /// Four prepared graphs are kept; short of memory, only that of the station on screen.
    func testFewPreparedGraphsAreKept() {
        func station(_ key: String) -> Station3D.Model {
            var m = F; m.key = key; return m
        }
        defer { StationRouter.letGo() }
        let first = StationRouter.prepare(station("s0"))
        for i in 1 ... 3 { _ = StationRouter.prepare(station("s\(i)")) }
        XCTAssertTrue(StationRouter.prepare(station("s0")) === first, "used again: the newest")
        let second = StationRouter.prepare(station("s1"))
        _ = StationRouter.prepare(station("s4")) // (s2 goes)
        XCTAssertTrue(StationRouter.prepare(station("s0")) === first)
        XCTAssertTrue(StationRouter.prepare(station("s1")) === second)
        for i in 5 ... 7 { _ = StationRouter.prepare(station("s\(i)")) }
        XCTAssertTrue(StationRouter.prepare(station("s1")) === second)
        XCTAssertFalse(StationRouter.prepare(station("s0")) === first)

        StationRouter.letGo(keeping: "s1")
        XCTAssertTrue(StationRouter.prepare(station("s1")) === second)
        StationRouter.letGo(keeping: "s") // (another station, however its name begins)
        XCTAssertFalse(StationRouter.prepare(station("s1")) === second)
    }

    // MARK: - The play-through

    func testPlayThrough() throws {
        let r = try route(p3, p1, StationRouter.Prefs(stepFree: true, day: Self.day))
        for eye in [false, true] {
            let play = StationPlay(.init(r, height: F.z), firstPerson: eye)
            XCTAssertEqual(play.pieces.count, r.steps.count - 1)
            let start = try XCTUnwrap(play.pose(at: 0)), end = try XCTUnwrap(play.pose(at: play.duration + 10))
            XCTAssertEqual(start.step, 0)
            XCTAssertEqual(start.level, r.points[0].level, accuracy: 1e-6)
            XCTAssertLessThan(Plane.length(end.xy, r.points.last!.xy), 1e-3)
            XCTAssertEqual(end.along, r.dists.last!, accuracy: 1e-3)
            // half way through the lift ride: half way between the floors, and it goes nowhere in plan
            let lift = try XCTUnwrap(r.steps.firstIndex { $0.kind == .elevator }),
                piece = try XCTUnwrap(play.piece(ofStep: lift))
            let p = try XCTUnwrap(play.pose(at: (piece.start + piece.end) / 2))
            XCTAssertEqual(p.level, -0.5, accuracy: 0.05)
            XCTAssertNil(p.direction)
            XCTAssertGreaterThanOrEqual(piece.end - piece.start, eye ? 3 : 2.5)
        }
    }
}

nonisolated extension StationScriptPayload {
    /// Exercise the production reader with mutated model and solid records.
    static func accepts<T: Codable>(_ value: T) -> Bool {
        guard let bytes = try? JSONEncoder().encode(value) else { return false }
        return (try? decode(T.self, from: bytes)) != nil
    }
}
