import SwiftUI
import UserNotifications
import XCTest
@testable import Santiago

/// What the watch is told by the app and what it may ask, with a watch and a followed journey of the test's own.
final class WatchTellerTests: XCTestCase {
    private final class Post: WatchPost {
        weak var teller: WatchTeller?
        var isThere = true, isReachable = false, isRefused = false
        var kept: [String: Any] = [:]
        private(set) var letters: [WatchNews] = []
        private(set) var said: [[String: Any]] = []
        func keep(_ context: [String: Any]) throws {
            if isRefused { throw CocoaError(.featureUnsupported) }
            kept = context
            if let n: WatchNews = WatchParcel.open(context, WatchParcel.news) { letters.append(n) }
        }
        func say(_ message: [String: Any]) {
            said.append(message)
        }
        var words: [WatchTripWord] { said.compactMap { WatchParcel.open($0, WatchParcel.trip) } }
    }
    private final class Notices: NoticeCenter {
        private(set) var there: [String: UNNotificationRequest] = [:]
        func attach(_: UNUserNotificationCenterDelegate, categories _: Set<UNNotificationCategory>) {}
        func name(_: Set<UNNotificationCategory>) {}
        func isDenied() async -> Bool {
            false
        }
        func authorize() async -> Bool {
            true
        }
        func add(_ r: UNNotificationRequest) {
            there[r.identifier] = r
        }
        func book(_ r: UNNotificationRequest) async {
            add(r)
        }
        func remove(_ ids: [String]) {
            for id in ids { there[id] = nil }
        }
        func pendingIDs() async -> [String] {
            Array(there.keys)
        }
    }

