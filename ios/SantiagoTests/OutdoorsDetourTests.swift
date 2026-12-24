import CoreLocation
import XCTest
@testable import Santiago

/// `JourneyStore.detour`: the journeys start or end elsewhere while an add-on covers the rest of the trip.
@MainActor
final class OutdoorsDetourTests: XCTestCase {
    /// Answers every plan, and keeps what was asked.
    private nonisolated final class Engine: @unchecked Sendable {
        private let lock = NSLock()
        private var _asked: [Kante_V1_PlanRequest] = []
        var asked: [Kante_V1_PlanRequest] { lock.withLock { _asked } }
        var plan: (Kante_V1_PlanRequest) throws -> Kante_V1_PlanResponse = { _ in .init() }
        var now = Date(kante: Fx.noon)
        var engine: JourneyEngine {
            JourneyEngine(known: { .with { $0.features = ["via", "via_place"] } }, ready: { .with { $0.features = ["via", "via_place"] } },
                          plan: { r in self.lock.withLock { self._asked.append(r) }; return try self.plan(r) },
                          walk: { _ in throw KanteError(reason: .down) }, trip: { _ in throw KanteError(reason: .down) },
                          saveShare: { _ in throw KanteError(reason: .down) }, share: { _ in throw KanteError(reason: .down) })
        }
    }

