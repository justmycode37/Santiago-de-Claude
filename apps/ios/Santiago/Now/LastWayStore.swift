import CoreLocation
import Observation
import SwiftUI

/// The last way home of the evening (`LastWay`): asked for in the background while the app is open, Home is set and it is evening. Now has a
/// line of it, an open journey one of the way back from where it goes, and it is told half an hour before it is time to leave.
@Observable
final class LastWayStore {
    /// From where they are; nil while there is nothing to say.
    private(set) var here: LastWay?
    /// From where the journey on show goes.
    private(set) var there: (journey: String, way: LastWay)?
    /// It is evening, and Home is set: a good fix is needed, also while the phone lies still and on every page. At home only one now and then.
    private(set) var needsPlace = false
    /// Where they were near Home, and when that was known last.
    @ObservationIgnored private var atHome: (place: LatLon, time: Double)?

    /// Where they are and what they are doing, as far as it matters here.
    struct Place {
        var here: LatLon?
        /// Of the trip that is followed, or open on the page on show.
        var destination: LatLon?
        /// It is followed, and they are not there yet.
        var isUnderWay = false
        var fixes: [LiveFix] = []
    }

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let search: SearchStore
    @ObservationIgnored private let reminders: ReminderCenter
    @ObservationIgnored private let engine: JourneyEngine
    @ObservationIgnored private let shelter: @Sendable () -> Shelter
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let online: () -> Bool
    @ObservationIgnored private let place: () -> Place
    @ObservationIgnored private let goal: () -> LatLon?
    @ObservationIgnored private let say: (String) -> Void
    @ObservationIgnored private var asks = (here: LastWayAsks(), there: LastWayAsks())
    @ObservationIgnored private var told = LastWayTold()
    /// (what is heard with the app out of sight waits until it is open)
    @ObservationIgnored private var isOpen = false

    /// How often it looks whether there is something to ask or to say (s): the line's minutes go on by themselves.
    static let everyS = 10.0

    #if DEBUG
        /// The app's, for the scenes.
        static weak var ofScenes: LastWayStore?
    #endif

    init(
        app: AppModel,
        search: SearchStore,
        live: LiveServices,
        engine: JourneyEngine? = nil,
        shelter: @autoclosure @escaping @Sendable () -> Shelter = .bundled,
        now: @escaping () -> Date = { AppClock.now },
        online: (() -> Bool)? = nil,
        place: (() -> Place)? = nil,
        goal: (() -> LatLon?)? = nil,
        say: ((String) -> Void)? = nil
    ) {
        (self.app, self.search, self.shelter, self.now, reminders) = (app, search, shelter, now, live.reminders)
        self.engine = engine ?? JourneyEngine(app.kante)
        self.online = online ?? { [weak app] in app?.journeys.isOnline ?? true }
        self.place = place ?? { [weak app, tracking = live.tracking] in
            guard let app else { return Place() }
            // (a trip that is followed is where they are going, whatever else is planned)
            let to = tracking.isTracking ? tracking.own?.to.coordinate : app.isTripOpen ? app.to?.coordinate : nil
            return Place(
                here: app.location.goodFix.map { LatLon($0.coordinate) },
                destination: to.map(LatLon.init),
                isUnderWay: tracking.isTracking && !tracking.isArrived,
                fixes: app.location.recentFixes.compactMap(LiveFix.init)
            )
        }
        // (where the journeys on show go)
        self.goal = goal ?? { [weak app] in app?.journeys.plannedTo.map { LatLon($0.coordinate) } }
        // (it opens what it says)
        self.say = say ?? { [weak search, weak live] text in
            search?.flash(text, .hint, button: String(localized: "Show")) { live?.openLastWay?() }
        }
        live.openLastWay = { [weak self] in self?.open() }
        #if DEBUG
            Self.ofScenes = self
        #endif
    }

    private var home: SavedPlace? { search.saved.get(.home) }

    /// While the app is on screen.
    func run() async {
        // (they may have gone out meanwhile)
        (isOpen, atHome) = (true, nil)
        defer { isOpen = false }
        while !Task.isCancelled {
            look()
            try? await Task.sleep(for: .seconds(Self.everyS))
        }
    }

