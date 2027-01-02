import CoreLocation
import MapKit
import SwiftUI
import UserNotifications
import XCTest
@testable import Santiago

private extension MapModel {
    /// The map is open, as its page says it. (The app itself starts on Now, and nobody sees the map before there is such a page.)
    func opened() {
        (isAway, isCovered) = (false, false)
    }
}

/// Following a journey with its reminders, from one journey to the next and over the end of the app; the engine and iOS's notifications
/// answer from the test.
@MainActor
final class LiveSessionTests: XCTestCase {
    /// The engine: every ride is cancelled, by its word; it answers when it is let.
    private actor Rides {
        private var waiting: [CheckedContinuation<Void, Never>] = [], isOpen = false
        private(set) var asked: [String] = []
        func trip(_ r: Kante_V1_TripRequest) async -> Kante_V1_Trip {
            asked.append(r.id)
            if !isOpen { await withCheckedContinuation { waiting.append($0) } }
            return others[r.id] ?? told ?? .with { $0.tripID = r.id; $0.serviceDate = r.date; $0.cancelled = true }
        }
        private var told: Kante_V1_Trip?
        /// From now on it says this of every ride.
        func tell(_ t: Kante_V1_Trip) {
            told = t
        }
        private var others: [String: Kante_V1_Trip] = [:]
        /// And this of the ride it is.
        func tellOfItself(_ t: Kante_V1_Trip) {
            others[t.tripID] = t
        }
        /// Answers what was asked until now.
        func answer() {
            waiting.forEach { $0.resume() }; waiting = []
        }
        func open() {
            isOpen = true; answer()
        }
        /// Answers only what was asked last.
        func answerLast() {
            waiting.popLast()?.resume()
        }
    }

    /// The engine on the phone: every plan reaches it, also when a followed trip is restored.
    private nonisolated final class Device: EngineSession {
        private var tasks: [EngineTask] = []
        func front(_ on: Bool, _ now: Int64) {
            tasks.append(.state(on ? .open : .closed))
        }
        func next(_ now: Int64) -> EngineTask {
            tasks.isEmpty ? .wait(till: -1) : tasks.removeFirst()
        }
        func ask(_ id: UInt64, _ method: String, _ request: Data, alone: Bool, _ now: Int64) {
            let answer: Data?
            switch method {
            case "Plan":
                guard let r = try? Kante_V1_PlanRequest(serializedBytes: request) else {
                    return tasks.append(.said(id, .none))
                }
                Wire.plans.append(r)
                guard !Wire.hasNoPlan else { return tasks.append(.said(id, .none)) }
                answer = try? Fx.chosen(.with {
                    $0.journeys = Wire.knowsNoWay ? [] : [Wire.journey]
                    $0.onward = #"{"arrival":\#(Wire.journey.arr)000,"exit":2}"#
                }, for: r).serializedData()
            case "GetTrip":
                answer = try? Wire.trip?.serializedData()
            case "Refresh":
                answer = Wire.trip.flatMap { t in
                    (try? Kante_V1_RefreshRequest(serializedBytes: request)).flatMap {
                        try? SaidStandIn.refresh($0.journeys, [t]).serializedData()
                    }
                }
            case "Vehicles":
                guard let b = (try? Kante_V1_VehiclesRequest(serializedBytes: request))?.bbox else {
                    return tasks.append(.said(id, .none))
                }
                Wire.boxes.append(LiveBox(
                    south: b.southWest.coordinate.latitude, west: b.southWest.coordinate.longitude,
                    north: b.northEast.coordinate.latitude, east: b.northEast.coordinate.longitude
                ))
                answer = try? Wire.vehicles?.serializedData()
                if answer == nil { Wire.vehiclesFailed += 1 }
            case "Around":
                Wire.looks += 1
                answer = try? Wire.around?.serializedData()
            default: answer = nil
            }
            tasks.append(.said(id, answer.map { .done($0, isLive: true) } ?? .none))
        }
        func again(online: Bool, _ now: Int64) {}
        func memoryIsShort(_ now: Int64) {}
        func prepare(_ request: Data, wakes: Bool, _ now: Int64) {}
        func cancel(_ id: UInt64, _ now: Int64) {}
        func room(memory: Bool, storage: Bool) {}
        func got(_ id: UInt64, _ file: EngineFile, _ now: Int64) {}
    }

    /// The server, which has nothing for a trip: the phone answers.
    private nonisolated final class Wire: URLProtocol {
        nonisolated(unsafe) static var journey = Kante_V1_Journey() // (set before anything is asked)
        nonisolated(unsafe) static var trip: Kante_V1_Trip? // (nil: no internet for that either)
        nonisolated(unsafe) static var vehicles: Kante_V1_VehiclesResponse?
        nonisolated(unsafe) static var around: Kante_V1_AroundResponse? // (the vehicles they may be in)
        nonisolated(unsafe) static var looks = 0 // (so many questions for those)
        nonisolated(unsafe) static var boxes: [LiveBox] = [] // (where they were asked for)
        nonisolated(unsafe) static var vehiclesFailed = 0 // (so many questions for them)
        nonisolated(unsafe) static var plans: [Kante_V1_PlanRequest] = [] // (what it was asked for)
        nonisolated(unsafe) static var hasNoPlan = false
        nonisolated(unsafe) static var knowsNoWay = false // (it answers, with no journey)

        override class func canInit(with request: URLRequest) -> Bool {
            true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }
        override func stopLoading() {}
        override func startLoading() {
            let method = request.url?.lastPathComponent ?? ""
            if method != "GetMeta", method != "GetFormation" { XCTFail("Local request reached the wire: \(method)") }
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
    }

    private var app: AppModel! { didSet { apps.append(app) } }
    /// All of a test's: what a store still has under way needs its app, which outside of tests goes on as long as the process.
    private var apps: [AppModel] = []
    private var notices: FakeNotices!, rides: Rides!, defaults: UserDefaults!, reminders: ReminderCenter!,
                tracking: TrackingStore!
    private let suite = "live-session-tests"
    /// When the test began. (XCTest makes the tests' objects long before: all of them at the start of the run.)
    private var now = 0.0
    private var device: LocalEngine!

    override func setUp() async throws {
        try RulesDoor.open()
        now = AppClock.now.timeIntervalSince1970
        device = LocalEngine(.init(
            server: URL(string: "https://engine.test")!,
            folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString),
            session: { _, _ in Device() },
            get: { _, _ in XCTFail("Unexpected download"); throw URLError(.notConnectedToInternet) }
        ))
        await device.isInFront(true)
        await until("the device engine opens") { self.device.isReady }
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        app = made()
        app.location.beExact()
        app.map.opened()
        fromHereToZug()
        (notices, rides) = (FakeNotices(), Rides())
        restart()
    }
    private func fromHereToZug(_ east: Double = 20_000) {
        app.to = AppPlace(id: "z", name: "Zug", coordinate: Town.at(east, 0), kind: .address)
        // (the simulator's own position, where it may tell it, is none of the trip's)
        app.location.pretend(CLLocation(
            coordinate: Town.at(0, 0),
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: Date(timeIntervalSinceNow: -3600)
        ))
    }
    /// Its page finds no way through a real station: that would hang on what the simulator has, or on the network.
    private func made() -> AppModel {
        AppModel(
            settings: SettingsStore(defaults: defaults),
            kante: KanteClient(baseURL: nil),
            stations: StationWalks { _ in throw KanteError(reason: .off) }
        )
    }
    override func tearDown() async throws {
        shownIn = nil
        tracking.stop()
        await rides.open()
        app.journeys.clear()
        // (XCTest keeps this object, and with it the apps, to the end of the run)
        apps.forEach { $0.map.end() }
        defaults.removePersistentDomain(forName: suite)
    }

    /// The app as it starts, with what was kept.
    /// - Parameters:
    ///   - reopen: what comes of looking for the kept journey
    ///   - ways: those through the 3D stations
    ///   - walk: the engine's
    ///   - isDown: the engine is not reached for the rides
    private func restart(
        reopen: ((KeptTrip) async -> JourneyStore.Reopened)? = nil,
        ways: @escaping (Set<StationAsk>) async -> [StationAsk: StationWay] = { _ in [:] },
        walk: @escaping @Sendable (Kante_V1_WalkRequest) async throws -> Kante_V1_Walk = { _ in
            throw KanteError(reason: .down)
        },
        online: @escaping () -> Bool = { true },
        isDown: Bool = false
    ) {
        let rides = rides!, clock = EngineClock()
        reminders = ReminderCenter(center: notices, defaults: defaults, now: { clock.now() })
        let engine = JourneyEngine(
            known: { nil },
            ready: { nil },
            plan: { _ in throw KanteError(reason: .down) },
            walk: walk,
            trip: { r in
                if isDown { throw KanteError(reason: .down) }
                return await rides.trip(r)
            }
        )
        tracking = TrackingStore(
            app: app,
            live: LiveVehiclesStore(app: app, clock: clock),
            reminders: reminders,
            clock: clock,
            engine: engine,
            defaults: defaults,
            reopen: reopen,
            stationWays: ways,
            online: online
        )
    }
    /// The first journey ever: both notices of its ride are there once iOS may show them, and again after they were refused for a while.
    func testBothNoticesAreBookedAfterThePermission() async {
        func offs() -> Int {
            notices.pending.keys.count { $0.hasPrefix(TripReminders.offPrefix) }
        }
        notices.isAsking = true
        list("first", in: 5)
        tracking.start(journeyID: "first")
        try? await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual([notices.stops.count, offs()], [0, 0])
        XCTAssertNotNil(tracking.follower?.view)
        XCTAssertNil(tracking.follower?.host.alight, "nobody knows yet, which is not no")
        notices.isAsking = false
        await until("both are booked") { notices.stops.count == 1 && offs() == 1 }
        XCTAssertEqual(tracking.follower?.host.alight, true)
        notices.denied = true
        await reminders.readPermission()
        notices.remove(Array(notices.pending.keys))
        notices.denied = false
        await reminders.readPermission()
        await until("both again") { notices.stops.count == 1 && offs() == 1 }
    }

    /// The app was ended while the train `id` was followed, and is started again.
    private func leaveOff(
        _ id: String = "old",
        in minutes: Double = 5,
        reopen: @escaping (KeptTrip) async -> JourneyStore.Reopened
    ) async {
        list(id, in: minutes)
        tracking.start(journeyID: id)
        await until("its alarm is booked") { notices.stops.count == 1 }
        restart(reopen: reopen)
        // (they are asked where they are clearly somewhere else)
        app.location.pretend(CLLocation(
            coordinate: Town.at(0, 20_000),
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: AppClock.now
        ))
        tracking.lookBack()
        await until("off the route") { tracking.leftOff != nil }
    }
    /// Lets what waits for the main actor run.
    private func turns() async {
        for _ in 0 ..< 50 { await Task.yield() }; try? await Task.sleep(for: .milliseconds(50))
    }
    /// A train in `minutes`, half an hour long, on the list as journey `id`; with `walk` metres to its stop before it.
    private func list(_ id: String, in minutes: Double, walk: Double? = nil, late: Double = 0,
                      through via: JourneyVia? = nil)
    {
        var j = journey(id, in: minutes, walk: walk, late: late)
        if let via {
            let there = via.place.coordinate, ride = j.legs[0].ride.from
            j.legs.insert(contentsOf: [
                Town.walk(.toVia, [Town.at(-900, 0), there], dep: now - 900, seconds: 300),
                Town.walk(.fromVia, [there, Town.at(0, 0)], dep: Double(ride.dep) - 500, seconds: 400, to: ride)
            ], at: 0)
            app.journeys.via = via
        }
        app.journeys.showOnboard(.init(journey: Journey(j), via: via))
    }
    private func journey(
        _ id: String,
        in minutes: Double,
        walk: Double? = nil,
        late: Double = 0
    ) -> Kante_V1_Journey {
        let t = now + minutes * 60, a = Town.stop(1, "a", "Bern", Town.at(0, 0), at: t, late: late * 60),
            b = Town.stop(2, "b", "Zug", Town.at(20_000, 0), at: t + 1800, late: late * 60)
        let there = walk.map { Town.walk(.access, [Town.at(-$0, 0), Town.at(0, 0)], dep: t - $0, seconds: $0, to: a) }
        return Fx.journey(id, [there, Town.ride(id, a, b, category: "IC", mode: .rail)].compactMap { $0 })
    }
    /// Until `is` holds, a few seconds at most.
    private func until(_ what: @autoclosure () -> String, _ holds: () async -> Bool) async {
        // (30 s and more, as the UI tests' `until`: a Mac that stands still for 15 s is no fault of the app)
        for _ in 0 ..< 3000 { if await holds() { return }; try? await Task.sleep(for: .milliseconds(10)) }
        XCTFail("never: \(what())") // (as it is by then)
    }

