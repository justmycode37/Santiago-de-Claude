// LOGIC_TEST
import XCTest
import simd
@testable import Santiago

/// The 3D scene while a station is being built again: what is tapped meanwhile counts, and nothing asked for is lost.
final class StationSceneTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private typealias XY = Station3D.XY
    /// Holds the builds back until it is opened.
    nonisolated private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var isShut = false, held: [CheckedContinuation<Void, Never>] = []
        var waiting: Int { lock.withLock { held.count } }
        func shut() {
            lock.withLock { isShut = true }
        }
        func open() {
            let all = lock.withLock { isShut = false; defer { held = [] }; return held }
            for c in all { c.resume() }
        }
        func pass() async {
            await withCheckedContinuation { c in
                let through = lock.withLock { if isShut { held.append(c) }; return !isShut }
                if through { c.resume() }
            }
        }
    }
    /// Which builds there were, and whether on the main thread.
    nonisolated private final class Made: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Bool] = []
        var onMain: [Bool] { lock.withLock { all } }
        func add() {
            lock.withLock { all.append(Thread.isMainThread) }
        }
    }
    private let gate = Gate()
    private let model = try! StationScriptPayload.decode(Station3D.Model.self, from: Data(Station3DFixture.script.utf8))
    private var solid: Station3D.Solid {
        var s = Station3D.Solid(key: model.key, name: model.name, levels: model.levels)
        s.slabs = model.levels.map { .init(
            level: $0.id,
            z: $0.z,
            rings: [[XY(-60, -50), XY(60, -50), XY(60, 24), XY(-60, 24)]]
        ) }
        return s
    }
    private func way(to ref: String) throws -> StationRouter.Route {
        try XCTUnwrap(StationRouter.route(
            model,
            from: .entrance("Station square"),
            to: .stop(.init(uic: "0000001", ref: ref)),
            prefs: .init(day: "2026-12-08")
        ))
    }
    /// The way to platform 1, and one with fewer steps.
    private func ways() throws -> (long: StationRouter.Route, short: StationRouter.Route) {
        let long = try way(to: "1")
        var short = long
        // (as the way to the door of a coach leaves out the last walk)
        let last = short.steps[short.steps.count - 3]
        short.points = Array(long.points[...last.to]); short.dists = Array(long.dists[...last.to]); short
            .edges = Array(long.edges.prefix(last.to))
        short.steps.removeLast(2)
        XCTAssertGreaterThan(long.steps.count, short.steps.count); XCTAssertGreaterThan(short.steps.count, 1)
        return (long, short)
    }
    private func scene(_ r: StationRouter.Route?) async -> StationSceneController {
        let c = StationSceneController(model: model, solid: solid, look: StationLook(dark: false)), gate = gate
        c.builder = { m, s, w, l in await gate.pass(); return try await StationSceneController.build(m, s, w, l) }
        c.viewport = .init(width: 390, height: 844, top: 120, bottom: 200, right: 64)
        await c.setRoute(r)
        c.tick(c.now)
        return c
    }
    /// Starts something that builds, and gives it back once its build waits.
    private func start(_ builds: Int = 1, _ f: @escaping () async -> Void) async -> Task<Void, Never> {
        gate.shut()
        let t = Task { await f() }
        while gate.waiting < builds { await Task.yield() }
        return t
    }
    /// Lets the time pass until nothing moves.
    private func runOut(_ c: StationSceneController) {
        var t = c.now
        for _ in 0 ..< 4000 where c.playing { t += 0.09; c.tick(t); if let i = c.step { XCTAssertLessThan(
            i,
            c.route?.steps.count ?? 0
        ) } }
        XCTAssertFalse(c.playing)
    }

    /// Opening a station lays it out once, and not on the main actor.
    func testAStationIsLaidOutOnce() async throws {
        let c = StationSceneController(model: model, solid: solid, look: StationLook(dark: false)),
            way = try way(to: "1")
        XCTAssertTrue(c.plan.solid.slabs.isEmpty, "nothing yet")
        XCTAssertEqual(c.plan.levels.map(\.id), model.levels.map(\.id).sorted())
        let made = Made()
        c.builder = { m, s, w, l in
            made.add()
            return try await StationSceneController.build(m, s, w, l)
        }
        await c.setRoute(way)
        XCTAssertEqual(made.onMain, [false])
        XCTAssertEqual(c.plan.solid.slabs.count, solid.slabs.count)
        XCTAssertEqual(c.route?.steps, way.steps)
        await c.setLook(StationLook(dark: false))
        XCTAssertEqual(made.onMain.count, 1, "the same light: nothing is built again")
    }

    func testPlayTappedWhileAShorterWayIsBuilt() async throws {
        let (long, short) = try ways(), c = await scene(long)
        let build = await start { await c.setRoute(short, fly: false) }
        c.go(to: long.steps.count - 2)
        c.startPlaying()
        c.tick(c.now + 0.05)
        XCTAssertTrue(c.playing); XCTAssertEqual(c.step, long.steps.count - 2)
        gate.open()
        await build.value
        XCTAssertEqual(c.route?.steps, short.steps)
        XCTAssertTrue(c.playing, "it goes on, on the new way")
        runOut(c)
        XCTAssertEqual(c.step, short.steps.count - 1)
    }

    func testTheSameStepByStep() async throws {
        let (long, short) = try ways(), c = await scene(long)
        c.still = true
        let build = await start { await c.setRoute(short, fly: false) }
        c.go(to: long.steps.count - 2)
        c.startPlaying()
        gate.open()
        await build.value
        XCTAssertTrue(c.isPlaying); XCTAssertLessThan(try XCTUnwrap(c.step), short.steps.count)
        c.halt()
    }

    func testATapDoesNotLoseTheNewWay() async throws {
        let (long, short) = try ways()
        let taps: [(String, (StationSceneController) async -> Void)] = [
            ("the whole station", { await $0.setShowsAll(true) }), (
                "dark",
                { await $0.setLook(StationLook(dark: true)) }
            ), ("eye height", { await $0.setFirstPerson(true) }),
        ]
        for (name, tap) in taps {
            let c = await scene(long)
            var shown: [Int] = []
            c.onRoute = { shown.append($0?.steps.count ?? 0) }
            let a = await start { await c.setRoute(short, fly: false) }, b = await start(2) { await tap(c) }
            gate.open()
            await a.value; await b.value
            XCTAssertEqual(c.route?.steps, short.steps, name)
            XCTAssertEqual(shown, [short.steps.count], "\(name): told once, when it is shown")
            XCTAssertEqual(c.wish.showsAll, name == "the whole station"); XCTAssertEqual(
                c.look.dark,
                name == "dark"
            ); XCTAssertEqual(c.firstPerson, name == "eye height")
        }
    }

    func testLeavingEyeHeightDoesNotLoseTheNewWay() async throws {
        let (long, short) = try ways(), floor = model.levels[0].id
        for leave: (StationSceneController) -> Void in [
            { $0.showWhole() },
            { $0.showFloor(floor) },
            { $0.setFollowing(true) }
        ] {
            let c = await scene(long)
            await c.setFirstPerson(true)
            XCTAssertTrue(c.firstPerson)
            let a = await start { await c.reaim(short) }
            leave(c)
            let b = await start(2) {}
            gate.open()
            await a.value; await b.value
            while c.firstPerson { await Task.yield() }
            XCTAssertEqual(c.route?.steps, short.steps)
        }
    }

    func testANewWayDoesNotLoseTheWalkAtEyeHeight() async throws {
        let (long, short) = try ways(), c = await scene(long)
        let a = await start { await c.setFirstPerson(true, playing: true) }, b = await start(2) { await c.setRoute(
            short,
            fly: false
        ) }
        XCTAssertFalse(c.isPlaying, "not before it is there")
        gate.open()
        await a.value; await b.value
        XCTAssertTrue(c.firstPerson); XCTAssertTrue(c.playing); XCTAssertEqual(c.route?.steps, short.steps)
        runOut(c)
        // tapped twice: it stays above
        let up = await scene(long), on = await start { await up.setFirstPerson(true, playing: true) },
            off = await start(2) { await up.setFirstPerson(false) }
        gate.open()
        await on.value; await off.value
        XCTAssertFalse(up.firstPerson); XCTAssertFalse(up.isPlaying)
    }

    func testAStepOrAFloorChosenMeanwhileStays() async throws {
        let (long, short) = try ways(), c = await scene(long), floor = model.levels[0].id
        var build = await start { await c.setRoute(short) }
        c.go(to: 1)
        gate.open()
        await build.value
        XCTAssertEqual(c.step, 1); XCTAssertEqual(c.mode, .step); XCTAssertEqual(c.route?.steps, short.steps)
        build = await start { await c.setRoute(long) }
        c.showFloor(floor)
        gate.open()
        await build.value
        XCTAssertEqual(c.mode, .floor(floor)); XCTAssertNil(c.step)
        // nothing chosen: the whole way
        await c.setRoute(short)
        XCTAssertEqual(c.mode, .whole); XCTAssertNil(c.step)
    }

    func testTheCameraStaysWhereItWasMoved() async throws {
        let (long, short) = try ways(), c = await scene(long)
        c.touched()
        c.pan(from: CGPoint(x: 100, y: 300), to: CGPoint(x: 160, y: 380))
        let at = c.camera
        await c.setRoute(short, fly: false)
        c.tick(c.now + 5)
        XCTAssertLessThan(distance(c.camera.eye, at.eye), 0.01); XCTAssertTrue(c.moved)
        await c.setRoute(long)
        c.tick(c.now + 5)
        XCTAssertGreaterThan(distance(c.camera.eye, at.eye), 1, "a way you picked is shown")
    }
}
