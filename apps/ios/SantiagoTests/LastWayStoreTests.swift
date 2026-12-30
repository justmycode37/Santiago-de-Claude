import CoreLocation
import UserNotifications
import XCTest
@testable import Santiago

/// The last way home from end to end: what is asked, shown, said and booked; the engine and iOS's notifications answer from the test.
@MainActor
final class LastWayStoreTests: XCTestCase {
    private nonisolated final class Engine: @unchecked Sendable {
        private let lock = NSLock()
        private var _asked: [Kante_V1_PlanRequest] = [], _answer: Result<[Kante_V1_Journey], KanteError> = .success([])
        var asked: [Kante_V1_PlanRequest] { lock.withLock { _asked } }
        var answer: Result<[Kante_V1_Journey], KanteError> {
            get { lock.withLock { _answer } } set { lock.withLock { _answer = newValue } }
        }
        var engine: JourneyEngine {
            JourneyEngine(known: { nil }, ready: { nil }, plan: { r in
                let found = try self.lock.withLock { self._asked.append(r); return self._answer }.get()
                return Fx.chosen(.with { $0.journeys = found }, for: r)
            }, walk: { _ in throw KanteError(reason: .down) }, trip: { _ in throw KanteError(reason: .down) })
        }
    }
    private final class Notices: NoticeCenter {
        private(set) var pending: [String: UNNotificationRequest] = [:]
        var may = true
        func attach(_ d: UNUserNotificationCenterDelegate, categories: Set<UNNotificationCategory>) {}
        func name(_ categories: Set<UNNotificationCategory>) {}
        func isDenied() async -> Bool {
            !may
        }
        func authorize() async -> Bool {
            may
        }
        func add(_ r: UNNotificationRequest) {
            pending[r.identifier] = r
        }
        func book(_ r: UNNotificationRequest) async {
            add(r)
        }
        func remove(_ ids: [String]) {
            for id in ids { pending[id] = nil }
        }
        func pendingIDs() async -> [String] {
            Array(pending.keys)
        }
        var body: String? { pending[LastWayReminder.id]?.content.body }
    }

    private var app: AppModel!, search: SearchStore!, live: LiveServices!, store: LastWayStore!,
                defaults: UserDefaults!,
                run: Task<
                    Void,
                    Never
                >?
    private let engine = Engine(), notices = Notices(), suite = "last-way-store-tests"
    private var now = Date.now, isOnline = true, place = LastWayStore.Place(), goal: LatLon?, said: [String] = []
    private let here = LatLon(lat: 46.95, lon: 7.44), home = LatLon(lat: 46.75, lon: 7.63)