    /// When the line on Now says something else by itself.
    var goes: [Date] { here.map { [$0.goes] } ?? [] }

    // MARK: From here

    /// Asks where it is due, shows what is known and says what is to be said.
    func look() {
        #if DEBUG
            if isStandIn { return }
        #endif
        guard isOpen else { return }
        let t = now(), s = t.timeIntervalSince1970
        guard let home, let date = LastConnection.evening(of: t) else { return quiet() }
        let p = place(), to = home.p.at
        if let here = p.here { atHome = here.metres(to: to) < LastWay.nearM ? (here, s) : nil }
        let isAtHome = atHome
            .map { $0.place.metres(to: to) < LastWay.nearM && abs(s - $0.time) < LastWayAsks.againS } == true
        if needsPlace == isAtHome { needsPlace = !isAtHome }
        // (home already, or on the way there: nobody is to be reminded any more; and none of the way to where Home was)
        let isGoingHome = [p.here, p.isUnderWay ? p.destination : nil].compactMap(\.self)
            .contains { $0.metres(to: to) < LastWay.nearM }
        if let r = reminders.lastWay,
           isGoingHome || r.isOver(now: s) || r.way.to.map({ $0 != to }) == true { reminders.dropLastWay() }
        guard let from = p.here, !LastWay.isQuiet(
            here: from,
            home: to,
            destination: p.destination,
            isUnderWay: p.isUnderWay,
            speed: LastWay.speed(p.fixes, now: s)
        ) else { return set(nil) }
        ask(\.asks.here, from: from, home: home, date: date, now: s) { [weak self] in self?.look() }
        let last = asks.here.last
        set(last)
        // (without its line nothing could take the reminder back; who counts on it hears that nothing goes)
        if let none = asks.here.none, reminders.lastWay != nil {
            reminders.dropLastWay()
            if none ==
                .nothingGoes { say(String(localized: "No way home is found any more tonight. Your reminder is off.")) }
        }
        guard let last else { return }
        let booked = reminders.lastWay.flatMap { $0.comes > s ? $0.way : nil }
        reminders.heard(of: last)
        if let r = reminders.lastWay, r.comes <= s, !reminders.isDenied { told.hasCome(r) }
        switch told.news(last, now: s, booked: booked) {
        case .leaveBy(let t): say(String(localized: "Last way home: leave by \(Guidance.clock(t))"))
        case .hasLeft(let t): say(String(localized: "The last way home has already left, at \(Guidance.clock(t))"))
        case nil: break
        }
    }
    private func set(_ l: LastWay?) {
        if here != l { here = l }
    }
    /// No evening, or no Home: what was heard is of no use any more.
    private func quiet() {
        set(nil)
        atHome = nil
        if needsPlace { needsPlace = false }
        asks.here.forget()
        if home == nil || reminders.lastWay?
            .isOver(now: now().timeIntervalSince1970) == true { reminders.dropLastWay() }
    }

    // MARK: From where a journey goes

    /// While a journey's page is on show. `journey`: the one it shows by now, under its own id (a new one with new live times), and when it is there.
    func watchThere(_ journey: () -> (id: String, end: Double?)?) async {
        var id: String?
        defer { if watched == id { (watched, there) = (nil, nil) } }
        while !Task.isCancelled {
            if let j = journey() {
                (id, watched) = (j.id, j.id)
                lookThere(j.id, end: j.end)
            }
            try? await Task.sleep(for: .seconds(Self.everyS))
        }
    }
    /// The way home from there, if the journey gets there in the evening.
    func there(_ j: Journey) -> LastWay? {
        there.flatMap { $0.journey == j.id ? $0.way : nil }
    }

    func lookThere(_ journey: String, end: Double?) {
        var way: LastWay?
        if let home, let end, let from = goal(),
           let date = LastConnection.evening(of: Date(timeIntervalSince1970: end)),
           from.metres(to: home.p.at) >= LastWay.nearM
        {
            ask(\.asks.there, from: from, home: home, date: date, now: now().timeIntervalSince1970) { [weak self] in
                if let self, watched == journey { show(asks.there.last(from: from), of: journey) }
            }
            way = asks.there.last(from: from) // (not that of the journey before, to somewhere else)
        }
        show(way, of: journey)
    }
    /// The journey whose page is on show.
    @ObservationIgnored private var watched: String?
    private func show(_ way: LastWay?, of journey: String) {
        guard there?.journey != journey || there?.way != way else { return }
        there = way.map { (journey, $0) }
    }

