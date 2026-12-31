// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// The Swift port against the web app's own answers for real stations (apps/ios/scripts/station3d-parity.mts). The models are
/// read from the checkout (`stations3d/`); STATION3D_PARITY names a larger set of answers.
final class Station3DParityTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private typealias SR = StationRouter
    private typealias JSON = [String: Any]
    nonisolated private static let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("data/stations3d")
    nonisolated(unsafe) private static var models: [String: Station3D.Model] = [:]
    private static let data: JSON = {
        let d = ProcessInfo.processInfo.environment["STATION3D_PARITY"]
            .flatMap { FileManager.default.contents(atPath: $0) } ?? Data(Station3DParityData.json.utf8)
        return (try? JSONSerialization.jsonObject(with: d) as? JSON) ?? [:]
    }()

    nonisolated private static let lock = NSLock()
    nonisolated private static func model(_ key: String) throws -> Station3D.Model {
        try lock.withLock {
            if let m = models[key] { return m }
            let m = try StationScriptPayload.decode(
                Station3D.Model.self,
                from: Data(contentsOf: root.appendingPathComponent("\(key).js"))
            )
            models[key] = m
            return m
        }
    }

    private func cases(_ name: String) throws -> [JSON] {
        if !FileManager.default
            .fileExists(atPath: Self.root.path) { throw XCTSkip("needs the checkout's stations3d folder") }
        let c = try XCTUnwrap(Self.data[name] as? [JSON])
        XCTAssertFalse(c.isEmpty)
        return c
    }
    private func number(_ a: Any?) -> Double? {
        (a as? NSNumber)?.doubleValue
    }
    private func xy(_ a: Any?) -> Station3D.XY? {
        (a as? [Double]).flatMap(Station3D.XY.from)
    }

    private func point(_ d: JSON) -> Station3DPoint? {
        if let s = d["stop"] as? JSON { return .platform(
            uic: s["uic"] as? String,
            ref: s["ref"] as! String,
            sector: s["sector"] as? String
        ) }
        return (d["entrance"] as? String).map { .entrance($0) }
    }
    private func endpoint(_ d: JSON) -> SR.Endpoint {
        if let s = d["stop"] as? JSON { return .stop(.init(
            uic: s["uic"] as? String,
            ref: s["ref"] as! String,
            sector: s["sector"] as? String
        )) }
        if let e = d["entrance"] as? String { return .entrance(e) }
        return .position(xy(d["xy"])!, level: number(d["level"]))
    }

    func testWalks() throws {
        for c in try cases("walks") {
            let p = c["prefs"] as! JSON, what = "\(c["key"]!) \(c["from"]!) → \(c["to"]!)"
            let prefs = SR.Prefs(
                stepFree: p["stepFree"] != nil,
                fewerStairs: p["fewerStairs"] != nil,
                noEscalators: p["noEscalators"] != nil,
                wheelchair: p["wheelchair"] != nil,
                day: p["date"] as? String
            )
            let r = SR.route(
                try Self.model(c["key"] as! String),
                from: endpoint(c["from"] as! JSON),
                to: endpoint(c["to"] as! JSON),
                prefs: prefs
            )
            guard let w = c["r"] as? JSON else { XCTAssertNil(r, what); continue }
            XCTAssertEqual(r?.seconds, w["s"] as? Int, what)
            XCTAssertEqual(r?.length, w["m"] as? Int, what)
            XCTAssertEqual(r?.nodes.count, w["n"] as? Int, what)
            XCTAssertEqual(
                r?.steps.map { "\($0.kind.rawValue) \($0.len) \($0.seconds) \($0.text)" },
                w["steps"] as? [String],
                what
            )
            XCTAssertEqual(r?.notice, w["notice"] as? String, what)
        }
    }

    // MARK: - Trains

    private func coach(_ i: Int, _ sectors: [String]) -> TrainCoach {
        TrainCoach(
            id: "c\(i)",
            pos: i + 1,
            number: i + 1,
            sectors: sectors,
            classes: .second,
            kind: i == 0 ? .loco : .coach,
            length: i == 0 ? 18.5 : 26.8
        )
    }

    private func check(_ L: TrainLayout?, _ want: Any?, _ what: String) {
        guard let w = want as? JSON else { return XCTAssertNil(L, what) }
        guard let L else { return XCTFail("no layout: \(what)") }
        func near(_ a: [Double], _ b: [Double], _ part: String) {
            XCTAssertTrue(
                a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 0.03 },
                "\(what) \(part): \(a) instead of \(b)"
            )
        }
        near([L.side.x, L.side.y, L.level], (w["side"] as! [Double]) + [number(w["level"])!], "side")
        XCTAssertEqual(
            [L.guessed, L.approx, L.narrow],
            [w["guessed"] as! Bool, w["approx"] as! Bool, w["narrow"] as! Bool],
            what
        )
        let secs = w["secs"] as! [[Any]]
        XCTAssertEqual(L.sectors.map(\.name), secs.map { $0[0] as! String }, what)
        near(L.sectors.flatMap { [$0.s0, $0.s1] }, secs.flatMap { [number($0[1])!, number($0[2])!] }, "sectors")
        near(
            L.cars.flatMap { [Double($0.idx), $0.s0, $0.s1, $0.a.x, $0.a.y, $0.noseA ? 1 : 0, $0.noseB ? 1 : 0] },
            (w["cars"] as! [[Double]]).flatMap { $0 },
            "coaches"
        )
        let doors = L.cars.prefix(2).flatMap { L.doors(of: $0.idx) }, wd = w["doors"] as! [[Any]]
        near(
            doors.flatMap { [$0.s, $0.xy.x, $0.xy.y] },
            wd.flatMap { [number($0[0])!, number($0[1])!, number($0[2])!] },
            "doors"
        )
        XCTAssertEqual(doors.map(\.sector), wd.map { $0[3] as? String }, what)
    }

    func testTrainsAlongThePlatforms() throws {
        for c in try cases("trains") {
            let m = try Self.model(c["key"] as! String), ref = c["ref"] as! String, what = "\(m.key) \(ref)"
            let of = Array(Set(m.sectors.filter { $0.ref == ref }.map(\.name))).sorted()
            check(
                TrainLayout.layout(m, ref: ref, coaches: (c["secs"] as! [String]).enumerated().map { coach(
                    $0.offset,
                    [$0.element]
                ) }),
                c["train"],
                what
            )
            check(
                TrainLayout.layout(m, ref: ref, coaches: nil, sectors: Array(of.prefix(2))),
                c["fill"],
                what + " by sectors"
            )
            check(
                TrainLayout.layout(m, ref: ref, coaches: nil, sectors: of, around: xy(c["around"]), maxLen: 106),
                c["near"],
                what + " by arrival"
            )
        }
        for c in try cases("approx") {
            check(
                TrainLayout
                    .layout(try Self.model(c["key"] as! String), ref: c["ref"] as! String, coaches: nil, approx: true),
                c["train"],
                "\(c["key"]!) \(c["ref"]!) approx"
            )
        }
    }

    func testTramsAndBusesAtTheirStops() throws {
        for c in try cases("stops") {
            let m = try Self.model(c["key"] as! String), uic = c["uic"] as! String, ref = c["ref"] as! String
            let at = xy(c["at"])
            check(
                TrainLayout
                    .atStop(m, kind: c["kind"] as? String == "tram" ? .tram : .bus, uic: uic, ref: ref, at: at,
                            heading: number(c["heading"])),
                c["train"],
                "\(m.key) \(uic) \(ref)"
            )
            XCTAssertNil(TrainLayout.atStop(m, kind: .bus, uic: uic, ref: ref, at: at, heading: nil))
        }
    }

    // MARK: - Coaches

    private func formation(_ d: JSON) -> Kante_V1_Formation {
        let n = d["n"] as! Int, first = d["first"] as! Int, id = d["id"] as! String, stops = d["stops"] as! [[Any]]
        var f = Kante_V1_Formation()
        f.vehicles = (0 ..< n).map { i in
            var v = Kante_V1_FormationVehicle()
            v.position = UInt32(i + 1); v.number = UInt32(i); v.evn = "\(id)\(i)"; v
                .typeCode = i == 0 ? "Re460" : "IC2000"; v.lengthM = i == 0 ? 18.5 : 26.8
            v.seatsFirst = i > 0 && i < first ? 60 : 0
            v.seatsSecond = i >= max(1, first) ? 110 : 0
            v.stops = stops.enumerated().map { k, s in
                let names = s[1] as! [String]
                var a = Kante_V1_FormationVehicleAt()
                a.uic = s[0] as! String
                a.sectors = names[min(names.count - 1, (k > 0 ? n - 1 - i : i) * names.count / n)]
                return a
            }
            return v
        }
        return f
    }

    private func check(_ p: CoachPlan?, _ want: Any?, _ what: String) {
        guard let w = want as? JSON else { return XCTAssertNil(p, what) }
        guard let p else { return XCTFail("no plan: \(what)") }
        XCTAssertEqual(p.coachID, w["coach"] as? String, what)
        XCTAssertEqual(p.missing?.rawValue, w["missing"] as? String, what)
        XCTAssertEqual(p.weighed.map(\.rawValue), w["weighed"] as? [String], what)
        XCTAssertEqual(p.nearest?.rawValue, w["nearest"] as? String, what)
        for (e, n) in [(p.board, "board"), (p.alight, "alight")] {
            let we = w[n] as? JSON
            XCTAssertEqual(e?.idx, we?["idx"] as? Int, "\(what) \(n)")
            XCTAssertEqual(e?.seconds, we?["s"] as? Int, "\(what) \(n)")
            XCTAssertEqual(e?.door?.s ?? -1, number(we?["at"]) ?? -1, accuracy: 0.03, "\(what) \(n)")
        }
    }

    func testCoachesOfRidesAndTrainsInARow() async throws {
        for (i, c) in try cases("rides").enumerated() {
            let keys = c["keys"] as! [String], refs = c["refs"] as! [String], trains = c["trains"] as! [JSON]
            let uics = [
                (trains[0]["stops"] as! [[Any]])[0][0],
                (trains[0]["stops"] as! [[Any]])[1][0],
                (trains[1]["stops"] as! [[Any]])[1][0]
            ].map { $0 as! String }
            let forms = trains.map(formation)
            let planner = CoachPlanner(
                formation: { t in .init(formation: forms[t.number.hasPrefix("1") ? 0 : 1]) },
                loadModel: { try? Self.model($0) }
            )
            func ride(_ k: Int, _ a: StationTrain.End, _ b: StationTrain.End) -> StationTrain {
                StationTrain(
                    id: "r\(i).\(k)",
                    mode: .train,
                    role: .board,
                    board: a,
                    alight: b,
                    number: "\(1000 * k + i)",
                    operatorName: "SBB",
                    day: "2026-11-24"
                )
            }
            func way(_ d: Any?) -> Station3DPoint? {
                point(d as! JSON)
            }
            var one = ride(
                1,
                .init(uic: uics[0], ref: refs[0], key: keys[0], walk: way(c["wayIn"])),
                .init(uic: uics[1], ref: refs[1], key: keys[1], walk: .platform(uic: uics[1], ref: refs[2]))
            )
            var two = ride(
                2,
                .init(uic: uics[1], ref: refs[2], key: keys[1], walk: .platform(uic: uics[1], ref: refs[1])),
                .init(uic: uics[2], ref: refs[3], key: keys[2], walk: way(c["wayOut"]))
            )
            guard one.board.walk != nil, two.alight.walk != nil else { continue }
            let s = CoachPlanner.Settings(
                travelClass: c["cls"] as! Int,
                prefs: .init(stepFree: c["stepFree"] as! Bool, day: "2026-12-08")
            ), what = "\(keys) \(refs)"
            var solo = one
            solo.id += "s"
            check(await planner.plan(solo, s), c["solo"], what)
            let chain = [one, two]
            one.chain = chain; two.chain = chain
            let both = c["chain"] as! [Any]
            check(await planner.plan(one, s), both[0], what + " first of two")
            check(await planner.plan(two, s), both[1], what + " second of two")
            let names = Array(Set(try Self.model(keys[0]).sectors.filter { $0.ref == refs[0] }.map(\.name))).sorted()
            let unknown = CoachPlanner(formation: { _ in .init(formation: nil) }, loadModel: { try? Self.model($0) })
            solo.board.sectors = names.prefix(2).joined(separator: ",")
            check(await unknown.plan(solo, s), c["near"], what + " by sectors")
            solo.id += "a"
            solo.board.sectors = ""
            check(await unknown.plan(solo, s), c["arrival"], what + " by arrival")
        }
    }

    /// The rides that all three apps are tested with.
    func testTheRidesOfAllApps() async throws {
        let file = try RepoFiles.data("shared/fixtures/coach-plans.json")
        let all = try XCTUnwrap(try JSONSerialization.jsonObject(with: file) as? JSON)
        let trains = all["trains"] as! [String: JSON]
        for c in all["cases"] as! [JSON] {
            let name = c["name"] as! String, rides = c["rides"] as! [JSON], isPublic = c["public"] as! Bool
            let forms = rides.map { ($0["train"] as? String).map { sharedFormation(trains[$0]!) } }
            // (as the store: nothing is asked for a private trip)
            let planner = CoachPlanner(
                formation: { t in .init(formation: t.fromPublicPlan ? forms[Int(t.number)! - 1] : nil) },
                loadModel: { try? Self.model($0) }
            )
            var row = rides.enumerated().map { i, r in
                StationTrain(
                    id: "\(name) \(i)", mode: .train, role: .board, board: sharedEnd(r["board"] as! JSON),
                    alight: sharedEnd(r["alight"] as! JSON), fromPublicPlan: isPublic, number: "\(i + 1)",
                    operatorName: "SBB", day: all["day"] as! String
                )
            }
            let chain = row
            for i in row.indices { row[i].chain = chain }
            let settings = CoachPlanner.Settings(
                travelClass: c["class"] as! Int,
                prefs: .init(wheelchair: c["wheelchair"] as! Bool, day: all["day"] as? String)
            )
            for (i, want) in (c["plans"] as! [JSON]).enumerated() {
                let on = await planner.plan(row[i], settings)
                let off = await planner.plan(row[i].with(role: .alight), settings)
                for (plan, end, key) in [(on, on?.board, "board"), (off, off?.alight, "alight")] {
                    let what = "\(name), train \(i + 1), \(key)", w = want[key] as? JSON
                    XCTAssertEqual(end?.idx, w?["idx"] as? Int, what)
                    XCTAssertEqual(end?.seconds, w?["seconds"] as? Int, what)
                    XCTAssertEqual(end?.door?.sector, w?["sector"] as? String, what)
                    guard w != nil else { continue }
                    XCTAssertEqual(plan?.coachID, w?["coach"] as? String, what)
                    XCTAssertEqual(plan?.nearest?.rawValue, w?["nearest"] as? String, what)
                }
            }
        }
    }

    private func sharedEnd(_ d: JSON) -> StationTrain.End {
        var walk: Station3DPoint?
        if let w = d["walk"] as? JSON {
            if let at = w["position"] as? [Double] { walk = .coordinate(latitude: at[0], longitude: at[1]) }
            else { walk = .platform(uic: w["uic"] as? String, ref: w["ref"] as! String) }
        }
        return .init(uic: d["uic"] as! String, ref: d["ref"] as! String, sectors: d["sectors"] as! String,
                     key: d["station"] as? String, walk: walk)
    }

    private func sharedFormation(_ train: JSON) -> Kante_V1_Formation {
        var f = Kante_V1_Formation()
        let stops = train["stops"] as! [String]
        f.vehicles = (train["vehicles"] as! [JSON]).enumerated().map { i, d in
            var v = Kante_V1_FormationVehicle()
            v.position = UInt32(i + 1); v.number = UInt32(i + 1); v.evn = d["evn"] as! String
            v.lengthM = Float(number(d["length"])!)
            v.seatsFirst = UInt32(d["first"] as! Int); v.seatsSecond = UInt32(d["second"] as! Int)
            v.stops = zip(stops, d["sectors"] as! [String]).map { uic, sectors in
                var a = Kante_V1_FormationVehicleAt()
                a.uic = uic; a.sectors = sectors
                return a
            }
            return v
        }
        return f
    }

    // MARK: - Layouts

    func testStationsWithALayoutOnly() throws {
        for c in try cases("layouts") {
            let uic = c["uic"] as! String
            let (m, s) = try StationLayout.decode(
                Data(contentsOf: Self.root.appendingPathComponent(StationLayout.pack(ofUic: uic))),
                uic: uic
            )
            XCTAssertEqual(m.name, c["name"] as? String)
            XCTAssertEqual(m.layoutNote, c["note"] as? String, uic)
            XCTAssertEqual(m.attribution, c["by"] as? [String], uic)
            XCTAssertEqual(m.levels.map(\.id), c["levels"] as? [Double], uic)
            XCTAssertEqual(
                [s.slabs.count, s.walls.count, s.labels.count, s.tracks.count, s.connectors.count, s.rooms.count,
                 s.shell.count],
                c["n"] as? [Int],
                uic
            )
            func sum(_ a: [Double]) -> Double {
                a.reduce(0, +)
            }
            let shell = sum(s.shell.map { $0.top + $0.base })
            let ways = sum(s.connectors.map { c -> Double in
                (c.zs.first ?? 0) + (c.pts.first?.z ?? 0) + Double(c.steps ?? 0)
            })
            let z: [Double] = [sum(s.slabs.map(\.z)), sum(s.tracks.map(\.z)), shell, ways]
            for (a, b) in zip(z, c["z"] as! [Double]) { XCTAssertEqual(a, b, accuracy: 0.02, uic) }
            let w = c["walk"] as! JSON, coords = (w["coords"] as! [[Double]]).map { CLLocationCoordinate2D(
                latitude: $0[1],
                longitude: $0[0]
            ) }
            let walk = StationJourneyWalk(parts: [.init(coords: coords, levels: [0, 0, -1, -1, 0], directions: [
                .init(coords: Array(coords[0 ..< 2]), text: "Walk along the street"), .init(
                    coords: Array(coords[1 ..< 3]),
                    text: "Take the stairs down",
                    connector: "stairs"
                ),
            ])], boarding: w["boarding"] as! Bool)
            let r = walk.route(in: m), want = c["r"] as? JSON
            XCTAssertEqual(r?.seconds, want?["s"] as? Int, uic)
            XCTAssertEqual(r?.length, want?["m"] as? Int, uic)
            XCTAssertEqual(
                r?.steps.map { "\($0.kind.rawValue) \($0.from)-\($0.to) \($0.len) \($0.seconds) \($0.text)" },
                want?["steps"] as? [String],
                uic
            )
        }
    }

    // MARK: - Where you are

    func testIndoorPosition() throws {
        let model = IndoorModel(try Self.model("bern"), day: "2026-12-08"), signs = SignLocator(model)
        for c in try cases("indoor") {
            // The frozen web replay used the pre-convergence pressure uncertainty and full stair strides.
            let f = IndoorFilter(model, .init(baroSigma: 1.2, stairsStep: 0, seed: 5)), id = c["id"] as! String
            if let p = c["prior"] as? JSON { f.prior(
                level: (p["li"] as? Int).map { model.raw.levels.sorted { $0.id < $1.id }[$0].id },
                x: number(p["x"]),
                y: number(p["y"]),
                r: number(p["r"])!
            ) } else if id == "lost-sign" { f.start() }
            var want = (c["out"] as! [[Double]])[...], next = 10.0
            for e in c["events"] as! [[Any]] {
                let t = number(e[0])!
                switch e[1] as! String {
                case "s": let h = number(e[2]); f.step(t: t, length: 0.7, heading: h, headingSigma: h == nil ? nil : 30)
                case "p": f.pressure(t: t, hPa: number(e[2])!)
                case "g": f.gps(t: t, x: number(e[2])!, y: number(e[3])!, accuracy: number(e[4]))
                case "l": SignLocator.apply(try XCTUnwrap(signs.match(e[2] as! String)), to: f, t: t)
                default: f.tick(t)
                }
                guard t >= next, let got = f.estimate() else { continue }
                next = t + 10
                let w = try XCTUnwrap(want.popFirst(), id)
                XCTAssertEqual(got.level, w[1], "\(id) at \(t) s")
                XCTAssertLessThan(hypot(got.x - w[2], got.y - w[3]), 0.1, "\(id) at \(t) s")
                XCTAssertEqual(got.levelProb, w[4], accuracy: 0.02, "\(id) at \(t) s")
                XCTAssertEqual(got.sigma, w[5], accuracy: 0.1, "\(id) at \(t) s")
                XCTAssertEqual(got.confident, w[6] == 1, "\(id) at \(t) s")
            }
            XCTAssertTrue(want.isEmpty, id)
        }
    }

    func testClosedIndoorFilterRejectsLateMeasurements() throws {
        let model = IndoorModel(try Self.model("bern"), day: "2026-12-08")
        let filter = IndoorFilter(model, .init(particles: 64, seed: 3))
        XCTAssertNotNil(filter.prior(level: 0))
        let guesses: [[Double]]? = Rules.ask(.indoor, ["guesses": try XCTUnwrap(filter.guesses)])
        XCTAssertEqual(guesses?.count, 64)
        filter.close()
        filter.close()
        XCTAssertNil(filter.gps(t: 1, x: 0, y: 0, accuracy: 5))
        XCTAssertNil(filter.last)
        XCTAssertFalse(filter.knowsHeight)
        XCTAssertNil(filter.guesses)
    }

    #if !canImport(KanteEngine)
        func testMissingIndoorFilterCanRecoverFromANewPrior() throws {
            let model = IndoorModel(try Self.model("bern"), day: "2026-12-08")
            let filter = Rules.$isShut.withValue(true) {
                let f = IndoorFilter(model, .init(particles: 64, seed: 3))
                XCTAssertNil(f.start())
                XCTAssertFalse(f.available)
                XCTAssertNil(SignLocator(model).match("Gleis 1"))
                return f
            }
            XCTAssertNotNil(filter.prior(level: 0))
            XCTAssertTrue(filter.available)
            Rules.$isShut.withValue(true) {
                XCTAssertNil(filter.tick(10))
                XCTAssertNil(filter.last)
                XCTAssertNil(filter.guesses)
            }
            XCTAssertNotNil(filter.prior(level: 0))
        }
    #endif

    func testSignRangesAndOCRSimilarity() {
        XCTAssertEqual(SignLocator.read("Gleise 1 – 8 →").ranges, [1 ... 8])
        XCTAssertEqual(SignLocator.read("Settori A-C").sectors, ["A", "B", "C"])
        XCTAssertEqual(SignLocator.normal("Zürich HB — G|eis ３!"), "zurich hb gleis 3")
        let sign = SignLocator.read("Statlon square")
        XCTAssertEqual(SignLocator.score(sign.text, sign.words, "Station square (north)"), 1 - 1.0 / 14,
                       accuracy: 0.00001)
    }

    func testSigns() throws {
        let signs = SignLocator(IndoorModel(try Self.model("bern"), day: "2026-12-08"))
        for c in try cases("signs") {
            let text = c["text"] as! String, m = try XCTUnwrap(signs.match(text)), want = c["obs"] as! [[Any]]
            XCTAssertEqual(m.explain, c["explain"] as? String, text)
            guard m.observations.count == want.count
            else { XCTFail("\(text): \(m.observations.map(\.label))"); continue }
            for (o, w) in zip(m.observations, want) {
                XCTAssertEqual(o.kind, w[0] as? String, text)
                XCTAssertEqual(o.strength, number(w[1])!, accuracy: 0.006, text)
                XCTAssertEqual(o.candidates.count, w[2] as? Int, text)
                guard let k = o.candidates.first, w.count > 3 else { continue }
                XCTAssertTrue(
                    zip([k.x, k.y, k.sigma], [w[3], w[4], w[6]]).allSatisfy { abs($0 - number($1)!) < 0.02 },
                    text
                )
                XCTAssertEqual(k.li, w[5] as? Int, text)
            }
        }
    }
}
