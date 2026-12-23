import CoreLocation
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
        func isDenied() async -> Bool { false }
        func authorize() async -> Bool { true }
        func add(_ r: UNNotificationRequest) { pending[r.identifier] = r }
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
            return .with { $0.tripID = r.id; $0.serviceDate = r.date; $0.cancelled = true }
        }
        /// Answers what was asked until now.
        func answer() { waiting.forEach { $0.resume() }; waiting = [] }
        func open() { isOpen = true; answer() }
    }

    private var app: AppModel!, notices: Notices!, rides: Rides!, defaults: UserDefaults!, reminders: ReminderCenter!, tracking: TrackingStore!
    private let suite = "live-session-tests"
    private let now = AppClock.now.timeIntervalSince1970

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil))
        app.to = AppPlace(id: "z", name: "Zug", coordinate: Town.at(20_000, 0), kind: .address)
        (notices, rides) = (Notices(), Rides())
        restart()
    }
    override func tearDown() async throws {
        tracking.stop()
        await rides.open()
        app.journeys.clear()
        defaults.removePersistentDomain(forName: suite)
    }

    /// The app as it starts, with what was kept.
    private func restart() {
        let rides = rides!, clock = EngineClock()
        reminders = ReminderCenter(center: notices, defaults: defaults, now: { clock.now() })
        let engine = JourneyEngine(known: { nil }, ready: { nil }, plan: { _ in throw KanteError(reason: .down) }, walk: { _ in throw KanteError(reason: .down) },
                                   trip: { await rides.trip($0) }, saveShare: { _ in throw KanteError(reason: .down) }, share: { _ in throw KanteError(reason: .down) })
        tracking = TrackingStore(app: app, live: LiveVehiclesStore(app: app, clock: clock), reminders: reminders, clock: clock, engine: engine, defaults: defaults)
    }
    /// A train in `minutes`, half an hour long, on the list as journey `id`.
    private func list(_ id: String, in minutes: Double) {
        let t = now + minutes * 60, a = Town.stop(1, "a", "Bern", Town.at(0, 0), at: t), b = Town.stop(2, "b", "Zug", Town.at(20_000, 0), at: t + 1800)
        app.journeys.showOnboard(.init(journey: Journey(Fx.journey(id, [Town.ride(id, a, b, category: "IC", mode: .rail)])), via: nil))
    }
    /// Until `is` holds, a few seconds at most.
    private func until(_ what: String, _ holds: () async -> Bool) async {
        for _ in 0..<500 { if await holds() { return }; try? await Task.sleep(for: .milliseconds(10)) }
        XCTFail("never: \(what)")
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
        // yes, but the engine cannot be reached: it can be tried again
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
        reminders.answer(content, ReminderCenter.Action.start.rawValue)
        XCTAssertEqual(got?.action, .start)
        XCTAssertEqual(got?.trip, TripReminders.tripID(t))
        XCTAssertEqual(got?.journey, journey)
        // five minutes more, and it can be started then as well
        got = nil
        reminders.answer(content, ReminderCenter.Action.snooze.rawValue)
        XCTAssertNil(got)
        let again = try XCTUnwrap(notices.pending[TripReminders.leaveID])
        XCTAssertEqual(try XCTUnwrap(again.trigger as? UNTimeIntervalNotificationTrigger).timeInterval, 300, accuracy: 2)
        reminders.answer(again.content, UNNotificationDefaultActionIdentifier)
        XCTAssertEqual(got?.journey, journey)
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