    override func setUp() async throws {
        try RulesDoor.open()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil))
        search = SearchStore(history: SearchHistory(defaults: defaults), saved: SavedPlaces(defaults: defaults))
        search.saved.setRole(
            .home,
            HistoryPlace(
                title: "Home street",
                sub: "",
                kind: "address",
                origin: "address",
                lat: home.lat,
                lon: home.lon
            )
        )
        live = LiveServices(app: app, notices: notices, defaults: defaults)
        now = at("22:00")
        place.here = here
        // (the simulator's own position is none of these tests')
        app.location.pretend(CLLocation(
            coordinate: here.coordinate,
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: AppClock.now
        ))
        engine.answer = .success([way("23:47"), way("00:11")])
        store = LastWayStore(
            app: app,
            search: search,
            live: live,
            engine: engine.engine,
            now: { [unowned self] in now },
            online: { [unowned self] in isOnline },
            place: { [unowned self] in place },
            goal: { [unowned self] in goal },
            say: { [unowned self] in said.append($0) }
        )
    }
    override func tearDown() async throws {
        run?.cancel()
        await run?.value
        defaults.removePersistentDomain(forName: suite)
    }

    /// Of tonight: the reminder's own clock is the phone's, so the evening is one that is still to come.
    private lazy var date = SwissTime.date(Date.now.addingTimeInterval(86400))
    private func at(_ time: String) -> Date {
        let day = SwissTime.moment(date: date, time: "12:00")!
        return SwissTime.moment(date: time < "04" ? SwissTime.date(day.addingTimeInterval(86400)) : date, time: time)!
    }
    /// A 10 min walk to its stop.
    private func way(_ ride: String) -> Kante_V1_Journey {
        let t = at(ride).kanteSeconds
        return Fx.journey(
            ride,
            [
                Fx.walk(.access, dep: t - 600, arr: t),
                Fx.ride(
                    "trip-\(ride)",
                    line: Fx.s3,
                    headsign: "Thun",
                    from: Fx.call(1, "Bern", dep: t),
                    to: Fx.call(9, "Thun", arr: t + 1800)
                )
            ]
        )
    }
    private func open() async {
        run = Task { await store.run() }; await until("it looks") { store.needsPlace }
    }
    private func look() {
        store.look()
    }

    func testAskedOnceShownAndSaidWhenItIsNear() async {
        await open()
        await until("it is known") { store.here != nil }
        XCTAssertEqual(store.here?.leave, at("00:01").timeIntervalSince1970)
        XCTAssertEqual(store.here?.stop, "Bern")
        look()
        XCTAssertEqual(engine.asked.count, 1)
        XCTAssertEqual(engine.asked[0].arriveBy, true)
        XCTAssertEqual(said, [])
        now = at("23:31")
        look()
        XCTAssertEqual(said, ["Last way home: leave by 00:01"])
        look()
        XCTAssertEqual(said.count, 1)
    }

    func testAskedAnewWithOtherPreferences() async {
        await open()
        await until("it is known") { store.here != nil }
        XCTAssertFalse(engine.asked[0].choose.lessWalking)
        app.settings.settings.lessWalking = true
        look()
        await until("it is asked again") { engine.asked.count == 2 }
        await until("it is known again") { store.here != nil }
        XCTAssertEqual(engine.asked.map(\.choose.lessWalking), [false, true])
        look()
        XCTAssertEqual(engine.asked.count, 2)
    }

    func testNothingIsAskedWithoutAnEveningAHomeOrAPlace() async {
        now = at("16:59")
        run = Task { await store.run() }
        await Task.yield()
        look()
        XCTAssertFalse(store.needsPlace)
        now = at("22:00")
        place.here = nil
        look()
        search.saved.remove(search.saved.get(.home)!.id)
        place.here = here
        look()
        place.here = home
        look()
        await Task.yield()
        XCTAssertEqual(engine.asked.count, 0)
        XCTAssertNil(store.here)
    }

    func testOutOfSightNothingIsAsked() async {
        look()
        await Task.yield()
        XCTAssertEqual(engine.asked.count, 0)
    }

    func testNoLineWhereItIsNearEnoughToWalk() async {
        engine.answer = .success([])
        await open()
        await until("it was asked") { engine.asked.count == 1 }
        XCTAssertNil(store.here)
    }

    func testTheReminderIsBookedMovedAndTakenBack() async throws {
        await open()
        await until("it is known") { store.here != nil }
        let way = try XCTUnwrap(store.here), isSet = await live.reminders.remind(of: way)
        XCTAssertTrue(isSet)
        XCTAssertEqual(notices.body, "Leave by 00:01 for the S3 at 00:11 from Bern. As of 22:00.")
        XCTAssertNotNil(
            ReminderCenter(center: notices, defaults: defaults, now: { Date.now.timeIntervalSince1970 }).lastWay,
            "known after a restart"
        )
        // (the last one is cancelled)
        engine.answer = .success([self.way("23:47")])
        now = at("22:11")
        look()
        await until("it has moved") { notices.body == "Leave by 23:37 for the S3 at 23:47 from Bern. As of 22:11." }
        // (on the way home)
        place = .init(here: here, destination: home, isUnderWay: true)
        look()
        XCTAssertNil(notices.body)
        XCTAssertNil(live.reminders.lastWay)
    }

    func testTheReminderGoesWhereThereIsNoLastWayAnyMore() async throws {
        await open()
        await until("it is known") { store.here != nil }
        _ = await live.reminders.remind(of: try XCTUnwrap(store.here))
        // (elsewhere; no answer says nothing)
        engine.answer = .failure(KanteError(reason: .down))
        place.here = LatLon(lat: 46.96, lon: 7.44)
        look()
        await until("no answer") { store.here == nil }
        XCTAssertNotNil(notices.body)
        engine.answer = .success([])
        now = at("22:02")
        look()
        await until("it is taken back") { notices.body == nil }
        XCTAssertNil(live.reminders.lastWay)
        look()
        XCTAssertEqual(
            said,
            ["No way home is found any more tonight. Your reminder is off."],
            "who counts on it hears of it, once"
        )
    }

    func testWhereItsTrainIsCancelledAndTheOneBeforeHasLeftItIsSaid() async throws {
        await open()
        await until("it is known") { store.here != nil }
        _ = await live.reminders.remind(of: try XCTUnwrap(store.here))
        engine.answer = .success([way("23:20")])
        now = at("23:25")
        look()
        await until("it is said") { !said.isEmpty }
        look()
        XCTAssertNil(notices.body)
        XCTAssertEqual(said, ["The last way home has already left, at 23:20"])
    }

    func testTheReminderGoesWithTheHomeItWasFor() async throws {
        await open()
        await until("it is known") { store.here != nil }
        _ = await live.reminders.remind(of: try XCTUnwrap(store.here))
        look()
        XCTAssertNotNil(notices.body)
        // (no answer for the new one)
        engine.answer = .failure(KanteError(reason: .down))
        search.saved.setRole(
            .home,
            HistoryPlace(
                title: "New street",
                sub: "",
                kind: "address",
                origin: "address",
                lat: home.lat,
                lon: home.lon + 0.1
            )
        )
        look()
        XCTAssertNil(notices.body)
        XCTAssertNil(live.reminders.lastWay)
    }

    func testAtHomeThePositionIsNotKeptFresh() async {
        await open()
        place.here = home
        look()
        XCTAssertFalse(store.needsPlace)
        // (it runs out)
        place.here = nil
        now = at("22:09")
        look()
        XCTAssertFalse(store.needsPlace)
        now = at("22:10")
        look()
        XCTAssertTrue(store.needsPlace, "now and then it looks whether they have gone out")
        place.here = home
        look()
        XCTAssertFalse(store.needsPlace)
        place.here = here
        look()
        XCTAssertTrue(store.needsPlace)
    }

    func testNoReminderWhereNotificationsAreOff() async throws {
        notices.may = false
        let isSet = await live.reminders.remind(of: LastWay(
            leave: now.timeIntervalSince1970 + 7200,
            ride: now.timeIntervalSince1970 + 7800,
            from: here,
            asked: now.timeIntervalSince1970
        ))
        XCTAssertFalse(isSet)
        XCTAssertNil(live.reminders.lastWay)
    }

    func testATapPlansItInTime() async throws {
        await open()
        await until("it is known") { store.here != nil }
        XCTAssertNil(search.app, "no page is there yet: the notification has started the app")
        live.openLastWay?()
        XCTAssertEqual(app.to?.coordinate.latitude ?? 0, home.lat, accuracy: 0.001)
        XCTAssertNil(app.from)
        XCTAssertEqual(app.journeys.query.date, at("00:01"))
        XCTAssertFalse(app.journeys.query.arriveBy)
    }

    func testFromWhereAJourneyGoes() async {
        goal = here
        // (live times have given the journey another id than the page was opened with)
        let journey = Journey(way("22:20"))
        let watching = Task { await store.watchThere { (journey.id, self.at("22:30").timeIntervalSince1970) } }
        await until("the way back is known") { store.there != nil }
        XCTAssertEqual(store.there(journey)?.leave, at("00:01").timeIntervalSince1970)
        // (a journey to somewhere else: nothing is known of there yet)
        goal = LatLon(lat: 46.85, lon: 7.5)
        engine.answer = .failure(KanteError(reason: .down))
        let before = engine.asked.count
        store.lookThere("other", end: at("22:30").timeIntervalSince1970)
        XCTAssertNil(store.there)
        await until("it is asked for") { engine.asked.count > before }
        watching.cancel()
        await watching.value
        XCTAssertNil(store.there)
        let asked = engine.asked.count
        store.lookThere("k", end: at("15:00").timeIntervalSince1970)
        XCTAssertNil(store.there, "it is there in the afternoon")
        XCTAssertEqual(engine.asked.count, asked)
    }

    private func until(_ what: String, _ isSo: () -> Bool, line: UInt = #line) async {
        for _ in 0 ..< 400 where !isSo() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isSo(), what, line: line)
    }
}
