import CoreLocation
import SwiftUI
import XCTest
@testable import Santiago

/// The planner's state from end to end, with an engine that answers from the test (apps/web/src/app/pill.ts, journey-nav.ts,
/// apps/web/tests/test_via_plan.mts, apps/web/tests/test_app_journey.mts).
@MainActor
final class JourneyStoreTests: XCTestCase {
    /// What the engine answers, and what it was asked.
    private nonisolated final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var _plans: [Kante_V1_PlanRequest] = []
        private var _walks = 0
        private var _trips: [String] = []
        private var _reversed = 0
        var plans: [Kante_V1_PlanRequest] { lock.withLock { _plans } }
        /// How many places of links were asked for.
        var reversed: Int { lock.withLock { _reversed } }
        var walks: Int { lock.withLock { _walks } }
        var trips: [String] { lock.withLock { _trips } }
        var meta: Kante_V1_Meta? = .with {
            $0.validFrom = "2026-12-01"; $0.validTo = "2026-12-12"
        }
        var plan: (Kante_V1_PlanRequest) throws -> Kante_V1_PlanResponse = { _ in .init() }
        var trip: (Kante_V1_TripRequest) throws -> Kante_V1_Trip = { _ in throw KanteError(reason: .down) }
        var place: () throws -> String = { "Kramgasse 12" }
        var now = Date(kante: Fx.noon)
        var walkGeometry = ""
        /// An answer to a walk waits for this where it is set, and the walk is one of these.
        var walkGate: Gate?
        var isHeld: @Sendable (Kante_V1_WalkRequest) -> Bool = { _ in true }
        /// An answer to a plan waits for this where it is set.
        var gate: Gate?
        var isOnline = true
        var fetched = 0
        var engine: JourneyEngine {
            JourneyEngine(known: { self.meta }, ready: { self.meta },
                          plan: { r in
                              self.lock.withLock { self._plans.append(r) }
                              let answer = Result { Fx.chosen(try self.plan(r), for: r) }
                              await self.gate?.wait()
                              return try answer.get()
                          },
                          walk: { r in
                              self.lock.withLock { self._walks += 1 }; if self
                                  .isHeld(r) { await self.walkGate?.wait() }; return .with {
                                  $0.durationS = 240; $0.distanceM = 300; $0.geometry = self.walkGeometry
                              }
                          },
                          trip: { r in self.lock.withLock { self._trips.append(r.id) }; return try self.trip(r) },
                          reverse: { r in
                              self.lock.withLock { self._reversed += 1 }
                              await self.gate?.wait()
                              let name = try self.place()
                              return .with { $0.name = name; $0.pos = r.pos }
                          })
        }
    }
    /// Holds answers back until it is opened.
    private actor Gate {
        private var isOpen = false, waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        }
        func open() {
            isOpen = true; waiting.forEach { $0.resume() }; waiting = []
        }
    }

    private var app: AppModel! { didSet { apps.append(app) } }
    /// All of a test's: what a store still has under way needs its app, which outside of tests goes on as long as the process.
    private var apps: [AppModel] = []
    private var engine: Answers!, defaults: UserDefaults!, store: JourneyStore!
    private let suite = "journey-store-tests"
    private let bern = AppPlace(
        id: "b",
        name: "Home",
        coordinate: .init(latitude: 46.94, longitude: 7.43),
        kind: .address
    )
    private let zurich = AppPlace(
        id: "z",
        name: "Work",
        coordinate: .init(latitude: 47.38, longitude: 8.55),
        kind: .address
    )

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        app = AppModel(kante: KanteClient(baseURL: nil))
        engine = Answers()
        store = newStore()
        app.from = bern
        app.to = zurich
    }
    override func tearDown() async throws {
        store.clear()
        defaults.removePersistentDomain(forName: suite)
    }

    /// No station has a model, unless a test gives one.
    private func newStore(stations: @escaping @Sendable (String) async throws -> Station3D.Model = { _ in
        throw KanteError(reason: .off)
    }) -> JourneyStore {
        let engine = engine!
        return JourneyStore(
            app: app,
            engine: engine.engine,
            stations: StationWalks(load: stations),
            defaults: defaults,
            now: { engine.now },
            online: { engine.isOnline },
            fetch: { _ in engine.fetched += 1; return nil }
        )
    }
    private func paged(_ j: Kante_V1_Journey) -> Kante_V1_PlanResponse {
        .with { $0.journeys = [j]; $0.later = "p" }
    }
    /// Lets what waits for the main actor run.
    private func turns() async {
        for _ in 0 ..< 50 { await Task.yield() }; try? await Task.sleep(for: .milliseconds(20))
    }

    private func answer(_ js: Kante_V1_Journey...) {
        engine.plan = { _ in .with { $0.journeys = js } }
    }
    private func plan() async {
        store.plan(); await store.settled()
    }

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

    /// On foot to platform 1 of a station with a model, and on by train.
    private var fromBern: Kante_V1_Journey {
        let bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)
        return Fx.journey("a", [
            Fx.walk(.access, dep: Fx.at(0), arr: Fx.at(9), from: .init(latitude: 46.9461, longitude: 7.4391), to: bern),
            Fx.ride(
                "ic",
                line: Fx.ic,
                headsign: "Zürich HB",
                from: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "1", dep: Fx.at(10), pos: bern),
                to: Fx.call(5, "Nowhere", id: "st:Parentch:1:sloid:99999", arr: Fx.at(60))
            ),
        ])
    }
    /// The train goes from another platform, which the timetable has at the very same spot.
    private func trainLeaves(from label: String, waits: Bool = true) async throws {
        let ride = try XCTUnwrap(store.timeline?.rides.first), call = ride.from
        engine.trip = { r in
            .with {
                ($0.tripID, $0.serviceDate, $0.liveInfo.state) = (r.id, r.date, .observed)
                var from = call
                (from.live, from.quay.label, from.quay.id) = (true, label, "ch:1:sloid:7000:0:\(label)")
                $0.calls = [from, ride.to]
            }
        }
        engine.now += 80
        await store.poll()
        if waits { await store.walked() }
    }

    /// The model of the station has to be fetched and does not come: the engine's walk to the new platform takes over, on the map too, until it does.
    func testTheEnginesWalkTakesOverWhileAStationLoads() async throws {
        let gate = Gate()
        store = newStore { key in await gate.wait(); return try StationWayTests.madeUp(key) }
        store.stationS = 0.05
        answer(fromBern)
        await plan()
        engine.walkGeometry = Polyline.encode([
            .init(latitude: 46.9461, longitude: 7.4391),
            .init(latitude: 46.9470, longitude: 7.4380),
            .init(latitude: 46.9488, longitude: 7.4391)
        ])
        try await trainLeaves(from: "3")
        XCTAssertEqual(store.timeline?.steps[0].isStations, false)
        XCTAssertEqual(store.timeline?.steps[0].walkS, 240, "the engine's")
        let walk = try XCTUnwrap(store.journey(id: "a")?.parts[0].walk)
        XCTAssertEqual([walk.durationS, Int32(walk.arr - walk.dep)], [240, 240], "the map's journey has it too")
        XCTAssertEqual(walk.arr, Fx.at(9), "there when it had to be")
        XCTAssertEqual(walk.geometry, engine.walkGeometry)

        await gate.open()
        for _ in 0 ..< 100
            where store.timeline?.steps[0].isStations != true { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(store.timeline?.steps[0].isStations, true, "it has come")
        XCTAssertEqual(
            store.timeline?.steps[0].walkS.map { Int32($0) },
            store.journey(id: "a")?.parts[0].walk?.durationS
        )
    }

    /// The engine is asked in the meantime, and the station's own way comes before its answer: that one stays.
    func testAStationsWayIsNotLostToALaterStreetWalk() async throws {
        let station = Gate(), street = Gate()
        store = newStore { key in await station.wait(); return try StationWayTests.madeUp(key) }
        store.stationS = 0.05
        engine.walkGate = street
        engine
            .isHeld = {
                !$0.to.quay.isEmpty
            } // (the whole walk to the platform; the one to the station's edge is answered)
        engine.walkGeometry = Polyline.encode([
            .init(latitude: 46.9461, longitude: 7.4391),
            .init(latitude: 46.9470, longitude: 7.4380),
            .init(latitude: 46.9488, longitude: 7.4391)
        ])
        answer(fromBern)
        await plan()
        try await trainLeaves(from: "3", waits: false)
        for _ in 0 ..< 100 where engine.walks < 1 { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(engine.walks, 1, "the engine is being asked")
        XCTAssertEqual(store.timeline?.steps[0].isStations, false)

        await station.open()
        for _ in 0 ..< 100
            where store.timeline?.steps[0].isStations != true { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(store.timeline?.steps[0].isStations, true)
        let seconds = try XCTUnwrap(store.timeline?.steps[0].walkS)
        await street.open()
        await store.walked()
        XCTAssertEqual(store.timeline?.steps[0].isStations, true, "the later answer does not take its place")
        XCTAssertEqual(store.timeline?.steps[0].walkS, seconds)
        XCTAssertEqual(store.journey(id: "a")?.parts[0].walk?.durationS, Int32(seconds))
    }

    /// The list still works out its ways as the trip is started: both wait for the same answer.
    func testAWayThatIsBeingWorkedOutIsNotAskedForTwice() async throws {
        let gate = Gate()
        store = newStore { key in await gate.wait(); return try StationWayTests.madeUp(key) }
        answer(fromBern)
        await plan()
        let f = TripFollower(
            try XCTUnwrap(store.timelines["a"]),
            options: .init(plan: app.settings.settings.planOptions),
            destination: zurich.coordinate,
            startsElsewhere: true
        )
        let ask = try XCTUnwrap(f.stationAsk(0) { [settings = app.settings.settings] in
            settings.stationPrefs(day: $0)
        })
        let store = store!, one = Task { await store.ways([ask]) }, two = Task { await store.ways([ask]) }
        await turns()
        await gate.open()
        let first = await one.value, second = await two.value
        XCTAssertNotNil(first[ask])
        XCTAssertNotNil(second[ask])
        for _ in 0 ..< 100
            where store.timeline?.steps[0].isStations != true { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(store.timeline?.steps[0].isStations, true, "and the list has it")
        XCTAssertEqual(engine.walks, 1, "the street to the station, once")
    }

    /// The engine is slow with a walk: the live times go on, and the walk is asked for anew where the platform has moved again meanwhile.
    func testTheLiveTimesDoNotWaitForAWalk() async throws {
        let gate = Gate()
        engine.walkGate = gate
        engine.walkGeometry = Polyline.encode([
            .init(latitude: 46.9461, longitude: 7.4391),
            .init(latitude: 46.9470, longitude: 7.4380),
            .init(latitude: 46.9488, longitude: 7.4391)
        ])
        answer(fromBern)
        await plan()
        try await trainLeaves(from: "3", waits: false)
        XCTAssertEqual(store.timeline?.rides.first?.from.quay.label, "3")
        XCTAssertFalse(store.asking)
        for _ in 0 ..< 100 where engine.walks < 1 { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(engine.walks, 1)
        try await trainLeaves(from: "5", waits: false)
        XCTAssertEqual(store.timeline?.rides.first?.from.quay.label, "5", "the walk to 3 is still being asked for")
        XCTAssertEqual(engine.walks, 1, "one round after the other")
        await gate.open()
        await store.walked()
        XCTAssertEqual(engine.walks, 2, "and the walk to 5")
        XCTAssertEqual(store.journey(id: "a")?.parts[0].walk?.durationS, 240)
        try await trainLeaves(from: "5")
        XCTAssertEqual(engine.walks, 2, "nothing has moved")
    }

    /// A reminder to leave for `t`, as the bell sets it.
    private func reminder(_ t: JourneyTimeline) -> TripReminders.Leave {
        .init(
            trip: TripReminders.tripID(t),
            at: t.start,
            body: "",
            journey: store.keepable(t),
            kept: KeptJourney(t, at: engine.now)
        )
    }
    /// Its journey is asked for once.
    private func ask(for l: TripReminders.Leave) async {
        store.awaitedPace = 0
        var isFirst = true, isAsked = false
        await store.keepAwaited(l) {
            defer { (isFirst, isAsked) = (false, !isFirst) }
            return !isAsked
        }
    }
    private var cancelled: (Kante_V1_TripRequest) throws -> Kante_V1_Trip { { r in .with { (
        $0.tripID,
        $0.serviceDate,
        $0.cancelled
    ) = (r.id, r.date, true) } } }

    /// A reminder is set for a journey that is not the chosen one, and other pages are on show.
    func testAJourneyThatIsWaitedForIsKeptUpToDate() async throws {
        var b = fromBern
        b.id = "b"
        answer(Fx.direct("a", dep: 10), b)
        await plan()
        app.path = [.events]
        store.select(id: "a")
        let l = reminder(try XCTUnwrap(store.timelines["b"])), ride = try XCTUnwrap(store.timelines["b"]?.rides.first),
            call = ride.from
        engine.trip = { r in
            .with {
                ($0.tripID, $0.serviceDate, $0.liveInfo.state) = (r.id, r.date, .observed)
                var from = call
                (from.live, from.quay.label, from.quay.id) = (true, "3", "ch:1:sloid:7000:0:3")
                $0.calls = [from, ride.to]
            }
        }
        await ask(for: l)
        XCTAssertEqual(engine.trips, [ride.legs[0].tripID], "that one alone")
        XCTAssertEqual(store.awaited?.timeline.rides.first?.from.quay.label, "3")
        XCTAssertEqual(store.timelines["b"]?.rides.first?.from.quay.label, "3", "on the list as well")
        XCTAssertEqual(store.selected?.id, "a")
        XCTAssertEqual(engine.walks, 0)
        store.select(id: "b")
        engine.now += 80
        await store.poll()
        await store.walked()
        XCTAssertEqual(engine.walks, 1, "the walk to the platform that moved while it was not chosen")
        XCTAssertEqual(
            store.awaited?.timeline.steps[0].walkS,
            store.timelines["b"]?.steps[0].walkS,
            "the reminder goes by it"
        )
        // the chosen one too, with something over it
        engine.trip = cancelled
        XCTAssertFalse(store.isOpen)
        await ask(for: l)
        XCTAssertEqual(store.timelines["b"]?.rides.first?.trouble(), .cancelled)
        XCTAssertEqual(store.awaited?.timeline.rides.first?.trouble(), .cancelled)
    }

    /// The trip is over, or another one is planned, or the app was ended: the reminder's journey is asked for all the same.
    func testAReminderHasItsJourneyWithoutThePage() async throws {
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        await plan()
        let t = try XCTUnwrap(store.timelines["b"]), l = try JSONDecoder().decode(
            TripReminders.Leave.self,
            from: JSONEncoder().encode(reminder(t))
        )
        engine.trip = { _ in throw KanteError(reason: .down) }
        await ask(for: l)
        XCTAssertEqual(store.awaited?.isKnown, true, "it is on the page")
        store.close()
        XCTAssertNil(store.timelines["b"])
        engine.trip = cancelled
        await ask(for: l)
        XCTAssertEqual(store.awaited?.timeline.rides.first?.trouble(), .cancelled)
        // the app was ended; its train is not there yet, and then it is
        store = newStore()
        engine.trip = { _ in throw KanteError(reason: .down) }
        await ask(for: l)
        XCTAssertEqual(store.awaited?.isKnown, false, "nothing is heard of it yet")
        XCTAssertEqual(store.awaited?.timeline.start, t.start)
        engine.trip = cancelled
        await ask(for: l)
        XCTAssertEqual(store.awaited?.isKnown, true)
        XCTAssertEqual(store.awaited?.timeline.rides.first?.trouble(), .cancelled)
        // hours before as well, and not once it has gone
        engine.now = Date(kante: Fx.at(-300))
        let before = engine.trips.count
        await ask(for: l)
        XCTAssertEqual(engine.trips.count, before + 1)
        store.forgetAwaited()
        XCTAssertNil(store.awaited)
    }

    /// Nothing is heard live, and the list is planned again: the train is late by the new plan, and the way to it starts later.
    func testANewPlanMovesTheReminder() async throws {
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        await plan()
        let t = try XCTUnwrap(store.timelines["b"])
        await ask(for: reminder(t))
        var late = Fx.direct("b", dep: 40, late: 6)
        late.legs[0].walk.dep = Fx.at(43)
        late.legs[0].walk.arr = Fx.at(45)
        answer(Fx.direct("a", dep: 10), late)
        await store.refresh()
        let new = try XCTUnwrap(store.timelines["b"])
        XCTAssertEqual(TripReminders.leaveTime(new), TripReminders.leaveTime(t).map { $0 + 360 })
        XCTAssertEqual(store.awaited.flatMap { TripReminders.leaveTime($0.timeline) }, TripReminders.leaveTime(new))
    }

    /// A list planned again knows less of the train than was heard of it since.
    func testANewListDoesNotUndoWhatTheReminderHasHeard() async throws {
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        await plan()
        let l = reminder(try XCTUnwrap(store.timelines["b"]))
        engine.trip = cancelled
        await ask(for: l)
        answer(Fx.direct("a", dep: 10))
        await store.refresh()
        XCTAssertNil(store.timelines["b"], "the planner has it no more")
        XCTAssertEqual(store.awaited?.timeline.rides.first?.trouble(), .cancelled)
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        await store.refresh()
        XCTAssertEqual(store.awaited?.timeline.rides.first?.trouble(), .cancelled)
        engine.trip = { r in .with { ($0.tripID, $0.serviceDate) = (r.id, r.date) } }
        await ask(for: l)
        XCTAssertNil(store.awaited?.timeline.rides.first?.trouble(), "it runs after all")
    }

    /// From the notification after the app was ended: the planner has a cancelled train no more.
    func testAReminderOpensItsJourneyThoughItIsNotOfferedAnyMore() async throws {
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        await plan()
        let l = reminder(try XCTUnwrap(store.timelines["b"])), kept = try XCTUnwrap(l.journey)
        func reopen() async -> String {
            store = newStore()
            engine.trip = cancelled
            await ask(for: l)
            switch await store
                .reopen(kept, orShow: l.kept)
            {
            case .found(let j): return j.id; case .gone: return "gone"; case .unanswered: return "unanswered"
            }
        }
        answer(Fx.direct("c", dep: 60))
        var found = await reopen()
        XCTAssertEqual(found, "b")
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("b")])
        XCTAssertEqual(store.journeys.map(\.id), ["b", "c"])
        XCTAssertEqual(store.selected?.id, "b")
        XCTAssertEqual(store.timeline?.rides.first?.trouble(), .cancelled, "at once")
        XCTAssertNil(store.notice, "it is there")
        // no other way at all; no answer
        engine.plan = { _ in throw KanteError(reason: .refused, code: 5) }
        found = await reopen()
        XCTAssertEqual(found, "b")
        XCTAssertEqual(store.journeys.map(\.id), ["b"])
        engine.plan = { _ in throw KanteError(reason: .down) }
        engine.now += 600
        found = await reopen()
        XCTAssertEqual(found, "b")
        XCTAssertEqual(store.phase, .loaded)
        XCTAssertNotNil(store.asOf, "the list is as old as the reminder")
        answer(Fx.direct("c", dep: 60))
        app.path = [.journeys]
        await store.findOthers()
        XCTAssertEqual(store.journeys.map(\.id), ["b", "c"])
    }

    /// Its screen is made anew (from a notification, or back from "pick on map") with the journey chosen before: the times are asked for at once.
    func testAJourneysNewScreenAsksForItsLiveTimes() async throws {
        answer(Fx.direct("a", dep: 10))
        await plan()
        try await Task
            .sleep(for: .milliseconds(
                100
            )) // (the store's own round has begun, with nothing on show: the next is in half a minute)
        engine.trip = { r in .with { ($0.tripID, $0.serviceDate, $0.cancelled) = (r.id, r.date, true) } }
        app.page = .now
        app.path = [.journeys, .journeyDetail("a")]
        XCTAssertNil(store.timeline?.rides.first?.trouble())
        let live = LiveServices(app: app, defaults: defaults),
            window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.rootViewController = UIHostingController(rootView: JourneyDetailScreen(journeyID: "a").environment(
            \.page,
            .now
        ).environment(\.route, .journeyDetail("a"))
            .environment(app!).environment(store!).environment(app.settings).environment(SearchStore())
            .environment(FareStore(defaults: defaults))
            .environment(Addons(defaults: defaults, existingDevice: false)).environment(live.onboard)
            .environment(live.tracking).environment(live.reminders))
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0 ..< 500
            where store.timeline?.rides.first?.trouble() == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.timeline?.rides.first?.trouble(), .cancelled)
    }

    /// The way through a 3D station comes beside the list, onto the journey the map and the followed trip take, and is there at once after a new plan.
    func testAWalkThroughA3DStation() async throws {
        let gate = Gate()
        store = newStore { key in await gate.wait(); return try StationWayTests.madeUp(key) }
        answer(fromBern)
        await plan()
        XCTAssertEqual(store.phase, .loaded, "the list does not wait")
        XCTAssertEqual(store.timeline?.steps[0].isStations, false)
        XCTAssertEqual(store.timeline?.steps[0].minutes, 9)
        await gate.open()
        for _ in 0 ..< 100
            where store.timeline?.steps[0].isStations != true { try? await Task.sleep(for: .milliseconds(50)) }
        let step = try XCTUnwrap(store.timeline?.steps[0]), seconds = try XCTUnwrap(step.walkS)
        XCTAssertTrue(step.isStations)
        XCTAssertEqual(Int32(seconds), store.journey(id: "a")?.parts[0].walk?.durationS)
        XCTAssertGreaterThan(seconds, 240, "the street's four minutes, and the way inside")
        let walks = engine.walks
        await store.refresh()
        XCTAssertEqual(store.timeline?.steps[0].isStations, true)
        XCTAssertEqual(store.timeline?.steps[0].walkS, seconds)
        XCTAssertEqual(engine.walks, walks)

        let one = try XCTUnwrap(store.timeline?.steps[0].lines.last?.last)
        try await trainLeaves(from: "3")
        let three = try XCTUnwrap(store.timeline?.steps[0].lines.last?.last)
        XCTAssertEqual(store.timeline?.steps[0].isStations, true)
        XCTAssertGreaterThan(GuidanceMath.distance(one, three), 10, "the way to platform 3")
    }

    /// "Start" before the station's model has answered: the page keeps the followed trip's walk until that has the way, and takes it from there.
    func testAFollowedTripsWalkDoesNotGoBackAndForth() async throws {
        let bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391), gate = Gate()
        store = newStore { key in await gate.wait(); return try StationWayTests.madeUp(key) }
        answer(Fx.journey("a", [
            Fx.walk(.access, dep: Fx.at(0), arr: Fx.at(9), from: .init(latitude: 46.9461, longitude: 7.4391), to: bern),
            Fx.ride(
                "ic",
                line: Fx.ic,
                headsign: "Zürich HB",
                from: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "1", dep: Fx.at(10), pos: bern),
                to: Fx.call(5, "Nowhere", id: "st:Parentch:1:sloid:99999", arr: Fx.at(60))
            ),
        ]))
        await plan()
        store.followedID = "a"
        var f = TripFollower(
            try XCTUnwrap(store.timelines["a"]),
            options: .init(plan: app.settings.settings.planOptions),
            destination: zurich.coordinate,
            startsElsewhere: true
        )
        store.followed(f.trip)
        let prefs: (String?) -> StationRouter
            .Prefs = { [settings = app.settings.settings] in settings.stationPrefs(day: $0) }
        let ask = try XCTUnwrap(f.stationAsk(0, prefs: prefs)), planned = store.timeline?.steps[0].walkS
        await gate.open()
        let ways = await store.ways([ask]), way = try XCTUnwrap(ways[ask])
        try await Task.sleep(for: .milliseconds(300)) // (the page's own round is through as well)
        XCTAssertEqual(store.timeline?.steps[0].isStations, false)
        XCTAssertEqual(store.timeline?.steps[0].walkS, planned)
        var watch = WalkWatch(f.trip)
        XCTAssertEqual(f.took([(0, ask, way)], prefs: prefs, watch: &watch, now: Double(Fx.noon)), [0])
        store.followed(f.trip)
        let seconds = try XCTUnwrap(store.timeline?.steps[0].walkS)
        XCTAssertEqual(store.timeline?.steps[0].isStations, true)
        XCTAssertEqual(store.journey(id: "a")?.parts[0].walk?.durationS, Int32(seconds), "the map draws it")
        // known by now: at once
        let walks = engine.walks, again = await store.ways([ask])
        XCTAssertNotNil(again[ask])
        XCTAssertEqual(engine.walks, walks)
        store.followedID = nil
    }

    /// The map goes to the ends of a trip the traveller asked for, not for one the app plans again by itself.
    func testTheMapHearsOfATripAsItIsAskedFor() async {
        func lat() -> [Double]? {
            store.asked?.map(\.latitude)
        }
        answer(Fx.direct("a", dep: 10))
        store.plan()
        XCTAssertEqual(store.phase, .loading)
        XCTAssertEqual(lat(), [46.94, 47.38])
        await store.settled()
        await store.refresh()
        XCTAssertNil(lat(), "the times again")
        store.query = JourneyTimeQuery(arriveBy: false, date: Date(kante: Fx.at(5)))
        store.plan()
        XCTAssertNil(lat(), "the same way at another time")
        await store.settled()
        store.via = JourneyVia(
            place: JourneyEnd(AppPlace(
                id: "o",
                name: "Olten",
                coordinate: .init(latitude: 47.35, longitude: 7.9),
                kind: .address
            )),
            stayS: 0
        )
        store.plan()
        XCTAssertEqual(lat(), [46.94, 47.35, 47.38])
        await store.settled()
    }

    /// Planned from the place the iPhone was locked at: once more from the first position of now, and only once.
    func testATripFromAnOldPositionIsPlannedAgain() async {
        func fix(_ lat: Double, age: Double) {
            app.location.pretend(CLLocation(
                coordinate: .init(latitude: lat, longitude: 7.44),
                altitude: 0,
                horizontalAccuracy: 8,
                verticalAccuracy: 5,
                timestamp: Date(timeIntervalSinceNow: -age)
            ))
        }
        answer(Fx.direct("a", dep: 10))
        app.from = nil
        fix(46.95, age: 3 * 3600)
        await plan()
        store.positionCame()
        await store.settled()
        XCTAssertEqual(engine.plans.count, 1, "still the old position")
        fix(46.80, age: 0)
        store.positionCame()
        XCTAssertNil(store.asked, "nobody asked for it")
        await store.settled()
        XCTAssertEqual(engine.plans.count, 2)
        XCTAssertNotEqual(engine.plans.first?.from, engine.plans.last?.from, "it starts at the new one")
        fix(46.70, age: 0)
        store.positionCame()
        await store.settled()
        XCTAssertEqual(engine.plans.count, 2, "a good start stays")
    }

    /// Its second plan gets no answer: the list from close by stays, one from another place does not.
    func testTheListStaysWhereTheBetterPositionGetsNoAnswer() async {
        func fix(_ lat: Double, age: Double) {
            app.location.pretend(CLLocation(
                coordinate: .init(latitude: lat, longitude: 7.44),
                altitude: 0,
                horizontalAccuracy: 8,
                verticalAccuracy: 5,
                timestamp: Date(timeIntervalSinceNow: -age)
            ))
        }
        app.from = nil
        for (lat, stays) in [(46.955, true), (46.97, false)] {
            store.clear()
            answer(Fx.direct("a", dep: 10))
            fix(46.95, age: 3 * 3600)
            await plan()
            XCTAssertEqual(store.phase, .loaded)
            engine.plan = { _ in throw KanteError(reason: .down) }
            fix(lat, age: 0)
            store.positionCame()
            await store.settled()
            XCTAssertEqual(store.phase, stays ? .loaded : .failed("Journeys unavailable right now."))
            if stays {
                XCTAssertEqual(store.journeys.map(\.id), ["a"])
                XCTAssertEqual(store.notice?.text, "Couldn’t replan. Your journey stays as it was.")
            }
        }
    }

    /// The journey that was followed when the app ended.
    func testAKeptJourneyIsFoundAgain() async throws {
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        await plan()
        let kept = store.keepable(try XCTUnwrap(store.timelines["b"]))
        func reopen() async -> String {
            switch await store
                .reopen(kept) { case .found(let j): j.id; case .gone: "gone"; case .unanswered: "unanswered" }
        }
        store.end()
        var found = await reopen()
        XCTAssertEqual(found, "b")
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("b")])
        // offered only with a bus after it now
        var more = Fx.direct("b", dep: 40)
        more.id = "c"
        var bus = Fx.direct("x", dep: 110).legs[1] // (after the walk to it)
        bus.ride.tripID = "bus"
        more.legs.append(bus)
        answer(Fx.direct("a", dep: 10), more)
        found = await reopen()
        XCTAssertEqual(found, "c")
        answer(Fx.direct("a", dep: 10))
        found = await reopen()
        XCTAssertEqual(found, "gone")
        engine.plan = { _ in throw KanteError(reason: .refused, code: 5) }
        found = await reopen()
        XCTAssertEqual(found, "gone")
        engine.plan = { _ in throw KanteError(reason: .down) }
        found = await reopen()
        XCTAssertEqual(found, "unanswered")
    }

    /// A notification opens it after the app was ended: from where it starts, not from its first stop, or the walk there would be missing.
    func testAKeptJourneyIsLookedForFromWhereItStarts() async throws {
        app.from = nil
        app.location.pretend(CLLocation(
            coordinate: .init(latitude: 46.9461, longitude: 7.4391),
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: engine.now
        ))
        answer(Fx.direct("b", dep: 40))
        await plan()
        let t = try XCTUnwrap(store.timelines["b"]), kept = store.keepable(t)
        XCTAssertEqual(kept.from.title, JourneyEnd.yourLocation)
        XCTAssertEqual(kept.from.latitude, 46.9461, accuracy: 1e-6)
        XCTAssertEqual(kept.at, Int(t.journey.dep), "in time for the walk")
        store.end()
        guard case .found = await store.reopen(kept) else { return XCTFail("not found") }
        XCTAssertEqual(try XCTUnwrap(engine.plans.last?.from.pos).coordinate.latitude, 46.9461, accuracy: 1e-6)
        XCTAssertEqual(
            store.followed("b")?.startsHere,
            true,
            "not from a place they chose: another way starts where they are by then"
        )
    }

    /// What is kept knows where they stood. A link made of it once it is open again does not: it is from the stop, as any other.
    func testALinkToAKeptJourneyDoesNotTellWhereTheyStood() async throws {
        app.from = nil
        app.location.pretend(CLLocation(
            coordinate: .init(latitude: 46.9461, longitude: 7.4391),
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: engine.now
        ))
        answer(Fx.direct("b", dep: 40))
        await plan()
        let t = try XCTUnwrap(store.timelines["b"]), own = try XCTUnwrap(store.followed("b")), kept = store.keepable(
            t,
            of: own
        )
        let k = KeptTrip(journey: kept, end: t.end, trip: own, plan: KeptJourney(t, at: engine.now))
        for isReminder in [false, true] {
            store = newStore()
            (app.from, app.to) = (nil, nil)
            guard case .found(let j) = isReminder ? await store.reopen(kept) : await store.goOn(k)
            else { return XCTFail("not there") }
            let told = try XCTUnwrap(store.share(j)), trip = LinkTrip(link: try XCTUnwrap(told.link), now: engine.now)
            XCTAssertEqual(trip?.from.id, t.rides[0].from.quay.stationID, "the stop, not where they stand")
            XCTAssertTrue(told.text.hasPrefix(t.rides[0].from.stopName))
        }
    }

    /// The followed journey goes on without asking anybody, and its list is planned only once they come to it.
    func testAFollowedJourneyGoesOnAsItWasKept() async throws {
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        await plan()
        let t = try XCTUnwrap(store.timelines["b"]), own = try XCTUnwrap(store.followed("b"))
        let k = KeptTrip(
            journey: store.keepable(t, of: own),
            end: t.end,
            trip: own,
            plan: KeptJourney(t, at: engine.now)
        )
        store = newStore()
        (app.from, app.to) = (nil, nil)
        engine.plan = { _ in throw KanteError(reason: .down) }
        let asked = engine.plans.count
        guard case .found(let j) = await store.goOn(k) else { return XCTFail("not there") }
        XCTAssertEqual(j.id, "b")
        XCTAssertEqual(j.parts.count, t.journey.parts.count)
        XCTAssertEqual(store.phase, .loaded)
        XCTAssertEqual(app.to.map { JourneyEnd($0) }, own.to)
        store.planIfNeeded()
        await store.settled()
        XCTAssertEqual(engine.plans.count, asked)
    }

    /// It is found by where they stood as it was kept. By now they are elsewhere: another plan goes from there, as soon as that is known, and is not
    /// made for that alone.
    func testAKeptJourneyIsPlannedAnewFromWhereTheyAre() async throws {
        func here(_ lat: Double) {
            app.location.pretend(CLLocation(
                coordinate: .init(latitude: lat, longitude: 7.4391),
                altitude: 0,
                horizontalAccuracy: 5,
                verticalAccuracy: 5,
                timestamp: engine.now
            ))
        }
        app.from = nil
        here(46.9461)
        answer(Fx.direct("b", dep: 40))
        await plan()
        let t = try XCTUnwrap(store.timelines["b"]), own = try XCTUnwrap(store.followed("b")), kept = store.keepable(
            t,
            of: own
        )
        let k = KeptTrip(journey: kept, end: t.end, trip: own, plan: KeptJourney(t, at: engine.now, withLive: true))
        for (isReminder, isKnown) in [(true, true), (false, true), (true, false), (false, false)] {
            let what = "reminder: \(isReminder), position: \(isKnown)"
            app = AppModel(kante: KanteClient(baseURL: nil))
            store = newStore()
            if isKnown { here(46.99) }
            guard case .found = isReminder ? await store.reopen(kept) : await store.goOn(k)
            else { return XCTFail("not there, \(what)") }
            if !isKnown {
                XCTAssertNotNil(app.origin, "it has a start all the same, \(what)")
                here(46.99)
                store.positionCame()
            }
            XCTAssertNil(app.from, what)
            XCTAssertEqual(try XCTUnwrap(app.origin).coordinate.latitude, 46.99, accuracy: 1e-6, what)
            let count = engine.plans.count
            store.planIfNeeded()
            await store.settled()
            XCTAssertEqual(engine.plans.count, count, "the same trip, \(what)")
            await plan()
            XCTAssertEqual(try XCTUnwrap(engine.plans.last?.from.pos).coordinate.latitude, 46.99, accuracy: 1e-6, what)
        }
    }

    /// The app is started again underground: the trip is on its page before their position is known, with the time that was picked. Going on with it keeps
    /// that time, and so does a new plan before it leaves.
    func testThePickedTimeStaysUntilThePositionIsKnown() async throws {
        app.from = nil
        app.location.pretend(CLLocation(
            coordinate: .init(latitude: 46.9461, longitude: 7.4391),
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: engine.now
        ))
        let asked = JourneyStore.TimeQuery(arriveBy: true, date: Date(kante: Fx.at(180)))
        store.query = asked
        answer(Fx.direct("b", dep: 40))
        await plan()
        let t = try XCTUnwrap(store.timelines["b"]), own = try XCTUnwrap(store.followed("b"))
        XCTAssertTrue(own.startsHere)
        XCTAssertEqual(store.asked(for: own), asked)
        let k = KeptTrip(
            journey: store.keepable(t, of: own),
            end: t.end,
            trip: own,
            asked: asked,
            plan: KeptJourney(t, at: engine.now, withLive: true)
        )
        app = AppModel(kante: KanteClient(baseURL: nil))
        store = newStore()
        guard case .found = await store.goOn(k) else { return XCTFail("not there") }
        XCTAssertNotNil(app.from, "where they were")
        XCTAssertEqual(store.asked(for: own), asked)
        store.replan(own, isFromHere: false, leaving: Double(Fx.at(40)))
        await store.settled()
        XCTAssertEqual(store.query, asked)
        // (another trip from the same place is not this one)
        app.to = bern
        XCTAssertNil(store.asked(for: own))
    }

    /// The trip before was planned from a rough position. Its page looks whether to plan again while the kept journey is being read: that one goes on.
    func testAKeptJourneyIsNotLostToTheTripBefore() async throws {
        func here(isRough: Bool) {
            app.location.pretend(
                CLLocation(coordinate: .init(latitude: 46.9461, longitude: 7.4391), altitude: 0, horizontalAccuracy: 5,
                           verticalAccuracy: 5, timestamp: engine.now),
                isRough: isRough
            )
        }
        answer(Fx.direct("b", dep: 40))
        await plan()
        let t = try XCTUnwrap(store.timelines["b"]), own = try XCTUnwrap(store.followed("b"))
        let k = KeptTrip(
            journey: store.keepable(t, of: own),
            end: t.end,
            trip: own,
            plan: KeptJourney(t, at: engine.now, withLive: true)
        )
        app.from = nil
        here(isRough: true)
        XCTAssertTrue(app.isStartRough)
        await plan()
        here(isRough: false)
        app.path = []
        let count = engine.plans.count, resuming = Task { await store.goOn(k) }
        while app.path.first != .journeys { await Task.yield() }
        store.planIfNeeded()
        guard case .found = await resuming.value else { return XCTFail("it is lost") }
        XCTAssertEqual(engine.plans.count, count)
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("b")])
    }

    /// The trip before was planned from an old position: that it is another by now is nothing to the kept journey.
    func testAKeptJourneyIsNotPlannedAgainForTheTripBefore() async throws {
        func fix(_ lat: Double, age: Double) {
            app.location.pretend(CLLocation(
                coordinate: .init(latitude: lat, longitude: 7.44),
                altitude: 0,
                horizontalAccuracy: 8,
                verticalAccuracy: 5,
                timestamp: Date(timeIntervalSinceNow: -age)
            ))
        }
        app.from = nil
        fix(46.95, age: 3 * 3600)
        answer(Fx.direct("b", dep: 40))
        await plan()
        let t = try XCTUnwrap(store.timelines["b"]), own = try XCTUnwrap(store.followed("b"))
        let k = KeptTrip(
            journey: store.keepable(t, of: own),
            end: t.end,
            trip: own,
            plan: KeptJourney(t, at: engine.now, withLive: true)
        )
        guard case .found = await store.goOn(k) else { return XCTFail("not there") }
        fix(46.80, age: 0)
        store.positionCame()
        await store.settled()
        XCTAssertEqual(engine.plans.count, 1)
        XCTAssertEqual(store.phase, .loaded)
    }

    /// Opened again within a minute: the list has this one journey, and the others are asked for as soon as they come to it.
    func testTheOthersOfAKeptTripAreAskedForOnItsList() async throws {
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        await plan()
        let t = try XCTUnwrap(store.timelines["b"]), own = try XCTUnwrap(store.followed("b"))
        let k = KeptTrip(
            journey: store.keepable(t, of: own),
            end: t.end,
            trip: own,
            plan: KeptJourney(t, at: engine.now, withLive: true)
        )
        store = newStore()
        engine.now += 60
        guard case .found = await store.goOn(k) else { return XCTFail("not there") }
        XCTAssertEqual(store.journeys.map(\.id), ["b"])
        XCTAssertEqual(store.asOf, SwissTime.clock(engine.now.addingTimeInterval(-60).kanteSeconds), "as it was kept")
        app.path = [.journeys]
        await store.returned()
        await store.settled()
        XCTAssertEqual(store.journeys.map(\.id), ["a", "b"])
        XCTAssertNil(store.asOf)
    }

    /// The time they picked stays, and the followed journey is one of the list for it, also where the planner has it there no more.
    func testAFollowedJourneyGoesOnWithTheTimeThatWasPicked() async throws {
        let picked: [JourneyStore.TimeQuery] = [
            .init(date: Date(kante: Fx.at(5))),
            .init(arriveBy: true, date: Date(kante: Fx.at(180))),
            .init()
        ]
        for asked in picked {
            store = newStore()
            (app.from, app.to, store.query) = (bern, zurich, asked)
            answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
            await plan()
            let t = try XCTUnwrap(store.timelines["b"]), own = try XCTUnwrap(store.followed("b"))
            XCTAssertEqual(store.asked(for: own), asked)
            let deadline = store.deadline
            let k = KeptTrip(
                journey: store.keepable(t, of: own),
                end: t.end,
                trip: own,
                asked: asked,
                plan: KeptJourney(t, at: engine.now, withLive: true)
            )
            store = newStore()
            (app.from, app.to) = (nil, nil)
            guard case .found = await store.goOn(k) else { return XCTFail("not there") }
            XCTAssertEqual(store.query, asked)
            XCTAssertEqual(store.deadline, deadline)
            answer(Fx.direct("a", dep: 10))
            app.path = [.journeys]
            await store.returned()
            await store.settled()
            XCTAssertEqual(engine.plans.last?.hasTime, asked.date != nil)
            XCTAssertEqual(engine.plans.last?.time, asked.date?.kanteSeconds ?? 0)
            XCTAssertEqual(engine.plans.last?.arriveBy, asked.arriveBy)
            XCTAssertEqual(store.journeys.map(\.id), ["a", "b"])
            XCTAssertEqual(store.query, asked)
        }
    }

    /// The same where it has to be looked for (kept without its plan, or that cannot be shown) and is found only at its own time by now: it is in the
    /// list of the time picked, and the next destination leaves then too.
    func testAKeptJourneyKeepsTheTimePicked() async throws {
        let its = Fx.direct("b", dep: 40), at100 = JourneyTimeQuery(arriveBy: true, date: Date(kante: Fx.at(100)))
        answer(its)
        await plan()
        let t = try XCTUnwrap(store.timelines["b"]), own = try XCTUnwrap(store.followed("b")), kept = store.keepable(t)
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(XCTUnwrap(KeptJourney(
            t,
            at: engine.now
        )))) as? [String: Any])
        record["record"] = Data([0xff]).base64EncodedString()
        let unreadable = try JSONDecoder().decode(
            KeptJourney.self,
            from: JSONSerialization.data(withJSONObject: record)
        )
        XCTAssertNil(unreadable.timeline(to: "Zürich HB"))
        engine.now = Date(kante: Fx.at(39))
        engine
            .plan = { r in .with { $0.journeys = [r.hasTime && !r.arriveBy && r.time <= t.journey.dep ? its : Fx.direct(
                "a",
                dep: 45
            )] } }
        for picked in [JourneyTimeQuery(), at100] {
            for plan in [nil, unreadable] {
                store = newStore()
                (app.from, app.to) = (nil, nil)
                let k = KeptTrip(journey: kept, end: t.end, trip: own, asked: picked, plan: plan)
                guard case .found(let j) = await store.goOn(k) else { return XCTFail("not found") }
                XCTAssertEqual(j.id, "b")
                XCTAssertEqual(store.query, picked)
                XCTAssertEqual(store.journeys.map(\.id), ["b", "a"], "in the list of the time picked")
            }
            app.to = AppPlace(name: "Chur", coordinate: .init(latitude: 46.85, longitude: 9.53), kind: .pin)
            await plan()
            XCTAssertEqual(try XCTUnwrap(engine.plans.last).hasTime, !picked.isNow)
        }
    }

    /// A position comes just as the plan has been answered, and "Your location" is there from then on: it is still their trip.
    func testAPositionThatComesWithTheAnswerDoesNotLoseTheKeptJourney() async throws {
        func here() {
            app.location.pretend(CLLocation(
                coordinate: .init(latitude: 46.9461, longitude: 7.4391),
                altitude: 0,
                horizontalAccuracy: 5,
                verticalAccuracy: 5,
                timestamp: engine.now
            ))
        }
        app.from = nil
        here()
        answer(Fx.direct("b", dep: 40))
        await plan()
        let kept = store.keepable(try XCTUnwrap(store.timelines["b"]))
        app = AppModel(kante: KanteClient(baseURL: nil))
        store = newStore()
        let store = store!
        func look() {
            withObservationTracking { _ = store.phase } onChange: {
                Task { @MainActor in
                    guard store.phase == .loaded else { return look() }
                    here()
                    store.positionCame()
                }
            }
        }
        look()
        guard case .found(let j) = await store.reopen(kept) else { return XCTFail("it is lost") }
        XCTAssertEqual(j.id, "b")
        XCTAssertNil(app.from)
    }

    /// A refresh takes the place of the plan it is looked for with: its answer counts.
    func testAKeptJourneyIsFoundThroughAnotherPlan() async throws {
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        await plan()
        let kept = store.keepable(try XCTUnwrap(store.timelines["b"])), store = store!
        async let found = store.reopen(kept)
        for _ in 0 ..< 200 where store.phase != .loading { await Task.yield() }
        store.plan(keepSelection: true)
        guard case .found(let j) = await found else { return XCTFail() }
        XCTAssertEqual(j.id, "b")
        // (they plan another trip meanwhile: neither found nor gone)
        async let other = store.reopen(kept)
        for _ in 0 ..< 200 where store.phase != .loading { await Task.yield() }
        app.to = AppPlace(name: "Chur", coordinate: .init(latitude: 46.85, longitude: 9.53), kind: .pin)
        store.plan()
        guard case .unanswered = await other else { return XCTFail() }
    }

    func testTheSettingsThatPlanTheTripAgain() {
        let before = store.planSettings, all = app.settings.settings
        defer { app.settings.settings = all }
        app.settings.settings.liveVehicles.toggle()
        XCTAssertEqual(store.planSettings, before, "nothing a plan asks for")
        app.settings.settings.lessOutside.toggle()
        XCTAssertNotEqual(store.planSettings, before)
        app.settings.settings.lessOutside.toggle()
        app.settings.settings.maxWalkMin += 5
        XCTAssertNotEqual(store.planSettings, before)
    }

    func testAnswersThatHaveNoJourney() async {
        engine.plan = { _ in throw KanteError(reason: .refused, code: 5) }
        await plan()
        XCTAssertEqual(store.phase, .noRoute)
        store.query.date = Date(kante: Fx.noon + 10 * 86400)
        await plan()
        XCTAssertEqual(
            store.phase,
            .failed("The timetable for Fri 18 Dec isn't available yet — it covers trips until Sat 12 Dec.")
        )
        store.query.date = nil
        app.from = AppPlace(name: "Next door", coordinate: zurich.coordinate, kind: .pin)
        await plan()
        XCTAssertEqual(store.phase, .failed("Start and destination can't be the same"))
    }

    /// No answer: whose fault it is, in words for a traveller.
    func testNoAnswerIsSaidPlainly() async {
        engine.plan = { _ in throw KanteError(reason: .down, message: "HTTP 502") }
        await plan()
        XCTAssertEqual(store.phase, .failed("Journeys unavailable right now."))
        XCTAssertTrue(store.canRetry)
        engine.isOnline = false
        await plan()
        XCTAssertEqual(store.phase, .failed("No connection. Journeys load once you're back online."))
        XCTAssertTrue(store.canRetry, "tried again once the network is back")
        engine.plan = { _ in throw KanteError(reason: .off) }
        await plan()
        XCTAssertEqual(store.phase, .failed("Journeys unavailable right now."))
        XCTAssertFalse(store.canRetry)
    }

    /// VoiceOver is told what came of a search the traveller asked for, and nothing of what the app asks by itself.
    func testVoiceOverIsToldHowASearchCameOut() async {
        var said: [String] = []
        store.announce = { said.append($0) }
        app.path = [.journeys]
        let first = Kante_V1_PlanResponse
            .with { $0.journeys = [Fx.direct("a", dep: 10), Fx.direct("b", dep: 40)]; $0.later = "p" }
        engine.plan = { $0.page.isEmpty ? first : .with { $0.journeys = [Fx.direct("c", dep: 70)] } }
        await plan()
        XCTAssertEqual(said.count, 1)
        XCTAssertTrue(said[0].hasPrefix("2 journeys found, the first at 12:"), said[0])
        await store.loadMore(earlier: false)
        XCTAssertEqual(said.dropFirst(), ["1 more journey"])

        // an old list is asked for again by the app: without a word
        said = []
        await plan()
        said = []
        engine.now += JourneyStore.oldS + 1
        await store.returned()
        await store.settled()
        XCTAssertEqual(said, [])

        // no answer, and then, once the network is back, one
        engine.plan = { _ in throw KanteError(reason: .down) }
        await plan()
        XCTAssertEqual(said, ["Journeys unavailable right now."])
        engine.plan = { _ in first }
        await store.cameOnline()
        await store.settled()
        XCTAssertEqual(said.count, 2, "they waited for it")
        engine.plan = { _ in .init() }
        await plan()
        XCTAssertEqual(said.last, "No public transport connection found for this trip.")

        // another page lies over the list
        app.path = [.journeys, .journeyDetail("a")]
        said = []
        await plan()
        XCTAssertEqual(said, [])
    }

    /// "Arrive by": the recommended journey is below the earlier ones, and a new list goes to it, once.
    func testAnArriveByListGoesToTheRecommendedJourneyOnce() async {
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 30))
        await plan()
        XCTAssertNil(store.bestToShow(), "leaving now it is where the list begins")
        store.query = .init(arriveBy: true, date: Date(kante: Fx.at(100)))
        await plan()
        XCTAssertEqual(store.bestID, "b")
        XCTAssertEqual(store.selected?.id, "b", "and it is the one that is marked")
        XCTAssertEqual(store.bestToShow(), "b")
        XCTAssertNil(store.bestToShow(), "not back to it from one of its journeys")
        await store.refresh()
        XCTAssertNil(store.bestToShow(), "nor after a refresh")
        await plan()
        XCTAssertEqual(store.bestToShow(), "b", "a new list")
    }

    /// A day outside the timetable is refused with OUT_OF_RANGE: said with the days there are, and not asked again.
    /// Any other refusal is a trip without a journey.
    func testADayOutsideTheTimetable() async {
        engine.plan = { _ in throw KanteError(
            reason: .refused,
            code: KanteError.outOfRange,
            message: "no timetable for 2026-12-18"
        ) }
        store.query.date = Date(kante: Fx.noon + 10 * 86400)
        await plan()
        XCTAssertEqual(
            store.phase,
            .failed("The timetable for Fri 18 Dec isn't available yet — it covers trips until Sat 12 Dec.")
        )
        XCTAssertEqual(engine.plans.count, 1)
        engine.plan = { _ in throw KanteError(
            reason: .refused,
            code: KanteError.invalidArgument,
            message: "coordinate outside the supported area"
        ) }
        store.query.date = nil
        await plan()
        XCTAssertEqual(store.phase, .noRoute)
    }

    /// Past the timetable's edge a page is empty and has no other after it; one that is refused can be asked for again.
    func testPagesAtTheEdgeOfTheTimetable() async {
        engine.meta?.validTo = "2026-12-08"
        let first = paged(Fx.direct("a", dep: 10))
        engine.plan = { _ in first }
        await plan()
        XCTAssertTrue(store.canLater)
        engine.plan = { _ in throw KanteError(reason: .refused, code: KanteError.outOfRange) }
        await store.loadMore(earlier: false)
        XCTAssertEqual(store.journeys.count, 1)
        XCTAssertTrue(store.canLater)
        XCTAssertNil(store.timetableEnd)
        engine.plan = { _ in .init() }
        await store.loadMore(earlier: false)
        XCTAssertEqual(store.journeys.count, 1)
        XCTAssertFalse(store.canLater)
        XCTAssertEqual(store.timetableEnd, "No later journeys: the timetable ends on today.")
    }

    /// "Other journeys" of a cancelled one: none of the list runs, later ones are asked for, and an old list is asked for again before.
    func testLaterJourneysAreLookedForWhereNoneRuns() async {
        var off = Fx.direct("a", dep: 30)
        off.legs[1].ride.cancelled = true
        let first = paged(off), later = paged(Fx.direct("b", dep: 60))
        engine.plan = { $0.page.isEmpty ? first : later }
        await plan()
        app.path = [.journeys]
        await store.findOthers()
        XCTAssertEqual(store.journeys.map(\.id), ["a", "b"])
        XCTAssertEqual(engine.plans.count, 2)
        await plan()
        engine.now = Date(kante: Fx.at(5))
        await store.findOthers()
        XCTAssertEqual(store.journeys.map(\.id), ["a", "b"])
        XCTAssertEqual(engine.plans.count, 5, "the list again, and later ones")
        // to be there by a time: earlier ones too
        let early = Fx.direct("e", dep: 20)
        engine.plan = { r in r.page == "e" ? .with { $0.journeys = [early] } : r.page.isEmpty ? .with { (
            $0.journeys,
            $0.earlier
        ) = ([off], "e") } : .init() }
        store.query = .init(arriveBy: true, date: Date(kante: Fx.at(120)))
        await plan()
        XCTAssertEqual(store.deadline, Double(Fx.at(120)))
        await store.findOthers()
        XCTAssertEqual(store.journeys.map(\.id), ["e", "a"])
    }

    func testAPageForTheTripBeforeIsNotPutOnTheNewOne() async {
        let pages = paged(Fx.direct("old", dep: 10))
        engine.plan = { _ in pages }
        await plan()
        XCTAssertTrue(store.canLater)
        // a page under way when another trip is planned
        let slow = Gate()
        engine.gate = slow
        engine.plan = { _ in .with { $0.journeys = [Fx.direct("old2", dep: 40)] } }
        let page = Task { await store.loadMore(earlier: false) }
        await turns()
        XCTAssertTrue(store.loadingMore)
        XCTAssertFalse(store.isLoadingEarlier)
        engine.gate = nil
        app.to = AppPlace(id: "o", name: "Olten", coordinate: .init(latitude: 47.35, longitude: 7.9), kind: .pin)
        answer(Fx.direct("new", dep: 20))
        await plan()
        XCTAssertFalse(store.loadingMore)
        await slow.open()
        await page.value
        XCTAssertEqual(store.journeys.map(\.id), ["new"])
        // "More" while a plan is under way: it is the list before that is still on show
        engine.plan = { _ in pages }
        await plan()
        let planning = Gate()
        engine.gate = planning
        store.plan()
        await turns()
        let asked = engine.plans.count
        await store.loadMore(earlier: false)
        XCTAssertEqual(engine.plans.count, asked)
        XCTAssertFalse(store.loadingMore)
        await planning.open()
        await store.settled()
        XCTAssertEqual(store.journeys.map(\.id), ["old"])
    }

    func testTheJourneyFromOnBoardIsListedOnce() async {
        answer(Fx.direct("a", dep: 10))
        await plan()
        var aboard = Journey(Fx.direct("x", dep: 5))
        aboard.viaLeftOut = false
        store.showOnboard(.init(journey: aboard, via: nil))
        XCTAssertEqual(store.selected?.id, "x")
        await store.refresh()
        XCTAssertEqual(store.selected?.id, "x")
        XCTAssertEqual(store.journeys.map(\.id), ["a"])
        XCTAssertNotNil(store.timeline)
    }

    func testAFareIsAskedForOnceAPlan() async {
        answer(Fx.direct("a", dep: 10))
        await plan()
        engine.fetched = 0
        await store.loadFare(store.selected!)
        let once = engine.fetched
        await store.loadFare(store.selected!)
        XCTAssertEqual(engine.fetched, once)
        await plan()
        await store.loadFare(store.selected!)
        XCTAssertEqual(engine.fetched, once * 2)
    }

    /// A store whose fare service has a price for `Fx.direct("a", dep: 10)`, once `before` lets its answer through.
    private func pricedStore(before: @escaping @Sendable () async throws -> Void) -> JourneyStore {
        let answers = engine!
        let connection = """
        {"connections":[{"sections":[{"journey":{"category":"IC"},"departure":{"station":{"id":"8507000"},"departure":"2026-12-08T12:10:00+0100"},
        "arrival":{"station":{"id":"8503000"},"arrival":"2026-12-08T13:06:00+0100"}}]}]}
        """
        return JourneyStore(
            app: app,
            engine: answers.engine,
            stations: StationWalks { _ in throw KanteError(reason: .off) },
            defaults: defaults,
            now: { answers.now },
            online: { answers.isOnline }
        ) { r in
            try await before()
            return Data((r
                    .httpMethod == "POST" ? #"{"currency":"CHF","fares":{"2nd":{"full":51,"halfFare":25.5}}}"# :
                    connection)
                .utf8)
        }
    }

    /// The page is closed before the price has come: it is there when the page is opened again.
    func testAFareComesAlsoAfterAQuickLook() async throws {
        try XCTSkipUnless(Rules.isThere)
        let gate = Gate()
        store = pricedStore {
            await gate.wait()
            try Task.checkCancellation() // (as the network does)
        }
        answer(Fx.direct("a", dep: 10))
        await plan()
        let j = try XCTUnwrap(store.selected), store = store!, look = Task { await store.loadFare(j) }
        await turns()
        look.cancel()
        await gate.open()
        await look.value
        await store.loadFare(j)
        XCTAssertEqual(store.fares[j.ridesKey], FareQuote(full: 51, halfFare: 25.5))
    }

    /// A journey opened in a tunnel: the price comes once the network is back, also where the first call only fails by then.
    func testAFareComesOnceTheNetworkIsBack() async throws {
        try XCTSkipUnless(Rules.isThere)
        let gate = Gate(), answers = engine!
        store = pricedStore {
            if answers.isOnline { return }
            await gate.wait()
            throw URLError(.notConnectedToInternet)
        }
        answer(Fx.direct("a", dep: 10))
        await plan()
        let j = try XCTUnwrap(store.selected), store = store!
        answers.isOnline = false
        let first = Task { await store.loadFare(j) }
        await turns()
        answers.isOnline = true
        let again = Task { await store.loadFare(j) }
        await turns()
        XCTAssertNil(store.fares[j.ridesKey])
        await gate.open()
        await first.value
        await again.value
        XCTAssertEqual(store.fares[j.ridesKey], FareQuote(full: 51, halfFare: 25.5))
    }

    // MARK: The via

    func testAViaThatIsTooClose() async {
        store.via = JourneyVia(place: JourneyEnd(title: "Pin", latitude: 47, longitude: 7.5), stayS: 600)
        let first = [Fx.direct("a", dep: 10)], next = [Fx.direct("b", dep: 40)]
        engine.plan = { r in
            if !r.via.isEmpty { throw KanteError(
                reason: .refused,
                code: 3,
                message: "a via station or place is an end of the journey"
            ) }
            return .with { $0.journeys = r.page.isEmpty ? first : next; $0.later = "p" }
        }
        await plan()
        XCTAssertEqual(
            store.notice?.text,
            "Pin is too close to the start or destination to route through it. Planned without it this time."
        )
        XCTAssertNil(store.timeline?.via)
        await store.loadMore(earlier: false)
        XCTAssertNotNil(store.timelines["b"])
        XCTAssertNil(store.timelines["b"]?.via, "a page of journeys that never went by it")
    }

    /// The bodies of the rows on the trip's card, and the list in its options.
    func testStopsOnTheWayAreAddedMovedAndTakenOff() {
        func end(_ name: String, _ latitude: Double) -> JourneyEnd {
            JourneyEnd(
                title: name,
                latitude: latitude,
                longitude: 7.5
            )
        }
        func now() -> [String] {
            store.vias.map { "\($0.place.title) \($0.stayS / 60)" }
        }
        for (i, name) in ["A", "B", "C", "D"].enumerated() { store.vias.put(
            end(name, 47 + Double(i) / 100),
            at: store.vias.count
        ) }
        XCTAssertEqual(now(), ["A 0", "B 0", "C 0"], "three at most")
        store.vias.setStay(600, at: 1)
        store.vias.move(at: 1, to: 0)
        XCTAssertEqual(now(), ["B 10", "A 0", "C 0"], "a stop takes its stay with it")
        store.vias.move([0], before: 3)
        XCTAssertEqual(now(), ["A 0", "C 0", "B 10"], "a list counts the places before it is taken out")
        store.vias.move([2], before: 1)
        XCTAssertEqual(now(), ["A 0", "B 10", "C 0"])
        store.vias.put(end("E", 47.2), at: 1)
        XCTAssertEqual(now(), ["A 0", "E 10", "C 0"], "another place has the stay of the one before")
        store.vias.put(end("A", 47), at: 2)
        XCTAssertEqual(Set(store.vias.rows.map(\.id)).count, 3, "a place that is on the way twice has two rows")
        store.vias.drop(at: 0)
        store.vias.move(at: 0, to: 5)
        store.vias.drop(at: 7)
        XCTAssertEqual(now(), ["E 10", "A 0"])
        store.vias.drop(at: 0)
        store.vias.drop(at: 0)
        XCTAssertNil(store.via)
    }

    /// With several none is left out: which one would it be?
    func testSeveralViasAreRefusedWithTheReason() async {
        store.via = .chain([("A", 47.0), ("B", 47.1)].map { JourneyVia(
            place: JourneyEnd(title: $0.0, latitude: $0.1, longitude: 7.5),
            stayS: 0
        ) })
        answer(Fx.direct("a", dep: 10))
        await plan()
        XCTAssertEqual(engine.plans.last?.via.count, 2)
        let asked = engine.plans.count
        engine.plan = { _ in throw KanteError(
            reason: .refused,
            code: 3,
            message: "a via station or place is an end of the journey"
        ) }
        await plan()
        XCTAssertEqual(engine.plans.count, asked + 1, "not asked again without them")
        XCTAssertEqual(
            store.phase,
            .failed("A via stop is too close to the start or destination. Remove it, or choose one further away.")
        )
        XCTAssertFalse(store.canRetry)
        engine.plan = { _ in throw KanteError(
            reason: .refused,
            code: 3,
            message: "two via places in a row are within walking distance"
        ) }
        await plan()
        XCTAssertEqual(
            store.phase,
            .failed(
                "Two via stops in a row are within walking distance of each other. Keep one of them, with a stay long enough for both."
            )
        )
        XCTAssertEqual(store.vias.count, 2, "they stay, to be changed")
    }

    // MARK: Joining a friend

    /// Without a position the app asks for a start.
    private func join() async {
        answer(Fx.direct("b", dep: 40))
        await plan()
        store.joinTrip()
        await store.settled()
    }

    func testAnotherStartKeepsTheFriendsTrip() async {
        await join()
        XCTAssertEqual(store.join?.needsStart, true)
        app.from = bern
        await plan()
        XCTAssertEqual(store.join?.needsStart, false)
        app.from = AppPlace(id: "o", name: "Olten", coordinate: .init(latitude: 47.35, longitude: 7.9), kind: .pin)
        await plan()
        XCTAssertNotNil(store.join)
        // to somewhere else it is a trip of one's own
        app.to = AppPlace(id: "t", name: "Thun", coordinate: .init(latitude: 46.75, longitude: 7.63), kind: .pin)
        await plan()
        XCTAssertNil(store.join)
    }

    func testYourLocationIsAStartForTheFriendsTrip() async {
        await join()
        app.from = nil
        store.startPicked()
        XCTAssertEqual(store.join?.needsStart, false)
    }

    // MARK: Departures

    func testAPlatformsBoardLeadsToTheWholeStop() async {
        var place = AppPlace(id: "stop:8507000", name: "Bern", coordinate: bern.coordinate, kind: .stop)
        place.info = ["platform": "7"]
        let model = DeparturesModel(stop: nil, board: [])
        await model.open(place, stops: nil)
        XCTAssertEqual(model.edge?.key, "7")
        model.choose(nil)
        await model.open(place, stops: nil)
        XCTAssertNil(model.edge)
    }

    /// All three pages are always there: what is open on one that is not in front, or under the search, neither asks nor counts.
    func testOnlyTheScreenInFrontIsLookedAt() {
        let search = SearchStore(), board = SheetRoute.departures(AppPlace(
            id: "8507000",
            name: "Bern",
            coordinate: bern.coordinate,
            kind: .stop
        ))
        app.page = .now
        XCTAssertTrue(app.isLookedAt(.now, nil, search), "the page itself")
        app.open(board)
        XCTAssertTrue(app.isLookedAt(.now, board, search), "what was opened on it")
        XCTAssertFalse(app.isLookedAt(.now, nil, search), "the page is under it")
        app.open(.journeys)
        XCTAssertFalse(app.isLookedAt(.now, board, search), "something was opened over it")
        XCTAssertTrue(app.isLookedAt(.now, .journeys, search))
        app.path.removeLast()
        XCTAssertTrue(app.isLookedAt(.now, board, search), "back on top")
        app.page = .explore
        XCTAssertFalse(app.isLookedAt(.now, board, search), "behind another page")
        app.page = .now
        app.searching = true
        XCTAssertFalse(app.isLookedAt(.now, board, search))
        app.searching = false
        search.page = .saved
        XCTAssertFalse(app.isLookedAt(.now, board, search), "under whatever covers the app (`hasCover`)")
        search.page = nil
        XCTAssertTrue(app.isLookedAt(.now, board, search))
    }

    /// The store asks for the times of the trip under the same rule.
    func testATripIsKeptUpToDateOnlyInFront() {
        let search = SearchStore()
        store.isCovered = { [app] in app!.hasCover(search) }
        app.page = .now
        XCTAssertFalse(store.isOpen)
        for route in [SheetRoute.journeys, .journeyDetail("a"), .tracking("a")] {
            app.path = [route]
            XCTAssertTrue(store.isOpen, "\(route)")
        }
        app.path = [.journeys, .journeyDetail("a"), .events]
        XCTAssertFalse(store.isOpen, "something was opened over it")
        app.path = [.journeys, .journeyDetail("a")]
        XCTAssertTrue(store.isOpen)
        app.page = .explore
        XCTAssertFalse(store.isOpen, "behind another page")
        app.page = .now
        app.searching = true
        XCTAssertFalse(store.isOpen, "under the search")
        app.searching = false
        app.showSettings = true
        XCTAssertFalse(store.isOpen, "under a cover")
        app.showSettings = false
        XCTAssertTrue(store.isOpen)
    }

    /// In a real view: behind another page the asking stops, and back in front it begins anew.
    func testABoardOnTheScreenStopsAskingBehindAnotherPage() async throws {
        struct Board: View {
            let search: SearchStore, asked: () -> Void
            @Environment(AppModel.self) private var app
            var body: some View {
                Color.clear.boardTurns(
                    BoardTurn(stop: "b", isLookedAt: app.isLookedAt(.now, nil, search)),
                    every: 0.02
                ) {} ask: { asked() }
            }
        }
        var asked = 0
        app.page = .now
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window
            .rootViewController = UIHostingController(rootView: Board(search: SearchStore()) { asked += 1 }
                .environment(app!))
        window.isHidden = false
        defer { window.isHidden = true }
        func asks(_ n: Int) async throws {
            for _ in 0 ..< 500 where asked < n { try await Task.sleep(for: .milliseconds(20)) }
        }

        try await asks(3)
        XCTAssertGreaterThanOrEqual(asked, 3)
        app.page = .explore
        try await Task.sleep(for: .milliseconds(500)) // (SwiftUI has seen it)
        let before = asked
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(asked, before, "nobody looks")
        app.page = .now
        try await asks(before + 2)
        XCTAssertGreaterThanOrEqual(asked, before + 2, "it is looked at again")
    }

    /// Back in front after a while: the board says from when it is, until the answer is there.
    func testABoardLeftForAWhileSaysFromWhenItIs() async {
        let stop = AppPlace(id: "8507000", name: "Bern", coordinate: bern.coordinate, kind: .stop), now = AppClock.now
        let old = DeparturesModel(stop: nil, board: [], askedAt: now - 300)
        XCTAssertNil(old.staleNote)
        await old.open(stop, stops: nil)
        XCTAssertEqual(old.staleSince, now - 300)
        XCTAssertNotNil(old.staleNote)
        let fresh = DeparturesModel(stop: nil, board: [], askedAt: now - 30)
        await fresh.open(stop, stops: nil)
        XCTAssertNil(fresh.staleNote, "as old as between two answers")
        let empty = DeparturesModel(stop: nil, board: [], phase: .loading, askedAt: now - 300)
        await empty.open(stop, stops: nil)
        XCTAssertNil(empty.staleNote, "there is nothing yet that could be old")
    }

    /// Online, and the engine does not answer: the board that stays says so too.
    func testAnOldBoardSaysThatItIsOld() async {
        let stop = AppPlace(id: "8507000", name: "Bern", coordinate: bern.coordinate, kind: .stop)
        let model = DeparturesModel(stop: nil, board: [], kante: KanteClient(baseURL: nil))
        XCTAssertNil(model.staleNote)
        await model.load(stop)
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertNotNil(model.staleNote)
        XCTAssertEqual(DeparturesModel.staleNote(since: Date(kante: Fx.noon), isOnline: true), "Departures as of 12:00")
        XCTAssertEqual(
            DeparturesModel.staleNote(since: Date(kante: Fx.noon), isOnline: false),
            "No connection · departures as of 12:00"
        )
    }

    // MARK: Links and saved journeys

    private func link(_ j: Kante_V1_Journey) -> SharedJourney {
        SharedJourney(
            from: JourneyEnd(bern),
            to: JourneyEnd(zurich),
            arriveBy: false,
            at: Int(Fx.at(0)),
            rides: Journey(j).ridesKey
        )
    }
    private func link(to j: Kante_V1_Journey) throws -> URL {
        try RulesDoor.open()
        return try XCTUnwrap(link(j).link)
    }

    func testALinkOpensItsJourneyUntilAnotherTripIsChosen() async throws {
        let b = Fx.direct("b", dep: 40)
        answer(Fx.direct("a", dep: 10), b)
        let opened = await store.open(link: try link(to: b))
        await store.settled()
        XCTAssertTrue(opened)
        XCTAssertEqual(store.selected?.id, "b")
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("b")])
        XCTAssertEqual(store.shared?.rides, Journey(b).ridesKey, "with the line's name, which a link has only a check of")
        XCTAssertEqual([app.from?.name, app.to?.name], ["Kramgasse 12", "Kramgasse 12"])
        XCTAssertNil(store.notice)
        store.planIfNeeded()
        XCTAssertEqual([engine.plans.count, engine.reversed], [1, 2])
        app.to = AppPlace(id: "o", name: "Olten", coordinate: .init(latitude: 47.35, longitude: 7.9), kind: .pin)
        await plan()
        XCTAssertNil(store.shared)
        // a train that does not run any more
        let gone = try link(to: Fx.direct("gone", dep: 20))
        await store.open(link: gone)
        await store.settled()
        XCTAssertTrue(store.isSharedMissing)
        XCTAssertEqual(store.shareShared()?.link, gone)
        XCTAssertEqual(app.path, [.journeys])
        let none = await store.open(link: URL(string: "https://example.org/")!)
        XCTAssertFalse(none)
    }

    /// Rides at another minute, and one that is gone: one plan, and it is said once.
    func testWhatHasChangedInALinkIsSaid() async throws {
        let was = Fx.direct("was", dep: 40), moved = Fx.direct("moved", dep: 42), url = try link(to: was)
        func change(_ now: UInt32?) -> Kante_V1_WantedChange {
            .with { ($0.stop, $0.dep) = ("Bern", Fx.at(40)); if let now { $0.depNow = now } }
        }
        func answer(wanted: String?, _ c: Kante_V1_WantedChange) {
            engine.plan = { _ in .with {
                $0.journeys = [moved]
                $0.choice.offers = [.with { $0.id = "moved" }]
                ($0.choice.best, $0.choice.changes) = ("moved", [c])
                if let wanted { $0.choice.wanted = wanted }
            } }
        }
        answer(wanted: "moved", change(Fx.at(42)))
        await store.open(link: url)
        await store.settled()
        XCTAssertEqual(engine.plans.count, 1)
        XCTAssertEqual(store.notice?.text, "Now leaves Bern at 12:42 instead of 12:40")
        XCTAssertEqual(store.shared?.rides, Journey(moved).ridesKey)
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("moved")])
        store.noticeShown()
        await store.refresh()
        XCTAssertNil(store.notice, "once")
        XCTAssertNotNil(store.shared)
        answer(wanted: nil, change(nil))
        await store.open(link: url)
        await store.settled()
        XCTAssertEqual(store.notice?.text, "The 12:40 from Bern no longer runs.")
        XCTAssertTrue(store.isSharedMissing)
    }

    /// A saved one takes the new minute too, and is the saved one still.
    func testASavedJourneyTakesTheNewMinute() async throws {
        answer(Fx.direct("was", dep: 40))
        await plan()
        store.toggleSaved()
        let e = try XCTUnwrap(store.saved.list(now: engine.now).first), moved = Fx.direct("moved", dep: 42)
        engine.plan = { _ in .with {
            $0.journeys = [moved]
            $0.choice.offers = [.with { $0.id = "moved" }]
            ($0.choice.best, $0.choice.wanted) = ("moved", "moved")
            $0.choice.changes = [.with { ($0.stop, $0.dep, $0.depNow) = ("Bern", Fx.at(40), Fx.at(42)) }]
        } }
        store.open(saved: e)
        await store.settled()
        XCTAssertEqual(store.notice?.text, "Now leaves Bern at 12:42 instead of 12:40")
        XCTAssertTrue(store.isSaved)
        let kept = store.saved.list(now: engine.now)
        XCTAssertEqual(kept.map(\.id), [e.id])
        XCTAssertEqual(kept.map(\.j.rides), [Journey(moved).ridesKey])
    }

    /// It says no rides: a plain search at its time.
    func testAnOldLinkIsASearch() async throws {
        try RulesDoor.open()
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        await store.open(link: URL(string: SharedJourney.webApp + "#r=dtqqrk0~1549ulj~Bern~~Thun~~~7.439~46.949~7.63~46.754")!)
        await store.settled()
        XCTAssertEqual([app.from?.name, app.to?.name], ["Bern", "Thun"])
        XCTAssertEqual([engine.plans.count, engine.reversed], [1, 0])
        XCTAssertEqual(engine.plans.last?.choose.hasWanted, false)
        XCTAssertEqual(store.notice?.text, SharedJourney.Message.older)
        XCTAssertNil(store.shared)
        XCTAssertFalse(store.isSharedMissing)
        XCTAssertEqual(app.path, [.journeys])
    }

    func testTheScreenDoesNotPlanWhileALinkIsRead() async throws {
        let b = Fx.direct("b", dep: 40)
        answer(Fx.direct("a", dep: 10), b)
        await plan()
        let slow = Gate(), url = try link(to: b)
        engine.gate = slow
        var asked = engine.plans.count
        var opening = Task { await store.open(link: url) }
        await turns()
        XCTAssertTrue(store.isReadingLink)
        store.planIfNeeded()
        await store.refresh()
        XCTAssertEqual(store.phase, .loading)
        XCTAssertEqual(engine.plans.count, asked)
        await slow.open()
        _ = await opening.value
        await store.settled()
        XCTAssertFalse(store.isReadingLink)
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("b")])
        // a trip chosen meanwhile is the one that counts
        let slower = Gate()
        engine.gate = slower
        opening = Task { await store.open(link: url) }
        await turns()
        (app.from, app.to) = (bern, zurich)
        engine.gate = nil
        asked = engine.plans.count
        store.planIfNeeded()
        await store.settled()
        XCTAssertEqual(engine.plans.count, asked + 1)
        await slower.open()
        _ = await opening.value
        await store.settled()
        XCTAssertNil(store.shared)
        XCTAssertEqual(engine.plans.count, asked + 1)
    }

    func testAnotherJourneyThanTheLinksIsTheTravellersOwn() async throws {
        let a = Fx.direct("a", dep: 10), b = Fx.direct("b", dep: 40)
        answer(a, b)
        await store.open(link: try link(to: b))
        await store.settled()
        store.select(id: "b")
        XCTAssertNotNil(store.shared)
        store.select(id: "a")
        XCTAssertNil(store.shared)
        store.joinTrip()
        store.leaveJoin()
        await store.settled()
        XCTAssertEqual(store.selected?.id, "a", "back to the one that was to be joined, not to the link's")
        XCTAssertNil(store.shared)
        // the link's is gone: its trip's others are offered, until one is taken
        await store.open(link: try link(to: Fx.direct("gone", dep: 20)))
        await store.settled()
        XCTAssertTrue(store.isSharedMissing)
        store.select(id: "a")
        XCTAssertFalse(store.isSharedMissing)
    }

    func testALinkThatCannotBeRead() async throws {
        let url = try link(to: Fx.direct("b", dep: 40))
        // its places are none, or cannot be asked for: then it is opened with "Try again"
        engine.place = { throw KanteError(reason: .refused) }
        await store.open(link: url)
        XCTAssertEqual(store.notice?.text, SharedJourney.Message.unreadable)
        XCTAssertEqual(store.phase, .idle)
        engine.place = { throw KanteError(reason: .down) }
        engine.isOnline = false
        await store.open(link: url)
        XCTAssertEqual(store.phase, .failed(JourneyTrip.Message.offline))
        XCTAssertTrue(store.canRetry)
        XCTAssertTrue(engine.plans.isEmpty)
        (engine.isOnline, engine.place) = (true, { "Kramgasse 12" })
        answer(Fx.direct("b", dep: 40))
        store.plan()
        await turns()
        await store.settled()
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("b")])
        XCTAssertFalse(store.isReadingLink)
        for bad in ["r=nonsense", "r=a1z141z3~~A~~B~~~7~47~8~47.5", "abc"] {
            store.noticeShown()
            await store.open(link: URL(string: SharedJourney.webApp + "#" + bad)!)
            XCTAssertEqual(store.notice?.text, SharedJourney.Message.unreadable)
            XCTAssertEqual(store.phase, .loaded, "what was on show stays")
        }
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
        // left before the answer came: it does not open again
        answer(Fx.direct("b", dep: 40))
        store.open(saved: e)
        app.path = []
        await store.settled()
        XCTAssertTrue(app.paths.everywhere.isEmpty)
        store.saved.remove(e.id, now: engine.now)
        XCTAssertTrue(SavedJourneyStore(defaults: defaults).list(now: engine.now).isEmpty)
    }

    /// Ski day opens the very journey it speaks of over its page, and back from it leads there, on whichever page and under whatever card that is.
    func testAJourneyOfSkiDayIsOpenedOverIt() async {
        let bern = JourneyEnd(title: "Bern", latitude: 46.949, longitude: 7.439), lift = JourneyEnd(
            title: "Weglosen",
            latitude: 47.02,
            longitude: 8.79
        )
        let under: [SheetRoute] = [.outdoor(.area(.ski, "hoch-ybrig")), .outdoor(.skiDay("hoch-ybrig"))]
        let b = Journey(Fx.direct("b", dep: 40))
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        app.page = .explore
        app.path = under
        store.open(planned: SharedJourney(from: bern, to: lift, arriveBy: true, at: Int(b.arr), rides: b.ridesKey))
        XCTAssertEqual(app.path, under + [.journeys])
        await store.settled()
        XCTAssertEqual(app.path, under + [.journeys, .journeyDetail("b")])
        XCTAssertEqual(app.to?.name, "Weglosen")
        // on foot: the trip, without a word that a journey is gone
        app.path = under
        store.open(planned: SharedJourney(from: bern, to: lift, arriveBy: true, at: Int(b.arr), rides: ""))
        await store.settled()
        XCTAssertEqual(app.path, under + [.journeys])
        XCTAssertNotEqual(store.notice?.text, SharedJourney.Message.gone)
        // with journeys open under Ski day, back from this one leads to Ski day all the same; the guide of a trip stays where it was
        app.path = [.tracking("a"), .journeys, .journeyDetail("a")] + under
        store.open(planned: SharedJourney(from: bern, to: lift, arriveBy: true, at: Int(b.arr), rides: b.ridesKey))
        await store.settled()
        XCTAssertEqual(app.path, [.tracking("a")] + under + [.journeys, .journeyDetail("b")])
        // a saved one has nothing under it
        app.showJourneys([.journeys])
        app.path = [.outdoor(.area(.ski, "hoch-ybrig")), .journeys]
        app.showJourneys([.journeys, .journeyDetail("b")])
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("b")])
    }

    /// What is over leaves the device at the next start; what is under way, or may be by a clock that is wrong, never does.
    // MARK: Joining a friend

    /// Without a position the app asks for a start.
    private func join() async {
        answer(Fx.direct("b", dep: 40))
        await plan()
        store.joinTrip()
        await store.settled()
    }

    func testAnotherStartKeepsTheFriendsTrip() async {
        await join()
        XCTAssertEqual(store.join?.needsStart, true)
        app.from = bern
        await plan()
        XCTAssertEqual(store.join?.needsStart, false)
        app.from = AppPlace(id: "o", name: "Olten", coordinate: .init(latitude: 47.35, longitude: 7.9), kind: .pin)
        await plan()
        XCTAssertNotNil(store.join)
        // to somewhere else it is a trip of one's own
        app.to = AppPlace(id: "t", name: "Thun", coordinate: .init(latitude: 46.75, longitude: 7.63), kind: .pin)
        await plan()
        XCTAssertNil(store.join)
    }

    func testYourLocationIsAStartForTheFriendsTrip() async {
        await join()
        app.from = nil
        store.startPicked()
        XCTAssertEqual(store.join?.needsStart, false)
    }

    // MARK: Departures

    func testAPlatformsBoardLeadsToTheWholeStop() async {
        var place = AppPlace(id: "stop:8507000", name: "Bern", coordinate: bern.coordinate, kind: .stop)
        place.info = ["platform": "7"]
        let model = DeparturesModel(stop: nil, board: [])
        await model.open(place, stops: nil)
        XCTAssertEqual(model.edge?.key, "7")
        model.choose(nil)
        await model.open(place, stops: nil)
        XCTAssertNil(model.edge)
    }

    /// All three pages are always there: what is open on one that is not in front, or under the search, neither asks nor counts.
    func testOnlyTheScreenInFrontIsLookedAt() {
        let search = SearchStore(), board = SheetRoute.departures(AppPlace(
            id: "8507000",
            name: "Bern",
            coordinate: bern.coordinate,
            kind: .stop
        ))
        app.page = .now
        XCTAssertTrue(app.isLookedAt(.now, nil, search), "the page itself")
        app.open(board)
        XCTAssertTrue(app.isLookedAt(.now, board, search), "what was opened on it")
        XCTAssertFalse(app.isLookedAt(.now, nil, search), "the page is under it")
        app.open(.journeys)
        XCTAssertFalse(app.isLookedAt(.now, board, search), "something was opened over it")
        XCTAssertTrue(app.isLookedAt(.now, .journeys, search))
        app.path.removeLast()
        XCTAssertTrue(app.isLookedAt(.now, board, search), "back on top")
        app.page = .explore
        XCTAssertFalse(app.isLookedAt(.now, board, search), "behind another page")
        app.page = .now
        app.searching = true
        XCTAssertFalse(app.isLookedAt(.now, board, search))
        app.searching = false
        search.page = .saved
        XCTAssertFalse(app.isLookedAt(.now, board, search), "under whatever covers the app (`hasCover`)")
        search.page = nil
        XCTAssertTrue(app.isLookedAt(.now, board, search))
    }

    /// The store asks for the times of the trip under the same rule.
    func testATripIsKeptUpToDateOnlyInFront() {
        let search = SearchStore()
        store.isCovered = { [app] in app!.hasCover(search) }
        app.page = .now
        XCTAssertFalse(store.isOpen)
        for route in [SheetRoute.journeys, .journeyDetail("a"), .tracking("a")] {
            app.path = [route]
            XCTAssertTrue(store.isOpen, "\(route)")
        }
        app.path = [.journeys, .journeyDetail("a"), .events]
        XCTAssertFalse(store.isOpen, "something was opened over it")
        app.path = [.journeys, .journeyDetail("a")]
        XCTAssertTrue(store.isOpen)
        app.page = .explore
        XCTAssertFalse(store.isOpen, "behind another page")
        app.page = .now
        app.searching = true
        XCTAssertFalse(store.isOpen, "under the search")
        app.searching = false
        app.showSettings = true
        XCTAssertFalse(store.isOpen, "under a cover")
        app.showSettings = false
        XCTAssertTrue(store.isOpen)
    }

    /// In a real view: behind another page the asking stops, and back in front it begins anew.
    func testABoardOnTheScreenStopsAskingBehindAnotherPage() async throws {
        struct Board: View {
            let search: SearchStore, asked: () -> Void
            @Environment(AppModel.self) private var app
            var body: some View {
                Color.clear.boardTurns(
                    BoardTurn(stop: "b", isLookedAt: app.isLookedAt(.now, nil, search)),
                    every: 0.02
                ) {} ask: { asked() }
            }
        }
        var asked = 0
        app.page = .now
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window
            .rootViewController = UIHostingController(rootView: Board(search: SearchStore()) { asked += 1 }
                .environment(app!))
        window.isHidden = false
        defer { window.isHidden = true }
        func asks(_ n: Int) async throws {
            for _ in 0 ..< 500 where asked < n { try await Task.sleep(for: .milliseconds(20)) }
        }

        try await asks(3)
        XCTAssertGreaterThanOrEqual(asked, 3)
        app.page = .explore
        try await Task.sleep(for: .milliseconds(500)) // (SwiftUI has seen it)
        let before = asked
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(asked, before, "nobody looks")
        app.page = .now
        try await asks(before + 2)
        XCTAssertGreaterThanOrEqual(asked, before + 2, "it is looked at again")
    }

    /// Back in front after a while: the board says from when it is, until the answer is there.
    func testABoardLeftForAWhileSaysFromWhenItIs() async {
        let stop = AppPlace(id: "8507000", name: "Bern", coordinate: bern.coordinate, kind: .stop), now = AppClock.now
        let old = DeparturesModel(stop: nil, board: [], askedAt: now - 300)
        XCTAssertNil(old.staleNote)
        await old.open(stop, stops: nil)
        XCTAssertEqual(old.staleSince, now - 300)
        XCTAssertNotNil(old.staleNote)
        let fresh = DeparturesModel(stop: nil, board: [], askedAt: now - 30)
        await fresh.open(stop, stops: nil)
        XCTAssertNil(fresh.staleNote, "as old as between two answers")
        let empty = DeparturesModel(stop: nil, board: [], phase: .loading, askedAt: now - 300)
        await empty.open(stop, stops: nil)
        XCTAssertNil(empty.staleNote, "there is nothing yet that could be old")
    }

    /// Online, and the engine does not answer: the board that stays says so too.
    func testAnOldBoardSaysThatItIsOld() async {
        let stop = AppPlace(id: "8507000", name: "Bern", coordinate: bern.coordinate, kind: .stop)
        let model = DeparturesModel(stop: nil, board: [], kante: KanteClient(baseURL: nil))
        XCTAssertNil(model.staleNote)
        await model.load(stop)
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertNotNil(model.staleNote)
        XCTAssertEqual(DeparturesModel.staleNote(since: Date(kante: Fx.noon), isOnline: true), "Departures as of 12:00")
        XCTAssertEqual(
            DeparturesModel.staleNote(since: Date(kante: Fx.noon), isOnline: false),
            "No connection · departures as of 12:00"
        )
    }

    // MARK: Links and saved journeys

    private func link(_ j: Kante_V1_Journey) -> SharedJourney {
        SharedJourney(
            from: JourneyEnd(bern),
            to: JourneyEnd(zurich),
            arriveBy: false,
            at: Int(Fx.at(0)),
            rides: Journey(j).ridesKey
        )
    }
    private func link(to j: Kante_V1_Journey) throws -> URL {
        try RulesDoor.open()
        return try XCTUnwrap(link(j).link)
    }

    func testALinkOpensItsJourneyUntilAnotherTripIsChosen() async throws {
        let b = Fx.direct("b", dep: 40)
        answer(Fx.direct("a", dep: 10), b)
        let opened = await store.open(link: try link(to: b))
        await store.settled()
        XCTAssertTrue(opened)
        XCTAssertEqual(store.selected?.id, "b")
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("b")])
        XCTAssertEqual(store.shared?.rides, Journey(b).ridesKey, "with the line's name, which a link has only a check of")
        XCTAssertEqual([app.from?.name, app.to?.name], ["Kramgasse 12", "Kramgasse 12"])
        XCTAssertNil(store.notice)
        store.planIfNeeded()
        XCTAssertEqual([engine.plans.count, engine.reversed], [1, 2])
        app.to = AppPlace(id: "o", name: "Olten", coordinate: .init(latitude: 47.35, longitude: 7.9), kind: .pin)
        await plan()
        XCTAssertNil(store.shared)
        // a train that does not run any more
        let gone = try link(to: Fx.direct("gone", dep: 20))
        await store.open(link: gone)
        await store.settled()
        XCTAssertTrue(store.isSharedMissing)
        XCTAssertEqual(store.shareShared()?.link, gone)
        XCTAssertEqual(app.path, [.journeys])
        let none = await store.open(link: URL(string: "https://example.org/")!)
        XCTAssertFalse(none)
    }

    /// Rides at another minute, and one that is gone: one plan, and it is said once.
    func testWhatHasChangedInALinkIsSaid() async throws {
        let was = Fx.direct("was", dep: 40), moved = Fx.direct("moved", dep: 42), url = try link(to: was)
        func change(_ now: UInt32?) -> Kante_V1_WantedChange {
            .with { ($0.stop, $0.dep) = ("Bern", Fx.at(40)); if let now { $0.depNow = now } }
        }
        func answer(wanted: String?, _ c: Kante_V1_WantedChange) {
            engine.plan = { _ in .with {
                $0.journeys = [moved]
                $0.choice.offers = [.with { $0.id = "moved" }]
                ($0.choice.best, $0.choice.changes) = ("moved", [c])
                if let wanted { $0.choice.wanted = wanted }
            } }
        }
        answer(wanted: "moved", change(Fx.at(42)))
        await store.open(link: url)
        await store.settled()
        XCTAssertEqual(engine.plans.count, 1)
        XCTAssertEqual(store.notice?.text, "Now leaves Bern at 12:42 instead of 12:40")
        XCTAssertEqual(store.shared?.rides, Journey(moved).ridesKey)
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("moved")])
        store.noticeShown()
        await store.refresh()
        XCTAssertNil(store.notice, "once")
        XCTAssertNotNil(store.shared)
        answer(wanted: nil, change(nil))
        await store.open(link: url)
        await store.settled()
        XCTAssertEqual(store.notice?.text, "The 12:40 from Bern no longer runs.")
        XCTAssertTrue(store.isSharedMissing)
    }

    /// A saved one takes the new minute too, and is the saved one still.
    func testASavedJourneyTakesTheNewMinute() async throws {
        answer(Fx.direct("was", dep: 40))
        await plan()
        store.toggleSaved()
        let e = try XCTUnwrap(store.saved.list(now: engine.now).first), moved = Fx.direct("moved", dep: 42)
        engine.plan = { _ in .with {
            $0.journeys = [moved]
            $0.choice.offers = [.with { $0.id = "moved" }]
            ($0.choice.best, $0.choice.wanted) = ("moved", "moved")
            $0.choice.changes = [.with { ($0.stop, $0.dep, $0.depNow) = ("Bern", Fx.at(40), Fx.at(42)) }]
        } }
        store.open(saved: e)
        await store.settled()
        XCTAssertEqual(store.notice?.text, "Now leaves Bern at 12:42 instead of 12:40")
        XCTAssertTrue(store.isSaved)
        let kept = store.saved.list(now: engine.now)
        XCTAssertEqual(kept.map(\.id), [e.id])
        XCTAssertEqual(kept.map(\.j.rides), [Journey(moved).ridesKey])
    }

    /// It says no rides: a plain search at its time.
    func testAnOldLinkIsASearch() async throws {
        try RulesDoor.open()
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        await store.open(link: URL(string: SharedJourney.webApp + "#r=dtqqrk0~1549ulj~Bern~~Thun~~~7.439~46.949~7.63~46.754")!)
        await store.settled()
        XCTAssertEqual([app.from?.name, app.to?.name], ["Bern", "Thun"])
        XCTAssertEqual([engine.plans.count, engine.reversed], [1, 0])
        XCTAssertEqual(engine.plans.last?.choose.hasWanted, false)
        XCTAssertEqual(store.notice?.text, SharedJourney.Message.older)
        XCTAssertNil(store.shared)
        XCTAssertFalse(store.isSharedMissing)
        XCTAssertEqual(app.path, [.journeys])
    }

    func testTheScreenDoesNotPlanWhileALinkIsRead() async throws {
        let b = Fx.direct("b", dep: 40)
        answer(Fx.direct("a", dep: 10), b)
        await plan()
        let slow = Gate(), url = try link(to: b)
        engine.gate = slow
        var asked = engine.plans.count
        var opening = Task { await store.open(link: url) }
        await turns()
        XCTAssertTrue(store.isReadingLink)
        store.planIfNeeded()
        await store.refresh()
        XCTAssertEqual(store.phase, .loading)
        XCTAssertEqual(engine.plans.count, asked)
        await slow.open()
        _ = await opening.value
        await store.settled()
        XCTAssertFalse(store.isReadingLink)
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("b")])
        // a trip chosen meanwhile is the one that counts
        let slower = Gate()
        engine.gate = slower
        opening = Task { await store.open(link: url) }
        await turns()
        (app.from, app.to) = (bern, zurich)
        engine.gate = nil
        asked = engine.plans.count
        store.planIfNeeded()
        await store.settled()
        XCTAssertEqual(engine.plans.count, asked + 1)
        await slower.open()
        _ = await opening.value
        await store.settled()
        XCTAssertNil(store.shared)
        XCTAssertEqual(engine.plans.count, asked + 1)
    }

    func testAnotherJourneyThanTheLinksIsTheTravellersOwn() async throws {
        let a = Fx.direct("a", dep: 10), b = Fx.direct("b", dep: 40)
        answer(a, b)
        await store.open(link: try link(to: b))
        await store.settled()
        store.select(id: "b")
        XCTAssertNotNil(store.shared)
        store.select(id: "a")
        XCTAssertNil(store.shared)
        store.joinTrip()
        store.leaveJoin()
        await store.settled()
        XCTAssertEqual(store.selected?.id, "a", "back to the one that was to be joined, not to the link's")
        XCTAssertNil(store.shared)
        // the link's is gone: its trip's others are offered, until one is taken
        await store.open(link: try link(to: Fx.direct("gone", dep: 20)))
        await store.settled()
        XCTAssertTrue(store.isSharedMissing)
        store.select(id: "a")
        XCTAssertFalse(store.isSharedMissing)
    }

    func testALinkThatCannotBeRead() async throws {
        let url = try link(to: Fx.direct("b", dep: 40))
        // its places are none, or cannot be asked for: then it is opened with "Try again"
        engine.place = { throw KanteError(reason: .refused) }
        await store.open(link: url)
        XCTAssertEqual(store.notice?.text, SharedJourney.Message.unreadable)
        XCTAssertEqual(store.phase, .idle)
        engine.place = { throw KanteError(reason: .down) }
        engine.isOnline = false
        await store.open(link: url)
        XCTAssertEqual(store.phase, .failed(JourneyTrip.Message.offline))
        XCTAssertTrue(store.canRetry)
        XCTAssertTrue(engine.plans.isEmpty)
        (engine.isOnline, engine.place) = (true, { "Kramgasse 12" })
        answer(Fx.direct("b", dep: 40))
        store.plan()
        await turns()
        await store.settled()
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("b")])
        XCTAssertFalse(store.isReadingLink)
        for bad in ["r=nonsense", "r=a1z141z3~~A~~B~~~7~47~8~47.5", "abc"] {
            store.noticeShown()
            await store.open(link: URL(string: SharedJourney.webApp + "#" + bad)!)
            XCTAssertEqual(store.notice?.text, SharedJourney.Message.unreadable)
            XCTAssertEqual(store.phase, .loaded, "what was on show stays")
        }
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
        // left before the answer came: it does not open again
        answer(Fx.direct("b", dep: 40))
        store.open(saved: e)
        app.path = []
        await store.settled()
        XCTAssertTrue(app.paths.everywhere.isEmpty)
        store.saved.remove(e.id, now: engine.now)
        XCTAssertTrue(SavedJourneyStore(defaults: defaults).list(now: engine.now).isEmpty)
    }

    /// Ski day opens the very journey it speaks of over its page, and back from it leads there, on whichever page and under whatever card that is.
    func testAJourneyOfSkiDayIsOpenedOverIt() async {
        let bern = JourneyEnd(title: "Bern", latitude: 46.949, longitude: 7.439), lift = JourneyEnd(
            title: "Weglosen",
            latitude: 47.02,
            longitude: 8.79
        )
        let under: [SheetRoute] = [.outdoor(.area(.ski, "hoch-ybrig")), .outdoor(.skiDay("hoch-ybrig"))]
        let b = Journey(Fx.direct("b", dep: 40))
        answer(Fx.direct("a", dep: 10), Fx.direct("b", dep: 40))
        app.page = .explore
        app.path = under
        store.open(planned: SharedJourney(from: bern, to: lift, arriveBy: true, at: Int(b.arr), rides: b.ridesKey))
        XCTAssertEqual(app.path, under + [.journeys])
        await store.settled()
        XCTAssertEqual(app.path, under + [.journeys, .journeyDetail("b")])
        XCTAssertEqual(app.to?.name, "Weglosen")
        // on foot: the trip, without a word that a journey is gone
        app.path = under
        store.open(planned: SharedJourney(from: bern, to: lift, arriveBy: true, at: Int(b.arr), rides: ""))
        await store.settled()
        XCTAssertEqual(app.path, under + [.journeys])
        XCTAssertNotEqual(store.notice?.text, SharedJourney.Message.gone)
        // with journeys open under Ski day, back from this one leads to Ski day all the same; the guide of a trip stays where it was
        app.path = [.tracking("a"), .journeys, .journeyDetail("a")] + under
        store.open(planned: SharedJourney(from: bern, to: lift, arriveBy: true, at: Int(b.arr), rides: b.ridesKey))
        await store.settled()
        XCTAssertEqual(app.path, [.tracking("a")] + under + [.journeys, .journeyDetail("b")])
        // a saved one has nothing under it
        app.showJourneys([.journeys])
        app.path = [.outdoor(.area(.ski, "hoch-ybrig")), .journeys]
        app.showJourneys([.journeys, .journeyDetail("b")])
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("b")])
    }

    /// What is over leaves the device at the next start; what is under way, or may be by a clock that is wrong, never does.
    func testAJourneyLongOverIsNotKept() {
        let now = Int(Date().timeIntervalSince1970), hour = 3600
        func entry(_ rides: String, arrives: Int) -> SavedJourney {
            let j = SharedJourney(
                from: JourneyEnd(title: "Bern", latitude: 46.949, longitude: 7.4391),
                to: JourneyEnd(title: "Basel SBB", latitude: 47.5476, longitude: 7.5895),
                arriveBy: false,
                at: now + arrives - hour,
                rides: rides,
                description: rides
            )
            return SavedJourney(id: rides, j: j, dep: now + arrives - hour, arr: now + arrives, t: now * 1000)
        }
        func kept() -> [String] {
            SavedJourneyLog.read(defaults).items.map(\.id)
        }
        defaults.set(
            SavedJourneyLog(items: [
                entry("ic|1", arrives: -30 * hour),
                entry("ic|2", arrives: -3 * hour),
                entry("ic|3", arrives: hour / 2)
            ]).data,
            forKey: SavedJourneyLog.key
        )
        let saved = SavedJourneyStore(defaults: defaults)
        XCTAssertEqual(kept(), ["ic|2", "ic|3"])
        XCTAssertEqual(saved.list(now: Date()).map(\.id), ["ic|3"])
        XCTAssertEqual(
            saved.list(now: Date(timeIntervalSinceNow: Double(-40 * hour))).map(\.id),
            ["ic|1", "ic|2", "ic|3"],
            "the store has them all, as it read them"
        )
        let data = defaults.data(forKey: SavedJourneyLog.key)
        _ = SavedJourneyStore(defaults: defaults)
        XCTAssertEqual(defaults.data(forKey: SavedJourneyLog.key), data, "nothing to write")
        defaults.set(SavedJourneyLog(items: [entry("ic|1", arrives: -30 * hour)]).data, forKey: SavedJourneyLog.key)
        _ = SavedJourneyStore(defaults: defaults)
        XCTAssertNil(defaults.data(forKey: SavedJourneyLog.key))
    }

    // MARK: Joining

    func testJoiningWaitsForAStartAndLeadsBack() async {
        answer(Fx.direct("a", dep: 40))
        await plan()
        XCTAssertTrue(store.canJoin)
        app.location.simulate(bern.coordinate) // (at the friend's start, wherever the simulator was left)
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
        await store.walked()
        XCTAssertEqual(store.timeline?.rides.first?.from.expectedDep, Fx.at(15))
        XCTAssertEqual(store.timeline.map { UInt32($0.end) }, Fx.at(71))
        XCTAssertEqual(engine.walks, 1, "the walk to the platform that moved")
        await store.poll()
        await store.walked()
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

    /// Every departure has left and nobody knows where they are now: nothing is planned from where the iPhone was locked.
    func testAListThatHasGoneWaitsForANewPosition() async {
        func fix(age: Double) {
            app.location.pretend(CLLocation(
                coordinate: bern.coordinate,
                altitude: 0,
                horizontalAccuracy: 8,
                verticalAccuracy: 5,
                timestamp: Date(timeIntervalSinceNow: -age)
            ))
        }
        store.startPace = 0.01
        app.from = nil
        fix(age: 600)
        answer(Fx.direct("a", dep: 10))
        await plan()
        app.path = [.journeys]
        engine.now = Date(kante: Fx.at(11))
        await store.returned()
        await store.settled()
        XCTAssertEqual(engine.plans.count, 1, "the list stays")
        XCTAssertEqual(store.phase, .loaded)
        fix(age: 0)
        await store.returned()
        await store.settled()
        XCTAssertEqual(engine.plans.count, 2)
    }

    /// A fix carries the phone's time, the app may be at another one (a test time, or the phone's clock is off).
    func testAFixIsFreshWhateverTimeTheAppIsAt() async {
        app.from = nil
        app.location.simulate(bern.coordinate)
        engine.now = Date(timeIntervalSinceNow: 5 * 86400)
        engine.plan = { [engine] _ in
            var j = Fx.direct("a", dep: 10)
            let by = UInt32(engine!.now.timeIntervalSince1970) + 600 - j.dep
            (j.dep, j.arr) = (j.dep + by, j.arr + by)
            j.legs = j.legs.map { l in
                var l = l
                if var w = l.walkLeg { (w.dep, w.arr) = (w.dep + by, w.arr + by); l.walk = w }
                if var r = l.rideLeg { (r.from.dep, r.from.aimedDep, r.to.arr, r.to.aimedArr) = (
                    r.from.dep + by,
                    r.from.aimedDep + by,
                    r.to.arr + by,
                    r.to.aimedArr + by
                ); l.ride = r }
                return l
            }
            return .with { $0.journeys = [j] }
        }
        await plan()
        engine.now += 800 // (its train leaves 13 minutes after the plan)
        let asked = Date.now
        await store.returned()
        await store.settled()
        XCTAssertEqual(engine.plans.count, 2)
        XCTAssertLessThan(Date.now.timeIntervalSince(asked), 5, "it waited for a new fix")
    }

    /// Planned from a rough place: once the exact one is known the same trip is planned from there, once.
    func testTheExactStartPlansTheTripAgain() async {
        func fix(_ accuracy: Double) -> CLLocation {
            CLLocation(
                coordinate: bern.coordinate,
                altitude: 0,
                horizontalAccuracy: accuracy,
                verticalAccuracy: 5,
                timestamp: Date()
            )
        }
        app.from = nil
        app.location.pretend(fix(9))
        app.location.changed(.authorizedWhenInUse, isPrecise: false)
        app.location.pretend(fix(4200))
        answer(Fx.direct("a", dep: 10))
        await plan()
        store.planIfNeeded()
        await store.settled()
        XCTAssertEqual(engine.plans.count, 1)
        app.location.changed(.authorizedWhenInUse, isPrecise: true)
        app.location.pretend(fix(9))
        for _ in 0 ..< 2 { store.planIfNeeded(); await store.settled() }
        XCTAssertEqual(engine.plans.count, 2)
    }

    /// The times of the other journeys are those of the plan: back on the list after a while they are asked for again, and nothing moves.
    func testAnOldListIsRefreshedQuietlyOnComingBack() async {
        answer(Fx.direct("a", dep: 30), Fx.direct("b", dep: 40))
        await plan()
        app.path = [.journeys]
        store.select(id: "b")
        let trips = store.tripNumber
        await store.returned()
        XCTAssertEqual(engine.plans.count, 1, "just asked for")
        XCTAssertNil(store.asOf)
        engine.now = Date(kante: Fx.at(5))
        XCTAssertEqual(store.asOf, "12:00")
        app.path = [.journeys, .journeyDetail("b")]
        await store.returned()
        XCTAssertEqual(engine.plans.count, 1, "not while one of them is read")
        app.path = [.journeys]
        await store.returned()
        XCTAssertTrue(store.isRefreshing)
        await store.settled()
        XCTAssertEqual(engine.plans.count, 2)
        XCTAssertNil(store.asOf)
        XCTAssertEqual([store.selected?.id, store.phase == .loaded ? "there" : "gone"], ["b", "there"])
        XCTAssertEqual(store.tripNumber, trips, "the map is not moved")
        // without an answer they stay, and nothing is said but from when they are
        engine.now = Date(kante: Fx.at(10))
        engine.plan = { _ in throw KanteError(reason: .down) }
        await store.returned()
        await store.settled()
        XCTAssertEqual(store.phase, .loaded)
        XCTAssertNil(store.notice)
        XCTAssertEqual(store.asOf, "12:05")
    }

    /// While a trip is followed its journeys are not forgotten by leaving their page.
    func testAFollowedTripOutlivesItsPage() async {
        answer(Fx.direct("a", dep: 10))
        await plan()
        (store.followedID, store.followedTrip) = ("a", store.followed("a"))
        store.close()
        XCTAssertEqual(app.to, zurich)
        XCTAssertEqual(store.selected?.id, "a")
        // another trip, planned meanwhile, does not
        answer(Fx.direct("x", dep: 20))
        app.to = AppPlace(id: "o", name: "Olten", coordinate: .init(latitude: 47.35, longitude: 7.9), kind: .address)
        await plan()
        store.close()
        XCTAssertNil(app.to)
        // and the followed one neither, once it is over
        (app.from, app.to) = (bern, zurich)
        answer(Fx.direct("a", dep: 10))
        await plan()
        (store.followedID, store.followedTrip) = (nil, nil)
        store.close()
        XCTAssertNil(app.to)
        XCTAssertNil(store.selected)
    }

    /// The followed journey is not always in the planner: its trip is known by its ends.
    func testAFollowedTripOutlivesItsPageWithoutItsJourney() async throws {
        answer(Fx.direct("a", dep: 10))
        await plan()
        // the one from on board, while the trip is asked for again with another setting: it is in no list then
        store.showOnboard(.init(journey: Journey(Fx.direct("x", dep: 5)), via: nil))
        (store.followedID, store.followedTrip) = ("x", store.followed("x"))
        XCTAssertNotNil(store.followedTrip)
        engine.gate = Gate()
        store.plan()
        XCTAssertEqual(store.phase, .loading)
        XCTAssertNil(store.journey(id: "x"))
        store.close()
        XCTAssertEqual([app.from, app.to], [bern, zurich])
        await engine.gate?.open()
        await store.settled()
        // it has left: the new list has it no more
        XCTAssertEqual(store.journeys.map(\.id), ["a"])
        store.close()
        XCTAssertEqual(app.to, zurich)
        // planned on from where they are
        app.from = nil
        store.close()
        XCTAssertEqual(app.to, zurich)
        // no answer
        app.from = bern
        engine.plan = { _ in throw KanteError(reason: .down) }
        await plan()
        store.close()
        XCTAssertEqual(app.to, zurich)
        // to there from somewhere else, by hand: another trip
        app.from = AppPlace(id: "o", name: "Olten", coordinate: .init(latitude: 47.35, longitude: 7.9), kind: .address)
        store.close()
        XCTAssertNil(app.to)
    }

    /// Another trip is over with its page also while it is asked for, with the followed one's list still on show.
    func testAnotherTripIsOverWhileItIsAskedFor() async {
        answer(Fx.direct("a", dep: 10))
        await plan()
        (store.followedID, store.followedTrip) = ("a", store.followed("a"))
        engine.gate = Gate()
        app.to = AppPlace(id: "o", name: "Olten", coordinate: .init(latitude: 47.35, longitude: 7.9), kind: .address)
        store.plan()
        XCTAssertNotNil(store.journey(id: "a"))
        store.close()
        XCTAssertNil(app.to)
        await engine.gate?.open()
    }

    func testTheMapDrawsTheTripThatIsFollowed() {
        func followed(_ path: [SheetRoute], selected: Bool = true) -> Bool {
            JourneyMapLayer.showsFollowed(
                path,
                hasSelected: selected
            )
        }
        XCTAssertTrue(followed([.journeys, .journeyDetail("a"), .tracking("a")]))
        XCTAssertTrue(followed([]))
        XCTAssertFalse(followed([.journeys]), "another trip is being looked at")
        XCTAssertTrue(followed([.journeys], selected: false), "which has no journeys yet")
    }

    /// "Show on the map", and closed there: back to the page it came from, with the trip.
    func testATripClosedOnTheMapGoesBackToItsPage() async {
        app.page = .now
        app.path = [.journeys, .journeyDetail("a")]
        app.showOnMap()
        XCTAssertEqual(app.page, .map)
        app.closeTrip()
        XCTAssertEqual(app.page, .now)
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("a")])
        XCTAssertTrue(app.mapPath.isEmpty)
        XCTAssertEqual(app.to, zurich)
        // one that was opened over the map is over
        app.page = .map
        app.open(.journeys)
        XCTAssertTrue(app.paths[.now].isEmpty, "one trip at a time")
        app.closeTrip()
        XCTAssertEqual(app.page, .map)
        XCTAssertTrue(app.mapPath.isEmpty)
        XCTAssertNil(app.to)
    }

    func testComingBackAsksForTheLiveTimesAtOnce() async {
        answer(Fx.direct("a", dep: 10))
        await plan()
        engine.trip = { r in .with { $0.tripID = r.id; $0.serviceDate = r.date; $0.liveInfo.state = .observed } }
        app.path = [.journeys]
        engine.isOnline = false
        await store.returned()
        XCTAssertNil(store.timeline?.rides.first?.live.first?.trip)
        engine.isOnline = true
        await store.cameOnline()
        XCTAssertNotNil(store.timeline?.rides.first?.live.first?.trip)
    }

    /// The app was left while it planned: the plan has failed by the time they are back, or does so then, and is made again.
    func testAPlanThatFailedMeanwhileIsMadeAgain() async {
        engine.plan = { _ in throw KanteError(reason: .down) }
        await plan()
        answer(Fx.direct("a", dep: 10))
        await store.returned()
        await store.settled()
        XCTAssertEqual(store.selected?.id, "a")

        let gate = Gate()
        engine.gate = gate
        engine.plan = { _ in throw KanteError(reason: .down) }
        store.clear()
        store.plan()
        await turns()
        XCTAssertEqual(store.phase, .loading)
        let store = store!, back = Task { await store.returned() }
        await turns()
        engine.gate = nil
        answer(Fx.direct("b", dep: 40))
        await gate.open()
        await back.value
        await store.settled()
        XCTAssertEqual(store.selected?.id, "b")
        XCTAssertEqual(engine.plans.count, 4)

        // what trying again does not help is left alone
        engine.plan = { _ in throw KanteError(reason: .off) }
        await plan()
        let asked = engine.plans.count
        await store.returned()
        await store.settled()
        XCTAssertEqual(engine.plans.count, asked)
    }

    func testAPlanWithoutAnAnswerLeavesTheJourneysThere() async {
        answer(Fx.direct("a", dep: 10))
        await plan()
        engine.now = Date(kante: Fx.at(11))
        engine.isOnline = false
        await store.returned()
        XCTAssertEqual(engine.plans.count, 1, "not without a network")
        engine.isOnline = true
        engine.plan = { _ in throw KanteError(reason: .down) }
        XCTAssertFalse(store.isAutomatic)
        await store.returned()
        await store.settled()
        XCTAssertTrue(store.isAutomatic, "nobody asked for it: it is not felt")
        XCTAssertEqual(engine.plans.count, 2)
        XCTAssertEqual(store.phase, .loaded)
        XCTAssertEqual(store.selected?.id, "a")
        XCTAssertEqual(store.notice?.text, "Couldn’t replan. Your journey stays as it was.")
        await store.refresh()
        XCTAssertFalse(store.isAutomatic, "pulled to refresh")
        XCTAssertEqual(store.phase, .loaded)
        // a new trip has nothing to go back to, and is tried again with the network
        await plan()
        XCTAssertNotEqual(store.phase, .loaded)
        XCTAssertTrue(store.canRetry)
        answer(Fx.direct("b", dep: 40))
        await store.cameOnline()
        await store.settled()
        XCTAssertTrue(store.isAutomatic)
        XCTAssertEqual(store.selected?.id, "b")
    }

    /// "Replan" while journey `id` is followed.
    private func replan(_ id: String, here: CLLocationCoordinate2D?, been: Int = 0) throws {
        let trip = try XCTUnwrap(store.followed(id)), t = try XCTUnwrap(store.timelines[id])
        store.replan(
            trip
                .ahead(on: t, place: here.map { _ in
                    StepPlace(i: 1, kmIn: 1)
                }, here: here, been: been, now: engine.now.timeIntervalSince1970),
            isFromHere: here != nil
        )
    }

    func testReplanningLeavesNowFromHere() async throws {
        store.via = JourneyVia(place: JourneyEnd(title: "Pin", latitude: 47, longitude: 7.5), stayS: 600)
        store.query = JourneyTimeQuery(arriveBy: true, date: Date(kante: Fx.at(70)))
        answer(Fx.direct("a", dep: 10))
        await plan()
        app.location.locationManager(
            CLLocationManager(),
            didUpdateLocations: [CLLocation(latitude: 47.1, longitude: 7.6)]
        )
        await turns()
        // no answer: all of the trip is as it was
        engine.plan = { _ in throw KanteError(reason: .down) }
        try replan("a", here: .init(latitude: 47.1, longitude: 7.6))
        await store.settled()
        XCTAssertEqual(store.phase, .loaded)
        XCTAssertEqual(app.from, bern)
        XCTAssertTrue(store.query.arriveBy)
        XCTAssertNotNil(store.via)
        XCTAssertTrue(store.wentBack)
        answer(Fx.direct("b", dep: 40))
        try replan("a", here: .init(latitude: 47.1, longitude: 7.6))
        await store.settled()
        XCTAssertNil(app.from)
        XCTAssertTrue(store.query.isNow)
        XCTAssertEqual(engine.plans.last?.hasTime, false)
        XCTAssertEqual(store.selected?.id, "b")
        XCTAssertFalse(store.wentBack)
        XCTAssertNotNil(store.via, "they have not said that they have been there")
        // without GPS it starts where it did
        app.from = bern
        await plan()
        try replan("b", here: nil, been: 1)
        await store.settled()
        XCTAssertEqual(app.from, bern)
        XCTAssertNil(store.via)
    }

    /// The engine answers that there is no way through the new stop: what is followed stays on the page, as without an answer.
    func testAFollowedTripStaysOnThePageWhereThereIsNoOtherWay() async throws {
        answer(Fx.direct("a", dep: 10))
        await plan()
        let trip = try XCTUnwrap(store.followed("a"))
        engine.plan = { _ in .init() }
        store.replan(
            trip.by([JourneyVia(place: JourneyEnd(title: "Pin", latitude: 47, longitude: 7.5), stayS: 600)]),
            isFromHere: false
        )
        await store.settled()
        XCTAssertTrue(store.wentBack)
        XCTAssertEqual(store.phase, .loaded)
        XCTAssertEqual(store.all.map(\.id), ["a"])
        XCTAssertNil(store.via)
        XCTAssertEqual(store.notice?.text, "Couldn’t replan. Your journey stays as it was.")
        // (pulled to refresh there is nothing to stay with)
        await store.refresh()
        XCTAssertFalse(store.wentBack)
    }

    /// The traveller has closed the trip, or is planning another one, while it is followed: the new way still goes where they are going.
    func testAFollowedTripIsPlannedOnWhateverIsOnThePage() async throws {
        let stay = JourneyVia(place: JourneyEnd(title: "Pin", latitude: 47, longitude: 7.5), stayS: 600),
            here = CLLocationCoordinate2D(
                latitude: 47.1,
                longitude: 7.6
            )
        store.via = stay
        answer(Fx.direct("a", dep: 10))
        await plan()
        let trip = try XCTUnwrap(store.followed("a"))
        XCTAssertEqual(trip.from, JourneyEnd(bern))
        XCTAssertFalse(trip.startsHere)
        XCTAssertEqual(trip.via, stay)
        app.location.locationManager(
            CLLocationManager(),
            didUpdateLocations: [CLLocation(latitude: 47.1, longitude: 7.6)]
        )
        await turns()
        var next = trip
        (next.from, next.startsHere) = (JourneyEnd(title: JourneyEnd.yourLocation, at: here), true)
        // closed; and without an answer it stays so
        store.end()
        app.settings.settings.stepFree = true // (chosen on the way)
        XCTAssertNil(store.followed("a"))
        engine.plan = { _ in throw KanteError(reason: .down) }
        store.replan(next, isFromHere: true)
        await store.settled()
        XCTAssertTrue(store.wentBack)
        XCTAssertNil(app.to)
        XCTAssertNil(store.via)
        XCTAssertEqual(store.phase, .idle)
        // the same with an answer, from another trip's journeys as well
        for other in [nil, bern] {
            app.to = other
            answer(Fx.direct("x", dep: 20))
            await plan()
            answer(Fx.direct("b", dep: 40))
            store.replan(next, isFromHere: true)
            await store.settled()
            XCTAssertEqual(store.selected?.id, "b")
            XCTAssertEqual(app.to.map { JourneyEnd($0) }, trip.to)
            XCTAssertNil(app.from)
            XCTAssertEqual(store.via, stay)
            let asked = try XCTUnwrap(engine.plans.last)
            XCTAssertEqual(Double(asked.to.pos.latE7) / 1e7, zurich.latitude, accuracy: 1e-6)
            XCTAssertEqual(asked.options.stairs, .never, "with the settings as they are now")
            XCTAssertEqual(asked.via.first?.stayS, 600)
        }
    }

    /// What is being planned on the page is asked for again where the followed trip gets no answer.
    func testAPlanUnderWayIsNotLostToAReplanWithoutAnAnswer() async throws {
        answer(Fx.direct("a", dep: 10))
        await plan()
        let trip = try XCTUnwrap(store.followed("a")), other = AppPlace(
            id: "o",
            name: "Olten",
            coordinate: .init(latitude: 47.35, longitude: 7.9),
            kind: .address
        )
        app.to = other
        store.plan()
        XCTAssertEqual(store.phase, .loading)
        let zurich = zurich
        engine.plan = { r in
            if abs(Double(r.to.pos.latE7) / 1e7 - zurich.latitude) < 1e-6 { throw KanteError(reason: .down) }
            return .with { $0.journeys = [Fx.direct("x", dep: 20)] }
        }
        store.replan(trip, isFromHere: false)
        await store.settled()
        XCTAssertTrue(store.wentBack)
        await store.settled()
        XCTAssertEqual(app.to, other)
        XCTAssertEqual(store.selected?.id, "x")
    }

    /// "Update route" with another trip on the page: the followed one is back, and no journey of the other beside it.
    func testTheJourneyFromOnBoardIsOfTheFollowedTrip() async throws {
        answer(Fx.direct("a", dep: 10))
        await plan()
        let trip = try XCTUnwrap(store.followed("a"))
        app.to = AppPlace(id: "o", name: "Olten", coordinate: .init(latitude: 47.35, longitude: 7.9), kind: .address)
        await plan()
        store.showOnboard(.init(journey: Journey(Fx.direct("x", dep: 5)), via: nil), of: trip)
        XCTAssertEqual(app.to.map { JourneyEnd($0) }, trip.to)
        XCTAssertEqual(store.all.map(\.id), [])
        let t = try XCTUnwrap(store.timelines["x"])
        XCTAssertEqual(t.destination, zurich.shownName)
        let kept = store.keepable(t, of: trip)
        XCTAssertEqual(kept.to, trip.to)
        XCTAssertEqual(kept.from, trip.from)
    }

    func testTheCopyHelpsAfterALaunchWhereTheEngineCannotBeReached() async {
        answer(Fx.direct("a", dep: 10))
        await plan()
        store.keepCopy()
        engine.plan = { _ in throw KanteError(reason: .down) }
        await plan()
        XCTAssertNil(store.copy, "a new plan is no return to the journey")
        store = newStore()
        await plan()
        XCTAssertEqual(store.copy?.rides.first?.line, "IC 8")
        store.query = JourneyTimeQuery(arriveBy: false, date: Date(kante: Fx.at(30)))
        await plan()
        XCTAssertNil(store.copy, "another trip")
        // the trip is left: the copy goes with it
        answer(Fx.direct("a", dep: 10))
        store = newStore()
        await plan()
        store.keepCopy()
        store.clear()
        XCTAssertNil(defaults.data(forKey: JourneyCopy.key))
    }

    func testAShareIsForAll() async throws {
        try RulesDoor.open()
        answer(Fx.direct("a", dep: 10))
        await plan()
        engine.isOnline = false
        let link = store.share(store.selected!)
        XCTAssertEqual(link?.link?.absoluteString.hasPrefix(SharedJourney.webApp + "#"), true, "no network is needed")
        XCTAssertEqual(link?.text.hasPrefix("Home to Work: 12:07 – 13:06 · IC 8"), true, link?.text ?? "")
    }

    /// "Last connection" in the time sheet.
    func testTheLastConnectionOfAnEvening() async throws {
        XCTAssertTrue(store.hasLastConnection)
        let minute = Int(try XCTUnwrap(SwissTime.moment(date: "2026-12-09", time: "00:31")).timeIntervalSince1970) /
            60 -
            Int(Fx.noon) / 60
        var night = Fx.direct("last", dep: minute)
        night.dep = Fx.at(minute - 3, 40)
        engine.plan = { _ in .with { $0.journeys = [Fx.direct("early", dep: 60), night] } }
        let last = try await store.lastDeparture(on: "2026-12-08")
        XCTAssertEqual(last.map(SwissTime.date), "2026-12-09", "the evening goes on past midnight")
        XCTAssertEqual(last, Date(kante: Fx.at(minute - 3)), "to the minute, as the wheels have it")
        let asked = try XCTUnwrap(engine.plans.last)
        XCTAssertTrue(asked.arriveBy)
        XCTAssertEqual(asked.to.pos.coordinate.latitude, zurich.coordinate.latitude, accuracy: 0.001)

        engine.plan = { _ in throw KanteError(reason: .refused, code: 5) }
        let none = try await store.lastDeparture(on: "2026-12-08")
        XCTAssertNil(none)
        engine.plan = { _ in throw KanteError(reason: .down) }
        do { _ = try await store.lastDeparture(on: "2026-12-08"); XCTFail("not said") } catch {}

        store.vias = [JourneyVia(place: JourneyEnd(bern), stayS: 0)]
        XCTAssertFalse(store.hasLastConnection, "with a stop on the way it is not looked for")
        store.vias = []
        app.to = nil
        XCTAssertFalse(store.hasLastConnection)
    }
}