    private func plan() async throws {
        Wire.journey = journey("a", in: 10)
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: wired,
                       stations: StationWalks { _ in throw KanteError(reason: .off) })
        app.map.opened()
        fromHereToZug()
        func station(_ name: String, _ east: Double) -> AppPlace {
            var s = AppPlace(id: name, name: name, coordinate: Town.at(east, 0), kind: .stop)
            s.kanteID = "st:" + name
            return s
        }
        app.from = station("Bern", 0)
        app.to = station("Zug", 20_000)
        app.journeys.plan()
        await app.journeys.settled()
        _ = try XCTUnwrap(app.journeys.timelines["a"])
    }

    func testTrackingLostADelayWhenLockingClosedTheEngine() async throws {
        try await plan()
        let leg = Wire.journey.legs[0].ride, dep = leg.from.dep + 300
        Wire.trip = .with { r in
            (r.tripID, r.serviceDate, r.line, r.calls) = (leg.tripID, leg.serviceDate, leg.line, [leg.from, leg.to])
            r.calls[0].dep = dep
            r.calls[1].arr += 300
            for i in 0 ... 1 { r.calls[i].live = true }
            r.liveInfo.state = .predicted
        }
        defer { Wire.trip = nil }
        let clock = EngineClock()
        tracking = TrackingStore(app: app, live: LiveVehiclesStore(app: app, clock: clock),
                                 reminders: reminders, clock: clock, defaults: defaults)
        tracking.setHidden(true)
        await device.isInFront(false)
        await until("engine closed") { self.device.state == .closed }
        tracking.start(journeyID: "a")
        await until("the delay reaches the followed ride") { tracking.trip?.rides[0].from.expectedDep == dep }
    }

    /// The widget "Next trip" shows the followed trip as long as it is followed. The rules say when that is over (engine/rust/crates/rules/src/follow/rounds.rs), also out
    /// of sight: all that goes with it ends.
    func testTheWidgetHearsOfTheTripUntilItEnds() async throws {
        defer { EngineClock.ahead = 0 }
        var told: [String?] = []
        tracking.tellOutside = { trip, _ in told.append(trip?.rides.first?.legs[0].tripID) }
        _ = try await followed(late: 0)
        XCTAssertTrue(told.contains("trip-old"))
        tracking.setHidden(true)
        EngineClock.ahead = 66 * 60
        await until("it is over") { !tracking.isTracking }
        XCTAssertEqual(told.last, .some(nil))
        XCTAssertEqual(app.location.tracking, .off)
        XCTAssertFalse(tracking.keepsScreenOn)
        XCTAssertNil(KeptTrip(defaults))
        await until("no alarm is left") { notices.pending.isEmpty }
        told = []
        tracking.forget()
        XCTAssertEqual(told, [nil], "left off, and not wanted any more")
    }

    /// The longest of the first railway tunnels, ridden from end to end: the engine is told of it.
    func testARidesTunnelsAreFound() async throws {
        let lines = String(decoding: try RepoFiles.data("shared/rail-tunnels.txt"), as: UTF8.self)
            .split(separator: "\n").prefix(200)
            .map { Polyline.decode(String($0), precision: 5) }
        let way = try XCTUnwrap(lines.max { LiveGeo.lengthKm($0) < LiveGeo.lengthKm($1) }), t = now + 300
        let a = Town.stop(1, "a", "Bern", way[0], at: t, label: "7"), b = Town.stop(
            2,
            "b",
            "Zug",
            way[way.count - 1],
            at: t + 1800
        )
        app.journeys.showOnboard(.init(
            journey: Journey(Fx.journey(
                "under",
                [Town.ride("under", a, b, category: "IC", mode: .rail, path: way, pathAt: [0, UInt32(way.count - 1)])]
            )),
            via: nil
        ))
        tracking.start(journeyID: "under")
        let host = app.map.hostView(), layer = JourneyMapLayer(app: app, tracking: tracking),
            screen = UIView(frame: CGRect(
                x: 0,
                y: 0,
                width: 402,
                height: 874
            ))
        host.view.frame = screen.bounds
        app.map.setCamera(center: way[0], zoom: 15, duration: 0)
        app.map.add(layer)
        screen.addSubview(host.view)
        // (the map's engine starts in a window, and knows the tunnels)
        let window = try inWindow(screen)
        defer { window.isHidden = true }
        screen.layoutIfNeeded()
        await until("the tunnel is found") { layer.sent.contains { $0.bores?.contains(1) == true } }
        app.map.remove(layer)
    }

    /// Land that goes down along the walk.
    private final class Land: MapLand {
        var asks = 0, isKnown = false
        private var plan: WalkCues.HillSamples?
        func look(at plan: WalkCues.HillSamples?) {
            self.plan = plan
            if plan != nil { asks += 1 }
        }
        var ground: WalkCues.HillGround? {
            guard isKnown, let plan else { return nil }
            // (the street the walk goes along: beside none nothing is said of a hill)
            let ends = [Town.at(-650, 0), Town.at(0, 0)].map(\.pair)
            return .init(heights: plan.points.indices.map { [600, 599, 597, 596][$0 % 4] },
                         streets: [.init(a: ends[0], b: ends[1], separated: false)])
        }
    }

    /// "Walk downhill" at the start of a walk comes as soon as the land there is known, and is looked up once.
    func testTheFirstStepsDownhill() async throws {
        try RulesDoor.open()
        let land = Land()
        app.map.debugLand = land
        list("a", in: 10, walk: 600)
        func stand() {
            app.location.onFix?(CLLocation(
                coordinate: Town.at(-600, 0),
                altitude: 0,
                horizontalAccuracy: 5,
                verticalAccuracy: 5,
                timestamp: AppClock.now
            ))
        }
        tracking.start(journeyID: "a")
        stand()
        await until("they are at its start") {
            stand(); return tracking.guidance?.action == .walk && tracking.guidance?.kind == .gps && land.asks > 0
        }
        XCTAssertNil(tracking.guidance?.hill, "the land is not known yet")
        XCTAssertTrue(tracking.guidance?.headline.hasPrefix("Walk to") == true)
        land.isKnown = true
        await until("it is said") { stand(); return tracking.guidance?.headline == "Walk downhill" }
        let asks = land.asks
        for _ in 0 ..< 5 { stand(); await turns() }
        XCTAssertEqual(land.asks, asks, "once for each walk")
        XCTAssertEqual(tracking.guidance?.hill, .down)
    }

    /// The time that was picked is kept with the journey, also with another one of the same trip; not that of a trip the page is on meanwhile.
    func testThePickedTimeIsKeptWithTheJourney() async throws {
        let picked = JourneyTimeQuery.picked(arriveBy: true, Date(timeIntervalSince1970: now + 7200))
        app.journeys.query = picked
        list("old", in: 5)
        tracking.start(journeyID: "old")
        XCTAssertEqual(KeptTrip(defaults)?.asked, picked)
        list("new", in: 10)
        (app.to, app.journeys.query) = (
            AppPlace(id: "c", name: "Chur", coordinate: Town.at(0, 9000), kind: .address),
            .init()
        )
        tracking.goOn("new")
        XCTAssertEqual(KeptTrip(defaults)?.asked, picked)
    }

    func testAfterTheAppWasEndedTheJourneyResumesAutomatically() async throws {
        list("old", in: 5)
        tracking.start(journeyID: "old")
        await until("its alarm is booked") { notices.stops.count == 1 }
        restart()
        tracking.lookBack()
        XCTAssertNil(tracking.leftOff)
        await until("opened without asking") { app.mapPath.last == .tracking("old") }
        XCTAssertEqual(notices.stops.count, 1, "until they have answered")
        // yes, but it is one kept by an earlier version, and the engine cannot be reached: it can be tried again
        var k = try XCTUnwrap(KeptTrip(defaults))
        k.plan = nil
        k.keep(defaults)
        restart()
        tracking.resume()
        XCTAssertNil(tracking.leftOff)
        await until("it is offered again") { tracking.leftOff != nil }
        XCTAssertFalse(tracking.isTracking)
        // no
        tracking.forget()
        XCTAssertNil(tracking.leftOff)
        XCTAssertNil(KeptTrip(defaults))
        await until("its alarm is taken back") { notices.stops.isEmpty }
        restart()
        tracking.lookBack()
        XCTAssertNil(tracking.leftOff)
    }

    /// A link or a widget opened the app at something else: that stays in front, and the journey goes on all the same.
    func testItGoesOnBehindWhatTheAppWasOpenedAt() async throws {
        list("old", in: 5)
        tracking.start(journeyID: "old")
        await until("it is kept") { KeptTrip(defaults) != nil }
        openAgain { self.app.open(.events); self.restart() }
        await until("it is followed") { tracking.isTracking }
        XCTAssertEqual(app.path, [.events])
        XCTAssertNil(tracking.leftOff)
        // Another trip: there is one at a time, and they are asked. So they are where they put in another destination while it is being brought back.
        openAgain { self.app.open(.journeys); self.restart() }
        await until("they are asked") { tracking.leftOff != nil }
        XCTAssertEqual(app.path, [.journeys])
        XCTAssertFalse(tracking.isTracking)
        openAgain()
        app.to = AppPlace(id: "x", name: "Chur", coordinate: Town.at(0, 9000), kind: .address)
        await until("it is offered") { tracking.leftOff != nil }
        XCTAssertEqual(app.to?.id, "x")
        XCTAssertFalse(tracking.isTracking)
    }

    /// What is opened while the journey is still being brought back is not taken away again, nor covered by it.
    func testWhatIsOpenedWhileItComesBackStays() async throws {
        list("old", in: 5)
        tracking.start(journeyID: "old")
        await until("it is kept") { KeptTrip(defaults) != nil }
        openAgain {
            self.restart { k in
                let found = await self.app.journeys.goOn(k)
                self.app.open(.events) // (a tap, or a link that comes a moment later)
                return found
            }
        }
        XCTAssertEqual(app.path, [])
        await until("it is followed") { tracking.isTracking }
        XCTAssertEqual(app.path, [.events])
        XCTAssertEqual(app.mapPath, [])
        XCTAssertNil(tracking.leftOff)
        // and with nothing open its own page is, over its list
        openAgain()
        await until("it is opened") { app.mapPath.last == .tracking("old") }
    }

    /// It went on by itself, and the rules say by the fixes that they are somewhere else (`two_fixes_say_that_they_are_somewhere_else` there): it ends, and they are
    /// asked. Its alarm stays until they have answered, and their own wish is not ended a second time.
    func testItIsOfferedAsSoonAsAFixHasThemElsewhere() async throws {
        func fix(ago: Double) {
            app.location.pretend(CLLocation(
                coordinate: Town.at(0, 20_000),
                altitude: 0,
                horizontalAccuracy: 10,
                verticalAccuracy: 5,
                timestamp: AppClock.now - ago
            ))
        }
        fromHereToZug()
        list("old", in: 5)
        tracking.start(journeyID: "old")
        await until("it is kept") { KeptTrip(defaults) != nil }
        openAgain()
        await until("it goes on at once") { app.mapPath.last == .tracking("old") }
        tracking.start(journeyID: "old") // (as its screen does)
        fix(ago: 12)
        XCTAssertTrue(tracking.isTracking, "a single one may be wrong")
        await until("its alarm is booked") { notices.stops.count == 1 }
        fix(ago: 4)
        await until("it is offered") { tracking.leftOff != nil }
        await turns()
        XCTAssertEqual(notices.stops.count, 1, "until they have answered")
        XCTAssertFalse(tracking.isTracking)
        XCTAssertFalse(app.mapPath.contains(.tracking("old")))
        XCTAssertNotNil(KeptTrip(defaults), "also after another start")
        tracking.resume()
        await until("it goes on") { app.mapPath.last == .tracking("old") }
        tracking.start(journeyID: "old")
        fix(ago: 8)
        fix(ago: 0)
        await turns()
        XCTAssertTrue(tracking.isTracking)
    }

    func testAJourneyNotFoundAgainKeepsItsAlarm() async throws {
        await leaveOff { _ in .gone }
        tracking.resume()
        await until("it says so") { tracking.isGone }
        XCTAssertNotNil(tracking.leftOff)
        XCTAssertNotNil(KeptTrip(defaults))
        XCTAssertEqual(notices.stops.count, 1)
        XCTAssertTrue(reminders.rules.hasStopAhead(now: now))
        // still so when the app comes back to the front, and after another start
        tracking.lookBack()
        XCTAssertTrue(tracking.isGone)
        restart { _ in .gone }
        tracking.lookBack()
        await until("still off the route") { tracking.leftOff != nil }
        XCTAssertEqual(notices.stops.count, 1)
        // another journey is started: its alarms alone
        let old = notices.stops[0]
        list("new", in: 10)
        tracking.start(journeyID: "new")
        XCTAssertNil(tracking.leftOff)
        XCTAssertFalse(tracking.isGone)
        await until("only the new one's is left") { notices.stops.count == 1 && notices.stops[0] != old }
    }

    func testTheQuestionStaysAwayWhileItIsAnswered() async throws {
        let gate = Rides()
        var asked = 0
        await leaveOff { _ in asked += 1; _ = await gate.trip(.with { $0.id = "wait" }); return .gone }
        tracking.resume()
        await until("it is looked for") { await !gate.asked.isEmpty }
        tracking.lookBack()
        XCTAssertNil(tracking.leftOff)
        tracking.resume()
        // ended meanwhile (on the lock screen, say)
        tracking.forget()
        await gate.open()
        await turns()
        XCTAssertEqual(asked, 1)
        XCTAssertNil(tracking.leftOff)
        XCTAssertFalse(tracking.isGone)
        XCTAssertNil(KeptTrip(defaults))
        XCTAssertEqual(notices.stops, [])
        XCTAssertFalse(app.path.contains(.tracking("old")))
    }

    // MARK: Out of the app and back: the way on the map

    /// The map with the followed journey on it.
    private func showMap(in3D: Bool) throws -> (host: MapHost, layer: JourneyMapLayer) {
        let host = app.map.hostView(), layer = JourneyMapLayer(app: app, tracking: tracking),
            screen = UIView(frame: CGRect(
                x: 0,
                y: 0,
                width: 402,
                height: 874
            ))
        host.view.frame = screen.bounds
        if in3D { app.map.in3D = true }
        app.map.setCamera(center: Town.at(-200, 0), zoom: 15, duration: 0)
        app.map.add(layer)
        screen.addSubview(host.view)
        shownIn = try inWindow(screen)
        screen.layoutIfNeeded()
        return (host, layer)
    }
    /// Keeps the map's window until the next one.
    private var shownIn: UIWindow? { didSet { oldValue?.isHidden = true } }
    /// Only in a window the map's engine starts, which chooses the journey's lines.
    private func inWindow(_ screen: UIView) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.rootViewController!.view.addSubview(screen)
        window.isHidden = false
        return window
    }
    /// Its walk and its ride are told as those of the journey they are on; the train's waits for its tracks. (How far they are there is to tell only once they are
    /// to have set out.)
    private func isFollowed(_ map: (host: MapHost, layer: JourneyMapLayer), onTheWay: Bool) -> Bool {
        let ways = drawn(map.layer)
        return ways.map(\.kind) == ["walk", "ride"] && !ways.contains(where: \.isWaiting) && map.host.lead != nil &&
            (map.layer.went != nil) == onTheWay
    }
    /// What the engine is told of the journey's ways. (Not the records: they have the times.)
    private struct Way: Equatable { var step: Int, kind: String, path: [[Double]], isWaiting: Bool }
    private func drawn(_ map: JourneyMapLayer) -> [Way] {
        map.sent.map { Way(step: $0.step, kind: $0.kind, path: $0.path, isWaiting: $0.waiting) }
    }
    private func ends(_ w: Way?) -> [Double] {
        guard let a = w?.path.first, let b = w?.path.last else { return [] }
        return [LiveGeo.distM(.init(pair: a), Town.at(-400, 0)), LiveGeo.distM(.init(pair: b), Town.at(0, 0))]
    }
    /// The app was ended and is opened again: nothing is left but what the device keeps.
    private func openAgain(here: CLLocationCoordinate2D? = nil, _ start: (() -> Void)? = nil) {
        app = made()
        app.location.beExact()
        app.map.opened()
        if let here { app.location.pretend(CLLocation(
            coordinate: here,
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: AppClock.now
        )) }
        if let start { start() } else { restart() }
        tracking.lookBack()
    }

    /// "Go on" after iOS has ended the app, without a network: the walk to the stop is drawn as before, long before the trip and on the walk, whether or not
    /// it is known where they are, on the flat map and in the world.
    func testAfterTheAppWasEndedTheWalkIsOnTheMapAgain() async throws {
        for (minutes, in3D, here) in [
            (66.0, false, nil),
            (66, true, Town.at(-400, 0)),
            (3, false, Town.at(-300, 0)),
            (3, true, nil)
        ] as [(Double, Bool, CLLocationCoordinate2D?)] {
            let what = "\(minutes) min, 3D: \(in3D), position: \(here != nil)"
            app.to = AppPlace(id: "z", name: "Zug", coordinate: Town.at(20_000, 0), kind: .address)
            if let here { app.location.pretend(CLLocation(
                coordinate: here,
                altitude: 0,
                horizontalAccuracy: 5,
                verticalAccuracy: 5,
                timestamp: AppClock.now
            )) }
            list("old", in: minutes, walk: 400)
            app.open(.tracking("old"))
            var map = try showMap(in3D: in3D)
            tracking.start(journeyID: "old")
            await until("its lines are drawn, \(what)") { isFollowed(map, onTheWay: minutes < 60) }
            let before = drawn(map.layer), steps = tracking.trip?.steps.count
            XCTAssertEqual(ends(before.first).map { $0 < 1 }, [true, true], what)
            app.map.remove(map.layer)

            openAgain(here: here)
            XCTAssertNil(tracking.leftOff, what)
            await until("it is opened, \(what)") { app.mapPath.last == .tracking("old") }
            map = try showMap(in3D: in3D)
            tracking.start(journeyID: "old") // (as its screen does)
            await until("its lines are drawn again, \(what)") { isFollowed(map, onTheWay: minutes < 60) }
            let after = drawn(map.layer)
            XCTAssertEqual(after.map(\.step), before.map(\.step), what)
            XCTAssertEqual(after.map(\.kind), before.map(\.kind), what)
            XCTAssertEqual(ends(after.first).map { $0 < 1 }, [true, true], what)
            XCTAssertEqual(tracking.trip?.steps.count, steps, what)
            // (on the way time has gone on)
            if minutes > 60 { XCTAssertEqual(after, before, what) }
            XCTAssertEqual(tracking.own?.startsHere, true, what)
            XCTAssertEqual(tracking.camera.state, .on, what)
            app.map.remove(map.layer)
            tracking.stop()
        }
    }

    /// Out of sight for a moment, or for an hour, and back; and out of its page with the back arrow, and in again by the strip.
    func testTheWayIsAsItWasAfterTheBackgroundAndTheBackArrow() async throws {
        defer { EngineClock.ahead = 0 }
        for in3D in [false, true] {
            EngineClock.ahead = 0
            list("old", in: 100, walk: 400)
            app.open(.tracking("old"))
            let map = try showMap(in3D: in3D)
            tracking.start(journeyID: "old")
            // (the ride's line waits for its tracks)
            await until("its walk and its ride are drawn") {
                drawn(map.layer).map(\.kind) == ["walk", "ride"] && !map.layer.sent[1].waiting
            }
            let before = drawn(map.layer)
            for away in [10.0, 3600] {
                map.host.wentBehind()
                tracking.setHidden(true)
                await turns()
                EngineClock.ahead += away
                map.host.cameBack()
                tracking.setHidden(false)
                tracking.lookBack()
                await turns()
                XCTAssertEqual(drawn(map.layer), before, "after \(away) s, 3D: \(in3D)")
                XCTAssertEqual(tracking.camera.state, .on)
            }
            app.paths[.map].removeLast()
            app.journeys.close() // (as its page does once it is gone)
            app.page = .now
            await turns()
            app.showGuide("old")
            tracking.start(journeyID: "old")
            await turns()
            XCTAssertEqual(app.mapPath.last, .tracking("old"))
            XCTAssertEqual(drawn(map.layer), before, "in again, 3D: \(in3D)")
            app.map.remove(map.layer)
            tracking.stop()
        }
    }

    // MARK: What was heard live, after the app was ended

    /// What the engine says of the followed ride: so many minutes late, and what `change` does to it.
    private func said(late: Double = 0, _ change: (inout Kante_V1_Trip) -> Void = { _ in }) throws -> Kante_V1_Trip {
        let leg = try XCTUnwrap(tracking.trip?.rides[0].legs[0]), s = UInt32(late * 60)
        return .with { r in
            (r.tripID, r.serviceDate, r.line, r.calls) = (leg.tripID, leg.serviceDate, leg.line, [leg.from, leg.to])
            r.calls[0].dep += s
            r.calls[1].arr += s
            for i in 0 ... 1 { r.calls[i].live = true }
            r.liveInfo.state = .predicted
            change(&r)
        }
    }
    /// The train in 5 minutes, half an hour long, is followed, and is `late` by what is heard of it. Returns when it is there by the plan.
    private func followed(late: Double) async throws -> Double {
        fromHereToZug() // (the app may be another one by now)
        list("old", in: 5)
        tracking.start(journeyID: "old")
        await rides.tell(try said(late: late))
        await rides.open()
        let there = now + 35 * 60
        await until("it is heard") {
            guard let r = tracking.trip?.rides[0], r.live[0].trip != nil else { return false }
            return r.to.live(arrival: true).map { abs($0 - there - late * 60) < 2 } == true
        }
        await until("its alarm is booked") { notices.stops.count == 1 }
        return there
    }
    private func goOn(_ id: String = "old") async {
        tracking.resume()
        await until("it is opened") { app.mapPath.last == .tracking(id) }
        tracking.start(journeyID: id) // (as its screen does)
        XCTAssertTrue(tracking.isTracking)
    }
    /// The alarm that is booked, as it is said.
    private var alarm: String? { notices.stops.first.flatMap { notices.pending[$0]?.content.body } }

    /// Five minutes late as the app was ended, and 20 by now: by what was heard it is over, but the engine is asked before it is given up. Where it
    /// is not reached, what was heard counts.
    func testADelayThatHasGrownMeanwhileIsAskedFor() async throws {
        defer { EngineClock.ahead = 0 }
        for isDown in [true, false] {
            EngineClock.ahead = 0
            rides = Rides()
            restart()
            let there = try await followed(late: 5), later = try said(late: 20)
            rides = Rides()
            EngineClock.ahead = 43 * 60
            openAgain { self.restart(isDown: isDown) }
            if isDown {
                await until("it is over") { KeptTrip(defaults) == nil }
                XCTAssertNil(tracking.leftOff)
                await until("so is its alarm") { notices.stops.isEmpty }
                continue
            }
            await until("it is asked for") { await rides.asked == ["trip-old"] }
            XCTAssertNotNil(KeptTrip(defaults), "until it is answered")
            XCTAssertEqual(notices.stops.count, 1)
            await rides.tell(later)
            await rides.open()
            await until("it is offered") { tracking.leftOff != nil }
            await goOn()
            XCTAssertEqual(try XCTUnwrap(tracking.trip?.end), there + 20 * 60, accuracy: 60)
            XCTAssertEqual(notices.stops.count, 1)
        }
    }

    /// "Go on", while it is still being asked whether it is over at all: what comes of that is too late.
    func testWhatComesOfLookingBackIsTooLateOnceItGoesOn() async throws {
        defer { EngineClock.ahead = 0 }
        _ = try await followed(late: 5)
        let over = try said(late: 5), later = try said(late: 20)
        rides = Rides()
        EngineClock.ahead = 43 * 60
        openAgain()
        await until("it is asked for") { await rides.asked.count == 1 }
        tracking.resume()
        await until("it is asked for by going on") { await rides.asked.count == 2 }
        await rides.tell(later)
        await rides.answerLast()
        await until("it is opened") { app.mapPath.last == .tracking("old") }
        await rides.tell(over)
        await rides.answer()
        await turns()
        XCTAssertNotNil(KeptTrip(defaults))
        XCTAssertEqual(notices.stops.count, 1)
        XCTAssertNil(tracking.leftOff)
        tracking.start(journeyID: "old")
        XCTAssertTrue(tracking.isTracking)
    }

    /// Another platform, and the way there; then no network, and the app is opened again twice: platform, way and alarm are as they were, and the
    /// station is asked for the way to the new platform.
    func testAMovedPlatformStaysAfterTheAppWasEnded() async throws {
        defer { EngineClock.ahead = 0 }
        // (where the walk begins: from the simulator's own place, inside the station, the way would be another one)
        let street = CLLocationCoordinate2D(latitude: 46.9461, longitude: 7.4391)
        app.location.pretend(CLLocation(
            coordinate: street,
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: AppClock.now
        ))
        var said = try await startToBern(models: Rides(), ways: { _ in [:] })
        said.calls[1].arr += 600
        for i in 0 ... 1 { said.calls[i].live = true }
        await rides.tell(said)
        await rides.open()
        await until("the way to the new platform") {
            tracking.trip?.rides[0].from.quay.label == "3" && tracking.trip?.steps[0].walkS == 333
        }
        await until("its alarm is booked") { notices.stops.count == 1 }
        let line = try XCTUnwrap(tracking.trip?.steps[0].lines.first),
            there = tracking.trip?.rides[0].to.live(arrival: true), before = alarm
        await until("it is kept so") { KeptTrip(defaults)?.plan?.timeline(to: "Zug")?.steps[0].walkS == 333 }
        for _ in 1 ... 2 {
            var platforms: [String?] = []
            openAgain(here: street) { self.restart(
                ways: { asks in platforms += asks.map(\.to.ref); return [:] },
                online: { false },
                isDown: true
            ) }
            await goOn("a")
            func check() throws {
                let t = try XCTUnwrap(tracking.trip)
                XCTAssertEqual(t.rides[0].from.quay.label, "3")
                XCTAssertEqual(t.steps[0].walkS, 333)
                XCTAssertTrue(t.steps[0].routed)
                XCTAssertEqual(t.steps[0].lines.first?.count, line.count)
                XCTAssertTrue(zip(try XCTUnwrap(t.steps[0].lines.first), line).allSatisfy { LiveGeo.distM($0, $1) < 1 })
                XCTAssertEqual(t.rides[0].to.live(arrival: true), there)
                XCTAssertEqual(alarm, before)
            }
            try check()
            EngineClock.ahead += 11 // (so long the network has to be away before it is said)
            await until("it is said that the times are old") { tracking.stale?.isOffline == true }
            await until("the station is asked") { !platforms.isEmpty }
            XCTAssertEqual(Set(platforms), ["3"])
            try check()
        }
    }

    /// The timetable page is closed, or on another trip, while the journey goes on: also after the app was ended.
    func testTheTripIsItsOwnWhateverIsOnThePage() async throws {
        let app = app!, zug = JourneyEnd(try XCTUnwrap(app.to))
        await leaveOff { _ in app.journeys.journey(id: "old").map { .found($0) } ?? .gone }
        XCTAssertEqual(KeptTrip(defaults)?.trip?.to, zug)
        // (found again, the page has its start as a place)
        app.from = AppPlace(id: "b", name: "Your location", coordinate: Town.at(0, 0), kind: .pin)
        tracking.resume(findsAnotherWay: true)
        await until("it is opened") { app.path.last == .tracking("old") }
        XCTAssertFalse(tracking.isReplanning)
        tracking.start(journeyID: "old")
        XCTAssertTrue(tracking.isReplanning, "as they wished")
        XCTAssertEqual(tracking.own?.to, zug)
        XCTAssertEqual(tracking.own?.startsHere, true)
        XCTAssertEqual(app.journeys.followedTrip, tracking.own)
        app.journeys.close()
        XCTAssertEqual(app.to.map { JourneyEnd($0) }, zug, "its page is left, not the trip")
        app.journeys.end()
        XCTAssertNil(app.to)
        await until("there is no answer") { !tracking.isReplanning }
        XCTAssertEqual(tracking.journeyID, "old")
        XCTAssertEqual(tracking.own?.to, zug)
        XCTAssertNil(app.to, "the page stays as they left it")
        XCTAssertEqual(KeptTrip(defaults)?.journey.to, zug)
    }

    // MARK: Another stop on the way

    private let rosengarten = JourneyVia(
        place: JourneyEnd(title: "Rosengarten", at: Town.at(12_000, 0), kanteID: "st:r"),
        stayS: 600
    )
    /// The journey `id`, begun or not, is followed, by an app whose engine answers with the journey "on".
    /// - Parameter to: so far east is the destination; the ride ends at 20 km
    private func underWay(in minutes: Double, from id: String = "old", to: Double = 20_000,
                          through via: JourneyVia? = nil) async throws
    {
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: wired)
        app.map.opened()
        fromHereToZug(to)
        restart()
        (Wire.plans, Wire.hasNoPlan, Wire.knowsNoWay) = ([], false, false)
        list(id, in: minutes, through: via)
        tracking.start(journeyID: id)
        await rides.tell(try said())
        await rides.open()
        var on = journey("on", in: minutes)
        on.legs[0].ride.onboard = true
        on.legs[0].ride.tripID = try XCTUnwrap(tracking.trip?.rides[0].legs[0].tripID)
        Wire.journey = on
    }

    /// Which of them are behind them and how the trip goes on by the others is the rules' (engine/rust/crates/rules/src/follow/vias_tests.rs).
    func testStopsOnTheWayAreChangedOnBoard() async throws {
        try await underWay(in: -10)
        let first = tracking.viasAhead(), search = search(), spot = pin(14_000), old = tracking.viasID
        func change(_ what: String, _ vias: [JourneyVia]) async {
            tracking.changeVias(vias, behind: 0)
            XCTAssertTrue(tracking.isReplanning, what)
            await until(what) { !tracking.isReplanning }
        }
        func names() -> [String]? {
            tracking.own?.via?.all.map(\.place.title)
        }
        XCTAssertTrue(first.vias.isEmpty)
        // without an answer, and without a way, it stays as it is
        for hasNoPlan in [true, false] {
            (Wire.hasNoPlan, Wire.knowsNoWay) = (hasNoPlan, !hasNoPlan)
            await change("there is no way", [rosengarten])
            XCTAssertEqual(tracking.journeyID, "old")
            XCTAssertNil(tracking.own?.via)
            XCTAssertNil(app.journeys.via)
            XCTAssertNotNil(app.journeys.journey(id: "old"), "its page still has it")
            XCTAssertEqual(app.journeys.notice?.text, "Couldn’t replan. Your journey stays as it was.")
        }
        (Wire.hasNoPlan, Wire.knowsNoWay) = (false, false)
        await change("the way on is there", [rosengarten])
        let asked = try XCTUnwrap(Wire.plans.last)
        XCTAssertEqual(asked.onboard.tripID, "trip-old")
        XCTAssertEqual(asked.via.map(\.stayS), [600])
        XCTAssertEqual(tracking.journeyID, "on")
        XCTAssertEqual(tracking.viasAhead().vias, [rosengarten])
        XCTAssertNotEqual(tracking.viasID, old, "a list opened before is of no use any more")
        let kept = try XCTUnwrap(KeptTrip(defaults)), ride = try XCTUnwrap(tracking.trip?.rides.first)
        XCTAssertEqual(kept.trip?.via, rosengarten, "and after the app was ended")
        XCTAssertEqual(
            kept.journey.from,
            JourneyEnd(ride.from),
            "found again from the stop passed last, not from where the trip began"
        )
        XCTAssertEqual(tracking.own?.startsHere, true, "the page still says that")
        // one that cannot be taken off stays too
        Wire.hasNoPlan = true
        await change("there is no answer", [])
        XCTAssertEqual(names(), ["Rosengarten"])
        Wire.hasNoPlan = false
        // a spot on the map, and one added to a list that was opened before all this: they come after those there are
        app.open(.tracking("old"))
        app.open(.place(spot))
        XCTAssertTrue(tracking.takesVia(spot))
        tracking.goVia(spot, search)
        XCTAssertEqual(app.mapPath, [.tracking("old")], "the card has gone, the guide is there")
        XCTAssertFalse(tracking.takesVia(spot), "one after the other")
        await until("the way on is there") { !tracking.isReplanning }
        tracking.addVia(pin(16_000), to: [], of: first)
        await until("the way on is there") { !tracking.isReplanning }
        XCTAssertEqual(names(), ["Rosengarten", "Spot 14000", "Spot 16000"])
    }

    // MARK: "Start" on another journey

    func testStartOnAnotherJourneyAsksFirst() async throws {
        list("old", in: 5)
        let old = try XCTUnwrap(app.journeys.journey(id: "old"))
        app.open(.journeys)
        tracking.open(old)
        XCTAssertEqual(app.mapPath.last, .tracking("old"), "nothing is followed yet: nothing is asked")
        tracking.start(journeyID: "old")
        tracking.open(old)
        XCTAssertNil(tracking.wantsStart, "it is the one that is followed")

        list("new", in: 40)
        let new = try XCTUnwrap(app.journeys.journey(id: "new"))
        app.page = .now
        app.path = [.journeys]
        tracking.open(new)
        XCTAssertEqual(tracking.wantsStart, "new")
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("new")], "asked on its own page")
        XCTAssertEqual(tracking.journeyID, "old", "it goes on")
        XCTAssertFalse(app.paths.everywhere.contains(.tracking("new")))
        XCTAssertNotNil(KeptTrip(defaults), "with all that is kept of it")
        XCTAssertEqual(tracking.underWay?.hasPrefix("Zug · "), true, "the question says which one ends")

        tracking.openInstead(new)
        XCTAssertNil(tracking.wantsStart)
        XCTAssertEqual(app.mapPath.last, .tracking("new"))
    }

    func testAfterTheArrivalNothingIsAsked() async throws {
        list("old", in: -29.9)
        tracking.start(journeyID: "old")
        for s in 0 ..< 4 {
            app.location.onFix?(CLLocation(
                coordinate: Town.at(20_000, 0),
                altitude: 0,
                horizontalAccuracy: 5,
                verticalAccuracy: 5,
                timestamp: AppClock.now.addingTimeInterval(Double(s) - 4)
            ))
        }
        await until("arrived") { tracking.isArrived }
        list("new", in: 40)
        app.open(.journeys)
        tracking.open(try XCTUnwrap(app.journeys.journey(id: "new")))
        XCTAssertNil(tracking.wantsStart)
        XCTAssertEqual(app.mapPath.last, .tracking("new"))
        // nor does a pin that is moved
        let search = search()
        XCTAssertTrue(tracking.movePin(.to, to: Town.at(15_000, 0), isFollowed: true, search))
        XCTAssertFalse(tracking.isTracking)
        XCTAssertNotEqual(search.moved?.isAsking, true)
    }

    // MARK: A pin of the trip under way that is moved

    func testAMovedPinAsksBeforeItEndsTheTripUnderWay() async throws {
        list("old", in: 5, walk: 400)
        app.open(.journeys)
        app.open(.tracking("old"))
        tracking.start(journeyID: "old")
        let search = search(), there = Town.at(15_000, 0)
        XCTAssertTrue(tracking.canMovePin(.to, isFollowed: true))
        XCTAssertFalse(tracking.canMovePin(.via(0), isFollowed: true), "its stops on the way are changed in its list")

        XCTAssertFalse(tracking.movePin(.to, to: .init(latitude: 48.86, longitude: 2.35), isFollowed: true, search))
        XCTAssertNil(search.moved, "nothing to ask")
        XCTAssertTrue(tracking.movePin(.to, to: there, isFollowed: true, search))
        XCTAssertEqual(search.moved?.isAsking, true)
        XCTAssertEqual(tracking.journeyID, "old", "it goes on")
        XCTAssertEqual(app.to?.name, "Zug")

        tracking.endAndMove(search)
        XCTAssertFalse(tracking.isTracking)
        XCTAssertNil(KeptTrip(defaults))
        await until("its destination is there") { app.to?.id != "z" }
        XCTAssertEqual(try XCTUnwrap(app.to).coordinate.longitude, there.longitude, accuracy: 1e-6)
        XCTAssertNil(app.from, "from where they are, as before")
        await until("the journeys are on show") { app.mapPath.last == .journeys }
    }

    /// The pins of the journey on the map: each can be moved, stands where it was let go, and VoiceOver goes on saying what it is.
    func testThePinsOfTheJourneyOnTheMapCanBeMoved() async throws {
        list("a", in: 30, walk: 600)
        app.journeys.via = rosengarten
        app.page = .map
        app.open(.journeys)
        app.location.pretend(CLLocation(
            coordinate: Town.at(-3000, 0),
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: AppClock.now
        )) // (not at its start)
        let store = search(), host = app.map.hostView(), layer = JourneyMapLayer(
            app: app,
            tracking: tracking,
            search: store
        ), screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        host.view.frame = screen.bounds
        app.map.setCamera(center: Town.at(-200, 0), zoom: 14, duration: 0)
        app.map.add(layer)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        func pins() -> [String: TransitPin] {
            Dictionary(layer.pins.filter(\.movable).map { ($0.id, $0) }) { a, _ in a }
        }
        await until("the pins are there: \(pins().keys.sorted())") { pins().keys.sorted() == ["end", "start", "via0"] }
        XCTAssertFalse(layer.moved("stop0", to: Town.at(0, 0)))
        let there = Town.at(-900, 300)
        XCTAssertTrue(layer.moved("start", to: there))
        func stands() -> Bool {
            pins()["start"].map { LiveGeo.distM(.init(pair: $0.at), there) < 1 } == true
        }
        await until("it stands there") { stands() }
        await until("no journeys go there") { if case .failed = app.journeys.phase { true } else { false } }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(stands(), "it stays, to be moved on")
        XCTAssertEqual(pins()["start"]?.spoken, pins()["start"].map { _ in String(localized: "Starting point") })
        app.from = app.to
        await until("the trip asks for another place: it is gone") { pins().isEmpty }
        app.map.remove(layer)
    }

    // MARK: A spot on the map as a stop on the way

    private func search() -> SearchStore {
        let s = SearchStore(history: SearchHistory(defaults: defaults), saved: SavedPlaces(defaults: defaults),
                            places: PlaceSearch(engine: FakeEngine(), memory: AnswerMemory()))
        s.attach(app)
        return s
    }
    private func pin(_ east: Double) -> AppPlace {
        SearchStore.pin(LatLon(Town.at(east, 0)), title: "Spot \(Int(east))")
            .appPlace
    }

    func testAPinIsAStopOfTheTripPlannedUnderItsCard() async throws {
        let search = search(), spot = pin(12_000)
        app.to = nil
        XCTAssertFalse(tracking.takesVia(spot), "no trip")
        fromHereToZug()
        app.page = .now
        app.open(.journeys)
        app.page = .map
        app.open(.place(spot))
        XCTAssertTrue(tracking.takesVia(spot))
        tracking.goVia(spot, search)
        XCTAssertEqual(app.journeys.vias.map(\.place.title), ["Spot 12000"])
        XCTAssertEqual(app.page, .now, "to the page that has the trip")
        XCTAssertTrue(app.mapPath.isEmpty)
        app.journeys.vias = [1, 2, 3].map { JourneyVia(place: JourneyEnd(pin($0 * 1000)), stayS: 0) }
        XCTAssertFalse(tracking.takesVia(pin(9000)), "three at most")
        app.journeys.vias = []
        XCTAssertFalse(tracking.takesVia(try XCTUnwrap(app.to)), "it is where they go")
    }

    /// What stands at a pin is known while the way by it is planned, or after.
    func testAPinOnTheWayGetsItsNameWithoutAnotherPlan() async throws {
        func pin(_ east: Double) -> JourneyVia {
            JourneyVia(
                place: JourneyEnd(title: "Dropped pin", at: Town.at(east, 0)),
                stayS: 0
            )
        }
        try await underWay(in: 60)
        let (first, second) = (pin(5000), pin(9000)), start = try XCTUnwrap(tracking.trip?.start),
            there = try XCTUnwrap(app.to)
        _ = await reminders.toggleLeave(try XCTUnwrap(app.journeys.timelines["old"]), journey: nil)
        tracking.changeVias([first], behind: 0)
        app.journeys.name(first.place, "Kramgasse 1")
        await until("it is planned") { !tracking.isReplanning }
        XCTAssertEqual(tracking.own?.via?.place.title, "Kramgasse 1")
        XCTAssertEqual(tracking.trip?.via?.place.title, "Kramgasse 1")
        XCTAssertEqual(Wire.plans.last?.onboard.tripID, "")
        XCTAssertEqual(
            Double(Wire.plans.last?.time ?? 0),
            start,
            accuracy: 1,
            "it has not begun, and leaves when it did"
        )
        tracking.changeVias(tracking.viasAhead().vias + [second], behind: 0)
        await until("it is planned") { !tracking.isReplanning }
        XCTAssertEqual(tracking.own?.via?.all.map(\.place.title), ["Kramgasse 1", "Dropped pin"])
        let plans = Wire.plans.count, open = tracking.viasID
        app.journeys.name(second.place, "Lauben 3")
        let names = ["Kramgasse 1", "Lauben 3"]
        XCTAssertEqual(tracking.own?.via?.all.map(\.place.title), names)
        XCTAssertEqual(tracking.trip?.via?.all.map(\.place.title), names)
        XCTAssertEqual(app.journeys.vias.map(\.place.title), names)
        XCTAssertEqual(app.journeys.timelines["on"]?.via?.all.map(\.place.title), names)
        XCTAssertEqual(tracking.viasID, open, "a list that is open stays")
        let kept = try XCTUnwrap(KeptTrip(defaults))
        XCTAssertEqual(kept.trip?.via?.all.map(\.place.title), names)
        XCTAssertEqual(kept.journey.via?.all.map(\.place.title), names)
        app.journeys.planIfNeeded()
        XCTAssertFalse(tracking.isReplanning)
        XCTAssertEqual(app.journeys.phase, .loaded, "a name is no other trip")
        XCTAssertEqual(Wire.plans.count, plans)
        // the destination was one without a name yet as they left: the page and the trip are still one
        app.to?.name = "Kramgasse 1"
        app.journeys.name(JourneyEnd(there), "Kramgasse 1")
        XCTAssertEqual(tracking.own?.to.title, "Kramgasse 1")
        XCTAssertEqual(app.journeys.followedTrip, tracking.own)
        XCTAssertEqual(KeptTrip(defaults)?.journey.to.title, "Kramgasse 1")
        XCTAssertNotNil(app.journeys.asked(for: try XCTUnwrap(tracking.own)))
    }

    /// The train in ten minutes is followed, and they are on bus 5, which left before it on the same way.
    private func isOnABus() async {
        let left = now - 100, line = Fx.line("5", category: "B", mode: .bus)
        let bus = Kante_V1_Trip.with { r in
            (r.tripID, r.serviceDate, r.line) = ("5", "2026-12-08", line)
            r.calls = [
                Town.stop(1, "a", "Bern", Town.at(0, 0), at: left, live: true),
                Town.stop(2, "b", "Zug", Town.at(20_000, 0), at: left + 1800, live: true)
            ]
            r.liveInfo.state = .predicted
        }
        await rides.tellOfItself(bus)
        // (as crates/client says it: `near.rs`)
        func at(_ east: Double) -> String {
            "[\(Town.at(east, 0).longitude),\(Town.at(east, 0).latitude)]"
        }
        Wire.around = .with {
            $0.trips = [bus]
            $0.known = """
            {"trips":[{"key":"5|2026-12-08","live":true,"line":"5","calls":[{"seq":1,"station":"a","ll":\(at(0)),"dep":\(left)},
            {"seq":2,"station":"b","ll":\(at(20_000)),"arr":\(left + 1800)}]}]}
            """
        }
        var on = journey("on", in: 0)
        (on.legs[0].ride.onboard, on.legs[0].ride.tripID, on.legs[0].ride.line) = (true, "5", line)
        Wire.journey = on
    }
    /// They are where it is from second `a` to `b` of the test; the clock says `b` then.
    private func rideAlong(from a: Int, to b: Int) {
        if b > 0 { AppClock.shared.start(at: Date(timeIntervalSince1970: now + Double(b))) }
        // CLLocation uses the phone's clock. LiveFix adds the simulated clock offset.
        let phoneStart = now - AppClock.shared.offset
        for s in stride(from: a, through: b, by: 4) {
            app.location.onFix?(CLLocation(
                coordinate: Town.at((Double(s) + 100) / 1800 * 20_000, 0),
                altitude: 0,
                horizontalAccuracy: 5,
                verticalAccuracy: 5,
                timestamp: Date(timeIntervalSince1970: phoneStart + Double(s))
            ))
        }
    }

    /// Before "Update route" they are asked about a stop on the way. Each answer leads to the new route, and the bus may be out of sight by then.
    func testUpdateRouteAfterAQuestionIsFollowed() async throws {
        defer { Wire.around = nil; AppClock.shared.stop() }
        let shop = JourneyVia(place: JourneyEnd(title: "Shop", at: Town.at(-500, 0)), stayS: 0)
        for hasBeen in [true, false] {
            AppClock.shared.stop()
            try await underWay(in: 10, through: shop)
            await isOnABus()
            var looked = Wire.looks
            rideAlong(from: -88, to: 0)
            await until("they look around") { Wire.looks > looked }
            await turns()
            rideAlong(from: 4, to: 24)
            await until("it is offered") { tracking.offer != nil }
            XCTAssertEqual(tracking.offer?.title, "Looks like you’re on the 5")
            looked = Wire.looks
            Wire.around = .with { $0.known = #"{"trips":[]}"# }
            rideAlong(from: 28, to: 148)
            await until("no bus is around") { Wire.looks > looked }
            await turns()
            XCTAssertNotNil(tracking.offer)
            let planned = Wire.plans.count
            tracking.takeOffer()
            XCTAssertEqual(tracking.question?.via, "Shop")
            await turns()
            XCTAssertEqual(Wire.plans.count, planned, "nothing is planned before they have said")
            tracking.answerVia(hasBeen)
            await until("the new route: \(app.journeys.notice?.text ?? "-")") { tracking.journeyID == "on" }
            XCTAssertEqual(Wire.plans.last?.onboard.tripID, "5")
            XCTAssertEqual(Wire.plans.last?.via.count, hasBeen ? 0 : 1)
            tracking.stop()
        }
    }

    /// What the rules know of them changes all along the way. The journey is not written again for that.
    func testWhatIsKnownIsKeptWithoutTheJourney() async throws {
        defer { AppClock.shared.stop() }
        try await underWay(in: -1)
        await turns()
        KeptTrip.settle()
        XCTAssertNotNil(defaults.data(forKey: KeptTrip.key))
        for key in [KeptTrip.key, KeptTrip.knownKey] { defaults.removeObject(forKey: key) }
        rideAlong(from: 0, to: 40)
        KeptTrip.settle()
        XCTAssertNil(defaults.data(forKey: KeptTrip.key))
        XCTAssertNotNil(defaults.string(forKey: KeptTrip.knownKey))
        XCTAssertEqual(defaults.string(forKey: KeptTrip.knownKey), tracking.follower?.kept)
        tracking.setHidden(true)
        XCTAssertNotNil(defaults.data(forKey: KeptTrip.key), "out of sight all of it is, as it goes by then")
    }

    /// The ways of a station are matched three times a second: the rules hear of each, and what is drawn waits for half a metre.
    func testAStepInAStationIsDrawnAtHalfAMetre() async throws {
        list("walk", in: 10, walk: 400)
        tracking.start(journeyID: "walk")
        app.location.onFix?(CLLocation(
            coordinate: Town.at(-320, 0), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
            timestamp: AppClock.now
        ))
        XCTAssertEqual(tracking.follower?.track?.i, 0, "they are on the walk")
        tracking.along(104.8, step: 0)
        // (the map has whole tens of metres of such a walk: the next step would be seen)
        XCTAssertEqual(tracking.mapProgress?.km, 0.1)
        tracking.along(105.1, step: 0)
        XCTAssertEqual(try XCTUnwrap(tracking.follower?.track).kmIn, 0.1051, accuracy: 0.00001)
        XCTAssertEqual(tracking.mapProgress?.km, 0.1)
        tracking.along(106, step: 0)
        XCTAssertEqual(tracking.mapProgress?.km, 0.11)
    }

    /// They go on every second, on the same step: what lists the steps hears nothing of it.
    func testOnTheSameStepTheListOfStepsIsLeftAlone() async throws {
        list("a", in: -5)
        tracking.start(journeyID: "a")
        await until("they are on the train") { tracking.currentStep == 0 && tracking.mapProgress != nil }
        nonisolated(unsafe) var isTold = false
        withObservationTracking { _ = tracking.currentStep } onChange: { isTold = true }
        let place = tracking.place, progress = tracking.mapProgress
        await until("they have gone on") { tracking.place != place && tracking.mapProgress != progress }
        XCTAssertFalse(isTold)
        tracking.stop()
        XCTAssertNil(tracking.currentStep)
        XCTAssertNil(tracking.mapProgress)
    }

    /// The way through a 3D station comes after "Start": the trip under way has it, and the journey on its page with it. The platform then
    /// moves: the way to that one is the station's as well, the engine (which gives no answer here) is not needed.
    func testAStationsOwnWayFoundOnTheWay() async throws {
        let gate = Rides(), bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391), t = now + 1200
        let stations = StationWalks(load: { try StationWayTests.madeUp($0) })
        restart(ways: { asks in
            _ = await gate.trip(.with { $0.id = "ways" })
            var out: [StationAsk: StationWay] = [:]
            for a in asks { out[a] = await StationWay.find(a, stations: stations) { _ in
                .with { $0.durationS = 200; $0.distanceM = 260 }
            } }
            return out
        })
        let start = CLLocationCoordinate2D(latitude: 46.9461, longitude: 7.4391)
        let ride = Fx.ride(
            "ic",
            line: Fx.ic,
            headsign: "Zürich HB",
            from: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "1", dep: UInt32(t), pos: bern),
            to: Fx.call(5, "Nowhere", id: "st:Parentch:1:sloid:99999", arr: UInt32(t + 3000), pos: Town.at(90_000, 0))
        )
        app.journeys.showOnboard(.init(journey: Journey(Fx.journey("a", [
            Fx.walk(
                .access,
                dep: UInt32(t - 600),
                arr: UInt32(t - 60),
                metres: 340,
                geometry: Polyline.encode([start, bern]),
                from: start,
                to: bern
            ), ride,
        ])), via: nil))
        tracking.start(journeyID: "a")
        await until("it is asked for") { await gate.asked == ["ways"] }
        XCTAssertEqual(tracking.trip?.steps[0].isStations, false)
        await gate.open()
        await until("the trip has it") { tracking.trip?.steps[0].isStations == true }
        XCTAssertEqual(app.journeys.timelines["a"]?.steps[0].isStations, true)
        XCTAssertEqual(tracking.trip?.steps[0].walkS, app.journeys.timelines["a"]?.steps[0].walkS)
        XCTAssertFalse(tracking.mapWays.isEmpty, "the map draws it")
        // another platform
        let was = try XCTUnwrap(tracking.trip?.steps[0].walkS), leg = try XCTUnwrap(tracking.trip?.rides[0].legs[0])
        await rides.tell(.with { r in
            (r.tripID, r.serviceDate, r.line, r.calls) = (leg.tripID, leg.serviceDate, leg.line, [leg.from, leg.to])
            r.calls[0].quay.label = "3"
            r.calls[0].quay.pos = Kante_V1_Coord(CLLocationCoordinate2D(latitude: 46.9487, longitude: 7.4391))
            r.liveInfo.state = .predicted
        })
        await rides.open()
        await until("the way to the new platform is the station's") {
            tracking.trip?.rides[0].from.quay.label == "3" && tracking.trip?.steps[0].isStations == true && tracking
                .trip?.steps[0].walkS != was
        }
        let asked = await gate.asked
        XCTAssertEqual(asked.count, 2)
        // another language: its directions are written anew
        tracking.relabel()
        await until("they are asked for again") { await gate.asked.count == 3 }
    }

    /// A walk to platform 1 of Bern, which has a model, and a train in 20 minutes; followed. The models answer once `gate` is open.
    private func startToBern(
        models gate: Rides,
        ways: ((Set<StationAsk>) async -> [StationAsk: StationWay])? = nil
    ) async throws -> Kante_V1_Trip {
        let bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391), t = now + 1200,
            start = CLLocationCoordinate2D(
                latitude: 46.9461,
                longitude: 7.4391
            )
        let stations = StationWalks(load: { try StationWayTests.madeUp($0) })
        restart(ways: ways ?? { asks in
            _ = await gate.trip(.with { $0.id = "ways" })
            var out: [StationAsk: StationWay] = [:]
            for a in asks { out[a] = await StationWay.find(a, stations: stations) { _ in
                .with { $0.durationS = 200; $0.distanceM = 260 }
            } }
            return out
        }, walk: { r in
            .with {
                ($0.kind, $0.durationS, $0.distanceM, $0.from.pos, $0.to.pos) = (
                    .access,
                    333,
                    330,
                    r.from.pos,
                    r.to.pos
                )
                $0.geometry = Polyline.encode([r.from.pos.coordinate, r.to.pos.coordinate])
            }
        })
        let ride = Fx.ride(
            "ic",
            line: Fx.ic,
            headsign: "Zürich HB",
            from: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "1", dep: UInt32(t), pos: bern),
            to: Fx.call(5, "Nowhere", id: "st:Parentch:1:sloid:99999", arr: UInt32(t + 3000), pos: Town.at(90_000, 0))
        )
        app.journeys.showOnboard(.init(journey: Journey(Fx.journey("a", [
            Fx.walk(
                .access,
                dep: UInt32(t - 600),
                arr: UInt32(t - 60),
                metres: 340,
                geometry: Polyline.encode([start, bern]),
                from: start,
                to: bern
            ), ride,
        ])), via: nil))
        tracking.start(journeyID: "a")
        let leg = try XCTUnwrap(tracking.trip?.rides[0].legs[0])
        return .with { r in
            (r.tripID, r.serviceDate, r.line, r.calls) = (leg.tripID, leg.serviceDate, leg.line, [leg.from, leg.to])
            r.calls[0].quay.label = "3"
            r.calls[0].quay.pos = Kante_V1_Coord(CLLocationCoordinate2D(latitude: 46.9487, longitude: 7.4391))
            r.liveInfo.state = .predicted
        }
    }

    func testLiveTimesDoNotWaitForAStationsModel() async throws {
        let models = Rides()
        var said = try await startToBern(models: models)
        tracking.stationS = 60 // (longer than the test)
        await rides.tell(said)
        await rides.open()
        await until("the platform is another one") { tracking.trip?.rides[0].from.quay.label == "3" }
        await until("its way is asked for") { await models.asked.count == 2 }
        // the walk still waits, and the train is late
        let dep = said.calls[0].dep + 300
        (said.calls[0].dep, said.calls[0].live) = (dep, true)
        await rides.tell(said)
        tracking.setHidden(true)
        tracking.setHidden(false) // (back in front it asks at once)
        await until("the delay is there") { tracking.trip?.rides[0].from.expectedDep == dep }
        XCTAssertEqual(tracking.trip?.steps[0].isStations, false)
        await models.open()
        await until("the station's way comes after it") { tracking.trip?.steps[0].isStations == true }
    }

    func testTheEnginesWalkStandsInForAStationsModel() async throws {
        let models = Rides(), said = try await startToBern(models: models)
        tracking.stationS = 0.05
        await rides.tell(said)
        await rides.open()
        await until("the engine's walk to the new platform") {
            tracking.trip?.rides[0].from.quay.label == "3" && tracking.trip?.steps[0].walkS == 333
        }
        XCTAssertEqual(tracking.trip?.steps[0].isStations, false)
        XCTAssertEqual(tracking.trip?.steps[0].routed, true)
        // the model is there after all
        await models.open()
        await until("the station's own way") { tracking.trip?.steps[0].isStations == true }
        XCTAssertNotEqual(tracking.trip?.steps[0].walkS, 333)
    }

    /// What is asked for a trip ends with it: at the start, while a moved platform waits for its way, and after that wait.
    func testEndingATripEndsWhatIsAskedForIt() async throws {
        actor Asks {
            private(set) var begun = 0, ended = 0
            func ways() async -> [StationAsk: StationWay] {
                begun += 1
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { ended += 1 }
                return [:]
            }
        }
        for limit in [30, 0.05] {
            let asks = Asks(), said = try await startToBern(models: Rides(), ways: { _ in await asks.ways() })
            tracking.stationS = limit
            await until("the start asks") { await asks.begun == 1 }
            await rides.tell(said)
            await rides.open()
            await until("the moved platform asks") { await asks.begun == 2 }
            if limit < 1 { await until("the engine's walk stands in") { tracking.trip?.steps[0].walkS == 333 } }
            tracking.stop()
            await until("both are given up") { await asks.ended == 2 }
            rides = Rides()
        }
    }

    func testAnotherWalkingSpeedWhileAStationIsAskedIsAskedForAgain() async throws {
        let models = Rides()
        _ = try await startToBern(models: models)
        await until("it is asked for") { await models.asked.count == 1 }
        app.settings.settings.walkKmh = 3
        await until("they walk at it") { tracking.follower?.options.walkKmh == 3 }
        await models.open()
        await until("the way at the new speed") { tracking.trip?.steps[0].isStations == true }
        let asked = await models.asked
        XCTAssertEqual(asked.count, 2)
    }

    func testTheLiveActivityLeadsBackToTheJourney() async throws {
        await leaveOff { _ in .gone }
        let live = LiveServices(app: app, notices: notices, defaults: defaults)
        (app.showSettings, app.searching) = (true, true)
        live.openTracking()
        XCTAssertFalse(app.searching)
        XCTAssertFalse(app.showSettings, "it is not left behind another screen")
        XCTAssertNil(live.tracking.leftOff, "it is looked for")
        live.appeared()
        XCTAssertNil(live.tracking.leftOff)
        // (the app has no engine here: it goes on as it was kept)
        await until("it is opened") { app.mapPath.last == .tracking("old") }
        XCTAssertFalse(live.tracking.isGone)
    }

    func testTheButtonsSpeakTheNewLanguage() throws {
        let before = AppText.shared.table
        defer { AppText.shared.table = before }
        let words = ReminderCenter.words
        let german = try XCTUnwrap(AppLanguage.of("de"))
        AppText.shared.table = .init(language: german, bundle: LanguageFiles.standard.bundle(german))
        XCTAssertNotEqual(ReminderCenter.words, words)
        tracking.relabel()
        XCTAssertEqual(Set(notices.buttons), Set(ReminderCenter.words))
    }

    func testNothingOfAVehicleGoesOnInTheBackground() {
        let vehicles = LiveVehiclesStore(app: app, kante: KanteClient(baseURL: nil))
        vehicles.open("trip|2026-12-08")
        vehicles.follow("trip|2026-12-08")
        XCTAssertTrue(vehicles.isBusy)
        vehicles.setActive(false)
        XCTAssertFalse(vehicles.isBusy)
        XCTAssertEqual(vehicles.followedKey, "trip|2026-12-08")
        vehicles.setActive(true)
        XCTAssertTrue(vehicles.isBusy)
        vehicles.setActive(false)
        vehicles.close("trip|2026-12-08")
    }

    /// The train is followed, the phone goes into the pocket for more than two minutes and comes out again: the map stays where the train was until
    /// it is known where it is now, and is there at once. It never shows the station it once started from.
    func testAfterAWhileInThePocketTheMapIsAtTheTrain() async throws {
        let a = Town.stop(1, "a", "Bern", Town.at(0, 0), at: now - 900), b = Town.stop(
            2,
            "b",
            "Zug",
            Town.at(20_000, 0),
            at: now + 900
        )
        func trip(at t: Double) -> Kante_V1_Trip {
            .with {
                ($0.tripID, $0.serviceDate, $0.calls) = ("trip", "2026-12-08", [a, b])
                ($0.position.state, $0.position.seq, $0.position.nextSeq) = (.between, 1, 2)
                ($0.position.dep, $0.position.arr, $0.position.t, $0.position.frac) = (
                    UInt32(now - 900),
                    UInt32(now + 900),
                    UInt32(t),
                    Float((t - now + 900) / 1800)
                )
            }
        }
        let ahead = EngineClock.ahead
        defer { (EngineClock.ahead, Wire.trip) = (ahead, nil) }
        Wire.trip = trip(at: now)
        wire()
        let host = app.map.hostView(), screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        host.view.frame = screen.bounds
        app.map.setCamera(center: Town.at(0, 3000), zoom: 15, duration: 0)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        let vehicles = LiveVehiclesStore(app: app, kante: wired), key = "trip|2026-12-08"
        func east() -> Double {
            Town.en(host.frame.center).e
        }
        vehicles.open(key)
        vehicles.follow(key)
        await until("the map is at the train") { abs(east() - 10_000) < 200 }

        vehicles.setActive(false)
        (EngineClock.ahead, Wire.trip) = (ahead + 300, nil)
        vehicles.setActive(true)
        for _ in 0 ..< 60 {
            XCTAssertEqual(east(), 10_000, accuracy: 200, "nothing new is known of it")
            try await Task.sleep(for: .milliseconds(10))
        }
        vehicles.setActive(false)
        Wire.trip = trip(at: now + 300)
        vehicles.setActive(true)
        await until("the map is where the train is now") {
            XCTAssertGreaterThan(east(), 9_800)
            return abs(east() - 13_333) < 200
        }
        vehicles.close(key)
    }

    /// The map of the app on a screen, as Start finds it: far out, over the whole journey.
    private func mapOnScreen(_ size: CGSize = CGSize(width: 402, height: 874)) -> (host: MapHost, screen: UIView) {
        let host = app.map.hostView(), screen = UIView(frame: CGRect(origin: .zero, size: size))
        host.view.frame = screen.bounds
        app.map.setCamera(center: Town.at(10_000, 0), zoom: 10, heading: 0, pitch: 0, duration: 0)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        return (host, screen)
    }
    private func fix(_ p: CLLocationCoordinate2D, ago: Double = 0) -> CLLocation {
        CLLocation(
            coordinate: p,
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: Date(timeIntervalSinceNow: -ago)
        )
    }
    private func off(_ p: CLLocationCoordinate2D) -> Double {
        LiveGeo.distM(
            app.map.viewport?.center ?? Town.at(90_000, 0),
            p
        )
    }

    /// However long before the trip Start is: the map goes to where they are at once, turned the way the phone points.
    func testStartGoesToWhereTheyAre() async throws {
        for minutesAhead in [41.0, 1200] { // (36 before the walk begins, and the day before)
            let map = mapOnScreen()
            list("a", in: minutesAhead, walk: 300)
            app.location.pretend(fix(Town.at(-300, 0)), heading: 40)
            tracking.start(journeyID: "a")
            await until("the map is at the traveller") {
                tracking.camera.isHere && off(Town.at(-300, 0)) < 150 && abs(app.map.zoom - 17.6) < 0.2
            }
            XCTAssertEqual(try XCTUnwrap(app.map.viewport).heading, 40, accuracy: 2)
            XCTAssertEqual(app.map.pitch, 45, accuracy: 2)
            // (a move by hand ends it, the location button brings it back)
            tracking.camera.pause()
            XCTAssertFalse(tracking.camera.isHere)
            tracking.camera.start()
            XCTAssertTrue(tracking.camera.isHere)
            tracking.stop()
            map.host.view.removeFromSuperview()
        }
    }

    /// The first Start of all: the system asks for the position and for notifications, and the app is not active until both are answered. The map does not wait.
    func testStartGoesToThemUnderAQuestionOfTheSystem() async throws {
        let map = mapOnScreen()
        defer { map.host.view.removeFromSuperview() }
        list("a", in: 41, walk: 300)
        app.location.pretend(fix(Town.at(-5000, 0), ago: 3600))
        tracking.camera.appState = { .inactive }
        tracking.start(journeyID: "a")
        await until("the map is at the first place") { off(Town.at(-300, 0)) < 150 }
        app.location.pretend(fix(Town.at(-900, 0)), heading: 40)
        await until("the map is at the traveller") { tracking.camera.isHere && off(Town.at(-900, 0)) < 150 }
    }

    /// Start on a small iPhone: the sheet stands at half its height and goes down only then. How close the map is comes from what is free in the end.
    func testHowCloseTheMapIsWaitsForTheSheet() async throws {
        let map = mapOnScreen(CGSize(width: 375, height: 667))
        defer { map.host.view.removeFromSuperview() }
        let close = try walkToABend()
        // (the second time after a trip that was ended before the sheet had come down: it has long been where it is as Start is touched)
        for endsFirst in [false, true] {
            app.map.insets = Self.halfUp
            if endsFirst {
                tracking.start(journeyID: "a")
                await until("the map is at the traveller") { tracking.camera.isHere }
                try await Task.sleep(for: .milliseconds(200))
                tracking.stop()
                try await Task.sleep(for: .milliseconds(800))
            }
            tracking.start(journeyID: "a")
            await until("the map is at the traveller") { tracking.camera.isHere }
            try await Task.sleep(for: .milliseconds(200))
            app.map.insets = Self.down
            await until("the bend is seen, \(endsFirst)") { abs(app.map.zoom - close) < 0.06 }
            tracking.stop()
            app.map.setCamera(zoom: 10, duration: 0)
        }
    }

    /// The phone has much to do at Start, and the sheet goes down only when how close the map is was chosen already.
    func testTheMapFollowsASheetThatComesDownLate() async throws {
        let map = mapOnScreen(CGSize(width: 375, height: 667))
        defer { map.host.view.removeFromSuperview() }
        let close = try walkToABend()
        app.map.insets = Self.halfUp
        tracking.start(journeyID: "a")
        await until("the map is as close as it is on foot") {
            tracking.camera.isHere && abs(app.map.zoom - FollowCam.walkZoom) < 0.06
        }
        try await Task.sleep(for: .milliseconds(800))
        app.map.insets = Self.down
        await until("the bend is seen") { abs(app.map.zoom - close) < 0.06 }
        tracking.stop()
    }

    /// They pull the sheet up to read, and let it down again: the map does not go in and out for that, nor for a little more room.
    func testHowCloseTheMapIsStaysWhenTheSheetGoesUpAndDown() async throws {
        let map = mapOnScreen(CGSize(width: 375, height: 667))
        defer { map.host.view.removeFromSuperview() }
        let close = try walkToABend()
        app.map.insets = Self.down
        tracking.start(journeyID: "a")
        await until("the bend is seen") { abs(app.map.zoom - close) < 0.06 }
        var bitLower = Self.down
        bitLower.bottom -= 30
        for (name, insets) in [("up", Self.halfUp), ("down", Self.down), ("a bit lower", bitLower)] {
            app.map.insets = insets
            for _ in 0 ..< 15 {
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertEqual(app.map.zoom, close, accuracy: 0.06, name)
            }
        }
        tracking.stop()
    }

    private static let halfUp = UIEdgeInsets(top: 150, left: 0, bottom: 440, right: 0), down = UIEdgeInsets(
        top: 150,
        left: 0,
        bottom: 230,
        right: 0
    )
    /// A walk whose first bend is out of sight on a small iPhone as close as the map usually is, as journey "a".
    /// - Returns: how close the map is for it to be seen, with the sheet down
    private func walkToABend() throws -> Double {
        let t = now + 2400, way = [Town.at(-150, 100), Town.at(-150, 0), Town.at(0, 0)], a = Town.stop(
            1,
            "a",
            "Bern",
            Town.at(0, 0),
            at: t
        ), b = Town.stop(2, "b", "Zug", Town.at(20_000, 0), at: t + 1800)
        app.journeys.showOnboard(.init(
            journey: Journey(Fx.journey(
                "a",
                [Town.walk(.access, way, dep: t - 300, seconds: 300, to: a), Town.ride("a", a, b)]
            )),
            via: nil
        ))
        app.location.pretend(fix(way[0]), heading: 180)
        let free = 667.0 - 150 - 230, seen = FollowCam.ahead(
            below: 0,
            above: free * (FollowCam.dotAt - 0.08),
            height: 667,
            zoom: FollowCam.walkZoom,
            latitude: way[0].latitude,
            pitch: FollowCam.pitch
        )
        let close = FollowCam.walkZoom(bend: try XCTUnwrap(FollowCam.bend(LiveLine(way), fromKm: 0)), seen: seen)
        XCTAssertLessThan(close, FollowCam.walkZoom - 0.1, "(the bend is out of sight at the usual one)")
        return close
    }

    /// Behind another page it rests, and is right at once when the map is seen again.
    func testTheMapBehindAnotherPageIsLeftAlone() async throws {
        let map = mapOnScreen()
        defer { map.host.view.removeFromSuperview() }
        list("a", in: 35, walk: 300)
        app.location.pretend(fix(Town.at(-300, 0)), heading: 40)
        tracking.start(journeyID: "a")
        await until("the map is at the traveller") { tracking.camera.isHere && off(Town.at(-300, 0)) < 150 }
        try await Task.sleep(for: .seconds(1))
        app.map.isCovered = true
        app.location.pretend(fix(Town.at(-900, 0)), heading: 40)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertGreaterThan(off(Town.at(-900, 0)), 400)
        app.map.isCovered = false
        await until("it is where they are now") { off(Town.at(-900, 0)) < 150 }
    }

    /// The trip goes on with the phone in the pocket, and the map is open: the way behind them is not drawn, and is right at once when the app is back.
    func testTheWayBehindThemIsNotDrawnInTheBackground() async throws {
        let map = mapOnScreen(), layer = JourneyMapLayer(app: app, tracking: tracking)
        defer { app.map.remove(layer); map.host.view.removeFromSuperview() }
        list("a", in: 5, walk: 300)
        app.location.pretend(fix(Town.at(-300, 0)), heading: 90)
        tracking.start(journeyID: "a")
        app.map.add(layer)
        await until("the map is at the traveller") { tracking.camera.isHere && off(Town.at(-300, 0)) < 150 }
        // (what is drawn at first has come to its end)
        func settled() async {
            var was: JourneyMapParts.Progress?
            repeat { was = layer.went; try? await Task.sleep(for: .milliseconds(700)) } while was != layer.went
        }
        await settled()
        let before = layer.went
        app.location.pretend(fix(Town.at(-250, 0)), heading: 90)
        await until("the way behind them is drawn") { layer.went != before }
        await settled()
        app.map.isBehind = true
        let was = layer.went
        for x in [-200.0, -150, -100] {
            app.location.pretend(fix(Town.at(x, 0)), heading: 90)
            try await Task.sleep(for: .milliseconds(400))
        }
        XCTAssertEqual(layer.went, was, "nothing is drawn")
        app.map.isBehind = false
        await until("it is drawn now") { layer.went != was }
    }

    /// Back from the background the map counts as seen a moment before the app may draw: it is where they are at once, and does not glide the whole way.
    func testTheMapDoesNotGlideAfterThePhoneWasInThePocket() async throws {
        let map = mapOnScreen()
        // (in a window: only there it glides)
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.rootViewController = UIViewController()
        window.rootViewController!.view.addSubview(map.screen)
        window.isHidden = false
        defer {
            map.host.view.removeFromSuperview()
            window.isHidden = true
        }
        list("a", in: 35, walk: 300)
        app.location.pretend(fix(Town.at(-300, 0)), heading: 40)
        tracking.start(journeyID: "a")
        await until("the map is at the traveller") { tracking.camera.isHere && off(Town.at(-300, 0)) < 150 }
        try await Task.sleep(for: .seconds(1))
        var state = UIApplication.State.background
        tracking.camera.appState = { state }
        app.map.isBehind = true
        app.location.pretend(fix(Town.at(-3000, 0)), heading: 40)
        try await Task.sleep(for: .milliseconds(400))
        app.map.isBehind = false
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertLessThan(off(Town.at(-300, 0)), 150, "not before the app may draw")
        // (each frame: `viewport` tells only of where it comes to rest)
        var onTheWay: [Double] = []
        app.map.onCameraMove(self) { f in
            let left = LiveGeo.distM(f.center, Town.at(-3000, 0))
            if left > 150, LiveGeo.distM(f.center, Town.at(-300, 0)) > 150 { onTheWay.append(left) }
        }
        state = .inactive
        await until("it is where they are now") { off(Town.at(-3000, 0)) < 150 }
        XCTAssertEqual(onTheWay, [], "in one step")
    }

    /// Moved by hand the day before the trip: the way back is there. A step they looked at is let go once the trip goes on, and the map stays.
    func testTheWayBackAndTheStepOnTheMap() async throws {
        list("b", in: 20 * 60, walk: 300)
        tracking.start(journeyID: "b")
        XCTAssertFalse(tracking.canGoBack)
        tracking.camera.pause()
        XCTAssertEqual(tracking.canGoBack, app.location.isAuthorized && app.location.isPrecise)

        list("a", in: 3.0 / 60, walk: 200)
        tracking.start(journeyID: "a")
        XCTAssertEqual(tracking.currentStep, 0)
        tracking.look(at: StepFocus(step: 1))
        XCTAssertEqual(tracking.camera.state, .paused)
        XCTAssertNotNil(app.journeys.focusedPart)
        await until("the train leaves") { tracking.currentStep == 1 }
        XCTAssertNil(tracking.focus)
        XCTAssertNil(app.journeys.focusedPart)
        XCTAssertEqual(tracking.camera.state, .paused, "the map is still theirs")
    }

    /// The sheet of a journey, in a window of its own.
    /// - Parameters:
    ///   - ride: the one they are on: the sixth of seven, from Dietikon
    ///   - left: seconds until it is over
    private func sheetUnderWay(rides: Int = 7, on ride: Int = 5,
                               left: Double = 300) async throws -> (window: UIWindow, live: LiveServices)
    {
        let towns = ["Olten", "Aarau", "Lenzburg", "Baden", "Wettingen", "Dietikon", "Altstetten"],
            names = (0 ..< rides).map { towns[$0 % 7] + ($0 < 7 ? "" : " \($0)") } + ["Zug"]
        // (ten minutes each)
        let stops = names.indices.map { Town.stop(
            UInt32($0 + 1),
            names[$0],
            names[$0],
            Town.at(Double($0) * 5000, 0),
            at: now + Double($0 - ride - 1) * 600 + left
        ) }
        app.journeys.showOnboard(.init(
            journey: Journey(Fx.journey("a", (0 ..< rides).map { Town.ride("r\($0)", stops[$0], stops[$0 + 1]) })),
            via: nil
        ))
        app.page = .map
        app.open(.tracking("a"))
        app.sheetHeight = 460 // (there is no sheet around it here, and the steps come up with its height)
        let live = LiveServices(app: app, notices: notices, defaults: defaults)
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window
            .rootViewController = UIHostingController(rootView: TrackingScreen(journeyID: "a").environment(app!)
                .environment(app.settings).environment(app.location)
                .environment(SearchStore()).environment(app.journeys).outdoorStores(app).addonStores(app)
                .liveStores(live))
        window.isHidden = false
        await until("it is followed") { live.tracking.currentStep != nil }
        return (window, live)
    }
    private func lists(in window: UIWindow) -> [UIScrollView] {
        func all(_ v: UIView) -> [UIView] {
            [v] + v.subviews.flatMap(all)
        }
        return all(window).compactMap { $0 as? UIScrollView }
    }
    /// How far the list in it is scrolled down.
    private func scrolled(in window: UIWindow) -> CGFloat {
        lists(in: window)
            .map { $0.contentOffset.y + $0.adjustedContentInset.top }.max() ?? 0
    }

    /// At half height too the whole journey is there, at the step under way, and it scrolls to its end; what to do now stays over it.
    func testWhatTheSheetShowsUnderWay() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let (window, live) = try await sheetUnderWay()
        defer { live.tracking.stop(); window.isHidden = true }
        window
            .frame = CGRect(x: 0, y: 0, width: 402,
                            height: 874) // (on a Mac's whole screen the list would come to its end)
        func shows(_ name: String) -> Bool {
            VoiceOverTree.labels(in: window).contains { $0.contains(name) }
        }
        await until("the lowest height is there") {
            !lists(in: window).isEmpty && lists(in: window).allSatisfy { !$0.isScrollEnabled }
        }
        XCTAssertFalse(shows("Aarau"), "at the lowest height only what to do now")
        await until("the list waits at the step under way") { scrolled(in: window) > 200 }

        app.detent = .half
        await until("the whole journey is there") { shows("Aarau") && shows("Zug") }
        await until("it scrolls") { lists(in: window).contains { $0.isScrollEnabled } }
        try await Task.sleep(for: .seconds(1))
        let half = scrolled(in: window)
        XCTAssertGreaterThan(half, 200, "it is at the step under way")
        app.detent = .large
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(scrolled(in: window), half, accuracy: 40, "and there at full height too")

        // a part that a station's 3D view has chosen ("Done"): over with the way back to where they are, and with the guide
        live.tracking.camera.pause()
        app.journeys.focusedPart = 1
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(app.journeys.focusedPart, 1)
        live.tracking.camera.start()
        await until("the whole trip is on the map") { app.journeys.focusedPart == nil }
        app.journeys.focusedPart = 1
        window.rootViewController = UIViewController()
        await until("and after the guide") { app.journeys.focusedPart == nil }
    }

    /// At rest the step under way is seen from its first line on: the ring and the time in it begin under what to do now, and under the list's fading edge.
    /// The rows over it become higher and lower with the text here, as they do when a delay comes in.
    func testTheStepUnderWayIsSeenFromItsFirstLine() async throws {
        try await firstLines()
    }
    func testTheStepUnderWayIsSeenFromItsFirstLineOnASmallIPhone() async throws {
        try await firstLines(CGRect(
            x: 0,
            y: 0,
            width: 375,
            height: 667
        ))
    }

    private func firstLines(_ screen: CGRect? = nil) async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let (window, live) = try await sheetUnderWay(rides: 14, on: 4)
        defer { live.tracking.stop(); window.isHidden = true }
        if let screen { window.frame = screen }
        app.detent = .half
        await stands("Wettingen", in: window, "at half height")
        window.traitOverrides.preferredContentSizeCategory = .extraExtraExtraLarge
        await stands("Wettingen", in: window, "at half height with large text")
        live.tracking.look(at: StepFocus(step: 12))
        await stands("Altstetten", in: window, "the one that was tapped")
        live.tracking.look(at: nil)
        window.traitOverrides.preferredContentSizeCategory = .large
        await stands("Wettingen", in: window, "with the text as it was")
        app.detent = .large
        await stands("Wettingen", in: window, "as far up as it goes")
        for size in [UIContentSizeCategory.accessibilityLarge, .large] {
            window.traitOverrides.preferredContentSizeCategory = size
            await stands("Wettingen", in: window, "\(size.rawValue)")
        }
        app.detent = .half
        await stands("Wettingen", in: window, "at half height again")
    }

    /// The next one too, once the trip has come to it.
    func testAStepReachedOnTheWayIsSeenFromItsFirstLine() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let (window, live) = try await sheetUnderWay(rides: 14, on: 4, left: 15)
        defer { live.tracking.stop(); window.isHidden = true }
        app.detent = .half
        await until("the list is at the one before") { scrolled(in: window) > 200 }
        for _ in 0 ..< 300 where live.tracking.currentStep != 10 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(live.tracking.currentStep, 10, "the next train is under way")
        await stands("Dietikon", in: window, "after")
    }

    /// The ring of the ride from `station` comes to stand right under the list's fading edge, and stays there.
    private func stands(_ station: String, in window: UIWindow, _ what: String, line: UInt = #line) async {
        /// From the lower edge of what stands over the list.
        func gap() -> CGFloat? {
            guard let list = lists(in: window).max(by: { $0.contentSize.height < $1.contentSize.height })
            else { return nil }
            let edge = list.convert(list.bounds, to: nil).minY + list.adjustedContentInset.top,
                all = VoiceOverTree.frames(in: window)
            guard let row = all.first(where: { $0.name == station || $0.name.hasPrefix(station + ",") })?.frame
            else { return nil }
            // (the ring is drawn with the strip, 28 points round the middle of its sign, which is what has a frame)
            return all.filter { $0.name == "Bus" }.map { $0.frame.midY - 14 }
                .min { abs($0 - row.minY) < abs($1 - row.minY) }.map { $0 - edge }
        }
        var last: CGFloat?, same = 0
        for _ in 0 ..< 100 where same < 6 {
            try? await Task.sleep(for: .milliseconds(200))
            let now = gap()
            same = now != nil && now == last && (10 ... 24).contains(now!) ? same + 1 : 0
            last = now
        }
        XCTAssertGreaterThanOrEqual(last ?? -1000, 10, "\(what): under the edge", line: line)
        XCTAssertLessThanOrEqual(last ?? 1000, 24, "\(what): too far down", line: line)
    }

    /// With the location off that is told with what to do now at the lowest height, which has room for both; at half height all of it after the journey.
    func testThatTheLocationIsOffFitsTheLowestHeight() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let (window, live) = try await sheetUnderWay()
        defer { live.tracking.stop(); window.isHidden = true }
        app.location.changed(.denied, isPrecise: true)
        func says(_ text: String) -> Bool {
            VoiceOverTree.labels(in: window).contains { $0.contains(text) }
        }
        await until("it is told") { says("Location is off") && says("Turn it on in Settings") }
        XCTAssertFalse(says("While your iPhone is locked"))
        await until("the lowest height has grown for it") { app.nowHeight > 150 }
        XCTAssertLessThanOrEqual(app.nowHeight + PresentationDetent.nowFoot, PresentationDetent.nowMost)
        app.detent = .half
        await until("all of it after the journey") { says("While your iPhone is locked") && says("Zug") }
        let labels = VoiceOverTree.labels(in: window)
        XCTAssertEqual(labels.filter { $0.contains("Location is off") }.count, 1)
        XCTAssertGreaterThan(
            try XCTUnwrap(labels.firstIndex { $0.contains("Location is off") }),
            try XCTUnwrap(labels.lastIndex { $0.contains("Zug") })
        )
    }

    /// A tapped step is the one the list goes to, with all the others still there.
    func testATappedStepIsInView() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let (window, live) = try await sheetUnderWay()
        defer { live.tracking.stop(); window.isHidden = true }
        app.detent = .large
        await until("the list is at the step under way") { scrolled(in: window) > 200 }
        try await Task.sleep(for: .seconds(1))
        let there = scrolled(in: window)
        live.tracking.look(at: StepFocus(step: 1))
        XCTAssertEqual(app.detent, .half)
        await until("it goes to the one tapped") { scrolled(in: window) < there - 100 }
        XCTAssertTrue(VoiceOverTree.labels(in: window).contains { $0.contains("Zug") }, "the rest is there")
        live.tracking.look(at: nil)
        await until("and back") { abs(scrolled(in: window) - there) < 40 }
    }

    /// Nobody knows yet where they are: the map waits at the trip's first place, never over the whole of it, and goes once a position comes.
    func testStartWaitsForThePositionAtTheFirstPlace() async throws {
        let map = mapOnScreen()
        defer { map.host.view.removeFromSuperview() }
        list("a", in: 35, walk: 300)
        // (the phone points elsewhere, and its last place is an hour old)
        app.location.pretend(fix(Town.at(-5000, 0), ago: 3600), heading: 200)
        tracking.start(journeyID: "a")
        XCTAssertFalse(tracking.camera.isHere, "the button does not say that the map is where they are")
        await until("the map is at the first place") { off(Town.at(-300, 0)) < 150 && abs(app.map.zoom - 17.6) < 0.2 }
        XCTAssertEqual(try XCTUnwrap(app.map.viewport).heading, 90, accuracy: 2, "the way there")
        app.location.pretend(fix(Town.at(-900, 0)))
        await until("the map is at the traveller") { tracking.camera.isHere && off(Town.at(-900, 0)) < 150 }
    }

    /// A line's card after a while on another page: the nearest to follow is not one of those the search once found.
    func testALinesCardForgetsWhatTheSearchFound() async {
        let line = Fx.line("6", category: "T", mode: .tram)
        func tram(_ id: String) -> Kante_V1_Vehicle {
            .with { ($0.tripID, $0.serviceDate, $0.line, $0.from, $0.to) = (
                id,
                "2026-12-08",
                line,
                Kante_V1_Coord(Town.at(0, 0)),
                Kante_V1_Coord(Town.at(500, 0))
            ) }
        }
        defer { Wire.vehicles = nil }
        Wire.vehicles = .with { $0.vehicles = [tram("now")] }
        wire()
        let vehicles = LiveVehiclesStore(app: app, kante: wired), p = Town.at(0, 0)
        vehicles.show(line: .init(id: LineSearch.key(line), line: line, vehicles: [tram("found")],
                                  box: .init(
                                      west: p.longitude - 0.02,
                                      south: p.latitude - 0.02,
                                      east: p.longitude + 0.02,
                                      north: p.latitude + 0.02
                                  )))
        XCTAssertEqual(vehicles.lineVehicles.map(\.tripID), ["found"])
        await until("the line's own answer is here") { vehicles.lineVehicles.map(\.tripID) == ["now"] }
        app.map.isAsleep = true
        vehicles.update()
        XCTAssertEqual(vehicles.lineVehicles.map(\.tripID), [])
        Wire.vehicles = .with { $0.vehicles = [tram("later")] }
        app.map.isAsleep = false
        vehicles.update()
        XCTAssertEqual(vehicles.lineVehicles.map(\.tripID), [])
        await until("it is heard of again") { vehicles.lineVehicles.map(\.tripID) == ["later"] }
        vehicles.show(line: nil)
    }

    /// The train they are in is 2 km further on by the engine's times, and so not in what the map shows: it is asked for all the same, and stays on the map where an answer has left it out.
    func testTheTrainTheyAreInIsAskedForBeyondTheView() async throws {
        let t = Date().timeIntervalSince1970, path = Polyline.encode(
            [Town.at(0, 0), Town.at(9000, 0)],
            precision: Polyline.hopPrecision
        )
        let train = Kante_V1_Vehicle.with {
            ($0.tripID, $0.serviceDate, $0.line, $0.from, $0.to) = (
                "train",
                "2026-12-08",
                Fx.line("6", category: "S", mode: .rail),
                Kante_V1_Coord(Town.at(0, 0)),
                Kante_V1_Coord(Town.at(9000, 0))
            )
            ($0.dep, $0.arr, $0.nextSeq, $0.way.path) = (UInt32(t - 240), UInt32(t + 210), 2, path)
        }
        defer { (Wire.vehicles, Wire.boxes) = (nil, []) }
        (Wire.vehicles, Wire.boxes) = (.with { $0.vehicles = [train] }, [])
        wire()
        app.settings.settings.liveVehicles = true
        app.map.hasDrawn = true
        let vehicles = LiveVehiclesStore(app: app, kante: wired, ways: TrackWays { nil })
        app.location.listen("own") { _ in } // (the simulator is somewhere, too)
        defer { vehicles.stop() }
        func look(at c: CLLocationCoordinate2D) {
            app.map.settled(MapViewport(
                center: c,
                region: .init(center: c, latitudinalMeters: 900, longitudinalMeters: 900),
                bounds: GeoBox(
                    west: c.longitude - 0.006,
                    south: c.latitude - 0.004,
                    east: c.longitude + 0.006,
                    north: c.latitude + 0.004
                ),
                zoom: 16,
                heading: 0,
                pitch: 0,
                distance: 1500,
                size: CGSize(width: 393, height: 852)
            ))
            vehicles.update()
        }
        /// 40 s behind the engine, at 20 m/s.
        func goes(_ seconds: ClosedRange<Double>) {
            for s in stride(from: seconds.lowerBound, through: seconds.upperBound, by: 1) {
                vehicles.own.take(CLLocation(
                    coordinate: Town.at(20 * (200 + s), 0),
                    altitude: 500,
                    horizontalAccuracy: 5,
                    verticalAccuracy: 5,
                    course: 90,
                    courseAccuracy: 5,
                    speed: 20,
                    speedAccuracy: 0.5,
                    timestamp: Date(timeIntervalSince1970: t + s)
                ))
            }
        }
        goes(-60 ... -50)
        look(at: Town.at(20 * 200, 0))
        await until("the train is there") { vehicles.vehicles.map(\.id) == ["train|2026-12-08"] }
        let asked = try XCTUnwrap(Wire.boxes.last)
        XCTAssertTrue(
            asked.contains(point: Town.at(20 * 200 + 3000, 0)) && asked.contains(point: Town.at(20 * 200 - 3000, 0)),
            "beyond the view"
        )
        XCTAssertLessThan(Self.diagonalKm(asked), 15)
        goes(-49 ... 0)
        XCTAssertEqual(vehicles.own.id, "train|2026-12-08")
        let seat = try XCTUnwrap(vehicles.carried(), "the camera of a trip goes with it")
        XCTAssertLessThan(
            LiveGeo.distM(seat, Town.at(20 * 200, 0)),
            100,
            "where the phone is, not 800 m ahead by the times"
        )
        // It is not in the answers any more.
        Wire.vehicles = .with { $0.vehicles = [] }
        for k in 1 ... 4 {
            let n = Wire.boxes.count
            look(at: Town.at(4000, 9000 * Double(k)))
            await until("asked again") { Wire.boxes.count > n }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(vehicles.vehicles.map(\.id), ["train|2026-12-08"], "it stays")
        XCTAssertEqual(vehicles.own.id, "train|2026-12-08")
    }

    /// A train waits for the way over the points to its platform, a bus for nothing; and what was still being laid when another view or none is looked at is dropped.
    func testATrainWaitsForItsTracks() async throws {
        func vehicle(_ id: String, _ mode: Kante_V1_Mode) -> Kante_V1_Vehicle {
            .with {
                ($0.tripID, $0.serviceDate, $0.line, $0.from, $0.to) = (
                    id,
                    "2026-12-08",
                    Fx.line("6", category: "S", mode: mode),
                    Kante_V1_Coord(Town.at(0, 0)),
                    Kante_V1_Coord(Town.at(500, 0))
                )
                $0.way.path = Polyline.encode([Town.at(0, 0), Town.at(500, 0)], precision: Polyline.hopPrecision)
            }
        }
        defer { Wire.vehicles = nil }
        wire()
        let p = Town.at(0, 0), trips: Set = ["bus|2026-12-08", "train|2026-12-08"]
        func box(_ east: Double) -> LiveBox {
            LiveBox(
                south: p.latitude - 0.02,
                west: p.longitude + east - 0.02,
                north: p.latitude + 0.02,
                east: p.longitude + east + 0.02
            )
        }
        /// What is done while the train's way is looked for, and what is on the map after that.
        func shown(_ meanwhile: (LiveVehiclesStore) -> Void) async -> [String] {
            Wire.vehicles = .with { $0.vehicles = [vehicle("bus", .bus), vehicle("train", .rail)] }
            let (opened, open) = AsyncStream.makeStream(of: Void.self)
            let vehicles = LiveVehiclesStore(
                app: app,
                kante: wired,
                ways: TrackWays { for await _ in opened { break }; return nil }
            )
            vehicles.watch(trips: trips, view: box(0))
            await until("the bus is there") { vehicles.vehicles.map(\.id) == ["bus|2026-12-08"] }
            meanwhile(vehicles)
            open.yield()
            for _ in 0 ..< 30 where vehicles.vehicles.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
            defer { vehicles.watch(trips: nil); vehicles.stop() }
            return vehicles.vehicles.map(\.id).sorted()
        }
        let both = await shown { _ in }
        XCTAssertEqual(both, trips.sorted())
        let none = await shown { $0.stop() }
        XCTAssertEqual(none, [])
        let other = await shown { Wire.vehicles = .with { $0.vehicles = [vehicle("bus", .bus)] }; $0.watch(
            trips: trips,
            view: box(1)
        ) }
        XCTAssertEqual(other, ["bus|2026-12-08"])
    }

    /// The trains of the journey under way have the times that its progress and "Get off" go by; the others those they most likely run at.
    func testTheTrainsOfTheJourneyHaveItsTimes() async throws {
        let now = Date.now.timeIntervalSince1970, line = Fx.line("1", category: "IC", mode: .rail)
        defer { Wire.vehicles = nil }
        Wire.vehicles = .with { $0.vehicles = ["mine", "other"].map { id in .with {
            ($0.tripID, $0.serviceDate, $0.line, $0.from, $0.to) = (
                id,
                "2026-12-08",
                line,
                Kante_V1_Coord(Town.at(0, 0)),
                Kante_V1_Coord(Town.at(9000, 0))
            )
            ($0.dep, $0.arr, $0.nextSeq) = (UInt32(now - 100), UInt32(now + 500), 2)
        } } }
        wire()
        let vehicles = LiveVehiclesStore(app: app, kante: wired, ways: TrackWays { nil }), p = Town.at(0, 0)
        vehicles.mineKey = "mine|2026-12-08"
        vehicles.show(line: .init(
            id: LineSearch.key(line),
            line: line,
            vehicles: [],
            box: .init(
                west: p.longitude - 0.02,
                south: p.latitude - 0.02,
                east: p.longitude + 0.02,
                north: p.latitude + 0.02
            )
        ))
        await until("both are there") { vehicles.vehicles.count == 2 }
        // (by how much the rules move the others: likely.rs)
        let hops = Dictionary(uniqueKeysWithValues: vehicles.vehicles.map { ($0.id, $0.hop) })
        XCTAssertEqual(hops["mine|2026-12-08"]?.dep, (now - 100).rounded(.down))
        XCTAssertNil(try XCTUnwrap(hops["mine|2026-12-08"]).likely)
        XCTAssertNotNil(try XCTUnwrap(hops["other|2026-12-08"]).likely)
        vehicles.show(line: nil)
        vehicles.stop()
    }

    /// As many as are on the map at once (the rules' `LIMIT`).
    private static let vehiclesShown = 300
    private static func diagonalKm(_ b: LiveBox) -> Double {
        LiveGeo.distM(.init(latitude: b.south, longitude: b.west), .init(latitude: b.north, longitude: b.east)) / 1000
    }

    /// A journey is followed: from near all vehicles are on the map as without one, from further off the journey's own; and of too many it is not those that are left out.
    func testTheOthersStayOnTheMapDuringAJourney() async throws {
        let now = Date.now.timeIntervalSince1970, line = Fx.line("4", category: "T", mode: .tram)
        defer { (Wire.vehicles, Wire.boxes) = (nil, []) }
        func vehicle(_ id: String, _ east: Double) -> Kante_V1_Vehicle {
            .with {
                ($0.tripID, $0.serviceDate, $0.line, $0.from, $0.to) = (
                    id,
                    "2026-12-08",
                    line,
                    Kante_V1_Coord(Town.at(east, 0)),
                    Kante_V1_Coord(Town.at(east + 400, 0))
                )
                ($0.dep, $0.arr, $0.nextSeq) = (UInt32(now - 60), UInt32(now + 600), 2)
            }
        }
        Wire.vehicles = .with { v in
            v.vehicles = (0 ..< Self.vehiclesShown + 20).map { vehicle("other\($0)", Double($0 % 40) * 10) }
            v.vehicles.append(vehicle("mine", 9000))
        }
        wire()
        app.settings.settings.liveVehicles = true
        app.map.hasDrawn = true
        let vehicles = LiveVehiclesStore(app: app, kante: wired, ways: TrackWays { nil }), c = Town.at(0, 0),
            mine = "mine|2026-12-08"
        defer { vehicles.watch(trips: nil); vehicles.stop() }
        func look(from zoom: Double) {
            app.map.settled(MapViewport(
                center: c,
                region: .init(center: c, latitudinalMeters: 900, longitudinalMeters: 900),
                bounds: GeoBox(
                    west: c.longitude - 0.006,
                    south: c.latitude - 0.004,
                    east: c.longitude + 0.006,
                    north: c.latitude + 0.004
                ),
                zoom: zoom,
                heading: 0,
                pitch: 0,
                distance: 1500,
                size: CGSize(width: 393, height: 852)
            ))
            vehicles.update()
        }
        look(from: 16)
        vehicles.watch(trips: [mine], view: LiveBox(
            south: c.latitude - 0.02,
            west: c.longitude - 0.02,
            north: c.latitude + 0.02,
            east: c.longitude + 0.13
        ))
        await until("all of them") { vehicles.vehicles.count == Self.vehiclesShown }
        XCTAssertNotNil(vehicles.vehicle(mine), "the farthest of them, and never left out")
        XCTAssertLessThan(Self.diagonalKm(try XCTUnwrap(Wire.boxes.last)), 4, "asked for is what the map shows")
        vehicles.mineKey = mine
        XCTAssertEqual(vehicles.focusedVehicle, mine)
        XCTAssertFalse(vehicles.stepsOthersBack)
        look(from: 12)
        await until("the journey's own") { vehicles.vehicles.map(\.id) == [mine] }
        look(from: 16)
        await until("all of them again") { vehicles.vehicles.count > 200 }
        app.settings.settings.liveVehicles = false
        vehicles.update()
        await until("as Settings says") { vehicles.vehicles.map(\.id) == [mine] }
    }

    /// The survey of the tracks is read before the first train comes, but only for a map that shows vehicles, and not in the way of its first frame.
    func testTheTracksAreReadOnceTheMapIsDrawn() async {
        actor Reads { private(set) var count = 0; func add() {
            count += 1
        } }
        // (the survey is let go at once: whoever asks again reads it again)
        let reads = Reads(), ways = TrackWays(rest: 0) { await reads.add(); return nil }, vehicles = LiveVehiclesStore(
            app: app,
            kante: KanteClient(baseURL: nil),
            ways: ways
        ), c = Town.at(0, 0)
        func look(from zoom: Double) {
            app.map.settled(MapViewport(
                center: c,
                region: .init(center: c, latitudinalMeters: 900, longitudinalMeters: 900),
                bounds: GeoBox(
                    west: c.longitude - 0.01,
                    south: c.latitude - 0.01,
                    east: c.longitude + 0.01,
                    north: c.latitude + 0.01
                ),
                zoom: zoom,
                heading: 0,
                pitch: 0,
                distance: 1500,
                size: CGSize(width: 393, height: 852)
            ))
            vehicles.update()
        }
        defer { vehicles.stop() }
        look(from: 15)
        await turns()
        var n = await reads.count
        XCTAssertEqual(n, 0, "nothing of the map is drawn yet")
        app.map.hasDrawn = true
        app.settings.settings.liveVehicles = false
        look(from: 15)
        await turns()
        n = await reads.count
        XCTAssertEqual(n, 0, "Settings has them off")
        app.settings.settings.liveVehicles = true
        look(from: 12)
        await turns()
        n = await reads.count
        XCTAssertEqual(n, 0, "too far away for vehicles")
        look(from: 15)
        await until("it is read") { await reads.count == 1 }
        await until("it is let go") { await !ways.hasNet }
        look(from: 15.5)
        await turns()
        n = await reads.count
        XCTAssertEqual(n, 1, "once")
    }

    /// No time passes for the app in the background: the survey does not wait there to be let go.
    func testInTheBackgroundTheTracksAreNotKept() async {
        let ways = TrackWays { nil }, vehicles = LiveVehiclesStore(
            app: app,
            kante: KanteClient(baseURL: nil),
            ways: ways
        )
        await ways.getReady()
        var has = await ways.hasNet
        XCTAssertTrue(has)
        vehicles.setActive(false)
        await until("it is let go") { await !ways.hasNet }
        has = await ways.hasNet
        XCTAssertFalse(has)
    }

    /// Nobody has chosen them: a map near enough shows them, and asks the app's engine for them (in a test never the real one).
    func testTheMapsVehiclesAreOnAndComeFromTheAppsEngine() async {
        defer { Wire.vehicles = nil }
        Wire.vehicles = .with { $0.vehicles = [.with { ($0.tripID, $0.serviceDate, $0.from, $0.to) = (
            "tram",
            "2026-12-08",
            Kante_V1_Coord(Town.at(0, 0)),
            Kante_V1_Coord(Town.at(500, 0))
        ) }] }
        wire()
        let host = app.map.hostView(), screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        host.view.frame = screen.bounds
        app.map.setCamera(center: Town.at(0, 0), zoom: 15, duration: 0)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        let vehicles = LiveServices(app: app, notices: notices, defaults: defaults).vehicles
        await until("they are there") {
            vehicles.update()
            return vehicles.vehicles.map(\.id) == ["tram|2026-12-08"]
        }
        app.settings.settings.liveVehicles = false
        vehicles.update()
        XCTAssertTrue(vehicles.vehicles.isEmpty, "turned off")
    }

    /// The first question gets lost, as in a tunnel, and the map does not move: they are there a moment later, not with the next turn (15 s).
    func testAFirstQuestionThatGotLostIsSoonAskedAgain() async {
        defer { Wire.vehicles = nil }
        (Wire.vehicles, Wire.vehiclesFailed) = (nil, 0)
        wire()
        let map = mapOnScreen()
        defer { map.host.view.removeFromSuperview() }
        app.map.setCamera(center: Town.at(0, 0), zoom: 15, duration: 0)
        let vehicles = LiveVehiclesStore(app: app, kante: wired)
        await until("it is lost") {
            vehicles.update()
            return Wire.vehiclesFailed == 1
        }
        XCTAssertTrue(vehicles.vehicles.isEmpty)
        Wire.vehicles = .with { $0.vehicles = [.with { ($0.tripID, $0.serviceDate, $0.from, $0.to) = (
            "tram",
            "2026-12-08",
            Kante_V1_Coord(Town.at(0, 0)),
            Kante_V1_Coord(Town.at(500, 0))
        ) }] }
        await until("they are there") { vehicles.vehicles.map(\.id) == ["tram|2026-12-08"] }
        vehicles.stop()
    }

    /// At another time there is no stream, only questions. When the map opens in the same moment as the time is changed, it is begun, given up and begun again before anything has run: still somebody asks.
    func testAtAnotherTimeTheyAreAskedForAlsoWhenItBeginsTwiceAtOnce() async {
        defer { AppClock.shared.stop(); Wire.vehicles = nil }
        AppClock.shared.start(at: AppClock.now.addingTimeInterval(86_400))
        Wire.vehicles = .with { $0.vehicles = [.with { ($0.tripID, $0.serviceDate, $0.from, $0.to) = (
            "tram",
            "2026-12-08",
            Kante_V1_Coord(Town.at(0, 0)),
            Kante_V1_Coord(Town.at(500, 0))
        ) }] }
        wire()
        let map = mapOnScreen()
        defer { map.host.view.removeFromSuperview() }
        app.map.setCamera(center: Town.at(0, 0), zoom: 15, duration: 0)
        await until("the map is there") { app.map.region != nil && app.map.zoom > 14.9 }
        let vehicles = LiveVehiclesStore(app: app, kante: wired)
        vehicles.update()
        vehicles.stop()
        vehicles.update()
        await until("they are there") { vehicles.vehicles.map(\.id) == ["tram|2026-12-08"] }
        vehicles.stop()
    }

    /// The app starts on Now, and the map makes its picture behind it: no vehicles are asked for until somebody opens the map. A short look at another
    /// page does not end them, a map that sleeps does.
    func testNoVehiclesAreAskedForBeforeTheMapIsOpened() async {
        let host = app.map.hostView(), screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        host.dozes = .seconds(600)
        host.view.frame = screen.bounds
        app.map.setCamera(center: Town.at(0, 0), zoom: 15, duration: 0)
        app.map.isAway = true
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        let vehicles = LiveVehiclesStore(app: app)
        await until("the map is there") { app.map.viewport != nil && app.map.region != nil && app.map.zoom > 14.9 }
        vehicles.update()
        XCTAssertFalse(vehicles.isBusy || app.map.isAsleep)
        app.map.isAway = false
        vehicles.update()
        XCTAssertTrue(vehicles.isBusy)
        app.map.isAway = true
        vehicles.update()
        XCTAssertTrue(vehicles.isBusy, "a short look")
        app.map.isAsleep = true
        vehicles.update()
        XCTAssertFalse(vehicles.isBusy)
        app.map.isAsleep = false
        vehicles.update()
        XCTAssertFalse(vehicles.isBusy, "awake for another picture")
    }

    func testAVehiclesTripIsNotAskedForWhileTheMapSleeps() {
        let vehicles = LiveVehiclesStore(app: app, kante: KanteClient(baseURL: nil))
        vehicles.open("trip|2026-12-08")
        XCTAssertTrue(vehicles.isBusy)
        app.map.isAsleep = true
        vehicles.update()
        XCTAssertFalse(vehicles.isBusy)
        app.map.isAsleep = false
        vehicles.update()
        XCTAssertTrue(vehicles.isBusy)
        vehicles.close("trip|2026-12-08")
    }

    func testWhatComesOfBeingOnAVehicleIsSaid() async {
        let onboard = OnboardStore(app: app), key = "trip|2026-12-08"
        async let choice: Void = onboard.choose(vehicle: key)
        await until("it is waited for") { onboard.asked == key }
        await choice
        XCTAssertEqual(onboard.state.said, "Live vehicles unavailable right now")
        onboard.leave(vehicle: "another")
        XCTAssertEqual(onboard.asked, key)
        onboard.leave(vehicle: key)
        XCTAssertNil(onboard.asked)
        XCTAssertNil(onboard.state.said)
    }

    /// Asked while a journey is followed, a vehicle's journey would open over that one.
    func testBeingOnBoardIsAskedOnlyWhereItHelps() {
        let onboard = OnboardStore(app: app) { [tracking] in tracking!.isTracking }
        app.location.changed(.authorizedWhenInUse, isPrecise: true)
        XCTAssertTrue(onboard.available)
        app.from = AppPlace(id: "b", name: "Bern", coordinate: Town.at(0, 0), kind: .address)
        XCTAssertFalse(onboard.available, "from elsewhere")
        app.from = nil
        list("a", in: 5)
        tracking.start(journeyID: "a")
        XCTAssertFalse(onboard.available, "one is followed")
        tracking.stop()
        XCTAssertTrue(onboard.available)
    }

    /// The same by the app itself: `LiveStores` tells of the page that opens, and of a journey that is followed. When that is over, its page goes.
    func testTheAppEndsTheLookForTheVehicle() async throws {
        let live = LiveServices(app: app, notices: notices, defaults: defaults), window = try onScreen(live), key = "trip|2026-12-08"
        defer { window.isHidden = true }
        list("a", in: 5)
        await live.onboard.choose(vehicle: key)
        XCTAssertEqual(live.onboard.asked, key)
        app.open(.journeyDetail("a"))
        await until("a journey is opened") { live.onboard.asked == nil }
        XCTAssertNil(live.onboard.state.said)
        await live.onboard.choose(vehicle: key)
        XCTAssertEqual(live.onboard.asked, key)
        list("b", in: 5)
        live.tracking.start(journeyID: "b")
        XCTAssertTrue(live.tracking.isTracking)
        await until("a journey is followed") { live.onboard.asked == nil }
        XCTAssertNil(live.onboard.state.said)
        app.paths[.map].append(.tracking("b"))
        live.tracking.stop()
        await until("its page is gone") { !app.paths[.map].contains(.tracking("b")) }
    }

    /// The app's stores on a screen of their own.
    /// - Parameter isActive: said to be in front, whatever the simulator makes of a second window
    private func onScreen(_ live: LiveServices, isActive: Bool = false) throws -> UIWindow {
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window
            .rootViewController = UIHostingController(rootView: Color.clear.journeyLinks().liveStores(live)
                .environment(app!).environment(app.journeys)
                .transformEnvironment(\.scenePhase) { if isActive { $0 = .active } })
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    private var wired: KanteClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        return KanteClient(baseURL: URL(string: "https://engine.test")!, session: URLSession(configuration: config),
                           local: device)
    }
    /// An app that asks its engine over the `Wire`.
    private func wire() {
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: wired)
        app.map.opened()
        app.from = AppPlace(id: "b", name: "Bern", coordinate: Town.at(0, 0), kind: .address)
        app.to = AppPlace(id: "z", name: "Zug", coordinate: Town.at(20_000, 0), kind: .address)
    }

    /// The bell is set, and they are on another page, under the search: the train is cancelled, and the reminder knows.
    func testTheTimeToLeaveHearsOfACancelledTrainWhereverTheyAre() async throws {
        Wire.journey = journey("a", in: 20)
        Wire
            .trip = .with {
                $0.tripID = "trip-a"; $0.serviceDate = Wire.journey.legs[0].ride.serviceDate; $0.cancelled = true
            }
        defer { Wire.trip = nil }
        wire()
        let live = LiveServices(app: app, notices: notices, defaults: defaults), window = try onScreen(
            live,
            isActive: true
        )
        defer { window.isHidden = true }
        app.page = .explore
        app.searching = true
        app.journeys.plan()
        await until("it is planned") { app.journeys.phase == .loaded }
        let t = try XCTUnwrap(app.journeys.timelines["a"])
        XCTAssertNotEqual(TripReminders.leaveNotice(t, now: now)?.title, "Ride cancelled")
        XCTAssertFalse(app.journeys.isOpen)
        _ = await live.reminders.toggleLeave(t, journey: app.journeys.keepable(t))
        await until("it says so") { notices.pending[TripReminders.offID] != nil }
        let said = try XCTUnwrap(notices.pending[TripReminders.offID])
        XCTAssertEqual(said.content.title, "Ride cancelled")
        XCTAssertNil(said.trigger, "at once")
        XCTAssertNil(notices.pending[TripReminders.leaveID], "in place of the time to leave")
        XCTAssertEqual(
            live.reminders.shown(TripReminders.offID, said.content.categoryIdentifier),
            [.banner, .sound, .list]
        )
        XCTAssertEqual(app.journeys.timelines["a"]?.rides.first?.trouble(), .cancelled)
        // a tap leads to it
        await live.reminders.answer(said.content, UNNotificationDefaultActionIdentifier)
        XCTAssertFalse(app.searching)
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("a")])
    }

    /// "Remind me", and back to Now: the trip is over with its page, and the reminder hears of its train. So it does after the app was ended,
    /// and then the notification opens the journey though the planner has it no more.
    func testTheTimeToLeaveHearsOfACancelledTrainOnceItsPageIsLeft() async throws {
        Wire.journey = journey("a", in: 20)
        defer { Wire.trip = nil }
        wire()
        app.journeys.awaitedPace = 0.01
        var live = LiveServices(app: app, notices: notices, defaults: defaults), window = try onScreen(
            live,
            isActive: true
        )
        defer { window.isHidden = true }
        app.page = .now
        app.path = [.journeys]
        app.journeys.plan()
        await until("it is planned") { app.journeys.phase == .loaded }
        app.path.append(.journeyDetail("a"))
        let t = try XCTUnwrap(app.journeys.timelines["a"])
        _ = await live.reminders.toggleLeave(t, journey: app.journeys.keepable(t))
        XCTAssertNotNil(notices.pending[TripReminders.leaveID])
        // (as the back button does, on each page)
        app.path.removeLast()
        try await Task.sleep(for: .milliseconds(50))
        app.path.removeLast()
        await until("the trip is over") { app.journeys.plannedTo == nil }
        XCTAssertTrue(app.journeys.timelines.isEmpty)
        XCTAssertNotNil(notices.pending[TripReminders.leaveID])
        let ride = Wire.journey.legs[0].ride
        func tell(cancelled: Bool) {
            Wire.trip = .with { ($0.tripID, $0.serviceDate, $0.calls, $0.cancelled) = (
                "trip-a",
                ride.serviceDate,
                [ride.from, ride.to],
                cancelled
            ) }
        }
        tell(cancelled: true)
        await until("it says so") { notices.pending[TripReminders.offID] != nil }
        XCTAssertEqual(notices.pending[TripReminders.offID]?.content.title, "Ride cancelled")
        XCTAssertNil(notices.pending[TripReminders.leaveID], "nobody is sent to it")
        tell(cancelled: false)
        await until("it runs after all") { notices.pending[TripReminders.leaveID] != nil }
        XCTAssertNil(notices.pending[TripReminders.offID])

        // the app is ended, and started again
        window.rootViewController = nil
        window.isHidden = true
        app.journeys.forgetAwaited()
        Wire.trip = nil
        Wire.journey = journey("b", in: 40)
        wire()
        app.journeys.awaitedPace = 0.01
        (app.from, app.to) = (nil, nil)
        live = LiveServices(app: app, notices: notices, defaults: defaults)
        window = try onScreen(live, isActive: true)
        await until("its journey is there") { app.journeys.awaited != nil }
        XCTAssertNotNil(notices.pending[TripReminders.leaveID], "nothing is heard of it yet")
        tell(cancelled: true)
        await until("it says so again") { notices.pending[TripReminders.offID] != nil }
        XCTAssertNil(notices.pending[TripReminders.leaveID])
        let said = try XCTUnwrap(notices.pending[TripReminders.offID])
        await live.reminders.answer(said.content, UNNotificationDefaultActionIdentifier)
        await until("it is open") { app.path == [.journeys, .journeyDetail("a")] }
        XCTAssertEqual(app.journeys.journeys.map(\.id), ["a", "b"])
        XCTAssertEqual(app.journeys.timeline?.rides.first?.trouble(), .cancelled)
        let next = JourneyListModel.next(
            app.journeys.journeys.compactMap { app.journeys.timelines[$0.id] },
            insteadOf: "a",
            SheetContext(now: now)
        )
        XCTAssertEqual(next?.id, "b")
    }

    /// The list was asked for again, and the live times gave the journey another id: "Start" on it leads back to the trip, which goes on as it is.
    func testStartOnTheFollowedJourneyDoesNotBeginAgain() async throws {
        Wire.journey = journey("a", in: 5)
        wire()
        restart()
        app.journeys.plan()
        await app.journeys.settled()
        tracking.open(try XCTUnwrap(app.journeys.journey(id: "a")))
        XCTAssertEqual(app.mapPath.last, .tracking("a"))
        tracking.start(journeyID: "a")
        XCTAssertEqual(tracking.journeyID, "a")
        app.popToRoot()

        Wire.journey.id = "a2"
        await app.journeys.refresh()
        let new = try XCTUnwrap(app.journeys.journey(id: "a"))
        XCTAssertEqual(new.id, "a2")
        XCTAssertTrue(tracking.follows("a2"))
        tracking.open(new)
        XCTAssertEqual(app.mapPath.last, .tracking("a"), "the page of the trip")
        tracking.start(journeyID: "a2")
        XCTAssertEqual(tracking.journeyID, "a", "not begun again")

        list("b", in: 20)
        XCTAssertFalse(tracking.follows("b"))
        tracking.open(try XCTUnwrap(app.journeys.journey(id: "b")))
        XCTAssertEqual(tracking.wantsStart, "b", "another one: they are asked first")
    }

    func testATripLeftWhileItWasFollowedIsOverWithIt() async throws {
        let live = LiveServices(app: app, notices: notices, defaults: defaults), window = try onScreen(live)
        defer { window.isHidden = true }
        list("a", in: 5)
        live.tracking.start(journeyID: "a")
        app.open(.tracking("a"))
        app.journeys.close()
        XCTAssertNotNil(app.to, "it is followed")
        try await Task.sleep(for: .milliseconds(100))
        live.tracking.stop()
        await until("it is over") { app.to == nil }
        XCTAssertTrue(app.mapPath.isEmpty)
        // its page is open: that is for them to leave
        app.to = AppPlace(id: "z", name: "Zug", coordinate: Town.at(20_000, 0), kind: .address)
        app.paths[.now] = [.journeys]
        live.hasEnded()
        XCTAssertNotNil(app.to)
    }

    /// (A vehicle still standing at its first stop, chosen as the one they are on: it has the bell too, and is on no list.)
    func testTheTimeToLeaveOfAJourneyFromOnBoardMovesWithIt() async throws {
        let live = LiveServices(app: app, notices: notices, defaults: defaults), window = try onScreen(live)
        defer { window.isHidden = true }
        list("a", in: 60)
        _ = await live.reminders.toggleLeave(try XCTUnwrap(app.journeys.timelines["a"]), journey: nil)
        try await Task.sleep(for: .milliseconds(100))
        list("a", in: 60, late: 10)
        await until("it has moved") { live.reminders.rules.leave.map { abs($0.at - (now + 4200)) < 2 } == true }
    }

    /// The buttons of the notifications go to whoever was attached last.
    func testAChangedSettingLeavesTheReminderCentreAsItIs() async throws {
        struct Root: View {
            let app: AppModel, live: LiveServices, drawn: () -> Void
            var body: some View {
                drawn()
                return Color.clear.opacity(app.settings.settings.alightBuzz ? 1 : 0.5).liveStores(live)
            }
        }
        let live = LiveServices(app: app, notices: notices, defaults: defaults), before = notices.attached
        var draws = 0
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Root(app: app, live: live) { draws += 1 })
        window.isHidden = false
        window.layoutIfNeeded()
        await until("it is drawn") { draws > 0 }
        let first = draws
        app.settings.settings.alightBuzz.toggle()
        await until("it is drawn again") { draws > first }
        XCTAssertEqual(notices.attached, before)
        XCTAssertTrue(notices.delegate === live.reminders)
        XCTAssertNotNil(live.reminders.acted)
        window.isHidden = true
    }
}