    private let suite = "watch-teller-tests"
    private var defaults: UserDefaults!, store: OutsideStore!, app: AppModel!, search: SearchStore!,
                tracking: TrackingStore!,
                post: Post!, teller: WatchTeller!, notices: Notices!, router: AppRouter!
    private var isInFront = false, mayNotify = true
    private var end: (() async -> Void)?

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        store = OutsideStore(defaults: defaults)
        store.tell(OutsideState.none)
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil))
        app.settings.settings.tripNotice = false // (no Live Activity: the watch hears of the trip all the same)
        search = SearchStore(history: SearchHistory(defaults: defaults), saved: SavedPlaces(defaults: defaults))
        (post, notices, router) = (Post(), Notices(), AppRouter())
        end = TripActivityActions.end
        make()
    }
    override func tearDown() async throws {
        TripActivityActions.end = end
        tracking.stop()
        post.isThere = false
        teller.lineChanged()
        defaults.removePersistentDomain(forName: suite)
    }
    /// The app as it starts.
    private func make() {
        let clock = EngineClock(), down: @Sendable (Any) throws -> Never = { _ in throw KanteError(reason: .down) }
        var engine = JourneyEngine(known: { nil }, ready: { nil }, plan: { try down($0) }, walk: { try down($0) },
                                   trip: { try down($0) })
        engine.publicRefresh = { try down($0) }
        tracking = TrackingStore(
            app: app,
            live: LiveVehiclesStore(app: app, clock: clock),
            reminders: ReminderCenter(center: notices, defaults: defaults, now: { clock.now() }),
            clock: clock,
            engine: engine,
            defaults: defaults,
            stationWays: { _ in [:] }
        )
        teller = WatchTeller(
            app: app, tracking: tracking, search: search, store: store, defaults: defaults, post: post,
            open: WatchOpener(
                notices: notices, router: router,
                isInFront: { [weak self] in self?.isInFront == true },
                mayNotify: { [weak self] in self?.mayNotify == true }
            )
        )
        let outside = OutsideJourneys(store: store) {}
        tracking.tellOutside = { [teller] in outside.follow($0); teller?.follow($0) }
        TripActivityActions.end = { [tracking] in tracking?.stop() }
    }
    private func until(_ what: String, _ holds: () -> Bool) async {
        for _ in 0 ..< 3000 { if holds() { return }; try? await Task.sleep(for: .milliseconds(10)) }
        XCTFail("never: \(what)")
    }
    /// A train in `minutes`, half an hour long, is followed from now on.
    private func start(_ id: String, in minutes: Double) {
        let t = tracking.now + minutes * 60, a = Town.stop(1, "a", "Bern", Town.at(0, 0), at: t),
            b = Town.stop(2, "b", "Zug", Town.at(20_000, 0), at: t + 1800)
        app.journeys.showOnboard(.init(
            journey: Journey(Fx.journey(id, [Town.ride(id, a, b, category: "IC", mode: .rail)])),
            via: nil
        ))
        tracking.start(journeyID: id)
    }
    private func home(_ title: String = "Kramgasse 49", id: String? = nil) -> HistoryPlace {
        HistoryPlace(title: title, sub: "Bern", kind: "address", origin: "address", lat: 46.94791, lon: 7.44979,
                     kanteID: id)
    }

    func testItHoldsTheSavedPlacesAndTheirStations() async throws {
        search.saved.setRole(.home, home())
        search.saved.addFav(HistoryPlace(title: "Bern", sub: "", kind: "station", origin: "kante", lat: 46.94881,
                                         lon: 7.43912, kanteID: "st:Parentch:1:sloid:7000"))
        store.remember(OutsideStop(uic: "8503125", name: "Uster"))
        await until("a letter with both") { post.letters.last?.state.places.count == 2 }
        let n = try XCTUnwrap(post.letters.last), star = try XCTUnwrap(n.state.places.last)
        XCTAssertEqual(n.spots["home"], WatchSpot(latitude: 46.94791, longitude: 7.44979))
        XCTAssertEqual(n.spots[star.id]?.station, "st:Parentch:1:sloid:7000")
        XCTAssertEqual(n.stops.map(\.uic), ["8503125", "8507000"])
        XCTAssertEqual(n.last?.uic, "8503125")
        // (the history is cleared: the starred one does not take its place)
        store.forgetStops()
        await until("a letter without it") { post.letters.last?.last == nil }
        XCTAssertEqual(post.letters.last?.stops.map(\.uic), ["8507000"])
        XCTAssertEqual(try Kante_V1_PlanOptions(serializedBytes: n.options), app.settings.settings.planOptions)
        XCTAssertNil(n.trip)
    }

    func testARemovedPlaceIsGoneWithTheNextLetterAndASettingComesWithOne() async throws {
        search.saved.setRole(.home, home())
        await until("Home is there") { post.letters.last?.spots["home"] != nil }
        search.saved.remove(try XCTUnwrap(search.saved.get(.home)).id)
        await until("Home is gone") { post.letters.last?.spots.isEmpty == true }
        XCTAssertEqual(post.letters.last?.state.places, [])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(post.letters.last), as: UTF8.self)
            .contains("Kramgasse"))
        app.settings.settings.stepFree = true
        await until("without steps") {
            (post.letters.last?.options).flatMap { try? Kante_V1_PlanOptions(serializedBytes: $0) }?.stairs == .never
        }
        XCTAssertEqual(post.letters.map(\.at), post.letters.map(\.at).sorted())
    }

    func testNothingIsSentWithoutAWatchAndNothingTwice() async throws {
        await until("the first letter") { post.letters.count == 1 }
        // (the app starts again, and nothing has changed)
        make()
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(post.letters.count, 1)
        post.isThere = false
        teller.lineChanged()
        search.saved.setRole(.home, home())
        start("a", in: 10)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(post.letters.count, 1)
        XCTAssertTrue(post.said.isEmpty)
        // (it comes back, and hears of both)
        post.isThere = true
        teller.lineChanged()
        await until("a letter") { post.letters.last?.trip != nil && post.letters.last?.spots["home"] != nil }
    }

    func testTheTripIsSaidWithoutALiveActivityAndItsEndAtOnce() async throws {
        post.isReachable = true
        start("a", in: 10)
        await until("the letter with the trip") { post.letters.last?.trip != nil }
        await until("a message") { !post.words.isEmpty }
        let trip = try XCTUnwrap(post.words.last?.trip)
        XCTAssertEqual(trip.now.badge?.label, "IC")
        XCTAssertEqual(trip.since, post.letters.last?.trip?.since)
        XCTAssertEqual(try XCTUnwrap(trip.since), tracking.now, accuracy: 30)
        // (which rides they are: on the same trip they may become others)
        XCTAssertNotNil(trip.rides)
        XCTAssertEqual(trip.rides, tracking.trip?.journey.ridesKey)
        // (there is no engine: they are the timetable's)
        XCTAssertNil(post.letters.last?.heard)
        // (by the timetable's clock, as the ride has it)
        XCTAssertEqual(trip.now.start.timeIntervalSince1970, try XCTUnwrap(tracking.trip).start, accuracy: 1)
        XCTAssertEqual(post.letters.last?.journeys.map(\.id), [OutsideJourney.followed])
        tracking.stop()
        // (no wait: iOS may put the app to sleep right after)
        XCTAssertNil(post.letters.last?.trip)
        XCTAssertEqual(post.letters.last?.journeys, [])
        let over = try XCTUnwrap(post.words.last)
        XCTAssertNil(over.trip)
        XCTAssertEqual(post.words.map(\.at), post.words.map(\.at).sorted())
        XCTAssertGreaterThan(over.at, trip.at)
        let count = post.said.count
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(post.said.count, count, "it is over")
    }

    func testAnEndEndsTheTripItWasFor() async throws {
        start("a", in: 10)
        await until("the first trip") { post.letters.last?.trip != nil }
        let first = try XCTUnwrap(post.letters.last?.trip?.since)
        tracking.stop()
        try await Task.sleep(for: .milliseconds(200))
        // (asked for now, with the iPhone away, and heard only after the next one was begun)
        let late = tracking.now
        try await Task.sleep(for: .milliseconds(200))
        start("b", in: 20)
        await until("the second trip") { (post.letters.last?.trip?.since).map { $0 > first } == true }
        var answer: WatchNews?
        teller.take(WatchAsked(what: .end, at: late) { answer = WatchParcel.open($0, WatchParcel.news) })
        await until("an answer") { answer != nil }
        XCTAssertTrue(tracking.isTracking)
        XCTAssertEqual(answer?.trip?.since, post.letters.last?.trip?.since, "the watch hears what is followed instead")
        teller.take(WatchAsked(what: .end, at: tracking.now) {
            answer = WatchParcel.open($0, WatchParcel.news)
        })
        await until("it is over") { !tracking.isTracking && answer?.trip == nil }
    }

    /// iOS starts the app again for a message, and the journey only goes on once it is opened.
    func testAfterTheAppWasEndedTheTripStaysAsItWasSaid() async throws {
        start("a", in: 10)
        await until("the trip") { post.letters.last?.trip != nil }
        let said = post.letters.last?.trip, old = tracking
        teller = nil
        make()
        XCTAssertEqual(teller.news()?.trip, said)
        tracking.forget()
        XCTAssertNil(teller.news()?.trip)
        old?.tellOutside = { _ in }
        old?.stop()
    }

    func testALinkOpensAtOnceOrWaitsForATap() async throws {
        search.saved.setRole(.home, home())
        isInFront = true
        teller.take(WatchAsked(what: .open(.home), at: tracking.now))
        await until("opened") { router.waiting?.link == .go(.home) }
        XCTAssertTrue(notices.there.isEmpty)

        isInFront = false
        router = AppRouter()
        teller.take(WatchAsked(what: .open(.work), at: tracking.now))
        await until("a notification") { !notices.there.isEmpty }
        let content = try XCTUnwrap(notices.there.values.first?.content)
        XCTAssertEqual(content.title, store.state.words.work)
        XCTAssertNil(router.waiting)
        XCTAssertTrue(WatchOpener.opened(content, router: router))
        XCTAssertEqual(router.waiting?.link, .go(.work))
        XCTAssertFalse(WatchOpener.opened(UNMutableNotificationContent(), router: router))
        // (hours ago)
        notices.remove(Array(notices.there.keys))
        teller.take(WatchAsked(what: .open(.home), at: tracking.now - 7200))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(notices.there.isEmpty)
    }

    func testWithoutNotificationsItOpensWhenTheyComeThemselves() async throws {
        mayNotify = false
        let opener = WatchOpener(notices: notices, router: router, isInFront: { false }, mayNotify: { false })
        await opener.open(.home, named: "Home")
        XCTAssertTrue(notices.there.isEmpty)
        XCTAssertNil(router.waiting)
        opener.cameToFront()
        XCTAssertEqual(router.waiting?.link, .go(.home))
    }

    /// Before the unlock nobody knows anything: the watch is answered at once, and what it wants waits.
    func testBeforeTheStoresAreThereAnAskWaits() async throws {
        let line = WatchLink()
        var answers = 0
        for what in [WatchAsk.news, .open(.home)] {
            line.session(.default, didReceiveMessage: WatchParcel.pack(what, as: WatchParcel.ask)) { _ in answers += 1 }
        }
        await until("both answers") { answers == 2 }
        isInFront = true
        XCTAssertNil(router.waiting)
        line.teller = teller
        await until("opened") { router.waiting?.link == .go(.home) }
    }
    func testAnEndFromBeforeTheStoresAreThereIsHeardToo() async throws {
        start("a", in: 10)
        await until("the trip") { post.letters.last?.trip != nil }
        let line = WatchLink()
        var answers = 0
        line.session(
            .default,
            didReceiveMessage: WatchParcel.pack(WatchAsk.end, as: WatchParcel.ask)
                .merging([WatchParcel.at: tracking.now]) { $1 }
        ) { _ in answers += 1 }
        await until("an answer") { answers == 1 }
        XCTAssertTrue(tracking.isTracking)
        line.teller = teller
        await until("it is over") { !tracking.isTracking }
    }

    /// The watch lets that word run out by its sign.
    func testOffTheRouteHasTheSignTheWatchKnowsItBy() {
        XCTAssertEqual(Guidance(kind: .trouble, action: .offRoute, key: "k").symbol(isSoonOff: false),
                       WatchTripRules.offRoute)
    }
}