    // MARK: Asking

    private func ask(
        _ slot: ReferenceWritableKeyPath<LastWayStore, LastWayAsks>,
        from: LatLon,
        home: SavedPlace,
        date: String,
        now s: Double,
        then: @escaping () -> Void
    ) {
        let settings = app.settings.settings, to = home.p.at
        guard let turn = self[keyPath: slot].ask(
            from: from,
            key: .init(date: date, home: to, options: settings.planOptions, lessOutside: settings.lessOutside),
            now: s
        ) else { return }
        guard online() else { self[keyPath: slot].answered(turn, .failed(isDown: true)); return }
        let planner = engine.plan, id = home.p.kanteID, most = settings.maxWalkMin * 60
        Task { [shelter, weak self] in
            let answer: LastWayAsks.Answer
            do {
                let found = try await Self.find(
                    planner,
                    { shelter() },
                    from: from,
                    to: to,
                    id: id,
                    date: date,
                    options: settings.planOptions,
                    lessOutside: settings.lessOutside
                )
                // (near enough to walk home: no last way)
                answer = found.walk.map { $0.durationS <= most } == true ? .walk : .found(found.last.map { LastWay(
                    $0,
                    from: from,
                    to: to,
                    asked: s
                ) })
            } catch { answer = .failed(isDown: (error as? KanteError)?.reason == .down) }
            if self?[keyPath: slot].answered(turn, answer) == true { then() }
        }
    }
    /// (beside the main thread: the shelter is read from the disk the first time)
    @concurrent private nonisolated static func find(
        _ plan: @escaping @Sendable (Kante_V1_PlanRequest) async throws -> Kante_V1_PlanResponse,
        _ shelter: @Sendable () -> Shelter,
        from: LatLon,
        to: LatLon,
        id: String?,
        date: String,
        options: Kante_V1_PlanOptions,
        lessOutside: Bool
    ) async throws -> LastConnection {
        try await JourneyPlanner(plan: plan, shelter: shelter()).lastConnection(
            from: from.coordinate,
            to: to.coordinate,
            toKanteID: id,
            date: date,
            options: options,
            lessOutside: lessOutside
        )
    }

    // MARK: Opening it

    /// The trip home, leaving in time for it. From its notification too: the app may have been started for that.
    func open() {
        guard let home else { return }
        search.attach(app) // (no page has done it yet where the notification has started the app)
        let s = now().timeIntervalSince1970, from = app.location.goodFix.map { LatLon($0.coordinate) }
        search.planFromHere(
            to: home.p.searchResult.appPlace,
            leaving: (here ?? reminders.lastWay?.way)?.departure(from: from, now: s)
        )
    }

    #if DEBUG
        /// A line that is not asked for (scenes).
        func stand(_ l: LastWay) {
            (here, isStandIn) = (l, true)
        }
        @ObservationIgnored private var isStandIn = false
    #endif
}

/// Puts the last way home into the environment, and looks for it while the app is on screen. (It stands around what has the app in its
/// environment, so it is given it.)
private struct LastWayRoot: ViewModifier {
    let store: LastWayStore
    let app: AppModel
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        let isOn = scene == .active, needsPlace = isOn && store.needsPlace
        content
            .environment(store)
            .task(id: isOn) { if isOn { await store.run() } }
            .task(id: needsPlace) { if needsPlace { await app.location.keepFixGood(for: "last-way-home") } }
    }
}

private extension HistoryPlace {
    var at: LatLon { LatLon(lat: lat, lon: lon) }
}

extension LastWay {
    /// The journey gets there too late for it.
    static func tooLate(_ l: LastWay) -> StepNote {
        StepNote(
            icon: .info,
            text: String(localized: "You arrive after the last way home from there (\(Guidance.clock(l.leave))).")
        )
    }
}

extension View {
    func lastWay(_ store: LastWayStore, _ app: AppModel) -> some View {
        modifier(LastWayRoot(store: store, app: app))
    }
}