    private let valley = SportPoint(8, 46), top = SportPoint(8, 46.0178), away = SportPoint(7.44, 46.95)
    private let suite = "outdoors-detour-tests"
    private var app: AppModel!, engine: Engine!, defaults: UserDefaults!, store: JourneyStore!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        app = AppModel(kante: KanteClient(baseURL: nil))
        let engine = Engine()
        self.engine = engine
        engine.plan = { _ in .with { $0.journeys = [Fx.direct("a", dep: 30), Fx.direct("b", dep: 60)] } }
        store = JourneyStore(app: app, shelter: .empty, engine: engine.engine, stations: StationWalks(load: { _ in throw KanteError(reason: .off) }), defaults: defaults, now: { engine.now }, online: { true }, fetch: { _ in nil })
        app.from = place("Top", top)
        app.to = place("Bern", away)
    }
    override func tearDown() async throws {
        store.clear()
        defaults.removePersistentDomain(forName: suite)
    }

    private func place(_ name: String, _ p: SportPoint) -> AppPlace { AppPlace(id: name, name: name, coordinate: p.coordinate, kind: .pin) }
    private var down: TripDetour { TripDetour(from: place("Valley", valley), leaving: Date(kante: Fx.noon + 1200), wayS: 1200) }
    private func take(_ d: TripDetour?) async { store.take(d); await store.settled() }

    func testTheJourneysStartInTheValley() async throws {
        store.plan()
        await store.settled()
        XCTAssertTrue(store.isOwnTrip)
        let before = store.answers, whole = try XCTUnwrap(store.selected)
        await take(down)
        XCTAssertEqual(store.answers, before + 1)
        XCTAssertEqual(engine.asked.last.map { Double($0.from.pos.latE7) / 1e7 } ?? 0, valley.lat, accuracy: 1e-6)
        XCTAssertEqual(engine.asked.last?.time, Fx.noon + 1200)
        XCTAssertEqual(store.plannedFrom?.name, "Valley")
        XCTAssertNil(store.query.date, "the trip keeps its own time")
        XCTAssertNotNil(store.timesOnDetour(whole))
        // planned again half an hour later: you leave later too
        engine.now += 1800
        await store.refresh()
        XCTAssertEqual(store.detour, down)
        XCTAssertEqual(engine.asked.last?.time, Fx.noon + 3000)
        // saved with the trip's own ends, and from before the way down
        let kept = try XCTUnwrap(store.draft).journey
        XCTAssertEqual(kept.from.title, "Top")
        XCTAssertEqual(kept.to.title, "Bern")
        XCTAssertEqual(kept.at, Int(whole.dep) - 1200)
        // the way is closed: the whole trip again
        await take(nil)
        XCTAssertEqual(engine.asked.last.map { Double($0.from.pos.latE7) / 1e7 } ?? 0, top.lat, accuracy: 1e-6)
        XCTAssertNil(store.timesOnDetour(whole))
    }

    func testTheViaStaysOnTheDetour() async {
        let thun = JourneyVia(place: JourneyEnd(title: "Thun", latitude: 46.75, longitude: 7.63), stayS: 600)
        let olten = JourneyVia(place: JourneyEnd(title: "Olten", latitude: 47.35, longitude: 7.91), stayS: 0)
        store.vias = [thun, olten]
        await take(down)
        XCTAssertEqual(engine.asked.last?.via.map(\.stayS), [600, 0])
        // one less, or another stay there: still the same way down
        store.vias = [JourneyVia(place: thun.place, stayS: 1200)]
        store.plan()
        await store.settled()
        XCTAssertEqual(store.detour, down)
        XCTAssertEqual(engine.asked.last?.via.map(\.stayS), [1200])
        // one more is another trip
        store.vias = [thun, olten]
        store.plan()
        await store.settled()
        XCTAssertEqual(store.detour, down, "both were there")
        store.vias.append(JourneyVia(place: JourneyEnd(title: "Biel", latitude: 47.13, longitude: 7.24), stayS: 0))
        store.plan()
        await store.settled()
        XCTAssertNil(store.detour)
    }

    func testADetourIsOverWithItsTrip() async {
        await take(down)
        app.to = place("Zürich", SportPoint(8.54, 47.38))
        store.plan()
        XCTAssertNil(store.detour)
        await store.settled()
        app.to = nil
        await take(down)
        XCTAssertNil(store.detour, "no trip")
    }

    func testADetourWithoutARouteGivesTheWholeTripBack() async {
        let valley = valley
        engine.plan = { r in
            if abs(Double(r.from.pos.latE7) / 1e7 - valley.lat) < 1e-6 { throw KanteError(reason: .refused, code: 5) }
            return .with { $0.journeys = [Fx.direct("whole", dep: 30)] }
        }
        store.take(down)
        for _ in 0..<200 where store.phase != .loaded { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(store.detour)
        XCTAssertEqual(store.journeys.map(\.id), ["whole"])
        // nor does one that cannot be asked for stay
        engine.plan = { _ in throw KanteError(reason: .down) }
        store.take(down)
        for _ in 0..<200 { if case .failed = store.phase { break }; try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(store.detour)
    }

    /// "Replan" while the journey on show is followed.
    private func replan(from here: CLLocationCoordinate2D) throws {
        let j = try XCTUnwrap(store.selected), trip = try XCTUnwrap(store.followed(j.id)), t = try XCTUnwrap(store.timelines[j.id])
        store.replan(trip.ahead(on: t, place: StepPlace(i: 1, kmIn: 0), here: here, been: 0, now: engine.now.timeIntervalSince1970), isFromHere: true)
    }

    /// Replanned on the way: the slope is behind them. Without an answer all stays, the detour too.
    func testReplanning() async throws {
        await take(down)
        // (the phone knows where it is: another start for the new way)
        app.location.locationManager(CLLocationManager(), didUpdateLocations: [CLLocation(latitude: 46.3, longitude: 7.8)])
        for _ in 0..<200 where app.location.location == nil { await Task.yield() }
        XCTAssertNotNil(app.location.location)
        engine.plan = { _ in throw KanteError(reason: .down) }
        try replan(from: SportPoint(7.8, 46.3).coordinate)
        XCTAssertEqual(store.detour, down)
        await store.settled()
        XCTAssertEqual(store.phase, .loaded)
        XCTAssertEqual(store.detour, down)
        XCTAssertEqual(app.from?.name, "Top")
        XCTAssertNotNil(store.timesOnDetour(try XCTUnwrap(store.selected)))
        engine.plan = { _ in throw KanteError(reason: .down) }
        await store.refresh()
        XCTAssertEqual(store.detour, down)
        // an answer from here: the way down to the valley is behind them
        engine.plan = { _ in .with { $0.journeys = [Fx.direct("c", dep: 90)] } }
        // (the simulator may report a position of its own meanwhile)
        let here = try XCTUnwrap(app.location.location).coordinate
        try replan(from: here)
        await store.settled()
        XCTAssertNil(store.detour)
        XCTAssertNil(app.from)
        XCTAssertEqual(engine.asked.last.map { Double($0.from.pos.latE7) / 1e7 } ?? 0, here.latitude, accuracy: 1e-6)
    }

    func testASavedJourneyTakesNoDetour() async throws {
        await take(down)
        store.toggleSaved()
        let saved = try XCTUnwrap(store.saved.list(now: engine.now).first)
        // (the same trip, asked for by its rides: from its own start)
        store.open(saved: saved)
        XCTAssertNil(store.detour)
        XCTAssertFalse(store.isOwnTrip)
        await store.settled()
        XCTAssertEqual(engine.asked.last.map { Double($0.from.pos.latE7) / 1e7 } ?? 0, top.lat, accuracy: 1e-6)
    }
}
