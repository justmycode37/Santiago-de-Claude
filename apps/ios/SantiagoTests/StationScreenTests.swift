// LOGIC_TEST
import CoreLocation
import XCTest
import simd
@testable import Santiago

/// What the station screen says and draws: camera, cutaway, labels, the card's texts, the choices of "Find your way" and the
/// position within a station.
final class StationScreenTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private typealias XY = Station3D.XY
    private typealias V3 = SIMD3<Float>
    private static let model: Station3D.Model = {
        let m = try! StationScriptPayload.decode(Station3D.Model.self, from: Data(Station3DFixture.script.utf8))
        return m
    }()
    private var model: Station3D.Model { Self.model }
    private func way(to ref: String = "1") throws -> StationRouter.Route {
        try XCTUnwrap(StationRouter.route(
            model,
            from: .entrance("Station square"),
            to: .stop(.init(uic: "0000001", ref: ref)),
            prefs: .init(day: "2026-12-08")
        ))
    }

    // MARK: - Camera

    private let view = StationCamera.Viewport(width: 390, height: 844, top: 120, bottom: 200, right: 64)
    private func point(_ p: V3, _ c: StationCamera) -> SIMD2<Float> {
        let q = StationCamera.projection(view, fov: StationCamera.fieldOfView, near: 1, far: 4000) * c.view * SIMD4(
            p,
            1
        )
        return SIMD2((q.x / q.w + 1) / 2 * view.width, (1 - q.y / q.w) / 2 * view.height)
    }

    func testTheFrameHoldsAllPointsClearOfTheCardAndTheButtons() {
        let pts = [V3(-80, 0, 20), V3(-20, 0, 60), V3(10, 5, 0), V3(90, 5, -70)]
        for c in [
            StationCamera.frame(pts, in: view),
            StationCamera.frame(pts, elev: 60, azimuth: 10, in: view),
            StationCamera.frame(pts, elev: 42, around: 30, most: 60, pad: 1.1, in: view)
        ] {
            for p in pts {
                let s = point(p, c)
                XCTAssertTrue((0 ... (view.width - view.right)).contains(s.x), "\(s)")
                XCTAssertTrue((view.top ... (view.height - view.bottom)).contains(s.y), "\(s)")
            }
        }
        XCTAssertGreaterThan(
            StationCamera.frame([V3(0, 0, 0), V3(1, 0, 0)], in: view).distance,
            20,
            "never nearer than a room"
        )
    }

    func testARayGoesThroughItsPoint() throws {
        let c = StationCamera.frame([V3(-40, 0, 0), V3(40, 0, 30)], in: view), g = try XCTUnwrap(c.ground(
            120,
            500,
            in: view
        )), s = point(g, c)
        XCTAssertEqual(s.x, 120, accuracy: 0.5); XCTAssertEqual(s.y, 500, accuracy: 0.5)
        XCTAssertNil(
            StationCamera(target: .zero, distance: 50, yaw: 0, pitch: 0.1).ground(195, 0, in: view),
            "above the horizon"
        )
    }

    func testGestures() throws {
        let start = StationCamera(target: V3(3, 0, 4), distance: 100, yaw: 0.4, pitch: 0.8), a = SIMD2<Float>(100, 400),
            b = SIMD2<Float>(
                180,
                470
            )
        let held = try XCTUnwrap(start.ground(a.x, a.y, in: view))
        var c = start
        c.pan(from: a, to: b, in: view)
        XCTAssertLessThan(
            simd_distance(try XCTUnwrap(c.ground(b.x, b.y, in: view)), held),
            0.05,
            "the ground stays under the finger"
        )
        c = start; c.zoom(2, at: a, in: view)
        XCTAssertEqual(c.distance, 50, accuracy: 0.01)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(c.ground(a.x, a.y, in: view)), held), 0.05)
        c.zoom(100, at: a, in: view); XCTAssertEqual(c.distance, StationCamera.nearest, accuracy: 0.01)
        c = start; c.turn(0.3, about: a, in: view)
        XCTAssertEqual(c.distance, 100, accuracy: 0.01); XCTAssertEqual(
            abs(StationCamera.wrap(c.yaw - start.yaw)),
            0.3,
            accuracy: 0.001
        )
        c = start; c.tilt(5); XCTAssertEqual(c.pitch, 1.5, accuracy: 0.001)
        c.tilt(-5); XCTAssertEqual(c.pitch, 0.09, accuracy: 0.001)
        c.hold(in: V3(-1, 0, -1), V3(1, 0, 1))
        XCTAssertLessThan(simd_distance(c.target, V3(1, 0, 1)), 0.01); XCTAssertEqual(c.distance, 100, accuracy: 0.01)
    }

    func testTheFlightGoesTheShortWayRound() {
        let a = StationCamera(target: .zero, distance: 100, yaw: 3, pitch: 0.6), b = StationCamera(
            target: V3(10, 0, 0),
            distance: 25,
            yaw: -3,
            pitch: 1
        )
        let m = a.towards(b, 0.5)
        XCTAssertEqual(m.distance, 50, accuracy: 0.05)
        XCTAssertEqual(abs(m.yaw), .pi, accuracy: 0.01)
        XCTAssertEqual(a.towards(b, 1), b)
        XCTAssertEqual(StationCamera.ease(0), 0); XCTAssertEqual(StationCamera.ease(0.5), 0.5); XCTAssertEqual(
            StationCamera.ease(1),
            1
        )
    }

    // MARK: - Cutaway

    func testTheCutawayTakesWhatStandsAboveTheWay() {
        // along the underpass at −5, its ceiling (the platforms) at 0; then up a lift
        let cut = StationCutaway(along: [V3(0, -4, 0), V3(40, -4, 0), V3(40, 1, 0)], ceilings: [0, 6], way: 1)
        XCTAssertEqual(cut.pieces.count, 2)
        XCTAssertEqual(cut.pieces[1].r, StationCutaway.shaftRadius)
        // what the labels are told of it: the strip in plan, its radius, and the height above which it is open
        let strip = cut.rows[0]
        XCTAssertEqual(strip[0 ..< 5], [0, 0, 40, 0, StationCutaway.radius])
        XCTAssertGreaterThan(strip[5], -4.9, "its own floor stays"); XCTAssertLessThan(strip[5], 0.5)
        let map = cut.map(), i = Int((20 - map.origin.x) / map.metres), j = Int((0 - map.origin.y) / map.metres),
            t = map.texels[j * map.width + i]
        XCTAssertEqual(t.x, cut.pieces[0].y); XCTAssertLessThan(t.y, -10)
        XCTAssertEqual(map.texels.count, map.width * map.height); XCTAssertLessThanOrEqual(
            max(map.width, map.height),
            322
        )
        XCTAssertGreaterThan(StationCutaway().map().texels[0].x, 1000)
        // a slope is cut in parts, each at its own height
        XCTAssertGreaterThan(
            Set(StationCutaway(along: [V3(0, 0, 0), V3(30, 6, 0)], ceilings: [], way: 1).pieces.map(\.y)).count,
            3
        )
    }

    // MARK: - Labels

    /// How many there are and which come first is Rust's (viewer/labels.rs); here: that it is asked with all it needs.
    func testLabelsMakeRoomForWhatMatters() throws {
        func l(_ style: StationLabel.Style, _ x: Float, _ priority: Int = 0) -> StationLabel {
            StationLabel(style: style, text: "x", at: SIMD3(x, 0, 0), z: 0, priority: priority)
        }
        // (from above, 1 m is 10 points)
        var view = StationLabels.View(matrix: [0.02, 0, 0, 0, 0, 0, 0, 0, 0, -0.02, 0, 0, 0, 0, 0, 1],
                                      size: SIMD2(1000, 1000))
        view.route = true
        func ask(_ labels: [StationLabel], size: SIMD2<Float>?) throws -> StationLabels.Answer {
            let items = labels.map { StationLabels.Item($0, stretch: 1, size: size) }
            return try StationLabels.place(JSONEncoder().encode(items), in: view)
        }
        let all = [l(.place, 0, 50), l(.next, 0), l(.start, 0), l(.shop, 0, 20), l(.platform(chosen: true), 20, 45),
                   l(.end, -49)]
        XCTAssertEqual(try ask(all, size: nil).measure, [0, 1, 2, 4, 5], "a shop does not matter enough")
        let placed = try ask(all, size: SIMD2(60, 20)).placed
        XCTAssertEqual(placed.map(\.index), [2, 5, 1, 4], "nothing over another")
        XCTAssertEqual(placed.map(\.rank), [100, 100, 99, 95])
        XCTAssertEqual(placed[0].y, 500)
        XCTAssertEqual(placed[1].aside, 28, accuracy: 0.01, "it moves in from the edge")
        XCTAssertEqual(placed[2].down, -26.5, accuracy: 0.01, "what is said now moves up over the other")
        view.rider = SIMD3(0, 0, 20)
        XCTAssertEqual(try ask([l(.next, 0)], size: SIMD2(60, 20)).placed.first?.y, 700, "it goes with who rides")
    }

    func testTheNextChangeOfFloorIsAnnounced() throws {
        let r = try way(), i = try XCTUnwrap(r.steps.firstIndex { StationLabels.changesFloor($0, in: model.levels) })
        XCTAssertEqual(StationLabels.manoeuvre(r, step: i, in: model.levels), i)
        if i > 0 { XCTAssertEqual(StationLabels.manoeuvre(r, step: 0, in: model.levels), i) }
        XCTAssertNil(StationLabels.manoeuvre(r, step: r.steps.count - 1, in: model.levels)
            .flatMap { r.steps[$0].kind == .arrive ? nil : $0 })
        XCTAssertEqual(
            [StationLabels.signed(-1), StationLabels.signed(0), StationLabels.signed(1.5)],
            ["−1", "0", "1.5"]
        )
        XCTAssertEqual(StationLabels.levelName(-1, model.levels), "−1 Underpass")
        XCTAssertEqual(StationGlyph.symbol(.escalator, down: true), StationGlyph.escalatorDown)
        XCTAssertTrue(StationGlyph.isDrawn(StationGlyph.symbol(.escalator))); XCTAssertFalse(StationGlyph
            .isDrawn(StationGlyph.symbol(.stairs)))
        let box = StationGlyph.escalator(down: true, side: 24).boundingBox
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 24, height: 24).contains(box))
    }

    // MARK: - What the card says

    func testTheWayInWords() throws {
        let r = try way(), min = max(1, Int((Double(r.seconds) / 60).rounded()))
        XCTAssertEqual(
            StationSay.summary(r, in: model.levels, layout: false),
            "\(r.length) m · \(min) min · 2 changes of floor"
        )
        XCTAssertEqual(
            StationSay.title(r, station: "Test", layout: false, picked: nil, label: nil),
            "The way to platform 1"
        )
        var rOne = r; rOne.toSectors = ["B"]
        XCTAssertEqual(
            StationSay.title(rOne, station: "Test", layout: false, picked: nil, label: nil),
            "The way to platform 1, sector B"
        )
        var rMany = r; rMany.toSectors = ["A", "D"]
        XCTAssertEqual(
            StationSay.title(rMany, station: "Test", layout: false, picked: nil, label: nil),
            "The way to platform 1, sectors A–D"
        )
        XCTAssertEqual(
            StationSay.title(r, station: "Test", layout: true, picked: nil, label: nil),
            "Your walk through Test"
        )
        XCTAssertEqual(StationSay.level(-1, in: model.levels), "Level −1, Underpass")
        XCTAssertEqual(StationSay.level(4, in: model.levels), "Level 4")
        let i = try XCTUnwrap(r.steps.firstIndex { StationLabels.changesFloor($0, in: model.levels) }), s = r.steps[i]
        XCTAssertEqual(StationSay.change(s, in: model.levels), "Stairs down to −1")
        XCTAssertEqual(
            StationSay.step(i, of: r, in: model.levels),
            "Step \(i + 1) of \(r.steps.count) · level 0 → −1 · \(s.len) m"
        )
        XCTAssertNil(StationSay.notice(r))
    }

    func testWhereYouAreInWords() {
        var u = StationFollower.State()
        XCTAssertNil(StationSay.you(u, in: model.levels))
        u.away = 2340; XCTAssertEqual(
            StationSay.you(u, in: model.levels)?.text,
            "You’re about 2.3 km from this station."
        )
        u.away = 420; XCTAssertEqual(StationSay.you(u, in: model.levels)?.text, "You’re about 400 m from this station.")
        u.away = nil; u.visible = true; u.accuracy = 12.4
        XCTAssertEqual(StationSay.you(u, in: model.levels)?.text, "Floor unknown · ±12 m")
        u.levelProbs = [0: 0.55, -1: 0.41, 1: 0.04]
        XCTAssertEqual(StationSay.you(u, in: model.levels)?.text, "Floor unsure: 0 55 % or −1 41 % · ±12 m")
        u.level = 0; u.levelProb = 0.58
        XCTAssertEqual(StationSay.you(u, in: model.levels), .init(text: "Probably level 0 (58 %) · ±12 m", sure: false))
        u.levelProb = 0.9; u.onWay = true
        XCTAssertEqual(
            StationSay.you(u, in: model.levels),
            .init(text: "You: level 0 · ±12 m · on the way", sure: true)
        )
    }

    func testFindYourWay() throws {
        let c = StationChoices(model, day: "2026-12-08"), first = try XCTUnwrap(c.starts.first)
        XCTAssertTrue(c.starts.contains { $0.name == "Station square" }); XCTAssertTrue(c.starts
            .contains { $0.name == "Platform 4" })
        let groups = c.goals(from: first.id)
        XCTAssertEqual(groups.first?.kind, .platforms)
        XCTAssertEqual(groups.first?.goals.map(\.title), ["1", "2", "3", "4"])
        XCTAssertFalse(groups.contains { $0.goals.contains { $0.id == first.id } }, "not where you start")
        XCTAssertFalse(groups.contains { $0.goals.isEmpty })
        for g in groups.flatMap(\.goals) { XCTAssertNotNil(
            StationRouter
                .route(model, from: first.endpoint, to: g.endpoint(from: first.at), prefs: .init(day: "2026-12-08")),
            g.title
        ) }
        var u = StationFollower.State()
        XCTAssertNil(StationChoices.you(u))
        u.visible = true; u.xy = XY(1, 2); u.levelProbs = [0: 0.4, -1: 0.6]
        XCTAssertEqual(StationChoices.you(u)?.endpoint, .position(XY(1, 2), level: -1))
    }

    // MARK: - The trains

    private func ride(_ role: StationTrain.Role, ref: String = "1", mode: StationTrain.Mode = .train) -> StationTrain {
        var t = StationTrain(
            id: "t\(role)",
            mode: mode,
            role: role,
            board: .init(uic: "0000001", ref: ref, name: "Test", key: "k"),
            alight: .init(uic: "0000001", ref: ref, name: "Brig", key: "k")
        )
        (t.line, t.number, t.headsign, t.category) = ("IC 8", "819", "Brig", "IC")
        t.departure = Double(Fx.at(7)); t.delayS = 120
        return t
    }
    private func coach(_ n: Int, _ sector: String, _ k: TrainCoach.Classes = .second) -> TrainCoach {
        TrainCoach(id: "\(n)", pos: n, number: n, sectors: [sector], classes: k, kind: .coach, length: 26)
    }

    func testTheCardOfATrain() {
        var r = StationRide(ride(.board))
        func say(_ k: Int = 2, wheelchair: Bool = false, shared: Bool = false) -> StationRideSay {
            StationRideSay(
                r,
                travelClass: k,
                wheelchair: wheelchair,
                shared: shared,
                details: false
            )
        }
        XCTAssertEqual(say().name, "IC 8 · 819"); XCTAssertEqual(say().place, "to Brig · platform 1 · 12:09")
        XCTAssertEqual(say().text, "Looking up the order of the coaches…"); XCTAssertNil(say().lead)
        var c = coach(5, "B"); c.wheelchair = true; c.goesTo = "Brig"
        r.shown = TrainShown(train: r.train, coaches: [coach(4, "A", .first), c], sectors: ["A", "B"])
        r.planned = true
        XCTAssertTrue(r.wantsNearestDoor)
        r.plan = CoachPlan(board: .init(idx: 1, door: nil, seconds: 130), alight: .init(idx: 1, door: nil, seconds: 20))
        r.target = [1]
        XCTAssertEqual(say().lead, "Get on coach 5 · sector B")
        XCTAssertEqual(
            say(wheelchair: true).text,
            "2nd class, with wheelchair spaces. The shortest walk: 2 min to its door here and under a minute from it at Brig. The train splits on the way: this coach goes to Brig."
        )
        XCTAssertEqual(say().source, "Coaches: Train Formation Service, opentransportdata.swiss")
        XCTAssertEqual(r.cars.map(\.sector), ["A", "B"]); XCTAssertEqual(
            r.cars.map(\.startsSector),
            [true, true]
        ); XCTAssertEqual(r.cars.map(\.mine), [false, true])
        XCTAssertEqual(
            r.spoken(r.cars[1]),
            "2nd class, coach 5, wheelchair spaces, goes to Brig, sector B, get on here"
        )
        var multi = coach(6, "B"); multi.sectors = ["B", "C"]
        XCTAssertEqual(
            StationRide.spoken(StationRide.Car(id: 0, coach: multi, sector: "B", mine: false), isBoarding: true),
            "2nd class, coach 6, sectors B and C"
        )
        r.plan = CoachPlan(missing: .travelClass); r.target = []
        XCTAssertEqual(say(1).lead, "No coach to suggest")
        XCTAssertEqual(say(1).text, "No open 1st class coach is listed for this train. The way leads to the platform.")
        r.plan = nil; r.shown = TrainShown(train: r.train, sectors: ["A", "D"], missing: .nokey)
        XCTAssertEqual(say().lead, "Stops in sectors A–D")
        XCTAssertEqual(say().text, "The order of its coaches isn’t available right now.")
        r.train.section = "Brig"
        XCTAssertEqual(say().lead,
                       "Board the section for Brig"); XCTAssertTrue(say().text.hasPrefix("Stops in sectors A–D. "))
    }

    func testTwoTrainsAtOneTrack() {
        let rides = StationRide.rides(of: Station3DRequest(
            stationID: "k",
            board: ride(.board),
            alight: ride(.alight, ref: "1A-C")
        ))
        XCTAssertEqual(rides.map(\.id), [.alight, .board]); XCTAssertEqual(rides.map(\.hidden), [true, false])
        XCTAssertEqual(
            StationRideSay(rides[0], travelClass: 2, wheelchair: false, shared: true, details: false).berth,
            "Same track as the one you take: not drawn now."
        )
        XCTAssertEqual(
            StationRide
                .rides(of: Station3DRequest(stationID: "k", board: ride(.board), alight: ride(.alight, ref: "3")))
                .map(\.hidden),
            [false, false]
        )
        var tram = StationRide(ride(.board, mode: .tram)); tram.train.line = "6"
        XCTAssertEqual(tram.title, "Tram 6"); XCTAssertTrue(tram.planned); XCTAssertFalse(tram.wantsNearestDoor)
        XCTAssertEqual(
            StationRideSay(tram, travelClass: 2, wheelchair: false, shared: false, details: false).text,
            "Stopping position unavailable."
        )
    }

    // MARK: - Floors

    /// Some layouts have floors between two others (85011, 85030, 85091).
    func testHalfFloorsAreFloors() throws {
        let levels = [-1, -0.5, 0, 0.5, 1].map { Station3D.Level(id: $0, z: $0 * 4.5, name: "") }
        XCTAssertEqual([-1, -0.5, 0.5, 0.4, 0.1, -3, 0.75].map { levels.floor(of: $0) }, [-1, -0.5, 0.5, 0.5, 0, -1, 1])
        // whole floors only: as before
        let whole = [levels[0], levels[2], levels[4]]
        XCTAssertEqual([-1, -0.5, 0.5, 0.4, 1.2].map { whole.floor(of: $0) }, [-1, -1, 1, 0, 1])
        var m = model
        m.levels = levels
        func step(_ kind: StationRouter.StepKind, _ from: Int, _ to: Int, _ level: Double,
                  _ toLevel: Double) -> StationRouter.Step
        {
            .init(
                kind: kind,
                from: from,
                to: to,
                level: level,
                toLevel: toLevel,
                dir: toLevel > level ? "up" : nil,
                len: 5,
                seconds: 5,
                text: ""
            )
        }
        let r = StationRouter.Route(
            points: [.init(0, 0, 0), .init(5, 0, 0), .init(9, 0, 0.5), .init(14, 0, 0.5)],
            nodes: [],
            length: 14,
            seconds: 15,
            steps: [
                step(.walk, 0, 1, 0, 0),
                step(.stairs, 1, 2, 0, 0.5),
                step(.walk, 2, 3, 0.5, 0.5),
                step(.arrive, 3, 3, 0.5, 0.5)
            ],
            dists: [0, 5, 9, 14],
            edges: [-1, -1, -1],
            fromDist: 0,
            toDist: 0
        )
        XCTAssertEqual(m.floors(of: nil).map(\.id), [1, 0.5, 0, -0.5, -1])
        XCTAssertEqual(m.floors(of: r).map(\.id), [0.5, 0])
        let solid = Station3D.Solid(key: "half", name: "", levels: levels)
        let plan = try StationPlan.build(m, solid, route: r, look: .init(dark: false)).plan
        XCTAssertEqual(plan.world.focus?.levels, [0, 0.5])
        // half a floor up is a change of floor (Zurich Airport and Arosa: 0.5 to 1, Felsberg: -0.5 to -1)
        let up = step(.stairs, 0, 1, 0.5, 1), down = step(.ramp, 0, 1, -0.5, -1)
        XCTAssertTrue(StationLabels.changesFloor(up, in: levels)); XCTAssertEqual(
            StationLabels.arrow(up, in: levels),
            "↑"
        )
        XCTAssertTrue(StationLabels.changesFloor(down, in: levels)); XCTAssertEqual(
            StationLabels.arrow(down, in: levels),
            "↓"
        )
        XCTAssertFalse(StationLabels.changesFloor(up, in: whole))
        var last = r
        last.steps[1] = up
        XCTAssertEqual(StationSay.changesOfFloor(last, in: levels).count, 1)
        XCTAssertEqual(StationSay.step(1, of: last, in: levels), "Step 2 of 4 · level 0.5 → 1 · 5 m")
    }

    // MARK: - Where you are

    func testThePositionInAStation() async {
        let s = IndoorSession(model, day: "2026-12-08"), here = model.toCoordinate(XY(0, -40)),
            far = model.toCoordinate(XY(
                900,
                0
            ))
        let none = await s.news(now: 1); XCTAssertNil(none, "nothing is known yet")
        await s.gps(latitude: here.latitude, longitude: here.longitude, accuracy: 6, course: 90, at: 2, now: 2)
        let first = await s.news(now: 2.1); XCTAssertNotNil(first)
        XCTAssertLessThan(hypot((first?.xy.x ?? 99), (first?.xy.y ?? 99) + 40), 15); XCTAssertEqual(first?.heading, 90)
        let again = await s.news(now: 2.2); XCTAssertNil(again, "nothing new")
        await s.gps(latitude: far.latitude, longitude: far.longitude, accuracy: 10, course: nil, at: 5, now: 5)
        let away = await s.away; XCTAssertTrue(away)
        let there = await s
            .news(now: 5.1); XCTAssertEqual(there?.xy.x ?? 0, 900, accuracy: 1); XCTAssertNil(there?.level)
        await s.gps(latitude: here.latitude, longitude: here.longitude, accuracy: 6, course: nil, at: 8, now: 8)
        await s.here(level: -1)
        let said = await s.news(now: 8.1); XCTAssertEqual(said?.level, -1)
        let a = await s.sign("Gleis 1", now: 9), b = await s.sign("Gleis 1", now: 12), c = await s.sign(
            "Gleis 1",
            now: 30
        )
        XCTAssertNotNil(a); XCTAssertNil(b, "the same sign a moment ago"); XCTAssertNotNil(c)
    }

    func testQueuedSignsNeedAFreshNearbyFix() async {
        let here = model.toCoordinate(XY(0, -34)), far = model.toCoordinate(XY(900, 0))
        for scenario in ["absent", "stale", "inaccurate", "left", "near"] {
            let s = IndoorSession(model, day: "2026-12-08")
            await s.enqueueSign("Gleis 1", at: 100, now: 101)
            let live = await s.live
            XCTAssertFalse(live)
            if scenario == "left" {
                await s.gps(
                    latitude: far.latitude,
                    longitude: far.longitude,
                    accuracy: 6,
                    course: nil,
                    at: 102,
                    now: 102
                )
            }
            if scenario != "absent" {
                await s.gps(
                    latitude: here.latitude, longitude: here.longitude, accuracy: scenario == "inaccurate" ? 60 : 6,
                    course: nil, at: scenario == "stale" ? 70 : 104, now: 104
                )
            }
            // Only a queued reading that counted can suppress the next direct read.
            let repeated = await s.sign("Gleis 1", now: 106) == nil
            XCTAssertEqual(repeated, scenario == "near", scenario)
            await s.close()
        }
    }

    /// A model without floors: the position is shown as it comes.
    func testAStationWithoutFloors() async {
        var m = model
        m.levels = []
        let s = IndoorSession(m, day: "2026-12-08"), here = m.toCoordinate(XY(0, -40))
        await s.start(of: try? way())
        await s.here(level: 0)
        await s.sign("Gleis 1", now: 1)
        await s.pressure(950, t: 1.5)
        await s.gps(latitude: here.latitude, longitude: here.longitude, accuracy: 6, course: nil, at: 2, now: 2)
        let fix = await s.news(now: 2.1)
        XCTAssertEqual(fix?.xy.y ?? 0, -40, accuracy: 1)
        XCTAssertNil(fix?.level)
    }

    func testADisturbedCompassSaysNothing() async {
        let s = IndoorSession(model, day: "2026-12-08"), here = model.toCoordinate(XY(0, -40))
        func heading(at t: Double) async -> Double? {
            await s.gps(latitude: here.latitude, longitude: here.longitude, accuracy: 6, course: 90, at: t, now: t)
            return await s.news(now: t)?.heading
        }
        await s.compass(200, accuracy: -1, now: 1)
        await s.compass(200, accuracy: 90, now: 1)
        let without = await heading(at: 1); XCTAssertEqual(without, 90, "the way you go, by GPS")
        await s.compass(200, accuracy: 12, now: 2)
        let with = await heading(at: 2); XCTAssertEqual(with, 200)
    }

    /// What a colour alone would not tell stands under the coach, and is spoken.
    func testTheWordsUnderACoach() {
        func car(_ change: (inout TrainCoach) -> Void) -> StationRide
            .Car
        {
            var c = coach(3, "A", .first); change(&c); return .init(
                id: 0,
                coach: c,
                sector: "A",
                mine: false
            )
        }
        XCTAssertEqual(car { _ in }.words, [])
        XCTAssertEqual(car { $0.closed = true }.words, ["Closed"])
        XCTAssertEqual(car { $0.declassed = true }.words, ["Open to all"])
        XCTAssertEqual(car { $0.closed = true; $0.declassed = true }.words, ["Closed"], "nobody gets on")
        let business = car { $0.business = true; $0.declassed = true }
        XCTAssertEqual(business.words, ["Business", "Open to all"])
        XCTAssertEqual(
            StationRide.spoken(business, isBoarding: true),
            "1st class, coach 3, Business, open to all classes today, sector A"
        )
        XCTAssertEqual(StationRide.Car(id: 0, coach: nil, sector: "A", mine: false).words, [])
    }

    /// The coaches of a train without its layout: sector A comes first, and each sector's letter once.
    func testARowOfCoachesStartsAtSectorA() {
        func coach(_ n: Int, _ sector: String) -> TrainCoach {
            TrainCoach(
                id: "\(n)",
                pos: n,
                number: n,
                sectors: sector.isEmpty ? [] : [sector],
                classes: .second,
                kind: .coach,
                length: 26.5
            )
        }
        let row = StationRide.row([coach(1, "C"), coach(2, "B"), coach(3, "B"), coach(4, "A")])
        XCTAssertEqual(row.map { $0.coach?.number }, [4, 3, 2, 1])
        XCTAssertEqual(row.map(\.startsSector), [true, true, false, true])
        XCTAssertEqual(StationRide.row([coach(1, ""), coach(2, "")]).map(\.startsSector), [false, false])
    }
}
