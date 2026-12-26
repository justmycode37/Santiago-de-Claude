import CoreLocation
import MapKit
import SwiftUI
import UserNotifications
import XCTest
@testable import Santiago

/// Following a journey with its reminders, from one journey to the next and over the end of the app; the engine and iOS's notifications
/// answer from the test.
@MainActor
final class LiveSessionTests: XCTestCase {
    private final class Notices: NoticeCenter {
        private(set) var attached = 0
        private(set) var pending: [String: UNNotificationRequest] = [:]
        weak var delegate: UNUserNotificationCenterDelegate?
        func attach(_ d: UNUserNotificationCenterDelegate, categories: Set<UNNotificationCategory>) { (attached, delegate) = (attached + 1, d) }
        var denied = false
        func status() async -> UNAuthorizationStatus { denied ? .denied : .authorized }
        private(set) var buttons: [String] = []
        func name(_ categories: Set<UNNotificationCategory>) { buttons = categories.flatMap { $0.actions.map(\.title) } }
        func authorize() async -> Bool { true }
        func add(_ r: UNNotificationRequest) { pending[r.identifier] = r }
        /// (iOS takes a moment)
        func book(_ r: UNNotificationRequest) async { try? await Task.sleep(for: .milliseconds(20)); add(r) }
        func remove(_ ids: [String]) { for id in ids { pending[id] = nil } }
        func pendingIDs() async -> [String] { Array(pending.keys) }
        var stops: [String] { pending.keys.filter { $0.hasPrefix(TripReminders.stopPrefix) } }
    }
    /// The engine: every ride is cancelled, by its word; it answers when it is let.
    private actor Rides {
        private var waiting: [CheckedContinuation<Void, Never>] = [], isOpen = false
        private(set) var asked: [String] = []
        func trip(_ r: Kante_V1_TripRequest) async -> Kante_V1_Trip {
            asked.append(r.id)
            if !isOpen { await withCheckedContinuation { waiting.append($0) } }
            return told ?? .with { $0.tripID = r.id; $0.serviceDate = r.date; $0.cancelled = true }
        }
        private var told: Kante_V1_Trip?
        /// From now on it says this of every ride.
        func tell(_ t: Kante_V1_Trip) { told = t }
        /// Answers what was asked until now.
        func answer() { waiting.forEach { $0.resume() }; waiting = [] }
        func open() { isOpen = true; answer() }
        /// Answers only what was asked last.
        func answerLast() { waiting.popLast()?.resume() }
        /// It is asked, and knows nothing of it.
        func refuse(_ r: Kante_V1_TripRequest) -> KanteError { asked.append(r.id); return KanteError(reason: .refused, code: KanteError.notFound) }
    }

    /// The engine over the wire: one journey to every plan, one answer for every ride, and no internet for all the rest.
    private nonisolated final class Wire: URLProtocol {
        nonisolated(unsafe) static var journey = Kante_V1_Journey() // (set before anything is asked)
        nonisolated(unsafe) static var trip: Kante_V1_Trip? // (nil: no internet for that either)
        nonisolated(unsafe) static var vehicles: Kante_V1_VehiclesResponse?
        nonisolated(unsafe) static var vehiclesFailed = 0 // (so many questions for them)
        nonisolated(unsafe) static var plans: [Kante_V1_PlanRequest] = [] // (what it was asked for)
        nonisolated(unsafe) static var hasNoPlan = false
        nonisolated(unsafe) static var knowsNoWay = false // (it answers, with no journey)

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        /// What was sent, without the five bytes before it.
        private var sent: Data {
            guard let s = request.httpBodyStream else { return request.httpBody.map { Data($0.dropFirst(5)) } ?? Data() }
            var all = Data(), part = [UInt8](repeating: 0, count: 4096)
            s.open()
            defer { s.close() }
            while case let n = s.read(&part, maxLength: part.count), n > 0 { all.append(contentsOf: part[..<n]) }
            return Data(all.dropFirst(5))
        }
        override func startLoading() {
            if request.url?.lastPathComponent == "Plan", let r = try? Kante_V1_PlanRequest(serializedBytes: sent) { Self.plans.append(r) }
            let answer: Data? = switch request.url?.lastPathComponent {
            case "Plan" where Self.hasNoPlan: nil
            case "Plan": try? Kante_V1_PlanResponse.with { $0.journeys = Self.knowsNoWay ? [] : [Self.journey] }.serializedData()
            case "GetTrip": try? Self.trip?.serializedData()
            case "Vehicles": try? Self.vehicles?.serializedData()
            default: nil
            }
            guard let answer else {
                if request.url?.lastPathComponent == "Vehicles" { Self.vehiclesFailed += 1 }
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            func frame(_ flag: UInt8, _ d: Data) -> Data { Data([flag]) + withUnsafeBytes(of: UInt32(d.count).bigEndian) { Data($0) } + d }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: frame(0, answer) + frame(0x80, Data("grpc-status: 0\r\n".utf8)))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private var app: AppModel! { didSet { apps.append(app) } }
    /// All of a test's: what a store still has under way needs its app, which outside of tests goes on as long as the process.
    private var apps: [AppModel] = []
    private var notices: Notices!, rides: Rides!, defaults: UserDefaults!, reminders: ReminderCenter!, tracking: TrackingStore!, vehicles: LiveVehiclesStore!
    private let suite = "live-session-tests"
    /// When the test began. (XCTest makes the tests' objects long before: all of them at the start of the run.)
    private var now = 0.0

    override func setUp() async throws {
        now = AppClock.now.timeIntervalSince1970
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        app = made()
        app.map.isAway = false // (the map is open; the app itself starts on Now)
        fromHereToZug()
        (notices, rides) = (Notices(), Rides())
        restart()
    }
    private func fromHereToZug(_ east: Double = 20_000) {
        app.to = AppPlace(id: "z", name: "Zug", coordinate: Town.at(east, 0), kind: .address)
        // (the simulator's own position, where it may tell it, is none of the trip's)
        app.location.pretend(CLLocation(coordinate: Town.at(0, 0), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date(timeIntervalSinceNow: -3600)))
    }
    /// Its page finds no way through a real station: that would hang on what the simulator has, or on the network.
    private func made() -> AppModel {
        AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil), stations: StationWalks { _ in throw KanteError(reason: .off) })
    }
    override func tearDown() async throws {
        tracking.stop()
        await rides.open()
        app.journeys.clear()
        defaults.removePersistentDomain(forName: suite)
    }

    /// The app as it starts, with what was kept.
    /// - Parameters:
    ///   - reopen: what comes of looking for the kept journey
    ///   - ways: those through the 3D stations
    ///   - walk: the engine's
    ///   - isDown: the engine is not reached for the rides
    ///   - knowsNone: it knows nothing of them
    private func restart(reopen: ((KeptTrip) async -> JourneyStore.Reopened)? = nil, ways: @escaping (Set<StationAsk>) async -> [StationAsk: StationWay] = { _ in [:] },
                         walk: @escaping @Sendable (Kante_V1_WalkRequest) async throws -> Kante_V1_Walk = { _ in throw KanteError(reason: .down) },
                         online: @escaping () -> Bool = { true }, isDown: Bool = false, knowsNone: Bool = false) {
        let rides = rides!, clock = EngineClock()
        reminders = ReminderCenter(center: notices, defaults: defaults, now: { clock.now() })
        let engine = JourneyEngine(known: { nil }, ready: { nil }, plan: { _ in throw KanteError(reason: .down) }, walk: walk,
                                   trip: { r in if isDown { throw KanteError(reason: .down) }; if knowsNone { throw await rides.refuse(r) }; return await rides.trip(r) }, saveShare: { _ in throw KanteError(reason: .down) }, share: { _ in throw KanteError(reason: .down) })
        vehicles = LiveVehiclesStore(app: app, clock: clock)
        tracking = TrackingStore(app: app, live: vehicles, reminders: reminders, clock: clock, engine: engine, defaults: defaults, reopen: reopen,
                                 stationWays: ways, online: online)
    }
    /// The app was ended while the train `id` was followed, and is started again.
    private func leaveOff(_ id: String = "old", in minutes: Double = 5, reopen: @escaping (KeptTrip) async -> JourneyStore.Reopened) async {
        list(id, in: minutes)
        tracking.start(journeyID: id)
        await until("its alarm is booked") { notices.stops.count == 1 }
        restart(reopen: reopen)
        tracking.lookBack()
        XCTAssertNotNil(tracking.leftOff)
    }
    /// Lets what waits for the main actor run.
    private func turns() async { for _ in 0..<50 { await Task.yield() }; try? await Task.sleep(for: .milliseconds(50)) }
    /// A train in `minutes`, half an hour long, on the list as journey `id`; with `walk` metres to its stop before it.
    private func list(_ id: String, in minutes: Double, walk: Double? = nil) {
        app.journeys.showOnboard(.init(journey: Journey(journey(id, in: minutes, walk: walk)), via: nil))
    }
    private func journey(_ id: String, in minutes: Double, walk: Double? = nil) -> Kante_V1_Journey {
        let t = now + minutes * 60, a = Town.stop(1, "a", "Bern", Town.at(0, 0), at: t), b = Town.stop(2, "b", "Zug", Town.at(20_000, 0), at: t + 1800)
        let there = walk.map { Town.walk(.access, [Town.at(-$0, 0), Town.at(0, 0)], dep: t - $0, seconds: $0, to: a) }
        return Fx.journey(id, [there, Town.ride(id, a, b, category: "IC", mode: .rail)].compactMap { $0 })
    }
    /// Until `is` holds, a few seconds at most.
    private func until(_ what: @autoclosure () -> String, _ holds: () async -> Bool) async {
        // (30 s and more, as the UI tests' `until`: a Mac that stands still for 15 s is no fault of the app)
        for _ in 0..<3000 { if await holds() { return }; try? await Task.sleep(for: .milliseconds(10)) }
        XCTFail("never: \(what())") // (as it is by then)
    }

    func testAnAnswerForTheJourneyBeforeIsNotForTheNewOne() async throws {
        list("old", in: 5)
        tracking.start(journeyID: "old")
        await until("the old ride is asked for") { await rides.asked == ["trip-old"] }
        list("new", in: 10)
        tracking.goOn("new")
        XCTAssertEqual(tracking.journeyID, "new")
        await until("the new ride is asked for as well") { await rides.asked.contains("trip-new") }
        XCTAssertEqual(tracking.trip?.rides[0].legs[0].tripID, "trip-new")
        XCTAssertNil(tracking.trip?.rides[0].trouble())
        // (both are answered in the order they were asked: the old one first)
        await rides.answer()
        await until("the new ride's own answer is taken") { tracking.trip?.rides[0].trouble() == .cancelled }
        XCTAssertEqual(tracking.trip?.rides.count, 1)
        XCTAssertEqual(notices.stops, [], "cancelled: nowhere to get off")
    }

