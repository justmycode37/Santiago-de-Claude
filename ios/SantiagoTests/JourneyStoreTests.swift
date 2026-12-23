import CoreLocation
import XCTest
@testable import Santiago

/// The planner's state from end to end, with an engine that answers from the test (src/app/pill.ts, journey-nav.ts,
/// tools/test_via_plan.mts, tools/test_app_journey.mts).
@MainActor
final class JourneyStoreTests: XCTestCase {
    /// What the engine answers, and what it was asked.
    private nonisolated final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var _plans: [Kante_V1_PlanRequest] = []
        private var _walks = 0
        var plans: [Kante_V1_PlanRequest] { lock.withLock { _plans } }
        var walks: Int { lock.withLock { _walks } }
        var meta: Kante_V1_Meta? = .with { $0.features = ["via", "via_place"]; $0.validFrom = "2026-12-01"; $0.validTo = "2026-12-12" }
        var plan: (Kante_V1_PlanRequest) throws -> Kante_V1_PlanResponse = { _ in .init() }
        var trip: (Kante_V1_TripRequest) throws -> Kante_V1_Trip = { _ in throw KanteError(reason: .down) }
        var share: () throws -> Kante_V1_SharedJourney = { throw KanteError(reason: .down) }
        var now = Date(kante: Fx.noon)
        var engine: JourneyEngine {
            JourneyEngine(known: { self.meta }, ready: { self.meta },
                          plan: { r in self.lock.withLock { self._plans.append(r) }; return try self.plan(r) },
                          walk: { _ in self.lock.withLock { self._walks += 1 }; return .with { $0.durationS = 240; $0.distanceM = 300 } },
                          trip: { try self.trip($0) }, saveShare: { _ in .with { $0.id = "Ab3dE6fG9h" } }, share: { _ in try self.share() })
        }
    }

    private var app: AppModel!, engine: Answers!, defaults: UserDefaults!, store: JourneyStore!
    private let suite = "journey-store-tests"
    private let bern = AppPlace(id: "b", name: "Home", coordinate: .init(latitude: 46.94, longitude: 7.43), kind: .address)
    private let zurich = AppPlace(id: "z", name: "Work", coordinate: .init(latitude: 47.38, longitude: 8.55), kind: .address)

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        app = AppModel(kante: KanteClient(baseURL: nil))
        engine = Answers()
        let engine = engine!
        store = JourneyStore(app: app, shelter: .empty, engine: engine.engine, defaults: defaults, now: { engine.now }, fetch: { _ in nil })
        app.from = bern
        app.to = zurich
    }
    override func tearDown() async throws {
        store.clear()
        defaults.removePersistentDomain(forName: suite)
    }

    private func answer(_ js: Kante_V1_Journey...) { engine.plan = { _ in .with { $0.journeys = js } } }
    private func plan() async { store.plan(); await store.settled() }

    func testAPlanHasItsJourneysAsSteps() async {
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        await plan()
        XCTAssertEqual(store.phase, .loaded)
        XCTAssertEqual(store.journeys.map(\.id), ["a", "b"])
        XCTAssertEqual(store.selected?.id, "a")
        XCTAssertEqual(store.timeline?.steps.last?.kind, .arrive)
        store.planIfNeeded()
        await store.settled()
        XCTAssertEqual(engine.plans.count, 1, "the same trip is not planned twice")
        // the same train, late: the old id leads to it
        store.select(id: "b")
        var late = Fx.direct("b", dep: 40, late: 4)
        late.id = "b2"
        answer(Fx.direct("a", dep: 10), late)
        await store.refresh()
        XCTAssertEqual(store.selected?.id, "b2")
        XCTAssertEqual(store.journey(id: "b")?.id, "b2")
    }

    func testAnswersThatHaveNoJourney() async {
        engine.plan = { _ in throw KanteError(reason: .refused, code: 5) }
        await plan()
        XCTAssertEqual(store.phase, .noRoute)
        store.query.date = Date(kante: Fx.noon + 10 * 86400)
        await plan()
        XCTAssertEqual(store.phase, .failed("The timetable for Fri 18 Dec isn't available yet — it covers trips until Sat 12 Dec."))
        store.query.date = nil
        app.from = AppPlace(name: "Next door", coordinate: zurich.coordinate, kind: .pin)
        await plan()
        XCTAssertEqual(store.phase, .failed("Start and destination can't be the same"))
    }

    // MARK: The via

    func testAViaTheEngineDoesNotTakeOrThatIsTooClose() async {
        store.via = JourneyVia(place: JourneyEnd(title: "Pin", latitude: 47, longitude: 7.5), stayS: 600)
        engine.meta?.features = ["via"]
        answer(Fx.direct("a", dep: 10))
        await plan()
        XCTAssertEqual(store.notice?.text, "Via stops aren't available right now")
        XCTAssertEqual(engine.plans.last?.via.count, 0)
        engine.meta?.features = ["via", "via_place"]
        let js = [Fx.direct("a", dep: 10)]
        engine.plan = { r in
            if !r.via.isEmpty { throw KanteError(reason: .refused, code: 3, message: "a via station or place is an end of the journey") }
            return .with { $0.journeys = js }
        }
        await plan()
        XCTAssertEqual(store.notice?.text, "Pin is too close to the start or destination to route through it. Planned without it this time.")
        XCTAssertNil(store.timeline?.via)
    }

    // MARK: Links and saved journeys

    private func link(_ j: Kante_V1_Journey) -> SharedJourney {
        SharedJourney(from: JourneyEnd(bern), to: JourneyEnd(zurich), arriveBy: false, at: Int(Fx.at(0)), rides: Journey(j).ridesKey)
    }

    func testALinkOpensItsJourneyUntilAnotherTripIsChosen() async throws {
        let b = Fx.direct("b", dep: 40), s = link(b)
        answer(Fx.direct("a", dep: 10), b)
        engine.share = { s.record }
        let opened = await store.open(link: URL(string: "https://kante.omniroute.app/s/Ab3dE6fG9h")!)
        await store.settled()
        XCTAssertTrue(opened)
        XCTAssertEqual(store.selected?.id, "b")
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("b")])
        XCTAssertEqual(store.shared?.rides, s.rides)
        store.planIfNeeded()
        XCTAssertEqual(store.phase, .loaded)
        app.to = AppPlace(id: "o", name: "Olten", coordinate: .init(latitude: 47.35, longitude: 7.9), kind: .pin)
        await plan()
        XCTAssertNil(store.shared)
        // the link that holds the journey itself, for a train no longer offered
        let long = await store.open(link: try XCTUnwrap(link(Fx.direct("gone", dep: 20)).link()))
        await store.settled()
        XCTAssertTrue(long)
        XCTAssertTrue(store.isSharedMissing)
        XCTAssertEqual(app.path, [.journeys])
        let none = await store.open(link: URL(string: "https://example.org/")!)
        XCTAssertFalse(none)
    }

    func testALinkThatCannotBeRead() async {
        for (error, text) in [(KanteError(reason: .refused), SharedJourney.Message.notKept), (KanteError(reason: .down), SharedJourney.Message.offline), (KanteError(reason: .off), SharedJourney.Message.off)] {
            engine.share = { throw error }
            await store.open(link: URL(string: "https://kante.omniroute.app/s/Ab3dE6fG9h")!)
            XCTAssertEqual(store.notice?.text, text)
            XCTAssertEqual(store.phase, .idle)
        }
        await store.open(link: URL(string: "https://justmycode37.github.io/Santiago-de-Claude/#r=nonsense")!)
        XCTAssertEqual(store.notice?.text, SharedJourney.Message.unreadable)
    }

    func testAJourneyIsSavedAndFoundAgain() async throws {
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        await plan()
        store.select(id: "b")
        store.toggleSaved()
        XCTAssertTrue(store.isSaved)
        XCTAssertEqual(store.notice?.text, SavedJourneyLog.Message.saved)
        let e = try XCTUnwrap(SavedJourneyStore(defaults: defaults).list(now: engine.now).first)
        XCTAssertEqual(e.title, "Home → Work")
        store.clear()
        store.open(saved: e)
        await store.settled()
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("b")])
        XCTAssertNil(store.shared, "it is the traveller's own")
        answer(Fx.direct("a", dep: 10))
        store.clear()
        store.open(saved: e)
        await store.settled()
        XCTAssertEqual(store.notice?.text, SharedJourney.Message.gone)
        XCTAssertEqual(app.path, [.journeys])
        store.saved.remove(e.id, now: engine.now)
        XCTAssertTrue(SavedJourneyStore(defaults: defaults).list(now: engine.now).isEmpty)
    }

    // MARK: Joining

    func testJoiningWaitsForAStartAndLeadsBack() async {
        answer(Fx.direct("a", dep: 40))
        await plan()
        XCTAssertTrue(store.canJoin)
        store.joinTrip()
        XCTAssertEqual(store.join?.needsStart, true)
        XCTAssertEqual(store.phase, .idle)
        app.from = AppPlace(id: "t", name: "Thun", coordinate: .init(latitude: 46.75, longitude: 7.63), kind: .pin)
        await plan()
        XCTAssertEqual(store.phase, .loaded)
        XCTAssertEqual(store.join?.needsStart, false)
        XCTAssertEqual(store.notice?.text, SharedJourney.Message.noMeeting, "no trip is known: only the way alone")
        XCTAssertEqual(engine.plans.last?.arriveBy, true)
        XCTAssertFalse(store.canJoin)
        store.leaveJoin()
        await store.settled()
        XCTAssertNil(store.join)
        XCTAssertEqual(app.from?.name, "Home")
        XCTAssertEqual(store.selected?.id, "a")
    }

    // MARK: Live times

    func testLiveTimesComeOntoTheJourneyOnShow() async {
        let a = Fx.direct("a", dep: 10)
        answer(a)
        await plan()
        let ride = a.legs[1].ride
        engine.trip = { r in
            .with {
                $0.tripID = r.id; $0.serviceDate = r.date
                $0.liveInfo.state = .observed
                var (from, to) = (ride.from, ride.to)
                (from.dep, from.live, from.quay.label, from.quay.id) = (Fx.at(15), true, "9", "ch:1:sloid:7000:0:9")
                from.quay.pos.latE7 += 5000
                (to.arr, to.live) = (Fx.at(71), true)
                $0.calls = [from, to]
            }
        }
        await store.poll()
        XCTAssertEqual(store.timeline?.rides.first?.from.expectedDep, Fx.at(15))
        XCTAssertEqual(store.timeline.map { UInt32($0.end) }, Fx.at(71))
        XCTAssertEqual(engine.walks, 1, "the walk to the platform that moved")
        await store.poll()
        XCTAssertEqual(engine.walks, 1, "once")
        XCTAssertNil(store.stale(offline: false))
        engine.now += 80
        XCTAssertEqual(store.stale(offline: false), "Live times unavailable")
    }

    func testAListWhoseDeparturesHaveLeftIsPlannedAgain() async {
        answer(Fx.direct("a", dep: 10))
        await plan()
        await store.returned()
        XCTAssertEqual(engine.plans.count, 1)
        engine.now = Date(kante: Fx.at(11))
        await store.returned()
        await store.settled()
        XCTAssertEqual(engine.plans.count, 2)
        store.query = JourneyTimeQuery(arriveBy: false, date: Date(kante: Fx.at(5)))
        await plan()
        await store.returned()
        XCTAssertEqual(engine.plans.count, 3, "a time was picked")
    }

    func testTheCopyHelpsWhereTheEngineCannotBeReached() async {
        answer(Fx.direct("a", dep: 10))
        await plan()
        store.keepCopy()
        engine.plan = { _ in throw KanteError(reason: .down) }
        store.clear()
        await plan()
        XCTAssertEqual(store.copy?.rides.first?.line, "IC 8")
        answer(Fx.direct("a", dep: 10))
        await plan()
        XCTAssertNil(store.copy)
    }

    func testAShareIsForAll() async {
        answer(Fx.direct("a", dep: 10))
        await plan()
        let link = await store.share(store.selected!)
        XCTAssertEqual(link?.url.absoluteString, "https://kante.omniroute.app/s/Ab3dE6fG9h")
        XCTAssertEqual(link?.text.hasPrefix("Home to Work: 12:07 – 13:06 · IC 8"), true, link?.text ?? "")
    }
}