    /// The longest of the first railway tunnels, ridden from end to end: the flat map neither looks for it nor moves the sign of the platform.
    func testOnlyTheWorldIn3DLooksForTunnels() async throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "rail-tunnels", withExtension: "txt") ?? Bundle.main.url(forResource: "rail-tunnels", withExtension: "txt", subdirectory: "Data/Map"))
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").prefix(200).map { Polyline.decode(String($0), precision: 5) }
        let way = try XCTUnwrap(lines.max { LiveGeo.lengthKm($0) < LiveGeo.lengthKm($1) }), t = now + 300
        let a = Town.stop(1, "a", "Bern", way[0], at: t, label: "7"), b = Town.stop(2, "b", "Zug", way[way.count - 1], at: t + 1800)
        app.journeys.showOnboard(.init(journey: Journey(Fx.journey("under", [Town.ride("under", a, b, category: "IC", mode: .rail, path: way, pathAt: [0, UInt32(way.count - 1)])])), via: nil))
        tracking.start(journeyID: "under")
        let host = app.map.hostView(), layer = JourneyMapLayer(app: app, tracking: tracking), screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        host.view.frame = screen.bounds
        app.map.setCamera(center: way[0], zoom: 17, duration: 0) // (from further away a ride is drawn as on a plan, without signs)
        app.map.add(layer)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        func sign() -> MapBand? { host.surfaces.lazy.flatMap(\.markers.values).first { $0.marker.id.hasPrefix("sign") }?.marker.band }
        func tunnels() -> Int { host.surfaces.lazy.flatMap(\.shapes.values).reduce(0) { $0 + $1.shape.tunnels.count } }
        await until("its platform is on the map") { sign() != nil }
        await turns()
        XCTAssertEqual(sign(), .pins)
        XCTAssertEqual(tunnels(), 0)
        host.world = MapHostTests.World("world")
        host.showsFlat = false // (as the real one says once it covers the flat map)
        await until("the tunnel is found") { tunnels() > 0 }
        XCTAssertEqual(sign(), .pins)
        app.map.remove(layer)
    }

    /// The time that was picked is kept with the journey, also with another one of the same trip; not that of a trip the page is on meanwhile.
    func testThePickedTimeIsKeptWithTheJourney() async throws {
        let picked = JourneyTimeQuery.picked(arriveBy: true, Date(timeIntervalSince1970: now + 7200))
        app.journeys.query = picked
        list("old", in: 5)
        tracking.start(journeyID: "old")
        XCTAssertEqual(KeptTrip(defaults)?.asked, picked)
        list("new", in: 10)
        (app.to, app.journeys.query) = (AppPlace(id: "c", name: "Chur", coordinate: Town.at(0, 9000), kind: .address), .init())
        tracking.goOn("new")
        XCTAssertEqual(KeptTrip(defaults)?.asked, picked)
    }

    func testAlarmsOfATripFromBeforeAreTakenBack() async throws {
        func addStray() { notices.add(UNNotificationRequest(identifier: TripReminders.stopPrefix + "stray", content: UNNotificationContent(), trigger: nil)) }
        addStray()
        list("old", in: 5)
        tracking.start(journeyID: "old")
        // (once the stray is gone this centre has done all it does by itself: it must not go on beside the next one)
        await until("its alarm alone is booked") { notices.stops.count == 1 && !notices.stops[0].hasSuffix("stray") }
        let old = try XCTUnwrap(notices.stops.first)
        addStray()
        // the app is ended, and started again
        restart()
        XCTAssertEqual(reminders.rules.stopIDs, [old])
        list("new", in: 10)
        tracking.start(journeyID: "new")
        await until("only the new one's is left") { notices.stops.count == 1 && notices.stops[0] != old }
    }

    func testAfterTheAppWasEndedTheJourneyIsOfferedAgain() async throws {
        list("old", in: 5)
        tracking.start(journeyID: "old")
        await until("its alarm is booked") { notices.stops.count == 1 }
        restart()
        tracking.lookBack()
        XCTAssertEqual(tracking.leftOff?.journey.to.title, "Zug")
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
        XCTAssertNotNil(tracking.leftOff)
        XCTAssertEqual(notices.stops.count, 1)
        // another journey is started: its alarms alone
        let old = notices.stops[0]
        list("new", in: 10)
        tracking.start(journeyID: "new")
        XCTAssertNil(tracking.leftOff)
        XCTAssertFalse(tracking.isGone)
        await until("only the new one's is left") { notices.stops.count == 1 && notices.stops[0] != old }
    }

    func testAJourneyThatIsOverIsNotOffered() async throws {
        var asked = 0
        await leaveOff { _ in asked += 1; return .unanswered }
        // (the app stays open until long after it; one kept by an earlier version, which cannot be asked for once more)
        var k = try XCTUnwrap(KeptTrip(defaults))
        (k.end, k.plan) = (now - 60, nil)
        k.keep(defaults)
        restart { _ in asked += 1; return .unanswered }
        tracking.resume()
        await turns()
        XCTAssertEqual(asked, 0)
        XCTAssertNil(KeptTrip(defaults))
        XCTAssertEqual(notices.stops, [])
    }

    func testTheQuestionGoesWhenTheJourneyIsOverMeanwhile() async throws {
        await leaveOff { _ in .unanswered }
        EngineClock.ahead = 3600
        defer { EngineClock.ahead = 0 }
        tracking.lookBack() // (it is back in front)
        await rides.open() // (the engine knows of no delay)
        await until("it is over") { tracking.leftOff == nil && KeptTrip(defaults) == nil }
        await until("so is its alarm") { notices.stops.isEmpty }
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

    func testAnotherWayIsLookedForOnceItIsFollowedAgain() async throws {
        let app = app!
        await leaveOff { _ in app.journeys.journey(id: "old").map { .found($0) } ?? .gone }
        tracking.resume(findsAnotherWay: true)
        await until("it is opened") { app.path.last == .tracking("old") }
        XCTAssertFalse(tracking.isReplanning)
        tracking.start(journeyID: "old") // (as its screen does)
        XCTAssertTrue(tracking.isTracking)
        // (without permission there is no position to wait for)
        XCTAssertEqual(tracking.isReplanning, tracking.gpsOff)
        app.location.onFix?(CLLocation(coordinate: Town.at(0, 0), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: AppClock.now))
        // (there is no engine here: the search is over at once, and what stays of it is its word)
        await until("another way was looked for from where they are") { app.journeys.notice?.text == JourneyTrip.Message.stays }
        await until("it is over") { !tracking.isReplanning }
        let said = app.journeys.notice?.id
        // "Go on" alone only goes on; nor is it for another journey
        tracking.stop()
        list("old", in: 5)
        tracking.start(journeyID: "old")
        app.location.onFix?(CLLocation(coordinate: Town.at(0, 0), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: AppClock.now))
        try await Task.sleep(for: .seconds(1.5)) // (it would begin with the next second)
        XCTAssertFalse(tracking.isReplanning)
        XCTAssertEqual(app.journeys.notice?.id, said)
    }

    // MARK: Out of the app and back: the way on the map

    /// The map with the followed journey on it.
    private func showMap(in3D: Bool) -> (host: MapHost, layer: JourneyMapLayer) {
        let host = app.map.hostView(), layer = JourneyMapLayer(app: app, tracking: tracking), screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        host.view.frame = screen.bounds
        if in3D { host.world = MapHostTests.World("world") }
        app.map.setCamera(center: Town.at(-200, 0), zoom: 15, duration: 0)
        app.map.add(layer)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        return (host, layer)
    }
    /// What of the journey is drawn: its lines with their colours, dots and strength.
    private func drawn(_ host: MapHost) -> [String: MapShape] {
        Dictionary(host.surfaces.flatMap { $0.shapes.values.map(\.shape) }.filter { $0.band == .journey }.map { ($0.id, $0) }) { a, _ in a }
    }
    private func ends(_ s: MapShape?) -> [Double] {
        guard case .line(let c)? = s?.geometry, let a = c.first, let b = c.last else { return [] }
        return [LiveGeo.distM(a, Town.at(-400, 0)), LiveGeo.distM(b, Town.at(0, 0))]
    }
    /// The app was ended and is opened again: nothing is left but what the device keeps.
    private func openAgain(here: CLLocationCoordinate2D? = nil, _ start: (() -> Void)? = nil) {
        app = made()
        app.map.isAway = false
        if let here { app.location.pretend(CLLocation(coordinate: here, altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: AppClock.now)) }
        if let start { start() } else { restart() }
        tracking.lookBack()
    }

    /// "Go on" after iOS has ended the app, without a network: the walk to the stop is drawn as before, long before the trip and on the walk, whether or not
    /// it is known where they are, on the flat map and in the world.
    func testAfterTheAppWasEndedTheWalkIsOnTheMapAgain() async throws {
        for (minutes, in3D, here) in [(66.0, false, nil), (66, true, Town.at(-400, 0)), (3, false, Town.at(-300, 0)), (3, true, nil)] as [(Double, Bool, CLLocationCoordinate2D?)] {
            let what = "\(minutes) min, 3D: \(in3D), position: \(here != nil)"
            app.to = AppPlace(id: "z", name: "Zug", coordinate: Town.at(20_000, 0), kind: .address)
            if let here { app.location.pretend(CLLocation(coordinate: here, altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: AppClock.now)) }
            list("old", in: minutes, walk: 400)
            app.open(.tracking("old"))
            var map = showMap(in3D: in3D)
            tracking.start(journeyID: "old")
            await until("its walk is drawn, \(what)") { drawn(map.host)["0.0line"] != nil }
            let before = drawn(map.host), steps = tracking.trip?.steps.count
            XCTAssertEqual(ends(before["0.0line"]).map { $0 < 1 }, [true, true], what)
            app.map.remove(map.layer)

            openAgain(here: here)
            XCTAssertNotNil(tracking.leftOff, what)
            tracking.resume()
            await until("it is opened, \(what)") { app.path.last == .tracking("old") }
            map = showMap(in3D: in3D)
            tracking.start(journeyID: "old") // (as its screen does)
            await until("its line is drawn, \(what)") { !drawn(map.host).isEmpty }
            let after = drawn(map.host)
            XCTAssertEqual(after.keys.sorted(), before.keys.sorted(), what)
            XCTAssertEqual(ends(after["0.0line"]).map { $0 < 1 }, [true, true], what)
            XCTAssertEqual(tracking.trip?.steps.count, steps, what)
            for (id, was) in before { XCTAssertEqual([after[id]?.stroke], [was.stroke], what); XCTAssertEqual(after[id]?.dash, was.dash, what) }
            if minutes > 60 { XCTAssertEqual(after, before, what) } // (on the way time has gone on)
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
            let map = showMap(in3D: in3D)
            tracking.start(journeyID: "old")
            await until("its walk is drawn") { drawn(map.host)["0.0line"] != nil }
            let before = drawn(map.host)
            for away in [10.0, 3600] {
                map.host.wentBehind()
                tracking.setHidden(true)
                await turns()
                EngineClock.ahead += away
                map.host.cameBack()
                tracking.setHidden(false)
                tracking.lookBack()
                await turns()
                XCTAssertEqual(drawn(map.host), before, "after \(away) s, 3D: \(in3D)")
                XCTAssertEqual(tracking.camera.state, .on)
            }
            app.path.removeLast()
            app.journeys.close() // (as its page does once it is gone)
            await turns()
            app.showGuide("old")
            tracking.start(journeyID: "old")
            await turns()
            XCTAssertEqual(app.path.last, .tracking("old"))
            XCTAssertEqual(drawn(map.host), before, "in again, 3D: \(in3D)")
            app.map.remove(map.layer)
            tracking.stop()
        }
    }

    /// What is kept as the app goes out of sight are the walks as they go by then.
    func testAWalkThatHasChangedIsKeptWithTheTrip() async throws {
        list("old", in: 60, walk: 400)
        tracking.start(journeyID: "old")
        let first = try XCTUnwrap(KeptTrip(defaults)?.plan?.timeline(to: "Zug"))
        XCTAssertEqual(first.journey.walks.first?.geometry, tracking.trip?.journey.walks.first?.geometry)
        XCTAssertEqual(first.steps.map(\.kind), tracking.trip?.steps.map(\.kind))
        KeptTrip.forget(defaults)
        tracking.setHidden(true)
        XCTAssertEqual(KeptTrip(defaults)?.plan?.timeline(to: "Zug")?.steps.count, tracking.trip?.steps.count)
    }

    // MARK: What was heard live, after the app was ended

    /// What the engine says of the followed ride: so many minutes late, and what `change` does to it.
    private func said(late: Double = 0, _ change: (inout Kante_V1_Trip) -> Void = { _ in }) throws -> Kante_V1_Trip {
        let leg = try XCTUnwrap(tracking.trip?.rides[0].legs[0]), s = UInt32(late * 60)
        return .with { r in
            (r.tripID, r.serviceDate, r.line, r.calls) = (leg.tripID, leg.serviceDate, leg.line, [leg.from, leg.to])
            r.calls[0].dep += s
            r.calls[1].arr += s
            for i in 0...1 { r.calls[i].live = true }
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
        await until("it is opened") { app.path.last == .tracking(id) }
        tracking.start(journeyID: id) // (as its screen does)
        XCTAssertTrue(tracking.isTracking)
    }
    /// The alarm that is booked, as it is said.
    private var alarm: String? { notices.stops.first.flatMap { notices.pending[$0]?.content.body } }

    /// Ten minutes late, and opened again three minutes after it should have been there; 40 late, and opened again half an hour after that: the journey, its
    /// end and its alarm are by the live times, before the engine has said anything, and also the second time.
    func testALateJourneyIsAsLateAfterTheAppWasEnded() async throws {
        defer { EngineClock.ahead = 0 }
        for (late, opened) in [(10.0, 3.0), (40, 31)] {
            EngineClock.ahead = 0
            let there = try await followed(late: late), before = alarm
            for time in 1...2 {
                rides = Rides() // (it does not answer)
                EngineClock.ahead = (35 + opened) * 60
                openAgain()
                let what = "\(late) min late, opened \(time) times"
                XCTAssertNotNil(tracking.leftOff, what)
                await goOn()
                await until("it is asked for, \(what)") { await rides.asked == ["trip-old"] }
                await turns()
                XCTAssertTrue(tracking.isTracking, what)
                XCTAssertEqual(try XCTUnwrap(tracking.trip?.rides[0].to.live(arrival: true)), there + late * 60, accuracy: 2, what)
                XCTAssertEqual(try XCTUnwrap(KeptTrip(defaults)).end, there + late * 60, accuracy: 60, what)
                XCTAssertEqual(notices.stops.count, 1, what)
                XCTAssertEqual(alarm, before, what)
            }
            tracking.stop()
            rides = Rides()
            restart()
        }
    }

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

    /// The app slept through the arrival, and the train is far later than it knew: it is asked for before the trip is taken to be over.
    func testATripIsNotOverBeforeItWasAskedFor() async throws {
        defer { EngineClock.ahead = 0 }
        let there = try await followed(late: 0), later = try said(late: 45)
        tracking.setHidden(true)
        EngineClock.ahead = 70 * 60 // (35 after the arrival)
        await rides.tell(later)
        tracking.setHidden(false)
        XCTAssertTrue(tracking.isTracking)
        await until("the delay is there") { tracking.trip.map { abs($0.end - there - 45 * 60) < 60 } == true }
        XCTAssertNotNil(KeptTrip(defaults))
        // without a delay it ends by itself
        EngineClock.ahead = 200 * 60
        tracking.setHidden(true)
        tracking.setHidden(false)
        await until("it is over") { !tracking.isTracking }
        XCTAssertNil(KeptTrip(defaults))
    }

    /// Out of sight, half an hour after the arrival: it is asked for once more at once, and the app is kept running for that alone. Then it ends by itself,
    /// without anybody opening the app, and without a network too.
    func testOutOfSightItEndsByItself() async throws {
        defer { EngineClock.ahead = 0 }
        for isDown in [false, true] {
            let what = "down: \(isDown)"
            EngineClock.ahead = 0
            rides = Rides()
            restart()
            _ = try await followed(late: 0)
            let said = try said()
            rides = Rides() // (it does not answer yet)
            EngineClock.ahead = 30 * 60
            openAgain { self.restart(isDown: isDown) }
            await goOn()
            if !isDown {
                await until("it is asked for") { await rides.asked.count == 1 }
                await rides.tell(said)
                await rides.answer()
            }
            await turns()
            tracking.setHidden(true)
            EngineClock.ahead = 66 * 60
            if !isDown {
                await until("it is asked for once more") { await rides.asked.count == 2 }
                await until("the app is kept running") { app.location.tracking == .coarse }
                XCTAssertTrue(tracking.isTracking)
                await rides.answer()
            }
            await until("it is over, \(what)") { !tracking.isTracking }
            XCTAssertEqual(app.location.tracking, .off, what)
            XCTAssertNil(KeptTrip(defaults), what)
            await until("so are its alarms, \(what)") { notices.stops.isEmpty }
            let count = await rides.asked.count
            XCTAssertEqual(count, isDown ? 0 : 2, what)
        }
    }

    private enum Said { case onTime, late10, late40, noNetwork, unknown, cancelled }
    /// The clock goes on by the minute from shortly before the arrival, whatever is heard of the train, and wherever they are: the trip ends by itself, with all
    /// that goes with it.
    private func endsByItself(_ said: Said) async throws {
        defer { EngineClock.ahead = 0 }
        for isHidden in [false, true] {
            for hasArrived in [true, false] {
                let what = "\(said), hidden: \(isHidden), arrived: \(hasArrived)", late = said == .late10 ? 10.0 : said == .late40 ? 40 : 0
                EngineClock.ahead = 0
                rides = Rides()
                app = made()
                app.map.isAway = false
                app.settings.settings.tripNotice = isHidden // (in front no Live Activity: the simulator can take 3 s to refuse one, again and again. The alarms are on by the buzz)
                fromHereToZug()
                restart(online: { said != .noNetwork }, isDown: said == .noNetwork, knowsNone: said == .unknown)
                // (half an hour by train, and 200 m on foot)
                let t = now + 300, a = Town.stop(1, "a", "Bern", Town.at(0, 0), at: t), b = Town.stop(2, "b", "Zug", Town.at(19_800, 0), at: t + 1800)
                app.journeys.showOnboard(.init(journey: Journey(Fx.journey("old", [
                    Town.ride("old", a, b, category: "IC", mode: .rail), Town.walk(.egress, [Town.at(19_800, 0), Town.at(20_000, 0)], dep: t + 1800, seconds: 180, from: b),
                ])), via: nil))
                tracking.start(journeyID: "old")
                if said != .cancelled { await rides.tell(try self.said(late: late)) }
                await rides.open()
                await turns()
                if isHidden { tracking.setHidden(true) }
                let end = 300 + 1800 + 180 + late * 60
                var over: Double?
                for s in stride(from: 1980.0, through: end + 4 * 3600, by: 60) {
                    EngineClock.ahead = s
                    let isThere = hasArrived && s >= end
                    app.location.pretend(CLLocation(coordinate: Town.at(isThere ? 20_000 : 10_000, 0), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: AppClock.now))
                    tracking.tick()
                    for _ in 0..<30 { await Task.yield() }
                    try? await Task.sleep(for: .milliseconds(2))
                    if !tracking.isTracking { over = s; break }
                }
                XCTAssertLessThanOrEqual(over ?? .infinity, end + (hasArrived ? 600 : 1800) + 300, what)
                XCTAssertGreaterThanOrEqual(over ?? 0, end, what)
                XCTAssertEqual(app.location.tracking, .off, what)
                XCTAssertFalse(tracking.keepsScreenOn, what)
                XCTAssertNil(KeptTrip(defaults), what)
                await until("no alarm is left, \(what)") { notices.pending.isEmpty }
            }
        }
    }
    func testATripEndsByItselfOnTime() async throws { try await endsByItself(.onTime) }
    func testATripEndsByItselfTenMinutesLate() async throws { try await endsByItself(.late10) }
    func testATripEndsByItselfFortyMinutesLate() async throws { try await endsByItself(.late40) }
    func testATripEndsByItselfWithoutANetwork() async throws { try await endsByItself(.noNetwork) }
    func testATripEndsByItselfUnknownToTheEngine() async throws { try await endsByItself(.unknown) }
    func testATripEndsByItselfCancelled() async throws { try await endsByItself(.cancelled) }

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
        await until("it is opened") { app.path.last == .tracking("old") }
        await rides.tell(over)
        await rides.answer()
        await turns()
        XCTAssertNotNil(KeptTrip(defaults))
        XCTAssertEqual(notices.stops.count, 1)
        XCTAssertNil(tracking.leftOff)
        tracking.start(journeyID: "old")
        XCTAssertTrue(tracking.isTracking)
    }

    /// The engine knows nothing of a ride: it is asked for while the ride is ahead, and no more once it should be over.
    func testARideTheEngineKnowsNothingOfIsNotAskedForForEver() async throws {
        defer { EngineClock.ahead = 0 }
        _ = try await followed(late: 0)
        rides = Rides()
        EngineClock.ahead = 30 * 60
        openAgain { self.restart(knowsNone: true) }
        await goOn()
        await until("it is asked for") { await rides.asked.count == 1 }
        await turns()
        for (minutes, count) in [(31.0, 2), (40, 2), (45, 2)] {
            tracking.setHidden(true)
            EngineClock.ahead = minutes * 60
            tracking.setHidden(false) // (back in front it asks at once)
            await turns()
            let asked = await rides.asked.count
            XCTAssertEqual(asked, count, "after \(minutes) min")
            XCTAssertTrue(tracking.isTracking)
        }
    }

    /// It was asked for before the app slept, and the answer comes long after the arrival: that is not how the train is by then, and it is asked for again.
    func testAnAnswerFromBeforeTheAppSleptIsAnOldOne() async throws {
        defer { EngineClock.ahead = 0 }
        list("old", in: 5)
        tracking.start(journeyID: "old")
        await until("it is asked for") { await rides.asked.count == 1 }
        await rides.tell(try said())
        EngineClock.ahead = 70 * 60
        await rides.answer()
        await until("it is asked for again") { await rides.asked.count == 2 }
        XCTAssertTrue(tracking.isTracking)
        await rides.tell(try said(late: 45))
        await rides.open()
        await until("the delay is there") { tracking.trip.map { abs($0.end - now - 80 * 60) < 60 } == true }
        XCTAssertTrue(tracking.isTracking)
    }

    /// Another platform, and the way there; then no network, and the app is opened again twice: platform, way and alarm are as they were, and the
    /// station is asked for the way to the new platform.
    func testAMovedPlatformStaysAfterTheAppWasEnded() async throws {
        var said = try await startToBern(models: Rides(), ways: { _ in [:] })
        said.calls[1].arr += 600
        for i in 0...1 { said.calls[i].live = true }
        await rides.tell(said)
        await rides.open()
        await until("the way to the new platform") { tracking.trip?.rides[0].from.quay.label == "3" && tracking.trip?.steps[0].walkS == 333 }
        await until("its alarm is booked") { notices.stops.count == 1 }
        let line = try XCTUnwrap(tracking.trip?.steps[0].lines.first), there = tracking.trip?.rides[0].to.live(arrival: true), before = alarm
        await until("it is kept so") { KeptTrip(defaults)?.plan?.timeline(to: "Zug")?.steps[0].walkS == 333 }
        for _ in 1...2 {
            var platforms: [String?] = []
            openAgain { self.restart(ways: { asks in platforms += asks.map(\.to.ref); return [:] }, online: { false }, isDown: true) }
            tracking.network.offlineS = 0.3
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
            await until("it is said that the times are old") { tracking.stale?.isOffline == true }
            await until("the station is asked") { !platforms.isEmpty }
            XCTAssertEqual(Set(platforms), ["3"])
            try check()
        }
    }

    /// The platform had moved, and the app was ended before the way there was found: it is asked for once it goes on.
    func testAWayNotFoundYetIsAskedForAfterTheAppWasEnded() async throws {
        let said = try await startToBern(models: Rides(), ways: { _ in [:] })
        let walk: @Sendable (Kante_V1_WalkRequest) async throws -> Kante_V1_Walk = { r in
            .with {
                ($0.kind, $0.durationS, $0.distanceM, $0.from.pos, $0.to.pos) = (.access, 222, 330, r.from.pos, r.to.pos)
                $0.geometry = Polyline.encode([r.from.pos.coordinate, r.to.pos.coordinate])
            }
        }
        // (kept as it is while the walk is still under way)
        var t = try XCTUnwrap(tracking.trip), k = try XCTUnwrap(KeptTrip(defaults))
        t.take(t.toAsk(now: now).map { ($0, said) }, at: Date(timeIntervalSince1970: now))
        k.plan = KeptJourney(t, withLive: true)
        k.keep(defaults)
        await rides.tell(said)
        await rides.open()
        openAgain { self.restart(walk: walk) }
        await goOn("a")
        XCTAssertEqual(tracking.trip?.rides[0].from.quay.label, "3")
        await until("the way to the new platform") { tracking.trip?.steps[0].walkS == 222 }
    }

    /// A cancelled train is still cancelled, without a network too, also the second time.
    func testACancelledRideStaysSoAfterTheAppWasEnded() async throws {
        list("old", in: 5)
        await rides.open() // (every ride is cancelled, by its word)
        tracking.start(journeyID: "old")
        await until("it is heard") { tracking.trip?.rides[0].trouble() == .cancelled }
        for _ in 1...2 {
            openAgain { self.restart(isDown: true) }
            await goOn()
            XCTAssertEqual(tracking.trip?.rides[0].trouble(), .cancelled)
            await turns()
            XCTAssertEqual(tracking.guidance?.replan, true)
        }
    }

    /// The timetable page is closed, or on another trip, while the journey goes on: also after the app was ended.
    func testTheTripIsItsOwnWhateverIsOnThePage() async throws {
        let app = app!, zug = JourneyEnd(try XCTUnwrap(app.to))
        await leaveOff { _ in app.journeys.journey(id: "old").map { .found($0) } ?? .gone }
        XCTAssertEqual(KeptTrip(defaults)?.trip?.to, zug)
        // (found again, the page has its start as a place)
        app.from = AppPlace(id: "b", name: "Your location", coordinate: Town.at(0, 0), kind: .pin)
        tracking.resume()
        await until("it is opened") { app.path.last == .tracking("old") }
        tracking.start(journeyID: "old")
        XCTAssertEqual(tracking.own?.to, zug)
        XCTAssertEqual(tracking.own?.startsHere, true)
        XCTAssertEqual(app.journeys.followedTrip, tracking.own)
        app.journeys.close()
        XCTAssertEqual(app.to.map { JourneyEnd($0) }, zug, "its page is left, not the trip")
        app.journeys.end()
        XCTAssertNil(app.to)
        tracking.replan()
        await until("there is no answer") { !tracking.isReplanning }
        XCTAssertEqual(tracking.journeyID, "old")
        XCTAssertEqual(tracking.own?.to, zug)
        XCTAssertNil(app.to, "the page stays as they left it")
        XCTAssertEqual(KeptTrip(defaults)?.journey.to, zug)
    }

    // MARK: Another stop on the way

    private let rosengarten = JourneyVia(place: JourneyEnd(title: "Rosengarten", at: Town.at(12_000, 0), kanteID: "st:r"), stayS: 600)
    /// The journey `id`, begun or not, is followed, by an app whose engine answers with the journey "on".
    /// - Parameter to: so far east is the destination; the ride ends at 20 km
    private func underWay(in minutes: Double, from id: String = "old", to: Double = 20_000) async throws {
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: wired)
        app.map.isAway = false
        fromHereToZug(to)
        restart()
        (Wire.plans, Wire.hasNoPlan, Wire.knowsNoWay) = ([], false, false)
        list(id, in: minutes)
        tracking.start(journeyID: id)
        await rides.tell(try said())
        await rides.open()
        var on = journey("on", in: minutes)
        on.legs[0].ride.onboard = true
        on.legs[0].ride.tripID = try XCTUnwrap(tracking.trip?.rides[0].legs[0].tripID)
        Wire.journey = on
    }

    func testAStopAddedOnBoardPlansOnFromTheVehicle() async throws {
        try await underWay(in: -10)
        XCTAssertTrue(tracking.vias.isEmpty)
        tracking.changeVias([rosengarten], behind: 0)
        XCTAssertTrue(tracking.isReplanning)
        XCTAssertEqual(tracking.vias, [rosengarten], "the trip's card has it at once")
        await until("the way on is there") { !tracking.isReplanning }
        let asked = try XCTUnwrap(Wire.plans.last)
        XCTAssertEqual(asked.onboard.tripID, "trip-old")
        XCTAssertEqual(asked.via.map(\.stayS), [600])
        XCTAssertEqual(tracking.journeyID, "on")
        XCTAssertEqual(tracking.own?.via, rosengarten)
        XCTAssertNil(tracking.coming)
        XCTAssertEqual(tracking.vias, [rosengarten])
        let kept = try XCTUnwrap(KeptTrip(defaults)), ride = try XCTUnwrap(tracking.trip?.rides.first)
        XCTAssertEqual(kept.trip?.via, rosengarten, "and after the app was ended")
        XCTAssertEqual(kept.journey.from, JourneyEnd(ride.from), "found again from the stop passed last, not from where the trip began")
        XCTAssertEqual(tracking.own?.startsHere, true, "the page still says that")
    }

    /// "Add a via stop" of the guide, which is open by itself: with another trip in the planner, or none.
    func testAStopAddedInTheGuideIsOfTheTripUnderWay() async throws {
        try await underWay(in: 60)
        Wire.journey = journey("on", in: 60)
        let search = SearchStore(), olten = AppPlace(id: "o", name: "Olten", coordinate: .init(latitude: 47.35, longitude: 7.9), kind: .address)
        search.attach(app)
        app.tracking = tracking
        app.journeys.end()
        app.path = [.tracking("old")]
        XCTAssertTrue(app.isTripUnderWay)
        XCTAssertEqual([app.shownFrom?.name, app.shownTo?.name], [nil, "Zug"])
        search.begin(.via)
        XCTAssertTrue(app.hasTripFields)
        search.pickEnd(rosengarten.place.place)
        XCTAssertEqual(tracking.vias.map(\.place.title), ["Rosengarten"])
        XCTAssertEqual(app.path, [.tracking("old")], "the guide stays open")
        await until("it is planned") { !tracking.isReplanning }
        XCTAssertEqual(tracking.own?.via?.place.title, "Rosengarten")
        // over it the planner has fields of its own, and what is changed there is the other trip's
        app.path = [.tracking("on")]
        app.to = olten
        app.open(.journeys)
        XCTAssertTrue(app.showsPlanner)
        XCTAssertFalse(app.isTripUnderWay)
        XCTAssertEqual(app.shownTo?.name, "Olten")
        app.path = [.tracking("on")]
        XCTAssertFalse(app.showsPlanner)
        XCTAssertEqual(app.shownTo?.name, "Zug")
    }

    /// `nameVia` of src/app/pins.ts: what stands at a pin is known while the way by it is planned, or after.
    func testAPinOnTheWayGetsItsNameWithoutAnotherPlan() async throws {
        try await underWay(in: 60)
        Wire.journey = journey("on", in: 60)
        app.tracking = tracking
        let (first, second) = (via("Dropped pin", 5000), via("Dropped pin", 9000))
        func name(_ v: JourneyVia, _ title: String) {
            app.journeys.nameVia(v.place, title)
            tracking.nameVias()
        }
        tracking.addVia(first.place)
        name(first, "Kramgasse 1")
        XCTAssertEqual(tracking.vias.map(\.place.title), ["Kramgasse 1"], "at once, before it is planned")
        await until("it is planned") { !tracking.isReplanning }
        XCTAssertEqual(tracking.own?.via?.place.title, "Kramgasse 1")
        XCTAssertEqual(tracking.trip?.via?.place.title, "Kramgasse 1")
        tracking.addVia(second.place)
        await until("it is planned") { !tracking.isReplanning }
        XCTAssertEqual(tracking.vias.map(\.place.title), ["Kramgasse 1", "Dropped pin"])
        let plans = Wire.plans.count
        name(second, "Lauben 3")
        let names = ["Kramgasse 1", "Lauben 3"]
        XCTAssertEqual(tracking.vias.map(\.place.title), names)
        XCTAssertEqual(tracking.trip?.via?.all.map(\.place.title), names)
        XCTAssertEqual(app.journeys.vias.map(\.place.title), names)
        XCTAssertEqual(app.journeys.timelines["on"]?.via?.all.map(\.place.title), names)
        let kept = try XCTUnwrap(KeptTrip(defaults))
        XCTAssertEqual(kept.trip?.via?.all.map(\.place.title), names)
        XCTAssertEqual(kept.journey.via?.all.map(\.place.title), names)
        app.journeys.planIfNeeded()
        XCTAssertFalse(tracking.isReplanning)
        XCTAssertEqual(app.journeys.phase, .loaded, "a name is no other trip")
        XCTAssertEqual(Wire.plans.count, plans)
    }

    /// Another start in the guide's fields is another trip: planned in front of it, to where the one under way goes.
    func testTheGuidesEndsAreChangedInThePlanner() async throws {
        try await underWay(in: 60)
        let search = SearchStore()
        search.attach(app)
        app.tracking = tracking
        app.journeys.end()
        app.to = AppPlace(id: "o", name: "Olten", coordinate: .init(latitude: 47.35, longitude: 7.9), kind: .address)
        app.path = [.tracking("old")]
        search.pickOnMap(.trip(.from))
        XCTAssertEqual(search.pickingOnMap, .trip(.from))
        search.leavePicking()
        XCTAssertEqual(app.path, [.tracking("old"), .journeys])
        app.back()
        app.path = [.tracking("old")]
        search.begin(.from)
        search.pickEnd(rosengarten.place.place)
        XCTAssertEqual([app.from?.name, app.to?.name], ["Rosengarten", "Zug"])
        XCTAssertEqual(app.path, [.tracking("old"), .journeys])
        XCTAssertEqual(tracking.journeyID, "old", "it goes on")
        XCTAssertNil(tracking.own?.from.flatMap { $0.title == "Rosengarten" ? $0 : nil })
    }

    /// The bar over the guide (`toggleRide`, `goToStep` of the web): a ride's vehicle, a step, and another time.
    func testTheTripsBarIsUsedAsOnTheWeb() async throws {
        try await underWay(in: 60)
        app.tracking = tracking
        app.path = [.tracking("old")]
        let trip = try XCTUnwrap(tracking.trip), ride = try XCTUnwrap(trip.lineRides.first)
        app.detent = .full
        tracking.tapped(.ride(step: ride))
        XCTAssertEqual(vehicles.ride?.key, trip.vehicle(ofRide: 0, now: tracking.now))
        XCTAssertNotNil(vehicles.ride)
        XCTAssertEqual([tracking.focus?.step, app.detent == .low ? 1 : 0], [ride, 1], "the map is free for it")
        app.detent = .full
        tracking.tapped(.ride(step: ride))
        XCTAssertNil(vehicles.ride, "again, and it is let go")
        XCTAssertEqual(app.detent, .full)
        tracking.tapped(.ride(step: ride))
        app.detent = .full
        tracking.tapped(.step(0))
        XCTAssertNil(vehicles.ride)
        XCTAssertEqual(tracking.focus, StepFocus(step: 0))
        XCTAssertEqual(app.detent, .mid)
        // another time is another trip, planned in front of the guide
        app.tripSheet = .arrival
        XCTAssertEqual(app.path, [.tracking("old")], "not before it is chosen")
        let query = JourneyTimeQuery(arriveBy: true, date: Date(timeIntervalSinceNow: 7200))
        app.planTrip(at: query)
        XCTAssertNil(app.tripSheet)
        XCTAssertEqual(app.path, [.tracking("old"), .journeys])
        XCTAssertEqual(app.journeys.query, query)
        XCTAssertEqual(tracking.journeyID, "old", "it goes on")
    }

    /// The vehicle of a ride has the map (`keepCamera` of the web's `goToStep`): its step is chosen, and the map goes to the vehicle as it lies, tilted and turned.
    func testTheMapStaysTiltedOnItsWayToARidesVehicle() async throws {
        try await underWay(in: 60)
        Wire.trip = try said()
        defer { Wire.trip = nil }
        let map = mapOnScreen()
        defer { map.host.view.removeFromSuperview() }
        app.map.setCamera(zoom: 16, heading: 40, pitch: 50, duration: 0)
        let ride = try XCTUnwrap(tracking.trip?.lineRides.first), moves = app.map.moves
        tracking.tapped(.ride(step: ride))
        XCTAssertEqual(tracking.focus, StepFocus(step: ride))
        XCTAssertTrue(app.map.hasCamera(vehicles))
        await until("the map is where it will leave") { off(Town.at(0, 0)) < 150 }
        XCTAssertEqual(map.host.frame.pitch, 50, accuracy: 0.5)
        XCTAssertEqual(map.host.frame.heading, 40, accuracy: 0.5)
        XCTAssertEqual(app.map.moves, moves, "nothing else has moved it")
        tracking.look(at: StepFocus(step: ride, platform: true))
        XCTAssertNil(vehicles.ride, "another look at the step takes the map")
    }

    /// The page of a journey shows the step of the ride that is tapped after the map has gone to its vehicle: it stays with that.
    func testAJourneysPageLeavesTheMapToTheRidesVehicle() async throws {
        list("a", in: 60)
        let live = LiveServices(app: app, notices: notices, defaults: defaults), t = try XCTUnwrap(app.journeys.timelines["a"]), ride = try XCTUnwrap(t.lineRides.first)
        let key = try XCTUnwrap(t.vehicle(ofRide: 0, now: now))
        app.open(.journeyDetail("a"))
        app.detent = .full
        live.vehicles.toggle(.init(key: key, line: t.rides[0].line, headsign: t.rides[0].headsign, board: t.rides[0].from.seq))
        XCTAssertEqual(app.detent, .low)
        JourneyScenes.step = StepFocus(step: ride)
        defer { JourneyScenes.step = nil }
        let window = try shown(JourneyDetailScreen(journeyID: "a"), live)
        defer { window.isHidden = true }
        await until("the step stands out on the map") { app.journeys.focusedPart == t.part(ofStep: ride) }
        try await Task.sleep(for: .milliseconds(500)) // (SwiftUI has seen it, and the sheet is at rest)
        XCTAssertEqual(live.vehicles.ride?.key, key)
        XCTAssertTrue(app.map.hasCamera(live.vehicles))
        XCTAssertEqual(app.detent, .low)
    }

    /// The planner has another trip by now: what is shared is the one under way, to its own destination.
    func testTheTripUnderWayIsSharedWhateverIsPlanned() async throws {
        try await underWay(in: 5)
        app.journeys.end()
        app.to = AppPlace(id: "o", name: "Olten", coordinate: .init(latitude: 47.35, longitude: 7.9), kind: .address)
        let t = try XCTUnwrap(tracking.trip)
        XCTAssertNil(app.journeys.journey(id: t.journey.id))
        XCTAssertEqual(app.journeys.keepable(t, of: tracking.own).to.title, "Zug")
        let link = await app.journeys.share(t, of: tracking.own)
        XCTAssertNotNil(link, "without the engine a long one")
    }

    /// The next stop of a train is where another way can begin, not the open track they are on.
    func testReplanOnBoardPlansOnFromTheVehicle() async throws {
        try await underWay(in: -10)
        let before = try XCTUnwrap(tracking.own)
        tracking.replan()
        await until("the way on is there") { !tracking.isReplanning }
        XCTAssertEqual(try XCTUnwrap(Wire.plans.last).onboard.tripID, "trip-old")
        XCTAssertEqual(tracking.journeyID, "on")
        XCTAssertEqual(tracking.own, before, "the same trip")
        Wire.hasNoPlan = true
        defer { Wire.hasNoPlan = false }
        tracking.replan()
        await until("there is no answer") { !tracking.isReplanning }
        XCTAssertEqual(tracking.journeyID, "on")
        XCTAssertEqual(app.journeys.notice?.text, "Couldn’t replan. Your journey stays as it was.")
    }

    func testWithoutAWayOnTheJourneyStaysWithItsStops() async throws {
        try await underWay(in: -10)
        Wire.hasNoPlan = true
        tracking.changeVias([rosengarten], behind: 0)
        await until("there is no answer") { !tracking.isReplanning }
        XCTAssertEqual(tracking.journeyID, "old")
        XCTAssertNil(tracking.own?.via)
        XCTAssertEqual(app.journeys.notice?.text, "Couldn’t replan. Your journey stays as it was.")
        // the other way round: one that cannot be taken off stays too
        Wire.hasNoPlan = false
        tracking.changeVias([rosengarten], behind: 0)
        await until("the way on is there") { !tracking.isReplanning }
        Wire.hasNoPlan = true
        tracking.changeVias([], behind: 0)
        await until("there is no answer") { !tracking.isReplanning }
        XCTAssertEqual(tracking.journeyID, "on")
        XCTAssertEqual(tracking.own?.via, rosengarten)
        XCTAssertEqual(tracking.vias, [rosengarten])
    }

    private func via(_ title: String, _ east: Double, stay: Int = 0) -> JourneyVia { JourneyVia(place: JourneyEnd(title: title, at: Town.at(east, 0)), stayS: stay) }

    /// `replanVia` of src/app/pill.ts: changed again before the first change is planned.
    func testALaterChangeWins() async throws {
        try await underWay(in: 60)
        Wire.journey = journey("on", in: 60)
        let (lunch, shop) = (via("Lunch", 5000), via("Shop", 9000))
        tracking.addVia(rosengarten.place)
        tracking.addVia(lunch.place)
        tracking.addVia(shop.place)
        let all = [JourneyVia(place: rosengarten.place, stayS: 0), lunch, shop]
        XCTAssertEqual(tracking.vias, all)
        await until("it is planned") { !tracking.isReplanning }
        XCTAssertEqual(tracking.own?.via?.all.map(\.place), all.map(\.place))
        tracking.addVia(via("Zug", 16_000).place)
        XCTAssertFalse(tracking.isReplanning, "no room")
        tracking.changeVias([shop, via("Lunch", 5000, stay: 43_260)])
        XCTAssertFalse(tracking.isReplanning, "over 12 h")
        // with no way by the later one all is as it was before the first
        Wire.knowsNoWay = true
        tracking.changeVias([shop])
        tracking.changeVias([lunch])
        await until("there is no way") { !tracking.isReplanning }
        XCTAssertEqual(tracking.vias.map(\.place), all.map(\.place))
        XCTAssertEqual(app.journeys.vias.map(\.place), all.map(\.place))
        XCTAssertNotNil(app.journeys.journey(id: "on"), "its page still has it")
    }

    /// "Replan" asks about the one they have been to; another one added takes it off the trip, and says so.
    func testAViaBehindThemIsTakenOffForAnother() async throws {
        let lunch = via("Lunch", -400), shop = via("Shop", 9000), t = now + 600
        let a = Town.stop(1, "a", "Bern", Town.at(0, 0), at: t), b = Town.stop(2, "b", "Zug", Town.at(20_000, 0), at: t + 1800)
        wire()
        restart()
        (Wire.plans, Wire.hasNoPlan, Wire.knowsNoWay) = ([], false, false)
        app.journeys.vias = [lunch]
        app.journeys.showOnboard(.init(journey: Journey(Fx.journey("a", [
            Town.walk(.toVia, [Town.at(-500, 0), Town.at(-400, 0)], dep: now - 200, seconds: 80), Town.walk(.fromVia, [Town.at(-400, 0), Town.at(0, 0)], dep: now - 120, seconds: 310, to: a),
            Town.ride("a", a, b, category: "IC", mode: .rail),
        ])), via: lunch))
        tracking.start(journeyID: "a")
        for k in 0...16 {
            app.location.onFix?(CLLocation(coordinate: Town.at(-500 + Double(k) * 20, 0), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date(timeIntervalSince1970: now - 200 + Double(k) * 12.5)))
        }
        await until("they are past it") { tracking.follower?.isViaDone(0, now: now) == true }
        tracking.replan()
        XCTAssertEqual(tracking.question?.via, "Lunch")
        XCTAssertFalse(tracking.isReplanning)
        Wire.journey = journey("b", in: 20)
        tracking.addVia(shop.place)
        XCTAssertNil(tracking.question, "it was of the vias before")
        XCTAssertEqual(tracking.vias, [shop])
        await until("it is planned") { !tracking.isReplanning }
        XCTAssertEqual(tracking.own?.via, shop)
        XCTAssertEqual(tracking.own?.startsHere, true)
        XCTAssertEqual(app.journeys.notice?.text, "Lunch is behind you, so it was taken off the trip.")
    }

    private func keepsItsTime(isClosed: Bool) async throws {
        try await underWay(in: 60)
        let start = try XCTUnwrap(tracking.trip?.start)
        if isClosed { app.journeys.end() }
        XCTAssertTrue(app.journeys.query.isNow)
        tracking.changeVias([rosengarten], behind: 0)
        await until("it is planned") { !tracking.isReplanning }
        let asked = try XCTUnwrap(Wire.plans.last)
        XCTAssertEqual(asked.onboard.tripID, "")
        XCTAssertEqual(Double(asked.time), start, accuracy: 1)
        XCTAssertEqual(asked.via.count, 1)
    }
    func testATripNotBegunKeepsItsTime() async throws { try await keepsItsTime(isClosed: true) }
    /// The page is on this trip and "Leave now": it was a later one of its list.
    func testATripNotBegunKeepsItsTimeWithItsPageOnLeaveNow() async throws { try await keepsItsTime(isClosed: false) }

    func testWithNoWayThroughTheNewStopThePageStaysToo() async throws {
        try await underWay(in: 60)
        Wire.knowsNoWay = true
        tracking.changeVias([rosengarten], behind: 0)
        await until("there is no way") { !tracking.isReplanning }
        XCTAssertFalse(Wire.plans.isEmpty)
        XCTAssertEqual(tracking.journeyID, "old")
        XCTAssertNil(tracking.own?.via)
        XCTAssertNil(app.journeys.via)
        XCTAssertNotNil(app.journeys.journey(id: "old"), "its page still has it")
        XCTAssertEqual(app.journeys.notice?.text, "Couldn’t replan. Your journey stays as it was.")
    }

    func testOffTheTrainWithoutAPositionItGoesOnFromItsStop() async throws {
        try await underWay(in: -31, to: 21_000)
        tracking.changeVias([rosengarten], behind: 0)
        await until("it is planned") { !tracking.isReplanning }
        let asked = try XCTUnwrap(Wire.plans.last)
        XCTAssertEqual(asked.onboard.tripID, "")
        XCTAssertEqual(asked.from.pos.coordinate.longitude, Town.at(20_000, 0).longitude, accuracy: 0.001)
    }

    /// Without a position, at the stop that is the destination: from there to there nothing can be planned.
    func testAtTheDestinationThePageStaysToo() async throws {
        try await underWay(in: -31)
        tracking.changeVias([rosengarten], behind: 0)
        await until("there is no way") { !tracking.isReplanning }
        XCTAssertEqual(tracking.journeyID, "old")
        XCTAssertNil(tracking.own?.via)
        XCTAssertNil(app.journeys.via)
        XCTAssertNotNil(app.journeys.journey(id: "old"), "its page still has it")
        XCTAssertNotNil(app.journeys.timelines["old"])
        XCTAssertEqual(app.journeys.notice?.text, "Couldn’t replan. Your journey stays as it was.")
    }

    func testWhatIsBehindIsSaid() {
        XCTAssertEqual(TrackingStore.isBehind(["Rosengarten"]), "Rosengarten is behind you, so it was taken off the trip.")
        XCTAssertEqual(TrackingStore.isBehind(["Lunch", "Shop"]), "Lunch and Shop are behind you, so they were taken off the trip.")
    }

    func testASettingChangedOnTheWayCountsAtOnce() async throws {
        app.settings.settings.stepFree = false
        list("a", in: 5)
        tracking.start(journeyID: "a")
        XCTAssertNotEqual(tracking.follower?.options.plan.stairs, .never)
        app.settings.settings.stepFree = true
        await until("the walks are step-free") { tracking.follower?.options.plan.stairs == .never }
        tracking.goOn("a")
        XCTAssertEqual(tracking.follower?.options.plan.stairs, .never)
    }

    /// Setting: a train in the tunnel, no position, the app on screen.
    func testTheAlarmToGetOffIsHeardOnScreen() async throws {
        list("a", in: -27)
        tracking.start(journeyID: "a")
        await until("its alarm is booked") { notices.stops.count == 1 }
        let id = notices.stops[0]
        XCTAssertEqual(reminders.shown(id, TripNotice.Kind.stop.rawValue), [.banner, .sound])
        XCTAssertEqual(reminders.shown(TripReminders.changeID, TripNotice.Kind.change.rawValue), [], "the page says it")
        XCTAssertEqual(reminders.shown(TripReminders.leaveID, TripNotice.Kind.leave.rawValue), [.banner, .sound, .list])
        tracking.stop()
        XCTAssertEqual(reminders.shown(id, TripNotice.Kind.stop.rawValue), [], "over")
        // the app was ended and is open again, unanswered: heard as well
        await leaveOff("b", in: -27) { _ in .gone }
        XCTAssertEqual(reminders.shown(notices.stops[0], TripNotice.Kind.stop.rawValue), [.banner, .sound])
    }

    /// Into a tunnel: the page says that the times are old, and out of it they are asked for at once.
    func testOutOfATunnelTheLiveTimesAreAskedForAtOnce() async throws {
        var isOnline = true
        restart(online: { isOnline })
        list("a", in: 5)
        await rides.tell(.with { t in
            t.tripID = "trip-a"
            t.liveInfo.state = .predicted
        })
        tracking.start(journeyID: "a")
        await until("it is asked for") { await rides.asked.count == 1 }
        await rides.answer()
        await until("its live times are there") { tracking.trip?.hasHeard(ride: 0) == true }
        XCTAssertNil(tracking.stale)
        (tracking.network.offlineS, tracking.network.askS) = (0.5, 0)
        isOnline = false
        await until("it is said") { tracking.stale == .init(text: "Offline · check times at the stop", isOffline: true) }
        let asked = await rides.asked.count
        XCTAssertEqual(asked, 1, "not half a minute later yet")
        isOnline = true
        await until("they are asked for") { await rides.asked.count == 2 }
        await until("nothing is old") { tracking.stale == nil }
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

    /// What was asked for before the network went is not given up when it is back.
    func testWhatIsAskedForIsNotGivenUpInATunnel() async throws {
        var isOnline = true
        restart(online: { isOnline })
        list("a", in: 5)
        tracking.start(journeyID: "a")
        await until("it is asked for") { await rides.asked.count == 1 }
        tracking.network.askS = 0
        isOnline = false
        try await Task.sleep(for: .seconds(1.3))
        isOnline = true
        try await Task.sleep(for: .seconds(1.3))
        let asked = await rides.asked.count
        XCTAssertEqual(asked, 1)
        await rides.answer()
        await until("its answer counts") { tracking.trip?.rides[0].trouble() == .cancelled }
    }

    /// In a pocket and without an answer of the engine: the train has gone by its timetable, and they are still far from it on the way there.
    /// (At the stop itself it may just be late: there only a measured departure counts, `testWhenABusHasGoneWithoutThem`.)
    func testAMissedRideIsSaidWithoutTheEngine() async throws {
        list("a", in: -9, walk: 400)
        tracking.start(journeyID: "a")
        tracking.setHidden(true)
        XCTAssertNil(notices.pending[TripReminders.missedID])
        XCTAssertFalse(tracking.wantsReplan)
        for s in 0..<8 {
            app.location.onFix?(CLLocation(coordinate: Town.at(-400, 0), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: AppClock.now.addingTimeInterval(Double(s) - 8)))
        }
        await until("it is said") { notices.pending[TripReminders.missedID] != nil }
        XCTAssertTrue(tracking.wantsReplan, "the button offers another way")
        XCTAssertEqual(tracking.guidance?.replan, true)
        tracking.stop()
        XCTAssertFalse(tracking.wantsReplan)
    }

    /// The way through a 3D station comes after "Start": the trip under way has it, and the journey on its page with it. The platform then
    /// moves: the way to that one is the station's as well, the engine (which gives no answer here) is not needed.
    func testAStationsOwnWayFoundOnTheWay() async throws {
        let gate = Rides(), bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391), t = now + 1200
        let stations = StationWalks(load: { try StationWayTests.madeUp($0) })
        restart(ways: { asks in
            _ = await gate.trip(.with { $0.id = "ways" })
            var out: [StationAsk: StationWay] = [:]
            for a in asks { out[a] = await StationWay.find(a, stations: stations) { _ in .with { $0.durationS = 200; $0.distanceM = 260 } } }
            return out
        })
        let start = CLLocationCoordinate2D(latitude: 46.9461, longitude: 7.4391)
        let ride = Fx.ride("ic", line: Fx.ic, headsign: "Zürich HB", from: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "1", dep: UInt32(t), pos: bern),
                           to: Fx.call(5, "Nowhere", id: "st:Parentch:1:sloid:99999", arr: UInt32(t + 3000), pos: Town.at(90_000, 0)))
        app.journeys.showOnboard(.init(journey: Journey(Fx.journey("a", [
            Fx.walk(.access, dep: UInt32(t - 600), arr: UInt32(t - 60), metres: 340, geometry: Polyline.encode([start, bern]), from: start, to: bern), ride,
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
            tracking.trip?.rides[0].from.quay.label == "3" && tracking.trip?.steps[0].isStations == true && tracking.trip?.steps[0].walkS != was
        }
        let asked = await gate.asked
        XCTAssertEqual(asked.count, 2)
        // another language: its directions are written anew
        tracking.relabel()
        await until("they are asked for again") { await gate.asked.count == 3 }
    }

    /// A walk to platform 1 of Bern, which has a model, and a train in 20 minutes; followed. The models answer once `gate` is open.
    private func startToBern(models gate: Rides, ways: ((Set<StationAsk>) async -> [StationAsk: StationWay])? = nil) async throws -> Kante_V1_Trip {
        let bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391), t = now + 1200, start = CLLocationCoordinate2D(latitude: 46.9461, longitude: 7.4391)
        let stations = StationWalks(load: { try StationWayTests.madeUp($0) })
        restart(ways: ways ?? { asks in
            _ = await gate.trip(.with { $0.id = "ways" })
            var out: [StationAsk: StationWay] = [:]
            for a in asks { out[a] = await StationWay.find(a, stations: stations) { _ in .with { $0.durationS = 200; $0.distanceM = 260 } } }
            return out
        }, walk: { r in
            .with {
                ($0.kind, $0.durationS, $0.distanceM, $0.from.pos, $0.to.pos) = (.access, 333, 330, r.from.pos, r.to.pos)
                $0.geometry = Polyline.encode([r.from.pos.coordinate, r.to.pos.coordinate])
            }
        })
        let ride = Fx.ride("ic", line: Fx.ic, headsign: "Zürich HB", from: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "1", dep: UInt32(t), pos: bern),
                           to: Fx.call(5, "Nowhere", id: "st:Parentch:1:sloid:99999", arr: UInt32(t + 3000), pos: Town.at(90_000, 0)))
        app.journeys.showOnboard(.init(journey: Journey(Fx.journey("a", [
            Fx.walk(.access, dep: UInt32(t - 600), arr: UInt32(t - 60), metres: 340, geometry: Polyline.encode([start, bern]), from: start, to: bern), ride,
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
        await until("the engine's walk to the new platform") { tracking.trip?.rides[0].from.quay.label == "3" && tracking.trip?.steps[0].walkS == 333 }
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

    func testAnotherLanguageWhileAStationIsAskedIsAskedForAgain() async throws {
        let models = Rides()
        _ = try await startToBern(models: models)
        await until("it is asked for") { await models.asked.count == 1 }
        tracking.relabel()
        await until("once more, though the first is not answered") { await models.asked.count == 2 }
        await models.open()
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
        await until("it is opened") { app.path.last == .tracking("old") }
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

    /// A vehicle's card and a line end where they leave the path, also under something else: no screen tells of that.
    func testAVehicleAndALineEndWhereverTheyWere() {
        let vehicles = LiveVehiclesStore(app: app, kante: KanteClient(baseURL: nil)), key = "trip|2026-12-08", p = Town.at(0, 0)
        func open() {
            app.path = [.line, .vehicle(key), .journeyDetail("a")]
            vehicles.show(line: .init(id: "l", line: Kante_V1_Line(), vehicles: [], box: .init(west: p.longitude - 0.02, south: p.latitude - 0.02, east: p.longitude + 0.02, north: p.latitude + 0.02)))
            vehicles.open(key)
        }
        open()
        app.path = [.line]
        vehicles.left([.vehicle(key), .journeyDetail("a")])
        XCTAssertNil(vehicles.selectedKey)
        XCTAssertNil(vehicles.trip)
        XCTAssertNotNil(vehicles.line, "still open")
        app.path = [.journeys]
        vehicles.left([.line])
        XCTAssertNil(vehicles.line)
        // open again by the time the sheet has gone
        open()
        vehicles.left([.vehicle(key), .line])
        XCTAssertEqual(vehicles.selectedKey, key)
        XCTAssertNotNil(vehicles.line)
        vehicles.stop()
        vehicles.close(key)
    }

    /// A tap on a ride of the journey: the map goes along, the sheet makes room; a second tap or a finger on the map ends all of it.
    func testARideIsFollowedOverTheMap() {
        let vehicles = LiveVehiclesStore(app: app, kante: KanteClient(baseURL: nil))
        func ride(_ key: String) -> LiveVehiclesStore.FollowedRide { .init(key: key, line: ShownLine(Kante_V1_Line(), to: "Zug"), headsign: "Zug", board: 1) }
        app.detent = .full
        vehicles.toggle(ride("trip|2026-12-08"))
        XCTAssertEqual(app.detent, .low)
        XCTAssertEqual([vehicles.followedKey, vehicles.selectedKey, vehicles.ride?.key], ["trip|2026-12-08", "trip|2026-12-08", "trip|2026-12-08"])
        // (it goes on as another train)
        vehicles.go(with: ride("next|2026-12-08"))
        XCTAssertEqual([vehicles.followedKey, vehicles.ride?.key], ["next|2026-12-08", "next|2026-12-08"])
        vehicles.toggle(ride("next|2026-12-08"))
        XCTAssertNil(vehicles.followedKey)
        XCTAssertNil(vehicles.selectedKey)
        XCTAssertNil(vehicles.ride)
        XCTAssertFalse(vehicles.isBusy)
        // something else takes the camera
        vehicles.toggle(ride("trip|2026-12-08"))
        app.map.takeCamera(self, losesTo: []) {}
        XCTAssertNil(vehicles.ride)
        XCTAssertNil(vehicles.selectedKey)
        app.map.releaseCamera(self)
    }

    /// The train is followed, the phone goes into the pocket for more than two minutes and comes out again: the map stays where the train was until
    /// it is known where it is now, and is there at once. It never shows the station it once started from.
    func testAfterAWhileInThePocketTheMapIsAtTheTrain() async throws {
        let a = Town.stop(1, "a", "Bern", Town.at(0, 0), at: now - 900), b = Town.stop(2, "b", "Zug", Town.at(20_000, 0), at: now + 900)
        func trip(at t: Double) -> Kante_V1_Trip {
            .with {
                ($0.tripID, $0.serviceDate, $0.calls) = ("trip", "2026-12-08", [a, b])
                ($0.position.state, $0.position.seq, $0.position.nextSeq) = (.between, 1, 2)
                ($0.position.dep, $0.position.arr, $0.position.t, $0.position.frac) = (UInt32(now - 900), UInt32(now + 900), UInt32(t), Float((t - now + 900) / 1800))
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
        func east() -> Double { Town.en(host.frame.center).e }
        vehicles.open(key)
        vehicles.follow(key)
        await until("the map is at the train") { abs(east() - 10_000) < 200 }

        vehicles.setActive(false)
        (EngineClock.ahead, Wire.trip) = (ahead + 300, nil)
        vehicles.setActive(true)
        for _ in 0..<60 {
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
        CLLocation(coordinate: p, altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date(timeIntervalSinceNow: -ago))
    }
    private func off(_ p: CLLocationCoordinate2D) -> Double { LiveGeo.distM(app.map.viewport?.center ?? Town.at(90_000, 0), p) }

    /// However long before the trip Start is: the map goes to where they are at once, turned the way the phone points.
    func testStartGoesToWhereTheyAreHalfAnHourBeforeTheTrip() async throws { try await startGoesToThem(minutesAhead: 41) } // (36 before the walk begins)
    func testStartGoesToWhereTheyAreTheDayBeforeTheTrip() async throws { try await startGoesToThem(minutesAhead: 20 * 60) }
    private func startGoesToThem(minutesAhead: Double) async throws {
        let map = mapOnScreen()
        defer { map.host.view.removeFromSuperview() }
        list("a", in: minutesAhead, walk: 300)
        app.location.pretend(fix(Town.at(-300, 0)), heading: 40)
        tracking.start(journeyID: "a")
        await until("the map is at the traveller") { tracking.camera.isHere && off(Town.at(-300, 0)) < 150 && abs(app.map.zoom - 17.6) < 0.2 }
        XCTAssertEqual(try XCTUnwrap(app.map.viewport).heading, 40, accuracy: 2)
        XCTAssertEqual(app.map.pitch, 45, accuracy: 2)
        // (a move by hand ends it, the location button brings it back)
        tracking.camera.pause()
        XCTAssertFalse(tracking.camera.isHere)
        tracking.camera.start()
        XCTAssertTrue(tracking.camera.isHere)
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
        let map = mapOnScreen(), layer = JourneyMapLayer(app: app, tracking: tracking), world = MapHostTests.World("world")
        defer { app.map.remove(layer); map.host.view.removeFromSuperview() }
        list("a", in: 5, walk: 300)
        app.location.pretend(fix(Town.at(-300, 0)), heading: 90)
        tracking.start(journeyID: "a")
        app.map.add(layer)
        map.host.world = world
        await until("the map is at the traveller") { tracking.camera.isHere && off(Town.at(-300, 0)) < 150 }
        // (what is drawn at first has come to its end)
        func settled() async { var was = -1; while was != world.shapes { was = world.shapes; try? await Task.sleep(for: .milliseconds(700)) } }
        await settled()
        let before = world.shapes
        app.location.pretend(fix(Town.at(-250, 0)), heading: 90)
        await until("the way behind them is drawn") { world.shapes > before }
        await settled()
        app.map.isBehind = true
        let was = world.shapes
        for x in [-200.0, -150, -100] {
            app.location.pretend(fix(Town.at(x, 0)), heading: 90)
            try await Task.sleep(for: .milliseconds(400))
        }
        XCTAssertEqual(world.shapes, was, "nothing is drawn")
        app.map.isBehind = false
        await until("it is drawn now") { world.shapes > was }
    }

    /// Back from the background the map counts as seen a moment before the app may draw: it is where they are at once, and does not glide the whole way.
    func testTheMapDoesNotGlideAfterThePhoneWasInThePocket() async throws {
        let map = mapOnScreen()
        // (in a window: only there it glides)
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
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
        XCTAssertTrue(tracking.canGoBack, "also without a position: the map goes to where the trip is")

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

    /// Another trip was planned while they are guided: the map of the guide shows the step they look at, and not what the planner has.
    func testTheStepOnTheMapIsOfTheTripThatIsFollowed() async throws {
        list("a", in: 30, walk: 400)
        app.open(.tracking("a"))
        tracking.start(journeyID: "a")
        list("b", in: 60, walk: 300)
        app.journeys.vias = [JourneyVia(place: JourneyEnd(title: "Olten", latitude: 47.35, longitude: 7.9), stayS: 0)]
        let map = showMap(in3D: false)
        defer { app.map.remove(map.layer) }
        await until("the followed trip is on the map") { drawn(map.host)["0.0line"] != nil }
        let whole = drawn(map.host)
        tracking.look(at: StepFocus(step: 1))
        await until("the other steps stand back") { drawn(map.host)["0.0line"] != whole["0.0line"] }
        XCTAssertTrue(map.host.surfaces.allSatisfy { $0.markers["via0"] == nil }, "the via is another trip's")
    }

    /// The sheet of a journey of seven trains, in a window of its own: they are on the sixth, from Dietikon.
    /// - Parameters:
    ///   - left: seconds until it is over
    ///   - iPhone: in the app's own sheet, on a screen of this size
    private func sheetUnderWay(left: Double = 300, on iPhone: CGSize? = nil) async throws -> (window: UIWindow, live: LiveServices) {
        let names = ["Olten", "Aarau", "Lenzburg", "Baden", "Wettingen", "Dietikon", "Altstetten", "Zug"]
        // (ten minutes each)
        let stops = names.indices.map { Town.stop(UInt32($0 + 1), names[$0], names[$0], Town.at(Double($0) * 5000, 0), at: now + Double($0 - 6) * 600 + left) }
        app.journeys.showOnboard(.init(journey: Journey(Fx.journey("a", (0..<7).map { Town.ride("r\($0)", stops[$0], stops[$0 + 1]) })), via: nil))
        return try await guide(on: iPhone)
    }
    /// The guide of journey "a", in a window of its own.
    private func guide(on iPhone: CGSize? = nil) async throws -> (window: UIWindow, live: LiveServices) {
        let live = LiveServices(app: app, notices: notices, defaults: defaults)
        app.open(.tracking("a"))
        let window = try shown(iPhone.map { AnyView(sheet(TrackingScreen(journeyID: "a"), on: $0)) } ?? AnyView(TrackingScreen(journeyID: "a")), live, on: iPhone)
        await until("it is followed") { live.tracking.currentStep != nil }
        return (window, live)
    }
    /// A screen in a window of its own, with all it reads.
    private func shown(_ screen: some View, _ live: LiveServices, on iPhone: CGSize? = nil) throws -> UIWindow {
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)), search = SearchStore()
        if let iPhone { window.frame = CGRect(origin: .zero, size: iPhone) }
        window.rootViewController = UIHostingController(rootView: screen.environment(app!).environment(app.settings).environment(app.location)
            .environment(search).environment(app.journeys).outdoorStores(app).addonStores(app, search).liveStores(live))
        window.isHidden = false
        return window
    }

    private func sheet(_ screen: some View, on iPhone: CGSize) -> some View {
        app.screen.size = iPhone
        return BottomSheet(kind: .journey(isOne: false), space: SheetSpace(screen: iPhone, safeTop: 20), detent: Bindable(app!).detent, onCover: { [app = app!] in app.sheetHeight = $0 }) { screen }.ignoresSafeArea()
    }
    private static let small = CGSize(width: 375, height: 667)
    /// The list in the sheet, and the part of the window it is seen in: under the head, and over the foot.
    private func steps(in window: UIWindow) -> (list: UIScrollView, seen: CGRect)? {
        func views(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(views) }
        guard let list = views(window).compactMap({ $0 as? UIScrollView }).max(by: { $0.contentSize.height < $1.contentSize.height }) else { return nil }
        let stop = VoiceOverTree.frames(in: window).first { $0.name == "Stop following the trip" }?.frame.minY ?? 0, all = list.convert(list.bounds, to: nil)
        return (list, CGRect(x: 0, y: all.minY, width: all.width, height: min(all.maxY, stop) - all.minY))
    }

    /// On a small iPhone at half height too the list begins right under what to do now, and stays where it was scrolled to as the trip goes on: nothing but the
    /// traveller moves it. A step that is tapped brings the sheet to half height, where the list begins at its top again (`placeSheet`).
    func testTheListUnderWayStaysWhereItIs() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let (window, live) = try await sheetUnderWay(left: 20, on: Self.small)
        defer { live.tracking.stop(); window.isHidden = true }
        func scrolled() -> CGFloat { steps(in: window).map { $0.list.contentOffset.y } ?? -1 }
        func first() -> CGRect? { VoiceOverTree.frames(in: window).first { $0.name == "Show full journey" }?.frame }
        app.detent = .mid
        await until("its first line is seen") {
            guard let seen = steps(in: window)?.seen, let first = first() else { return false }
            return scrolled() == 0 && first.minY >= seen.minY && first.maxY <= seen.maxY
        }
        app.detent = .full
        await until("it is all the way up") { app.sheetHeight > 550 }
        let before = try XCTUnwrap(live.tracking.currentStep)
        try XCTUnwrap(steps(in: window)).list.contentOffset.y = 100
        await until("the next train is under way") { live.tracking.currentStep.map { $0 > before } == true }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(scrolled(), 100, accuracy: 1, "they had scrolled there")
        live.tracking.look(at: StepFocus(step: 1))
        XCTAssertEqual(app.detent, .mid)
        await until("the list begins at its top") { scrolled() == 0 }
        XCTAssertTrue(VoiceOverTree.labels(in: window).contains { $0.contains("Zug") }, "the rest is there")
    }

    /// Turn by turn on a small iPhone: the direction looked at is seen between the head and the foot, the last one of the list too (`scrollActiveStep`).
    func testTheDirectionLookedAtIsSeen() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let start = now + 1800, a = Town.stop(1, "a", "Bern", Town.at(0, 0), at: start - 1800), b = Town.stop(2, "b", "Zug", Town.at(20_000, 0), at: start)
        // (a corner every 100 m)
        let corners = (0..<12).map { Town.at(20_000 + Double(($0 + 1) / 2) * 100, Double($0 / 2) * 100) }
        var home = Town.walk(.egress, corners, dep: start, seconds: 900, from: b)
        home.walk.steps = corners.indices.dropLast().map { n in .with { ($0.kind, $0.text, $0.distM, $0.from, $0.to) = (n == 0 ? .depart : .walk, "Street \(n + 1)", 100, UInt32(n), UInt32(n + 1)) } }
        app.journeys.showOnboard(.init(journey: Journey(Fx.journey("a", [Town.ride("a", a, b, category: "IC", mode: .rail), home])), via: nil))
        let (window, live) = try await guide(on: Self.small)
        defer { live.tracking.stop(); window.isHidden = true }
        let trip = try XCTUnwrap(live.tracking.trip), step = try XCTUnwrap(trip.steps.indices.last { trip.directions($0).count > 1 }), all = trip.directions(step)
        XCTAssertGreaterThan(all.count, 8)
        app.detent = .full
        await until("it is all the way up") { app.sheetHeight > 550 }
        for n in [4, all.count - 1, 1] {
            live.tracking.look(at: StepFocus(step: step, direction: n))
            XCTAssertEqual(app.detent, .mid)
            await until("direction \(n) is seen") {
                guard let seen = steps(in: window)?.seen, seen.height > 48 else { return false }
                // (the head names it too)
                return VoiceOverTree.frames(in: window).contains { $0.name.contains(WalkWords.local(all[n].text)) && $0.frame.minY >= seen.minY + 7 && $0.frame.maxY <= seen.maxY - 7 }
            }
        }
    }

    /// The whole journey is there, with what to do now over it and what can be done at its foot.
    func testWhatTheSheetShowsUnderWay() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let (window, live) = try await sheetUnderWay()
        defer { live.tracking.stop(); window.isHidden = true }
        func labels() -> [String] { VoiceOverTree.labels(in: window) }
        await until("the whole journey is there") { ["Olten", "Aarau", "Zug"].allSatisfy { name in labels().contains { $0.contains(name) } } }
        await until("what to do now is there") { live.tracking.guidance.map { labels().contains($0.spoken) } == true }
        XCTAssertTrue(labels().contains("Stop following the trip"))
        XCTAssertFalse(labels().contains("Back to where you are"), "the map is there")
        live.tracking.camera.pause()
        await until("the way back is offered") { labels().contains("Back to where you are") }
    }

    /// With the location off that is said once, over the steps, with the way to change it.
    func testThatTheLocationIsOffIsSaidOverTheSteps() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let (window, live) = try await sheetUnderWay()
        defer { live.tracking.stop(); window.isHidden = true }
        app.location.changed(.denied, isPrecise: true)
        func at(_ text: String) -> [Int] { let all = VoiceOverTree.labels(in: window); return all.indices.filter { all[$0].contains(text) } }
        await until("it is told") { !at("Location is off").isEmpty && !at("Turn it on in Settings").isEmpty }
        XCTAssertEqual(at("Location is off").count, 1)
        XCTAssertLessThan(try XCTUnwrap(at("Turn it on in Settings").first), try XCTUnwrap(at("Zug").last))
    }

    /// A part that a station's 3D view has chosen ("Done"): over with the way back to where they are, and with the guide.
    func testAChosenPartIsOverWithTheWayBackAndWithTheGuide() async throws {
        list("a", in: 3.0 / 60, walk: 200)
        let (window, live) = try await guide()
        defer { live.tracking.stop(); window.isHidden = true }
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
            .with { ($0.tripID, $0.serviceDate, $0.line, $0.from, $0.to) = (id, "2026-12-08", line, Kante_V1_Coord(Town.at(0, 0)), Kante_V1_Coord(Town.at(500, 0))) }
        }
        defer { Wire.vehicles = nil }
        Wire.vehicles = .with { $0.vehicles = [tram("now")] }
        wire()
        let vehicles = LiveVehiclesStore(app: app, kante: wired), p = Town.at(0, 0)
        vehicles.show(line: .init(id: LineSearch.key(line), line: line, vehicles: [tram("found")],
                                  box: .init(west: p.longitude - 0.02, south: p.latitude - 0.02, east: p.longitude + 0.02, north: p.latitude + 0.02)))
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

    /// A train waits for the way over the points to its platform, a tram for nothing; and what was still being laid when another view or none is looked at is dropped.
    func testATrainWaitsForItsTracks() async throws {
        func vehicle(_ id: String, _ mode: Kante_V1_Mode) -> Kante_V1_Vehicle {
            .with {
                ($0.tripID, $0.serviceDate, $0.line, $0.from, $0.to) = (id, "2026-12-08", Fx.line("6", category: "S", mode: mode), Kante_V1_Coord(Town.at(0, 0)), Kante_V1_Coord(Town.at(500, 0)))
                $0.way.path = Polyline.encode([Town.at(0, 0), Town.at(500, 0)], precision: Polyline.hopPrecision)
            }
        }
        defer { Wire.vehicles = nil }
        wire()
        let p = Town.at(0, 0), trips: Set = ["tram|2026-12-08", "train|2026-12-08"]
        func box(_ east: Double) -> LiveBox { LiveBox(south: p.latitude - 0.02, west: p.longitude + east - 0.02, north: p.latitude + 0.02, east: p.longitude + east + 0.02) }
        /// What is done while the train's way is looked for, and what is on the map after that.
        func shown(_ meanwhile: (LiveVehiclesStore) -> Void) async -> [String] {
            Wire.vehicles = .with { $0.vehicles = [vehicle("tram", .tram), vehicle("train", .rail)] }
            let (opened, open) = AsyncStream.makeStream(of: Void.self)
            let vehicles = LiveVehiclesStore(app: app, kante: wired, ways: TrackWays { for await _ in opened { break }; return nil })
            vehicles.watch(trips: trips, view: box(0))
            await until("the tram is there") { vehicles.vehicles.map(\.id) == ["tram|2026-12-08"] }
            meanwhile(vehicles)
            open.yield()
            for _ in 0..<30 where vehicles.vehicles.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
            defer { vehicles.watch(trips: nil); vehicles.stop() }
            return vehicles.vehicles.map(\.id).sorted()
        }
        let both = await shown { _ in }
        XCTAssertEqual(both, trips.sorted())
        let none = await shown { $0.stop() }
        XCTAssertEqual(none, [])
        let other = await shown { Wire.vehicles = .with { $0.vehicles = [vehicle("tram", .tram)] }; $0.watch(trips: trips, view: box(1)) }
        XCTAssertEqual(other, ["tram|2026-12-08"])
    }

    /// The survey of the tracks is read before the first train comes, but only for a map that shows vehicles, and not in the way of its first frame.
    func testTheTracksAreReadOnceTheMapIsDrawn() async {
        actor Reads { private(set) var count = 0; func add() { count += 1 } }
        // (the survey is let go at once: whoever asks again reads it again)
        let reads = Reads(), ways = TrackWays(rest: 0) { await reads.add(); return nil }, vehicles = LiveVehiclesStore(app: app, kante: KanteClient(baseURL: nil), ways: ways), c = Town.at(0, 0)
        func look(from zoom: Double) {
            app.map.settled(MapViewport(center: c, region: .init(center: c, latitudinalMeters: 900, longitudinalMeters: 900),
                                        bounds: GeoBox(west: c.longitude - 0.01, south: c.latitude - 0.01, east: c.longitude + 0.01, north: c.latitude + 0.01),
                                        zoom: zoom, heading: 0, pitch: 0, distance: 1500, size: CGSize(width: 393, height: 852)))
            vehicles.update()
        }
        defer { vehicles.stop() }
        app.settings.settings.liveVehicles = true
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
        let ways = TrackWays { nil }, vehicles = LiveVehiclesStore(app: app, kante: KanteClient(baseURL: nil), ways: ways)
        await ways.getReady()
        var has = await ways.hasNet
        XCTAssertTrue(has)
        vehicles.setActive(false)
        await until("it is let go") { await !ways.hasNet }
        has = await ways.hasNet
        XCTAssertFalse(has)
    }

    /// Turned on, a map near enough shows them, and asks the app's engine for them (in a test never the real one).
    func testTheMapsVehiclesComeFromTheAppsEngine() async {
        defer { Wire.vehicles = nil }
        Wire.vehicles = .with { $0.vehicles = [.with { ($0.tripID, $0.serviceDate, $0.from, $0.to) = ("tram", "2026-12-08", Kante_V1_Coord(Town.at(0, 0)), Kante_V1_Coord(Town.at(500, 0))) }] }
        wire()
        let host = app.map.hostView(), screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        host.view.frame = screen.bounds
        app.map.setCamera(center: Town.at(0, 0), zoom: 15, duration: 0)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        let vehicles = LiveServices(app: app, notices: notices, defaults: defaults).vehicles
        vehicles.update()
        XCTAssertFalse(vehicles.isBusy, "off at first")
        app.settings.settings.liveVehicles = true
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
        app.settings.settings.liveVehicles = true
        let map = mapOnScreen()
        defer { map.host.view.removeFromSuperview() }
        app.map.setCamera(center: Town.at(0, 0), zoom: 15, duration: 0)
        let vehicles = LiveVehiclesStore(app: app, kante: wired)
        await until("it is lost") {
            vehicles.update()
            return Wire.vehiclesFailed == 1
        }
        XCTAssertTrue(vehicles.vehicles.isEmpty)
        Wire.vehicles = .with { $0.vehicles = [.with { ($0.tripID, $0.serviceDate, $0.from, $0.to) = ("tram", "2026-12-08", Kante_V1_Coord(Town.at(0, 0)), Kante_V1_Coord(Town.at(500, 0))) }] }
        await until("they are there") { vehicles.vehicles.map(\.id) == ["tram|2026-12-08"] }
        vehicles.stop()
    }

    /// At another time there is no stream, only questions. When the map opens in the same moment as the time is changed, it is begun, given up and begun again before anything has run: still somebody asks.
    func testAtAnotherTimeTheyAreAskedForAlsoWhenItBeginsTwiceAtOnce() async {
        defer { AppClock.shared.stop(); Wire.vehicles = nil }
        AppClock.shared.start(at: AppClock.now.addingTimeInterval(86_400))
        Wire.vehicles = .with { $0.vehicles = [.with { ($0.tripID, $0.serviceDate, $0.from, $0.to) = ("tram", "2026-12-08", Kante_V1_Coord(Town.at(0, 0)), Kante_V1_Coord(Town.at(500, 0))) }] }
        wire()
        app.settings.settings.liveVehicles = true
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

    /// No vehicles are asked for until somebody sees the map. A short look at another page does not end them, a map that sleeps does.
    func testNoVehiclesAreAskedForBeforeTheMapIsOpened() async {
        let host = app.map.hostView(), screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        host.dozes = .seconds(600)
        host.view.frame = screen.bounds
        app.map.setCamera(center: Town.at(0, 0), zoom: 15, duration: 0)
        app.map.isAway = true
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        app.settings.settings.liveVehicles = true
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

    /// The vehicle chosen, and one still looked for, are for the trip on the page: neither outlives it.
    func testAChosenVehicleGoesWithItsTrip() async throws {
        wire()
        restart()
        (Wire.hasNoPlan, Wire.knowsNoWay) = (false, false)
        let onboard = OnboardStore(app: app), on = journey("on", in: -10), leg = on.legs[0].ride
        var trip = Kante_V1_Trip()
        (trip.tripID, trip.serviceDate, trip.line, trip.calls) = (leg.tripID, leg.serviceDate, leg.line, [leg.from, leg.to])
        let pick = OnboardStore.Pick(trip: trip, at: now, match: RideMatch(key: "", score: 1, boardSeq: 1, lastSeq: 1, nextSeq: 2, km: 1), track: true)
        func choose() async throws {
            Wire.journey = on
            await onboard.choose(pick)
            guard case .chosen = onboard.state else { return XCTFail("not chosen") }
            XCTAssertNotNil(app.journeys.onboardJourney)
        }
        func isIdle() -> Bool { if case .idle = onboard.state { true } else { false } }
        try await choose()
        app.journeys.close()
        (app.from, app.to) = (AppPlace(id: "b", name: "Bern", coordinate: Town.at(0, 0), kind: .address), AppPlace(id: "c", name: "Chur", coordinate: Town.at(20_000, 0), kind: .address))
        XCTAssertTrue(isIdle(), "with its trip")
        app.journeys.plan()
        await app.journeys.settled()
        XCTAssertTrue(isIdle())
        // the same trip at another time
        try await choose()
        app.journeys.query = JourneyTimeQuery(date: Date(timeIntervalSince1970: now + 3600))
        app.journeys.plan()
        XCTAssertTrue(isIdle(), "planned anew")
        await app.journeys.settled()
        // still looked for as the trip changes
        async let late: Void = onboard.choose(pick)
        for _ in 0..<10_000 where !onboard.state.isBusy { await Task.yield() } // (the answer may be quick)
        XCTAssertTrue(onboard.state.isBusy)
        app.journeys.clear()
        await late
        XCTAssertTrue(isIdle())
        XCTAssertNil(app.journeys.onboardJourney)
    }

    /// It is offered for a trip from here, now, and not while a journey is followed (`canOnboard` of src/app/sheet-content.ts).
    func testBeingOnBoardIsAskedOnlyWhereItHelps() {
        let onboard = OnboardStore(app: app)
        app.tracking = tracking
        app.location.changed(.authorizedWhenInUse, isPrecise: true)
        XCTAssertTrue(onboard.available)
        app.journeys.query = JourneyTimeQuery(date: Date(timeIntervalSince1970: now + 3600))
        XCTAssertFalse(onboard.available, "at another time")
        app.journeys.query = JourneyTimeQuery()
        app.from = AppPlace(id: "b", name: "Bern", coordinate: Town.at(0, 0), kind: .address)
        XCTAssertFalse(onboard.available, "from elsewhere")
        app.from = nil
        list("a", in: 5)
        tracking.start(journeyID: "a")
        XCTAssertFalse(onboard.available, "one is followed")
        tracking.stop()
        XCTAssertTrue(onboard.available)
    }

    /// "Already on board?" still looks as another journey is opened: that one is not covered, and nothing is said any more.
    func testAnotherJourneyEndsTheLookForTheVehicle() async {
        let onboard = OnboardStore(app: app), key = "trip|2026-12-08"
        async let choice: Void = onboard.choose(vehicle: key)
        await until("it is waited for") { onboard.asked == key }
        let old: [SheetRoute] = [.journeys]
        var new = old
        new.append(.tracking("a"))
        onboard.opened(new, since: old)
        XCTAssertEqual(onboard.asked, key, "that is no journey opened")
        new.append(.journeyDetail("a"))
        onboard.opened(new, since: old)
        XCTAssertNil(onboard.asked)
        await choice
        XCTAssertNil(onboard.state.said)
        // (closed again is none opened)
        async let again: Void = onboard.choose(vehicle: key)
        await until("it is waited for") { onboard.asked == key }
        onboard.opened(old, since: new)
        XCTAssertEqual(onboard.asked, key)
        onboard.end()
        await again
        XCTAssertNil(onboard.asked, "followed")
        XCTAssertNil(onboard.state.said)
    }

    /// "Remind me" for the way home, set while the way to work is followed.
    func testTheReminderForAnotherTripStays() async throws {
        list("home", in: 300)
        let home = try XCTUnwrap(app.journeys.timelines["home"])
        list("work", in: 5)
        tracking.start(journeyID: "work")
        let isSet = await reminders.toggleLeave(home, journey: nil)
        XCTAssertTrue(isSet)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertTrue(reminders.rules.isLeaveSet(home))
        tracking.stop()
        XCTAssertNotNil(notices.pending[TripReminders.leaveID])
    }

    func testASnoozedReminderIsKnownAfterARestart() async throws {
        list("a", in: 4)
        let t = try XCTUnwrap(app.journeys.timelines["a"])
        _ = await reminders.toggleLeave(t, journey: app.journeys.keepable(t))
        let content = try XCTUnwrap(notices.pending[TripReminders.leaveID]).content
        await reminders.answer(content, ReminderCenter.Action.snooze.rawValue)
        XCTAssertEqual(try XCTUnwrap(reminders.rules.leave).at, AppClock.now.timeIntervalSince1970 + 300, accuracy: 3)
        restart()
        XCTAssertTrue(reminders.rules.isLeaveSet(t))
        reminders.takeBack(try XCTUnwrap(reminders.rules.leave))
        XCTAssertNil(notices.pending[TripReminders.leaveID])
    }

    /// "5 more minutes" pressed before the first unlock: only the time that is left is waited.
    func testAnAnswerHeardLateCountsFromWhenItWasGiven() async throws {
        list("a", in: 4)
        let t = try XCTUnwrap(app.journeys.timelines["a"])
        _ = await reminders.toggleLeave(t, journey: app.journeys.keepable(t))
        await reminders.answer(try XCTUnwrap(notices.pending[TripReminders.leaveID]).content, ReminderCenter.Action.snooze.rawValue, ago: 100)
        XCTAssertEqual(try XCTUnwrap(notices.pending[TripReminders.leaveID]?.trigger as? UNTimeIntervalNotificationTrigger).timeInterval, 200, accuracy: 2)
        XCTAssertEqual(try XCTUnwrap(reminders.rules.leave).at, AppClock.now.timeIntervalSince1970 + 200, accuracy: 3)
    }

    func testOnePutOffBesideAnotherIsKnownAfterARestart() async throws {
        list("a", in: 4)
        let a = try XCTUnwrap(app.journeys.timelines["a"])
        _ = await reminders.toggleLeave(a, journey: nil)
        let content = try XCTUnwrap(notices.pending[TripReminders.leaveID]).content
        list("b", in: 300)
        let b = try XCTUnwrap(app.journeys.timelines["b"])
        _ = await reminders.toggleLeave(b, journey: nil)
        await reminders.answer(content, ReminderCenter.Action.snooze.rawValue)
        XCTAssertNotNil(notices.pending[TripReminders.snoozedID])
        restart()
        XCTAssertTrue(reminders.rules.isLeaveSet(a))
        // its trip has started
        list("a", in: 4)
        tracking.start(journeyID: "a")
        XCTAssertNil(notices.pending[TripReminders.snoozedID])
        XCTAssertNotNil(notices.pending[TripReminders.leaveID], "the other trip's stays")
        XCTAssertTrue(reminders.rules.isLeaveSet(b))
    }

    func testATimeToLeaveBringsItsJourneyAlong() async throws {
        list("a", in: 120)
        let t = try XCTUnwrap(app.journeys.timelines["a"]), journey = app.journeys.keepable(t)
        let isSet = await reminders.toggleLeave(t, journey: journey)
        XCTAssertTrue(isSet)
        let content = try XCTUnwrap(notices.pending[TripReminders.leaveID]).content
        restart()
        XCTAssertTrue(reminders.rules.isLeaveSet(t))
        var got: ReminderCenter.Answer?
        reminders.acted = { got = $0 }
        await reminders.answer(content, ReminderCenter.Action.start.rawValue)
        XCTAssertEqual(got?.action, .start)
        XCTAssertEqual(got?.trip, TripReminders.tripID(t))
        XCTAssertEqual(got?.journey, journey)
        // five minutes more, and it can be started then as well
        got = nil
        await reminders.answer(content, ReminderCenter.Action.snooze.rawValue)
        XCTAssertNil(got)
        let again = try XCTUnwrap(notices.pending[TripReminders.leaveID])
        XCTAssertEqual(try XCTUnwrap(again.trigger as? UNTimeIntervalNotificationTrigger).timeInterval, 300, accuracy: 2)
        await reminders.answer(again.content, UNNotificationDefaultActionIdentifier)
        XCTAssertEqual(got?.journey, journey)
    }

    /// The app's stores on a screen of their own.
    /// - Parameter isActive: said to be in front, whatever the simulator makes of a second window
    private func onScreen(_ live: LiveServices, isActive: Bool = false) throws -> UIWindow {
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = UIHostingController(rootView: Color.clear.journeyLinks().liveStores(live).environment(app!).environment(app.journeys).environment(SearchStore()).transformEnvironment(\.scenePhase) { if isActive { $0 = .active } })
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    private var wired: KanteClient {
        let wired = URLSessionConfiguration.ephemeral
        wired.protocolClasses = [Wire.self]
        return KanteClient(baseURL: URL(string: "https://engine.test")!, session: URLSession(configuration: wired))
    }
    /// An app that asks its engine over the `Wire`.
    private func wire() {
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: wired)
        app.map.isAway = false
        app.from = AppPlace(id: "b", name: "Bern", coordinate: Town.at(0, 0), kind: .address)
        app.to = AppPlace(id: "z", name: "Zug", coordinate: Town.at(20_000, 0), kind: .address)
    }

    func testAClosedPageLeavesTheTimeToLeave() async throws {
        Wire.journey = journey("a", in: 60)
        wire()
        let live = LiveServices(app: app, notices: notices, defaults: defaults), window = try onScreen(live)
        defer { window.isHidden = true }
        app.journeys.plan()
        await until("it is planned") { app.journeys.phase == .loaded }
        XCTAssertNotNil(app.journeys.plannedTo)
        let t = try XCTUnwrap(app.journeys.timelines["a"])
        _ = await live.reminders.toggleLeave(t, journey: app.journeys.keepable(t))
        try await Task.sleep(for: .milliseconds(100))
        app.journeys.close()
        XCTAssertNil(app.journeys.plannedTo)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNotNil(notices.pending[TripReminders.leaveID])
        let set = try XCTUnwrap(live.reminders.rules.waiting(now: now).first)
        XCTAssertEqual(set.destination, "Zug")
        live.reminders.takeBack(set)
        XCTAssertNil(notices.pending[TripReminders.leaveID])
    }

    /// The bell is set, and they are on another page, under the search: the train is cancelled, and the reminder knows.
    func testTheTimeToLeaveHearsOfACancelledTrainWhereverTheyAre() async throws {
        Wire.journey = journey("a", in: 20)
        Wire.trip = .with { $0.tripID = "trip-a"; $0.serviceDate = Wire.journey.legs[0].ride.serviceDate; $0.cancelled = true }
        defer { Wire.trip = nil }
        wire()
        let live = LiveServices(app: app, notices: notices, defaults: defaults), window = try onScreen(live, isActive: true)
        defer { window.isHidden = true }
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
        XCTAssertEqual(live.reminders.shown(TripReminders.offID, said.content.categoryIdentifier), [.banner, .sound, .list])
        XCTAssertEqual(app.journeys.timelines["a"]?.rides.first?.trouble(), .cancelled)
        // a tap leads to it
        await live.reminders.answer(said.content, UNNotificationDefaultActionIdentifier)
        XCTAssertFalse(app.searching)
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("a")])
    }

    /// "Remind me", and back to the home sheet: the trip is over with its page, and the reminder hears of its train. So it does after the app was ended,
    /// and then the notification opens the journey though the planner has it no more.
    func testTheTimeToLeaveHearsOfACancelledTrainOnceItsPageIsLeft() async throws {
        Wire.journey = journey("a", in: 20)
        defer { Wire.trip = nil }
        wire()
        app.journeys.awaitedPace = 0.01
        var live = LiveServices(app: app, notices: notices, defaults: defaults), window = try onScreen(live, isActive: true)
        defer { window.isHidden = true }
        app.path = [.journeys]
        app.journeys.plan()
        await until("it is planned") { app.journeys.phase == .loaded }
        app.path.append(.journeyDetail("a"))
        let t = try XCTUnwrap(app.journeys.timelines["a"])
        _ = await live.reminders.toggleLeave(t, journey: app.journeys.keepable(t))
        XCTAssertNotNil(notices.pending[TripReminders.leaveID])
        // (as the close button does, on each sheet)
        app.path.removeLast()
        try await Task.sleep(for: .milliseconds(50))
        app.path.removeLast()
        await until("the trip is over") { app.journeys.plannedTo == nil }
        XCTAssertTrue(app.journeys.timelines.isEmpty)
        XCTAssertNotNil(notices.pending[TripReminders.leaveID])
        let ride = Wire.journey.legs[0].ride
        func tell(cancelled: Bool) { Wire.trip = .with { ($0.tripID, $0.serviceDate, $0.calls, $0.cancelled) = ("trip-a", ride.serviceDate, [ride.from, ride.to], cancelled) } }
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
        let next = JourneyListModel.next(app.journeys.journeys.compactMap { app.journeys.timelines[$0.id] }, insteadOf: "a", SheetContext(now: now))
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
        XCTAssertEqual(app.path.last, .tracking("a"))
        tracking.start(journeyID: "a")
        XCTAssertEqual(tracking.journeyID, "a")
        app.popToRoot()

        Wire.journey.id = "a2"
        await app.journeys.refresh()
        let new = try XCTUnwrap(app.journeys.journey(id: "a"))
        XCTAssertEqual(new.id, "a2")
        XCTAssertTrue(tracking.follows("a2"))
        tracking.open(new)
        XCTAssertEqual(app.path.last, .tracking("a"), "the page of the trip")
        tracking.start(journeyID: "a2")
        XCTAssertEqual(tracking.journeyID, "a", "not begun again")

        list("b", in: 20)
        XCTAssertFalse(tracking.follows("b"))
        tracking.open(try XCTUnwrap(app.journeys.journey(id: "b")))
        XCTAssertEqual(app.path.last, .tracking("b"), "another one is started")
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
        XCTAssertTrue(app.path.isEmpty)
        // its page is open: that is for them to leave
        app.to = AppPlace(id: "z", name: "Zug", coordinate: Town.at(20_000, 0), kind: .address)
        app.path = [.journeys]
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
        list("a", in: 70)
        await until("it has moved") { live.reminders.rules.leave.map { abs($0.at - (now + 4200)) < 2 } == true }
    }

    func testATappedTimeToLeaveIsNotLeftBehindTheSearch() async throws {
        let live = LiveServices(app: app, notices: notices, defaults: defaults)
        list("a", in: 60)
        _ = await live.reminders.toggleLeave(try XCTUnwrap(app.journeys.timelines["a"]), journey: nil)
        app.searching = true
        await live.reminders.answer(try XCTUnwrap(notices.pending[TripReminders.leaveID]).content, UNNotificationDefaultActionIdentifier)
        XCTAssertFalse(app.searching)
        XCTAssertEqual(app.path, [.journeys, .journeyDetail("a")])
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
