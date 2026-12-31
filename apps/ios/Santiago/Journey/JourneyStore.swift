import Accessibility
import CoreLocation
import Foundation
import Observation
import UIKit

/// The journey planner's state: the journeys the engine offers from `app.origin` to `app.to`, the one the traveller
/// has chosen, and the time they asked for. Other features read `journeys`, `selected` and `journey(id:)`, and call
/// `plan()` after changing the trip's ends (`startJourney` of apps/web/src/app/pill.ts, apps/web/src/app/journey-nav.ts, live-engine.ts).
@Observable
final class JourneyStore {
    typealias TimeQuery = JourneyTimeQuery

    enum Phase: Equatable {
        /// No trip yet: an end is missing.
        case idle
        case loading
        case loaded
        /// The engine found no route.
        case noRoute
        /// The engine is off or cannot be reached, or has no timetable for that day: the message says so.
        case failed(String)
    }
    /// It failed for want of an answer: "Try again" may help, and it is tried again once the network is back.
    private(set) var canRetry = false
    /// It failed because the engine on this device could not answer: why. Once that is open, it is planned by itself.
    private(set) var failedFor: EngineStand?
    /// The trip under way can only be planned on this device, which cannot yet: why it takes so long.
    var waitsFor: EngineStand? {
        // (where stairs are to be avoided, the ways without them have to be here too)
        let avoids = app.settings.settings.planOptions.stairs != .ok
        let stand = app.engine.stand == .ready && avoids ? app.engine.ways : app.engine.stand
        guard phase == .loading, link == nil, let stand, stand.isComing || stand == .waysHeldBack,
              let from = app.origin,
              let to = app.to,
              !(from.isPublicStation && to.isPublicStation && (via?.all ?? []).allSatisfy(\.place.isPublicStation))
        else { return nil }
        return stand
    }
    /// The engine on this device has opened, or has the ways without stairs by now.
    func engineOpened() {
        if isFailed, failedFor != nil { plan(keepSelection: false, back: nil, isAutomatic: true) }
    }
    /// A shared journey's link whose places are not known yet. Nothing else is planned meanwhile, unless the traveller chooses a trip.
    private var link: URL?
    var isReadingLink: Bool { link != nil }

    /// Something to say for a moment.
    struct Notice: Equatable, Identifiable { var id: Int; var text: String }

    /// Getting onto a friend's trains (docs/journeys.md, apps/web/src/join-trip.ts).
    struct Join {
        var friend: Journey
        /// What to go back to.
        var back: SharedJourney
        /// `back` is the link that was opened.
        var wasShared: Bool
        /// Where both are on the same vehicle, by journey.
        var meetings: [String: Meeting] = [:]
        /// "More ways to meet" is open.
        var all = false
        /// No start is known yet: the traveller picks one. Asked once by itself; put aside, the trip's card has it.
        var needsStart = false
        var askedForStart = false
    }

    // MARK: State

    /// Every journey by public transport, in order of departure.
    var journeys: [Journey] { result?.list ?? [] }
    /// On foot all the way, when that is near enough (up to about 3.5 km and 50 minutes).
    var walkOnly: Journey? { result?.walk }
    /// The one the engine and the traveller's settings put first.
    var bestID: String? { result?.best.id }
    private(set) var selectedID: String?
    /// The journey from on board the vehicle the traveller is on ("Already on board?", Live/OnboardStore.swift): offered beside
    /// the planned ones until the trip changes.
    private(set) var onboardJourney: Journey?
    private(set) var phase: Phase = .idle
    var query = TimeQuery()
    var tripPreferences: Kante_V1_Choose?
    var routePreferences: Kante_V1_Choose { tripPreferences ?? app.settings.settings.routePreferences }
    /// The settings, with the hills as this trip wants them.
    private var routeOptions: Kante_V1_PlanOptions {
        var o = app.settings.settings.planOptions
        if routePreferences.flatter { o.hills = .avoid } else if o.hills == .avoid { o.hills = .normal }
        return o
    }

    func comparison(_ row: JourneyRowModel) -> String {
        guard let j = journey(id: row.id) else { return "" }
        let c = routePreferences
        var notes: [String] = []
        let preferred = c.lessWalking || c.flatter || c.fewerChanges || c.lessOutside
        if bestID == row.id, result?.shared?.id != row.id, row.canRecommend, !j.missedConnection,
           query.windowS != nil || preferred
        {
            notes.append(preferred ? String(localized: "Recommended") : String(localized: "Fastest"))
        }
        if c.lessWalking {
            let minutes = SwissTime.minutes((Int(j.api.walkS) + 30) / 60)
            notes.append(minutes + " " + String(localized: "walking"))
        }
        if c.flatter { notes.append("↑ " + String(j.walks.reduce(0) { $0 + Int($1.climbM) }) + " m") }
        return notes.joined(separator: " · ")
    }
    /// A stop on the way, with the time to spend there; `plan()` after changing it.
    /// The first stop on the way, with those after it (JourneyStore+Vias.swift).
    var via: JourneyVia?
    /// A part of the chosen journey the traveller is looking at (its index in `Journey.parts`); the map keeps its
    /// colour and fades the rest. nil: the whole journey.
    var focusedPart: Int? { didSet { if focusedPart != nil { fitted = nil } } }
    /// A step that was tapped on a page without a map: the journey over the map opens at it.
    var stepWanted: StepFocus?
    /// What the map was last fitted to (`JourneyFit`); nil once a step had the camera.
    @ObservationIgnored var fitted: String?
    /// The ends of a trip that was just asked for, and the stop on the way: the map goes there while it is planned. nil: it is the same way again, or the app plans
    /// by itself (back in front, a better position).
    @ObservationIgnored private(set) var asked: [CLLocationCoordinate2D]?
    /// The map went to those ends, and nobody has moved it since if `MapModel.moves` is still this.
    @ObservationIgnored var aimed: Int?
    /// The trip whose list has gone to its recommended journey (`bestToShow`).
    @ObservationIgnored private var bestShown: Int?
    /// More journeys before and after these can be asked for.
    var canEarlier: Bool { result?.earlier != nil }
    var canLater: Bool { result?.later != nil }
    var loadingMore: Bool { flow.loadingMore }
    /// Which of the two pages is under way.
    var isLoadingEarlier: Bool { flow.isLoadingEarlier }

    /// The ends the journeys were planned for (the pins of the map, what a share says).
    private(set) var plannedFrom: AppPlace?
    private(set) var plannedTo: AppPlace?
    /// Whether the plan was "arrive by" (what a share records).
    private(set) var plannedArriveBy = false
    /// The via of the journeys on show; nil where the engine took none.
    private var plannedVia: JourneyVia?
    /// The trip's own ends, where a detour's are the plan's.
    private var plannedOwn: (from: AppPlace, to: AppPlace, via: JourneyVia?)?
    /// Counts the plans answered: the journeys on screen are new (what add-ons offer for them is worked out anew).
    private(set) var answers = 0
    /// When the journeys on show were answered.
    private var answeredAt: Date?
    /// The list is what was kept of a trip: old, however short they were away.
    private var isListKept = false
    /// Earlier or later journeys were added to them.
    @ObservationIgnored private var isPaged = false
    /// While loading: only the times are asked for again, by the app itself; the list stays as it is.
    private(set) var isRefreshing = false
    /// Another start or end for the plan while an add-on covers part of the trip (Journey/TripAddons.swift).
    private(set) var detour: TripDetour?

    /// The journey of the link that was opened, while its trip is the one on show.
    private(set) var shared: SharedJourney?
    /// The link's journey is not offered: its own trip's others are, behind "See available routes".
    private(set) var isSharedMissing = false
    private(set) var join: Join?
    private(set) var notice: Notice?
    /// The journeys kept on the device.
    let saved: SavedJourneyStore
    /// The journey as it was when the app was last left, while its trip cannot be planned.
    private(set) var copy: JourneyCopy?
    /// The standard fare by `Journey.ridesKey`.
    private(set) var fares = Limited<String, FareQuote>(60)

    /// The journeys as steps, with the times, platforms and walks as they are now, by journey id.
    private(set) var timelines: [String: JourneyTimeline] = [:]
    /// Trips are being asked for right now.
    private(set) var asking = false

    /// The journey the traveller looks at: the chosen one, else the first.
    var selected: Journey? {
        selectedID.flatMap(journey(id:)) ?? bestID.flatMap(journey(id:))
    }
    /// It as steps.
    var timeline: JourneyTimeline? { selected.flatMap { timelines[$0.id] } }

    /// Every journey offered, the walk included, in the order the screen lists them.
    var all: [Journey] { journeys + (walkOnly.map { [$0] } ?? []) }

    /// With the one from on board a vehicle: whatever they can have open.
    var allOpen: [Journey] { all + (onboardJourney.map { [$0] } ?? []) }

    func journey(id: String) -> Journey? {
        let id = aliases[id] ?? id
        return journeys
            .first { $0.id == id } ?? (walkOnly?.id == id ? walkOnly : nil) ??
            (onboardJourney?.id == id ? onboardJourney : nil)
    }

    /// The best journey from on board `trip`, past its call `lastSeq`, to where the trip goes, by the via; nil where there is none.
    /// - Parameter followed: the trip that is followed; nil: the one on this page
    func planOnboard(
        _ trip: Kante_V1_Trip,
        at: Date,
        lastSeq: Int,
        nextSeq: Int?,
        of followed: FollowedTrip? = nil
    ) async throws -> OnboardOffer? {
        guard let to = followed?.to ?? app.to.map({ JourneyEnd($0) }),
              let from = UInt32(exactly: lastSeq) else { return nil }
        let via = followed.map(\.via) ?? (join == nil ? via : nil)
        let r = JourneyPlanning.onboardRequest(
            trip,
            lastSeq: from,
            nextSeq: nextSeq.flatMap(UInt32.init(exactly:)),
            to: to,
            options: app.settings.settings.planOptions,
            via: via,
            now: now()
        )
        guard let res = try await JourneyPlanner(plan: engine.plan).ask(r),
              var j = JourneyPlanning.onboard(res.answer, trip: trip, tripAt: at, fromSeq: from) else { return nil }
        j.viaLeftOut = res.leftOut
        return OnboardOffer(journey: j, via: via)
    }
    struct OnboardOffer { var journey: Journey; var via: JourneyVia? }

    /// Offers the journey from on board a vehicle and chooses it; nil forgets it.
    /// - Parameter followed: the trip it goes on with: where the page has no trip any more, or another one, it comes back to this one
    func showOnboard(_ offer: OnboardOffer?, of followed: FollowedTrip? = nil) {
        if let followed = followed.map(named), offer != nil {
            if !isOnPage(followed) { clear() }
            put(followed)
        }
        onboardJourney = offer?.journey
        guard let offer else { return }
        let j = offer.journey, via = named(offer.via)
        timelines[j.id] = JourneyTimeline(
            j,
            destination: app.to?.shownName ?? "",
            via: via,
            extraMin: app.settings.settings.extraChangeMin
        )
        timelines[j.id]?.keepPrivate()
        tellAwaited(timelines[j.id].map { [$0] } ?? [])
        if j.viaLeftOut, let via { say(JourneyTrip.Message.viaLeftOut(via.place.title)) }
        walkThroughStations()
        select(j)
    }

    /// The journey by the rides it makes (an id changes when live times move).
    func journey(ridesKey key: String) -> Journey? {
        key.isEmpty ? nil : journeys.first { $0.ridesKey == key }
    }

    // MARK: Plumbing

    unowned let app: AppModel
    private var result: PlanResult?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// What the last plan was for (the ends and the time): a screen that appears again does not plan again.
    @ObservationIgnored private var planKey: PlanKey?
    /// The last plan started at a place that is only roughly the traveller's.
    @ObservationIgnored private var wasStartRough = false
    /// The position of the last plan's start, where it was not one of now.
    @ObservationIgnored private var vagueStart: CLLocation?
    /// The trip the detour is for.
    @ObservationIgnored private var detourKey: TripKey?
    /// A journey's id changes when its live times move: where a new plan has the same rides, the old id leads to it.
    private var aliases: [String: String] = [:]
    /// Counts the trips planned (a refresh of the times is not a new one): the map fits a new trip.
    private(set) var tripNumber = 0
    /// Counts the plans (and clears): an answer for an earlier one is not for the journeys now on screen.
    @ObservationIgnored private var generation = 0
    private var flow = PlanFlow()
    /// A saved journey being opened: found again, it is opened; else its trip is shown.
    @ObservationIgnored private var restoring: SharedJourney?
    /// The trip `shared` and `join` belong to.
    private var linkKey: TripKey?
    /// The traveller's own trip: not a link's, a saved journey's or a friend's, whose rides are what counts. Only then add-ons offer theirs.
    var isOwnTrip: Bool { linkKey == nil && shared == nil && join == nil }
    /// Whether the first trip since the launch is still the one asked for (`reopened` of journey-actions.ts), and which it is.
    @ObservationIgnored private var isReopening = true
    @ObservationIgnored private var reopenedKey: TripKey?
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var liveID: String?
    /// Counts the journeys followed: an answer for the round before is not for this one.
    @ObservationIgnored private var liveRound = 0
    /// The rides no certain fare was found for, in this plan.
    @ObservationIgnored private var fareless: Set<String> = []
    /// The fares being asked for: they go on where the journey's page is closed meanwhile.
    @ObservationIgnored private var fareTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var news: LiveNews?
    @ObservationIgnored private var walks: WalkWatch?
    /// The journey a reminder to leave is set for, as it is now. Not one of `timelines`: those go with the page, and a list planned again may not
    /// have it any more.
    private(set) var awaited: AwaitedJourney?
    /// Whether a notification says that a ride of it is off (set by `LiveServices`).
    @ObservationIgnored var isOffNotified: (JourneyTimeline) -> Bool = { _ in false }
    /// Of the seconds between two times of asking for it, this part is waited (tests).
    @ObservationIgnored var awaitedPace = 1.0
    /// The walks of a journey that is not the chosen one as its live times began to come (`pollAwaited`): they are routed again once it is chosen.
    @ObservationIgnored private var beside: [String: WalkWatch] = [:]
    /// Shown again where the planner has it no more (`reopen`).
    @ObservationIgnored private var hasKept = false
    /// Routes its walks again, beside the live times; and there are newer ones since it looked at them.
    @ObservationIgnored private var walkTask: Task<Void, Never>?
    @ObservationIgnored private var hasMoved = false
    /// The ways through the 3D stations that are known, those being worked out (whoever needs one meanwhile waits for the same), and the
    /// round that asks for the others.
    @ObservationIgnored private var stationWays: [StationAsk: StationWay] = [:]
    @ObservationIgnored private var comingWays: [StationAsk: Task<StationWay?, Never>] = [:]
    /// So long a walk with a moved platform waits for the station's own way (s).
    @ObservationIgnored var stationS = 4.0
    @ObservationIgnored private var stationTask: Task<Void, Never>?
    @ObservationIgnored private let stations: StationWalks
    /// Something lies over the whole app (`AppModel.hasCover`; set by `RootView`).
    @ObservationIgnored var isCovered: () -> Bool = { false }
    @ObservationIgnored private let engine: JourneyEngine
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored let connection: ConnectionWatch?
    @ObservationIgnored private let online: () -> Bool
    @ObservationIgnored private let fetch: @Sendable (URLRequest) async throws -> Data?

    init(
        app: AppModel,
        engine: JourneyEngine? = nil,
        stations: StationWalks = .shared,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = { AppClock.now },
        online: (() -> Bool)? = nil,
        fetch: @escaping @Sendable (URLRequest) async throws -> Data? = JourneyStore.fetch
    ) {
        self.app = app
        self.engine = engine ?? JourneyEngine(app.kante)
        self.stations = stations
        self.defaults = defaults
        self.now = now
        self.fetch = fetch
        saved = SavedJourneyStore(defaults: defaults)
        let watch = online == nil ? ConnectionWatch() : nil
        connection = watch
        self.online = online ?? { watch?.isOnline != false }
        watch?.cameBack = { [weak self] in Task { await self?.cameOnline() } }
    }

    var isOnline: Bool { online() }
    /// Whether photos are loaded just now: not in Low Data Mode.
    var takesPhotos: Bool { isOnline && connection?.isConstrained != true }

    /// - Parameter haptic: nil where something else is felt for it
    func say(_ text: String, _ haptic: Haptic? = .warning) {
        notice = Notice(id: (notice?.id ?? 0) + 1, text: text)
        if let haptic { Haptics.play(haptic) }
    }
    func noticeShown() {
        notice = nil
    }

    // MARK: Choosing

    func select(_ journey: Journey) {
        if selectedID != journey.id { focusedPart = nil }
        selectedID = journey.id
        leaveLink(for: journey)
        startLive()
    }
    func select(id: String) {
        if let j = journey(id: id) { select(j) }
    }

    /// Another journey than the link's is chosen: from now on it is a trip like any other.
    private func leaveLink(for journey: Journey) {
        guard join == nil, restoring == nil else { return }
        if shared?.rides != journey.ridesKey { (shared, isSharedMissing, linkKey) = (nil, false, nil) }
    }

    // MARK: Pins

    /// What was found to stand where a pin was set, also for a plan that was asked for before that was known.
    @ObservationIgnored private var pinNames: [JourneyEnd: String] = [:]
    /// The followed trip takes the names too.
    @ObservationIgnored var pinNamed: () -> Void = {}

    /// The pin has its name wherever the page has it, and nothing is planned again for that (`nameVia` of apps/web/src/app/pins.ts). (Only what a journey says of
    /// its destination stays: its reminder is known by that.)
    func name(_ pin: JourneyEnd, _ title: String) {
        pinNames[pin] = title
        let new = named(via), own = plannedOwn.map(named)
        if via != new { via = new }
        (plannedVia, plannedOwn) = (named(plannedVia), own)
        (plannedFrom, plannedTo) = (plannedFrom.map(named), plannedTo.map(named))
        nameTimelines()
        pinNamed()
    }
    func named(_ place: JourneyEnd) -> JourneyEnd {
        var p = place
        if let title = pinNames[place] { p.title = title }
        return p
    }
    func named(_ via: JourneyVia?) -> JourneyVia? {
        via?.renamed { named($0) }
    }
    func named(_ trip: FollowedTrip) -> FollowedTrip {
        var t = trip
        (t.from, t.to, t.via) = (trip.from.map { named($0) }, named(trip.to), named(trip.via))
        return t
    }
    private func named(_ place: AppPlace) -> AppPlace {
        var p = place
        if let title = pinNames[JourneyEnd(place)] { p.name = title }
        return p
    }
    private func named(_ own: (from: AppPlace, to: AppPlace, via: JourneyVia?))
        -> (from: AppPlace, to: AppPlace, via: JourneyVia?)
    {
        (named(own.from), named(own.to), named(own.via))
    }
    private func nameTimelines() {
        guard !pinNames.isEmpty else { return }
        timelines = timelines.mapValues {
            var t = $0
            t.nameVias { named($0) }
            return t
        }
    }

    // MARK: Planning

    /// The trip: its two ends as chosen, the via and the time.
    private struct TripKey: Equatable {
        /// The start as chosen; nil: where the traveller is, once that is known.
        var from: String?, isStartKnown: Bool
        var to: String?, arriveBy: Bool, at: UInt32?, windowS: UInt32?, via: JourneyVia?
        var publicFrom: Bool, publicTo: Bool

        func differsOnlyInStart(from other: TripKey) -> Bool {
            var other = other
            (other.from, other.isStartKnown) = (from, isStartKnown)
            other.publicFrom = publicFrom
            return other == self
        }
    }
    private var tripKey: TripKey {
        TripKey(
            from: app.from?.id,
            isStartKnown: app.origin != nil,
            to: app.to?.id,
            arriveBy: query.arriveBy,
            at: query.date?.kanteSeconds,
            windowS: query.windowS,
            via: via?.unnamed,
            publicFrom: app.from?.isPublicStation == true,
            publicTo: app.to?.isPublicStation == true
        )
    }
    /// What decides that the journeys are planned again.
    private struct PlanKey: Equatable { var trip: TripKey, preferences: Kante_V1_Choose }
    private var wantedKey: PlanKey { PlanKey(trip: tripKey, preferences: routePreferences) }

    /// The settings that decide which journeys are found: changed in Settings, the trip on show is planned again.
    struct PlanSettings: Equatable { var options: Kante_V1_PlanOptions, preferences: Kante_V1_Choose }
    var planSettings: PlanSettings { PlanSettings(
        options: app.settings.settings.planOptions,
        preferences: routePreferences
    ) }

    /// Plans the trip from or to somewhere else, for an add-on that covers the rest; nil: the whole trip again.
    func take(_ detour: TripDetour?) {
        take(detour, isAutomatic: false)
    }
    private func take(_ detour: TripDetour?, isAutomatic: Bool) {
        if detour != nil { forgetLink() }
        self.detour = detour
        detourKey = tripKey
        plan(keepSelection: false, back: nil, isAutomatic: isAutomatic)
    }

    /// When a journey leaves and arrives as things are now, if it is one of those planned for the detour; else nil.
    func timesOnDetour(_ journey: Journey) -> (start: Date, end: Date)? {
        guard detour?.covers(from: plannedFrom, to: plannedTo) == true,
              all.contains(where: { $0.id == journey.id }) else { return nil }
        return timelines[journey.id]
            .map { (Date(timeIntervalSince1970: $0.start), Date(timeIntervalSince1970: $0.end)) } ?? (
                journey.departure,
                journey.arrival
            )
    }

    /// The plan for a detour came to nothing: the whole trip is planned instead, unless journeys for the detour are on screen.
    private func isBackFromDetour(noRoute: Bool) -> Bool {
        guard let detour,
              noRoute || all.isEmpty || !detour.covers(from: plannedFrom, to: plannedTo) else { return false }
        take(nil, isAutomatic: isAutomatic)
        return true
    }

    /// Plans where the trip, the time or Less outside have changed since the last plan, the last one failed, or the exact start is known by now.
    func planIfNeeded() {
        if launch()?.plan == true { plan() }
    }

    private func launch(keep: Bool = false, automatic: Bool = false) -> PlanWire.Start? {
        PlanWire.launch(PlanWire.Launch(
            announcing: saysOutcome,
            automatic: automatic,
            betterStart: wasStartRough && !app.isStartRough,
            failed: isFailed,
            following: followedID != nil,
            hasEnd: app.to != nil,
            idle: phase == .idle,
            keep: keep,
            loading: phase == .loading,
            missingStart: app.origin == nil,
            sameQuery: planKey == wantedKey
        ))
    }

    /// A new position is there: a trip that was planned from one of before, or from a first guess, is planned again from the first good one.
    /// Where that gets no answer the list from close by stays, and it is said; from further off nobody could follow it.
    func positionCame() {
        startsHere()
        guard let old = vagueStart, app.location.isCurrent, let new = app.location.location else { return }
        vagueStart = nil
        guard followedID == nil, app.from == nil, app.to != nil, planKey == wantedKey, StartPosition.plansAgain(
            from: old,
            at: new
        ) else { return }
        plan(
            keepSelection: app.path
                .contains { if case .journeyDetail = $0 { true } else { false } }, // (one that is being read stays)
            back: StartPosition.staysUseful(from: old, at: new) ? kept : nil,
            isAutomatic: phase == .loading ? isAutomatic : true
        )
        asked = nil
    }

    /// A journey that was kept is found by where they stood then. Now that it is there, "Your location" is where they are: a new plan goes from there.
    private func startsHere() {
        guard phase == .loaded, app.from?.kind == .currentLocation, app.location.location != nil else { return }
        let isPlanned = planKey == wantedKey, isLinked = linkKey == tripKey
        app.from = nil
        if isPlanned { planKey = wantedKey }
        if isLinked { linkKey = tripKey }
    }

    private var isFailed: Bool { if case .failed = phase { return true } else { return false } }

    /// Plans from `app.origin` to `app.to` with the traveller's settings and `query`. The journeys of the last plan
    /// stay on screen until the new answer is in. `keepSelection`: the chosen journey stays chosen, and on screen
    /// where the new answer no longer has it (it has left, say): a plan to refresh the times, not a new trip.
    /// When the last sensible connection of the trip leaves on the evening of the Swiss day `day`, to the minute; nil: none was found.
    func lastDeparture(on day: String) async throws -> Date? {
        guard let from = app.origin, let to = app.to.map({ JourneyEnd($0) }) else { return nil }
        let last = try await JourneyPlanner(plan: engine.plan)
            .lastConnection(
                from: from.coordinate,
                fromStation: isOwnTrip && restoring == nil ? JourneyEnd(from).publicStart(to: to) : nil,
                to: to.coordinate,
                toKanteID: to.kanteID,
                date: day,
                options: routeOptions,
                preferences: routePreferences
            ).last
        return last.map { Date(kante: $0.dep - $0.dep % 60) }
    }

    func plan(keepSelection: Bool = false) {
        plan(keepSelection: keepSelection, back: nil)
    }

    /// The app made the last plan by itself (back in front, back online): what comes of it is said, but not felt.
    private(set) var isAutomatic = false
    /// How the plan came out, for the hand.
    private func felt(_ h: Haptic) -> Haptic? {
        isAutomatic ? nil : h
    }

    /// VoiceOver is told how the plan came out: the traveller asked for it, or waits for one that failed or is still under way.
    @ObservationIgnored private var saysOutcome = false
    /// (after what it is reading, the page's name most of all)
    @ObservationIgnored var announce: (String) -> Void = { text in
        var said = AttributedString(text)
        said.accessibilitySpeechAnnouncementPriority = .low
        AccessibilityNotification.Announcement(said).post()
    }
    /// Only for the list: a journey's own page is read by itself.
    private func tell(_ text: String?) {
        if let text, isOpen, app.path.last == .journeys { announce(text) }
    }
    private func tellOutcome(_ text: String?) {
        if saysOutcome { tell(text) }
        saysOutcome = false
    }
    /// "5 journeys found, the first at 12:04".
    private var foundText: String? {
        if isSharedMissing { return String(localized: "The shared connection is no longer offered.") }
        let list = journeys.isEmpty ? all : journeys
            .filter { join?.all == true || join?.meetings[$0.id]?.offered != false }
        return JourneyListModel.found(
            list.compactMap { timelines[$0.id] },
            SheetContext(now: now().timeIntervalSince1970)
        )
    }

    /// - Parameter back: what to go back to where no answer comes; nil: the failure is shown.
    private func plan(keepSelection: Bool, back: Kept?, isAutomatic: Bool = false) {
        if let link, app.to == nil {
            // (its places could not be asked for: again)
            if isFailed { Task { await open(link: link, isAgain: true, isAutomatic: isAutomatic) } }
            return
        }
        guard let action = launch(keep: keepSelection, automatic: isAutomatic) else {
            flow.cancel()
            fail(JourneyTrip.Message.unavailable, canRetry: true)
            return
        }
        self.isAutomatic = isAutomatic
        saysOutcome = action.announce
        (link, isRefreshing) = (nil, false)
        wentBack = false
        generation += 1
        asked = nil
        if !keepSelection { tripNumber += 1; onboardJourney = nil }
        // (another trip than the link's, or the friend's; from another start it is still the friend's that is joined)
        if let was = linkKey,
           was !=
           tripKey { if join != nil, tripKey.differsOnlyInStart(from: was) { linkKey = tripKey } else { forgetLink() } }
        if let j = join, j.needsStart {
            if app.to?.id != j.back.to.place.id { forgetLink() } else if app.from == nil {
                // (joining waits for the start the traveller picks, wherever they are)
                flow.cancel()
                show(nil)
                self.detour = nil
                phase = .idle
                return
            } else { linkKey = tripKey }
        }
        // (an add-on's way is for the trip it was offered for. Where the plan may come to nothing the journeys on show keep theirs until then)
        let detour = detourKey == tripKey && linkKey == nil ? detour : nil
        if back == nil { self.detour = detour }
        guard let own = app.to, let from = detour?.from ?? app.origin else {
            clear()
            return
        }
        let to = detour?.to ?? own
        let settings = app.settings.settings, start = JourneyEnd(from), end = JourneyEnd(to)
        let query = detour?.leaves(now: now()).map { TimeQuery(date: $0) } ?? query
        planKey = wantedKey
        wasStartRough = detour?.from == nil && app.isStartRough
        vagueStart = detour?.from == nil && app.from == nil && !app.location.isCurrent ? app.location.location : nil
        if vagueStart != nil { app.location.renew() }
        if app.from != nil || detour?.from != nil, start.isSame(as: end) {
            // (they got off where the trip goes: it stays as it is)
            if let back, back.isFollowed { return goBack(to: back) }
            if detour != nil { return take(nil, isAutomatic: isAutomatic) }
            flow.cancel()
            show(nil)
            fail(JourneyTrip.Message.sameEnds)
            return
        }
        join?.needsStart = false
        let keep = keepSelection ? selected : nil
        if reopenedKey == nil { reopenedKey = tripKey } else if reopenedKey != tripKey { isReopening = false }
        copy = isReopening ? JourneyCopy(data: defaults.data(forKey: JourneyCopy.key), to: to.shownName, now: now()) :
            nil
        let preferences = routePreferences
        let incoming = restoring == nil && join == nil ? shared : nil
        let linked = incoming?.from.station == start.station && incoming?.to.station == end.station
            && end.station != nil && incoming?.via == via
        let trip = JourneyTrip(
            from: start,
            to: end,
            query: query,
            via: join == nil ? via : nil,
            options: routeOptions,
            lessOutside: preferences.lessOutside,
            preferences: preferences,
            wanted: (restoring ?? shared)?.rides ?? (back?.requiresLivePlan == true ? keep?.ridesKey : nil),
            linkedStart: linked ? incoming?.from.station : nil,
            friend: join?.friend
        )
        phase = .loading
        // (the same way at another time: the map shows it already)
        let isSameWay = plannedFrom.map { JourneyEnd($0).isSame(as: start) } == true && plannedTo
            .map { JourneyEnd($0).isSame(as: end) } == true && plannedVia == trip.via
        if !keepSelection, !isAutomatic,
           !isSameWay { asked = ([start] + (trip.via?.all.map(\.place) ?? []) + [end]).map(\.coordinate) }
        let planned = Planned(from: from, to: to, own: (app.origin ?? from, own, trip.via), detour: detour)
        guard let ticket = flow.begin(retry: action.retry, allowed: trip.canFetchPlanFiles) else {
            fail(JourneyTrip.Message.unavailable, canRetry: true)
            return
        }
        task = Task { [weak self] in await self?.run(
            trip,
            planned,
            ticket: ticket,
            keep: keep,
            back: back,
            extraMin: settings.extraChangeMin
        ) }
        if let task { flow.cancelWork = { task.cancel() } }
    }

    /// The ends of a plan, and the trip they are for.
    private struct Planned { var from: AppPlace, to: AppPlace, own: (from: AppPlace, to: AppPlace, via: JourneyVia?),
                                 detour: TripDetour?
    }

    /// The journeys on show with their trip (`keepShown()`): what a plan without an answer goes back to.
    private struct Kept {
        var from: AppPlace?, to: AppPlace?, phase: Phase, query: TimeQuery, via: JourneyVia?, onboard: Journey?,
            planKey: PlanKey?, linkKey: TripKey?
        var shared: SharedJourney?, isSharedMissing: Bool, join: Join?
        var detourKey: TripKey?
        var publicTrip: Bool
        /// Nobody asked for the plan: nothing is said where it comes to nothing.
        var isQuiet = false
        /// Keep the current plan until the device can refresh it with live data.
        var requiresLivePlan = false
        /// Of a trip that is followed: gone back to as well where the answer is that there is no way.
        var isFollowed = false
    }
    private var kept: Kept? { phase == .loaded ? pageNow : nil }
    /// The page as it is, whatever is on it.
    private var pageNow: Kept {
        Kept(
            from: app.from,
            to: app.to,
            phase: phase,
            query: query,
            via: via,
            onboard: onboardJourney,
            planKey: planKey,
            linkKey: linkKey,
            shared: shared,
            isSharedMissing: isSharedMissing,
            join: join,
            detourKey: detourKey,
            publicTrip: flow.publicTrip
        )
    }
    private func goBack(to k: Kept, because: String? = nil) {
        let from = k.from.map(named), to = k.to.map(named)
        if app.from != from { app.from = from }
        if app.to != to { app.to = to }
        (query, via, onboardJourney, planKey, linkKey) = (k.query, named(k.via), k.onboard, k.planKey, k.linkKey)
        (shared, isSharedMissing, join, detourKey) = (k.shared, k.isSharedMissing, k.join, k.detourKey)
        if let result, k.phase == .loaded {
            let snapshot = PlanWire.Snapshot(
                allowed: flow.publicTrip,
                list: result.list.map(\.id),
                recorded: k.publicTrip,
                selected: selected?.id,
                walk: result.walk?.id
            )
            let restored = PlanWire.restore(snapshot)
            flow.restore(result, allowed: restored?.allowed == true)
        }
        // (what was being planned there is asked for again)
        if k.phase == .loading { plan() } else { phase = k.phase }
        wentBack = true
        if !k.isQuiet { say(because ?? JourneyTrip.Message.stays, felt(.warning)) }
    }

    /// The last plan got no answer, and what was on show before is again.
    private(set) var wentBack = false

    private func fail(_ text: String, canRetry: Bool = false, for stand: EngineStand? = nil) {
        (phase, self.canRetry, failedFor) = (.failed(text), canRetry, stand)
        if let h = felt(.failure) { Haptics.play(h) }
        tellOutcome(text)
    }

    /// Plans again and waits for the answer (pull to refresh); without one the journeys stay.
    func refresh() async {
        plan(keepSelection: true, back: kept)
        await task?.value
    }

    /// The trip journey `id` is for, to follow it (`TrackingStore.start`): what the journeys were planned for, not what the page asks for by now.
    func followed(_ id: String) -> FollowedTrip? {
        guard journey(id: id) != nil, let to = plannedOwn?.to ?? app.to else { return nil }
        let from = plannedOwn?.from ?? app.origin
        return FollowedTrip(
            from: from.map { JourneyEnd($0) },
            startsHere: from.map { $0.kind == .currentLocation } ?? true,
            to: JourneyEnd(to),
            via: plannedOwn.map { $0.via } ?? (join == nil ? via : nil)
        )
    }
    /// The time asked for on the page, where that is on this trip.
    func asked(for t: FollowedTrip) -> TimeQuery? {
        isOnPage(t) ? query : nil
    }
    /// The page is on this trip: the journeys it shows, or is asking for, go there from the same start.
    private func isOnPage(_ t: FollowedTrip) -> Bool {
        // (one from where they are starts, until that is known, where they were: `put`)
        // Restoring an end drops permission for remote searches. It still names the same place.
        func matches(_ place: AppPlace?, _ end: JourneyEnd?) -> Bool {
            guard let place, let end else { return place == nil && end == nil }
            var shown = JourneyEnd(place)
            shown.isPublicStation = end.isPublicStation
            return shown == end
        }
        return matches(app.to, t.to) && (t.startsHere && app.from == nil || matches(app.from, t.from))
    }
    /// The page's trip goes somewhere else than the followed one, or there from another place than that or where they are. By its ends: the followed
    /// journey itself may be missing from the list (it has left, a setting has changed), or still be on it while another trip is asked for.
    private var isOnAnotherTrip: Bool {
        guard let t = followedTrip else { return false }
        guard let to = app.to, JourneyEnd(to).isSame(as: t.to) else { return true }
        guard let from = app.from, from.kind != .currentLocation, let own = t.from else { return false }
        return !JourneyEnd(from).isSame(as: own)
    }
    /// Its ends and its via on the page.
    private func put(_ t: FollowedTrip) {
        if app.to.map({ JourneyEnd($0) }) != t.to { app.to = t.to.place }
        // (they start from where they are, once that is known)
        if t.startsHere,
           app.location.location != nil { if app.from != nil { app.from = nil } }
        else if app.from.map({ JourneyEnd($0) }) != t.from { app.from = t.from?.place }
        if via != t.via { via = t.via }
    }

    /// The trip that was followed is the page's own again, to be changed there (nothing is planned yet). At another trip's time it leaves now.
    func take(_ t: FollowedTrip) {
        let trip = named(t)
        if !isOnPage(trip) { query = TimeQuery() }
        put(trip)
    }

    /// Plans the followed trip on ("Replan" while following it), leaving now and with the settings as they are, whatever is
    /// on the page: it comes back to this trip.
    /// Without an answer, or where there is no way, all stays as it was (`wentBack`).
    /// - Parameters:
    ///   - trip: from where they are, by what is still ahead (`FollowedTrip.ahead`)
    ///   - isFromHere: they are on the way, at a place GPS has told
    ///   - leaving: the journey has not begun, and leaves then: the time that was asked for stays, or is this where that was "now" or the page is on another trip
    func replan(_ trip: FollowedTrip, isFromHere: Bool, leaving: Double? = nil) {
        let trip = named(trip)
        var back = pageNow
        back.isFollowed = true
        let wanted = leaving
            .map { isOnPage(trip) && !query.isNow ? query : TimeQuery(date: Date(timeIntervalSince1970: $0)) }
        put(trip)
        // (neither their position nor the trip's start is known: there is nothing to plan from)
        if app.origin == nil, detour?.from == nil { return goBack(to: back) }
        // (another way for them, not the link's journey or onto their friend's trip again)
        forgetLink()
        query = wanted ?? TimeQuery()
        // (the way down to the valley is behind them, or they never took it)
        if isFromHere, detour?.from != nil { detourKey = nil }
        plan(keepSelection: false, back: back)
    }

    /// The journey that is followed (Live/TrackingStore.swift): its live times come from there, they are not asked for here as well.
    @ObservationIgnored var followedID: String?
    /// The rides of it they have been on: where those are boarded no longer matters.
    @ObservationIgnored var followedRiding: Set<Int> = []
    /// The trip it is for (`TrackingStore.own`).
    @ObservationIgnored var followedTrip: FollowedTrip?
    /// The followed journey as it is now, with the ways its walks go.
    func followed(_ t: JourneyTimeline) {
        guard let id = followedID, let j = journey(id: id) else { return }
        timelines[j.id] = t
        timelines[j.id]?.keepPrivate()
        followedShown = j.id
        takeWalks(of: t, for: j.id)
    }
    /// The journey of the list that is as the followed trip has it: the stations' ways come from there too, or its times would go back and forth.
    @ObservationIgnored private var followedShown: String?

    /// Waits for the plan under way.
    func settled() async {
        await task?.value
    }

    private func forgetLink() {
        (shared, isSharedMissing, join, restoring, linkKey) = (nil, false, nil, nil, nil)
    }

    /// Forgets the journeys (the trip has no end), and the copy kept of the one that was on show.
    func clear() {
        if plannedTo != nil {
            isReopening = false
            defaults.removeObject(forKey: JourneyCopy.key)
        }
        link = nil
        flow.cancel()
        generation += 1
        tripNumber += 1
        onboardJourney = nil
        show(nil)
        planKey = nil
        (wasStartRough, vagueStart) = (false, nil) // (that was another trip's)
        aliases = [:]
        plannedFrom = nil
        plannedTo = nil
        plannedOwn = nil
        detour = nil
        copy = nil
        forgetLink()
        phase = .idle
    }

    /// The traveller closes the journeys: the trip is over, unless it is being followed. (Another one that was planned meanwhile is over too.)
    func close() {
        if followedID == nil || isOnAnotherTrip { end() }
    }
    /// The trip is over, with its via and its time.
    func end() {
        tripPreferences = nil
        (app.from, app.to, via, query) = (nil, nil, nil, TimeQuery())
        clear()
    }

    private func run(_ trip: JourneyTrip, _ planned: Planned, ticket: PlanFlow.Ticket,
                     keep: Journey?, back: Kept?, extraMin: Int) async
    {
        let started = generation, aboard = keep != nil && keep?.id == onboardJourney?.id
        var settled = false
        defer { if !settled { flow.finish(ticket, result: nil) } }
        do {
            try Task.checkCancellation()
            let out = try await trip.plan(engine, now: now(), localOnly: !ticket.remote)
            try Task.checkCancellation()
            guard flow.current(ticket) else { return }
            let via = trip.friend == nil ? trip.via : nil
            var lines = await Self.timelines(
                out.result?.all ?? [],
                to: named(planned.to).shownName,
                via: via,
                extraMin: extraMin
            )
            guard !Task.isCancelled, flow.current(ticket) else { return }
            let merged = out.result.flatMap {
                JourneyPlanning.reconcile(
                    $0, old: all, aliases: aliases, keep: keep, aboard: aboard,
                    followWanted: keep.map { shared?.rides == $0.ridesKey || back?.requiresLivePlan == true } ?? false,
                    requireLive: back?.requiresLivePlan == true,
                    decide: { self.flow.complete(ticket, $0) }
                )
            }
            if out.result != nil, merged == nil { return }
            if out.result == nil, !flow.finish(ticket, result: nil) { return }
            settled = true
            if let id = merged?.rows.kept, lines[id] == nil { lines[id] = timelines[id] }
            if let back, out.result == nil || merged?.rows.usable == false {
                let outcome = PlanWire.Outcome(
                    back: true,
                    following: back.isFollowed,
                    noRoute: true,
                    requireLive: back.requiresLivePlan,
                    usable: merged?.rows.usable == true
                )
                if outcome.result?.restore == true { return goBack(to: back) }
            }
            detour = planned.detour
            if out.result == nil, isBackFromDetour(noRoute: true) { return }
            (plannedFrom, plannedTo, plannedOwn) = (named(planned.from), named(planned.to), named(planned.own))
            (answers, answeredAt, isListKept, isPaged) = (answers + 1, now(), false, false)
            guard var r = out.result, let merged else {
                show(nil)
                let meta = await engine.ready()
                guard started == generation else { return }
                let asked = query.date ?? now(), day = SwissTime.date(asked)
                let outcome = PlanWire.Outcome(
                    day: day,
                    noRoute: true,
                    validFrom: meta?.validFrom,
                    validTo: meta?.validTo
                )
                if outcome.result?.outside == true, let meta { fail(JourneyListModel.notCovered(
                    asked: asked,
                    validFrom: meta.validFrom,
                    validTo: meta.validTo,
                    now: now()
                )) } else {
                    phase = .noRoute
                    if let h = felt(.warning) { Haptics.play(h) }
                    tellOutcome(JourneyTrip.Message.noWay)
                }
                if restoring != nil { forgetLink() }
                return
            }
            // the chosen journey stays, even where the engine has no such journey any more (it has left)
            r.list = merged.list
            if !flow.publicTrip {
                r.keepPrivate()
                for id in lines.keys { lines[id]?.keepPrivate() }
            }
            aliases = merged.rows.aliases
            if let q = out.query, q != query { query = q }
            planKey = wantedKey
            if linkKey != nil { linkKey = tripKey }
            plannedArriveBy = r.request.arriveBy
            join?.meetings = out.meetings
            let wasMissing = isSharedMissing
            isSharedMissing = shared != nil && r.shared == nil
            // (a ride may leave at another minute by now)
            if let found = r.shared { shared?.rides = found.ridesKey }
            (copy, isReopening, plannedVia) = (nil, false, named(via))
            show(r, timelines: lines, selected: merged.rows.selected)
            phase = .loaded
            opened(r, trip: trip, isRefresh: keep != nil, wasMissing: wasMissing)
            tellOutcome(foundText)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, flow.current(ticket) else { return }
            let isOutside = (error as? KanteError)?.isOutsideTimetable == true
            // (the vias as they are: nothing to try again)
            let refusal = error is UnsupportedPreferences ?
                String(localized: "This engine does not support flexible journeys yet.") : JourneyPlanner
                .viaRefusal(error)
            let outcome = PlanWire.Outcome(
                back: back != nil,
                outside: isOutside,
                refusal: refusal != nil,
                unavailable: (error as? KanteError)?.canRetry == false
            )
            .result
            if let back, outcome?.restore == true { return goBack(to: back, because: refusal) }
            detour = planned.detour
            if isBackFromDetour(noRoute: false) { return }
            let text = if let refusal { refusal } else { await failure(error) }
            if started == generation { fail(
                text,
                canRetry: outcome?.retry == true,
                for: (error as? KanteError)?.stand
            ) }
        }
    }

    /// What a new answer says, and where it leads: the journey of a link or a saved one is opened.
    private func opened(_ r: PlanResult, trip: JourneyTrip, isRefresh: Bool, wasMissing: Bool) {
        if r.viaLeftOut, let via = named(trip.via) {
            say(JourneyTrip.Message.viaLeftOut(via.place.title), felt(.warning))
        }
        if trip.friend != nil, join?.meetings.isEmpty == true { say(SharedJourney.Message.noMeeting, felt(.warning)) }
        let saved = restoring
        restoring = nil
        // (left before the answer came: nothing opens again)
        guard trip.wanted != nil, app.paths.everywhere.contains(.journeys) else { return }
        let changed = SharedJourney.Message.changed(r.choice?.changes ?? [])
        let input = PlanWire.Open(
            kept: hasKept,
            linked: shared != nil,
            missing: wasMissing,
            refresh: isRefresh,
            restoring: saved != nil,
            shared: r.shared?.id
        )
        guard let opening = PlanWire.open(input) else { return }
        if opening.detail, let found = r.shared {
            app.showJourneys([.journeys, .journeyDetail(found.id)])
            if opening.renew, let saved, saved.rides != found.ridesKey, let d = draft(of: found) {
                self.saved.renew(saved, d)
            }
        }
        if opening.announceChanges {
            let gone = !isRefresh && r.shared == nil && saved != nil ? SharedJourney.Message.gone : nil
            if let text = changed ?? gone { say(text, felt(.warning)) }
        }
    }

    private func show(_ r: PlanResult?, timelines: [String: JourneyTimeline] = [:], selected: String? = nil) {
        let onboard = onboardJourney.flatMap { o in self.timelines[o.id].map { (o.id, $0) } }
        result = r
        fareless = []
        self.timelines = timelines
        tellAwaited(timelines.values)
        beside = [:]
        followedShown = nil
        if let onboard, r != nil {
            self.timelines[onboard.0] = onboard.1
            self.timelines[onboard.0]?.keepPrivate()
        }
        nameTimelines()
        selectedID = selected
        // (the steps are new ones: a new round looks at them from the start)
        stopLive()
        guard r != nil else { stationTask?.cancel(); stationWays = [:]; return }
        walkThroughStations()
        startLive()
    }

    @concurrent private nonisolated static func timelines(_ js: [Journey], to: String, via: JourneyVia?,
                                                          extraMin: Int) async -> [String: JourneyTimeline]
    {
        Dictionary(
            js
                .map {
                    ($0.id, JourneyTimeline($0, destination: to, via: $0.viaLeftOut ? nil : via, extraMin: extraMin))
                },
            uniquingKeysWith: { a, _ in a }
        )
    }

    /// Why the planner gave no answer.
    func reason(_ error: any Error) -> String {
        switch (error as? KanteError)?.reason {
        case .down: isOnline ? JourneyTrip.Message.unavailable : JourneyTrip.Message.offline
        case .off: JourneyTrip.Message.unavailable
        // (left for another app meanwhile: nothing is wrong, and it goes on)
        case .private,
             .notYet: (error as? KanteError)?.stand.map { $0.text ?? EngineStand.opening.text ?? "" } ?? JourneyTrip
            .Message.privateData
        case .refused, nil: JourneyTrip.Message.wrong
        }
    }

    private func failure(_ error: Error) async -> String {
        guard (error as? KanteError)?.isOutsideTimetable == true else { return reason(error) }
        let meta = await engine.ready()
        return JourneyListModel.notCovered(
            asked: query.date ?? now(),
            validFrom: meta?.validFrom ?? "",
            validTo: meta?.validTo ?? "",
            now: now()
        )
    }

    /// The app is back in front, or the network is back: the live times are asked for at once, a plan that got no answer is made again, and so is
    /// "Leave now" where every departure on the list has left meanwhile.
    func returned() async {
        guard isOnline else { return }
        let polled = isOpen ? Task { await poll() } : nil
        await planAgain()
        await polled?.value
    }
    private func planAgain() async {
        let asked = generation
        // (one that was under way as the app was left often fails only now)
        if phase == .loading { await settled() }
        guard asked == generation else { return }
        switch replanning.effect {
        case .retry: plan(keepSelection: false, back: nil, isAutomatic: true)
        case .replace:
            if await isStartKnown(), asked == generation, replanning.effect == .replace {
                plan(keepSelection: false, back: kept, isAutomatic: true)
            }
        case .refresh: refreshIfOld()
        default: break
        }
    }
    /// The list is on top again, after one of its journeys or another page.
    func listIsBack() {
        if phase == .loaded { Task { await returned() } }
    }

    /// Only the chosen journey is kept up to date: the times of the others are those of the plan. Older than this they are asked for again
    /// when the traveller comes back to the list, quietly; until then, or without an answer, the list says from when they are.
    static let oldS = 180.0
    private var isOld: Bool { isListKept || answeredAt.map { now().timeIntervalSince($0) > Self.oldS } ?? false }
    /// "14:05", where the list is that old.
    var asOf: String? { isOld ? answeredAt.map { SwissTime.clock($0.kanteSeconds) } : nil }
    /// (pages that were added by hand are not taken away again)
    private func refreshIfOld() {
        var decision = replanning
        decision.departures = []
        guard decision.effect == .refresh, var back = kept else { return }
        back.isQuiet = true
        plan(keepSelection: true, back: back, isAutomatic: true)
        isRefreshing = true
    }
    /// (where the traveller was when it was locked is not where they leave from now: without a new position the list stays)
    private func isStartKnown() async -> Bool {
        if app.from != nil { return true }
        for _ in 0 ..< 20 where !isHereNow { try? await Task.sleep(for: .seconds(startPace)) }
        return isHereNow
    }
    /// How often a new position is looked for (tests look faster).
    @ObservationIgnored var startPace = 0.5

    /// The network is back.
    func cameOnline() async {
        await returned()
    }
    private var isHereNow: Bool { app.location.fixAge.map { $0 < 90 } ?? false }
    private var replanning: PlanWire.Replan {
        let detail = app.paths.everywhere.contains { route in
            switch route { case .journeyDetail, .tracking: return true; default: return false }
        }
        let showingNow = phase == .loaded && query.isNow && !detail && selected?.isWalkOnly != true
        let departures = journeys.compactMap { timelines[$0.id] }.map {
            $0.rides.first?.from.live(arrival: false) ?? Double($0.journey.dep)
        }
        return PlanWire.Replan(
            aboard: onboardJourney != nil,
            departures: showingNow ? departures : [],
            failed: isFailed,
            joined: join != nil,
            now: now().timeIntervalSince1970,
            old: isOld,
            paged: isPaged,
            retryable: canRetry,
            visible: phase == .loaded && app.path.last == .journeys,
            wanted: shared != nil
        )
    }

    /// The recommended journey of a new "arrive by" list, which stands below the earlier ones: the list goes to it once, not again after a refresh.
    func bestToShow() -> String? {
        guard phase == .loaded, plannedArriveBy, bestShown != tripNumber else { return nil }
        bestShown = tripNumber
        return bestID.flatMap { id in journeys.dropFirst().contains { $0.id == id } ? id : nil }
    }

    // MARK: Earlier and later

    /// None of the list can be made: later ones are asked for, after the list itself where it is old. (Who has to be there by a time is there too
    /// late with those: earlier ones first.)
    func findOthers() async {
        refreshIfOld()
        await settled()
        if plannedArriveBy { await loadMore(earlier: true) }
        await loadMore(earlier: false)
    }
    /// When they have to be there.
    var deadline: Double? {
        plannedArriveBy ? result.flatMap { $0.request.hasTime ? Double($0.request.time) : nil } : nil
    }

    /// Adds the earlier or later journeys for the same trip (`more()`).
    func loadMore(earlier: Bool) async {
        guard phase == .loaded, let old = result else { return }
        let linked = shared != nil && restoring == nil && join == nil
        guard let request = old.pageRequest(earlier: earlier, lessOutside: routePreferences.lessOutside),
              let ticket = flow.page(earlier: earlier, allowed: request.canFetchPlanFiles(linked: linked))
        else { return }
        do {
            let planner = engine.planner(linked: linked, localOnly: !ticket.remote)
            let pageTask = Task { try await planner.ask(request) }
            flow.cancelWork = { pageTask.cancel() }
            let answer = try await withTaskCancellationHandler {
                try await pageTask.value
            } onCancel: { pageTask.cancel() }
            try Task.checkCancellation()
            guard flow.current(ticket) else { return }
            let fresh = JourneyPlanning.pageRows(answer, for: old, publicSearch: planner.publicSearch)
            let prepared = await Self.timelines(
                fresh.filter { timelines[$0.id] == nil }, to: plannedTo?.shownName ?? "",
                via: plannedVia, extraMin: app.settings.settings.extraChangeMin
            )
            try Task.checkCancellation()
            // Read the selection after suspension. The traveller may have picked a different ride meanwhile.
            guard let page = JourneyPlanning.adding(
                answer?.answer, fresh: fresh, earlier: earlier, to: old, chosen: selected,
                aliases: aliases, missing: shared != nil && isSharedMissing, meta: engine.known(),
                decide: { self.flow.complete(ticket, $0) }
            ) else { throw URLError(.cannotDecodeContentData) }
            let r = page.result
            (result, isPaged) = (r, true)
            let lines = prepared.filter { id, _ in r.list.contains { $0.id == id } }
            timelines.merge(lines) { a, _ in a }
            if !flow.publicTrip {
                result?.keepPrivate()
                for id in timelines.keys { timelines[id]?.keepPrivate() }
            }
            tellAwaited(lines.keys.compactMap { timelines[$0] })
            aliases = page.rows.aliases
            selectedID = page.rows.selected
            isSharedMissing = shared != nil && r.shared == nil
            if r.viaLeftOut, !old.viaLeftOut,
               let via = plannedVia { say(JourneyTrip.Message.viaLeftOut(via.place.title)) }
            walkThroughStations()
            startLive()
            let count = page.rows.added
            tell(count > 0 ? JourneyListModel.added(count) : earlier ? nil : timetableEnd)
        } catch {
            if flow.finish(ticket, result: nil),
               !Task.isCancelled { say(JourneyTrip.Message.pageFailed(earlier: earlier)) }
        }
    }

    /// "No later journeys: the timetable ends on …", where that is why there are none.
    var timetableEnd: String? {
        guard !canLater, join == nil, let last = journeys.last, let meta = engine.known() else { return nil }
        return JourneyListModel.timetableEnd(last: last.departure, validTo: meta.validTo, now: now())
    }

    // MARK: Live times

    /// Set where the live times on show are old.
    func stale(offline: Bool) -> String? {
        timeline?.stale(now: now(), offline: offline, asking: asking)
    }

    /// Poll only while the sheet shows journeys. Stop or switch tasks when the selection changes.
    private func startLive() {
        guard let j = selected, let t = timelines[j.id] else { return stopLive() }
        if liveID == j.id, liveTask != nil { return }
        stopLive()
        liveID = j.id
        news = LiveNews(t.rides)
        walks = beside.removeValue(forKey: j.id) ?? WalkWatch(t)
        liveTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                var delay = JourneyTimeline.pollS
                if let self, self.isOnShow { delay = await self.refreshSelected() }
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }
    private func stopLive() {
        liveTask?.cancel()
        walkTask?.cancel()
        (liveTask, liveID, news, walks, asking) = (nil, nil, nil, nil, false)
        (walkTask, hasMoved) = (nil, false)
        liveRound += 1
    }
    private var isOnShow: Bool { UIApplication.shared.applicationState == .active && isOpen }
    /// The trip is what was opened last on the page on show, and nothing lies over it. (Whatever is on show, a trip that is followed goes on
    /// asking, Live/TrackingStore.swift, and one with a reminder to leave, `keepAwaited`.)
    var isOpen: Bool {
        if app.searching || isCovered() { return false }
        switch app.path.last { case .journeys?, .journeyDetail?, .tracking?: return true; default: return false }
    }

    /// A journey restored by its rides can initially have estimated walks. Try
    /// again as live files and the walking map become available.
    private func askWithMap() {
        guard let r = result, let j = selected, case .journeyDetail? = app.path.last, var back = kept else { return }
        let decision = PlanWire.Replan(
            aboard: onboardJourney != nil,
            approximate: j.parts.contains { $0.walk?.approximate == true },
            blocked: !isOnline,
            following: isFollowed(j),
            joined: join != nil,
            map: true,
            realtime: r.isRealtime,
            selected: j.id,
            shared: r.shared?.id,
            wanted: r.wanted != nil
        )
        guard decision.effect == .replaceLive else { return }
        (back.isQuiet, back.requiresLivePlan) = (true, true)
        plan(keepSelection: true, back: back, isAutomatic: true)
    }

    /// The ways that were not known are looked for again on this device, as the journey is opened and now and then: another trip may have brought them.
    private func askGuesses(_ t: JourneyTimeline) {
        let s = now().timeIntervalSince1970
        guard t.steps.contains(where: \.isGuess), app.engine.stand == .ready,
              guessesAt.map({ $0.id != t.journey.id || abs(s - $0.at) > Self.guessesS }) ?? true else { return }
        guessesAt = (t.journey.id, s)
        walks?.askGuesses(t)
        rerouteBeside(t.journey.id)
    }
    @ObservationIgnored private var guessesAt: (id: String, at: Double)?
    private static let guessesS = 300.0

    /// Asks once for the trips of the journey on show and puts them on it. The walks that they move are routed again beside it (`walked`).
    func poll() async {
        _ = await refreshSelected()
    }

    private func refreshSelected() async -> Double {
        askWithMap()
        guard !asking, let id = liveID, id != followedNow, let t = timelines[id] else { return JourneyTimeline.pollS }
        askGuesses(t)
        let time = now().timeIntervalSince1970
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard let q = t.question(now: time) else {
            return t.pollDelay(now: time, failed: false, lowPower: lowPower)
        }
        asking = true
        let round = liveRound, answer = try? await engine.cachedRefresh([q.journey])
        // (another journey is on show by now, and has its own round)
        guard round == liveRound, timelines[id] != nil else { return JourneyTimeline.pollS }
        asking = false
        let at = now()
        take(answer, to: q, for: id, at: at)
        return t.pollDelay(now: at.timeIntervalSince1970, failed: answer == nil, lowPower: lowPower)
    }
    private var followedNow: String? { followedID.map { aliases[$0] ?? $0 } }
    func isFollowed(_ j: Journey) -> Bool {
        followedNow == j.id
    }

    // MARK: A reminder to leave

    /// Keeps the live times of the journey a reminder is set for (`LiveStores`), wherever in the app the traveller is and whatever is on the page:
    /// often from half an hour before its start on, and every few minutes before that. Ends with the task it runs in, or once `isAwaited` says so.
    func keepAwaited(_ l: TripReminders.Leave, while isAwaited: () -> Bool) async {
        guard isAwaited() else { return }
        await startAwaiting(l)
        while !Task.isCancelled, isAwaited(), awaited != nil {
            let succeeded = await pollAwaited()
            guard let a = awaited, !Task.isCancelled else { return }
            let wait = a.timeline.awaitedS(
                now: now().timeIntervalSince1970, failed: !succeeded,
                lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled
            )
            try? await Task.sleep(for: .seconds(wait * awaitedPace))
        }
    }
    /// The journey of a reminder: the one on the page as it was set, or after a start of the app the one that was kept with it. (Also with the app not
    /// in front, where it is not asked for: a new plan moves it too.)
    func startAwaiting(_ l: TripReminders.Leave) async {
        func isIts(_ t: JourneyTimeline) -> Bool {
            l.isOf(t) && l.kept.map { $0.rides == t.journey.ridesKey } != false
        }
        if let a = awaited, a.trip == l.trip, a.fromPublicPlan == l.fromPublicPlan,
           isIts(a.timeline) { return }
        awaited = allOpen.lazy.compactMap { self.timelines[$0.id] }.first {
            isIts($0) && (!l.fromPublicPlan || $0.journey.fromPublicPlan)
        }.map { AwaitedJourney(
            trip: l.trip,
            $0,
            fromPublicPlan: l.fromPublicPlan
        ) }
        guard awaited == nil, let kept = l.kept else { return }
        let t = await Self.timeline(of: kept, to: l.destination)
        if !Task.isCancelled, awaited == nil, let t {
            awaited = AwaitedJourney(trip: l.trip, t, isRebuilt: true, fromPublicPlan: l.fromPublicPlan)
        }
    }
    @concurrent private nonisolated static func timeline(of kept: KeptJourney,
                                                         to destination: String) async -> JourneyTimeline?
    {
        kept.timeline(
            to: destination
        )
    }
    /// The page has new plans: the reminder goes by the one that makes its rides.
    private func tellAwaited(_ new: some Sequence<JourneyTimeline>) {
        for t in new { awaited?.take(from: t) }
    }
    /// Its pins have their names by now (`TripReminders.namePins`): new plans of the page say them too.
    func nameAwaited(_ l: TripReminders.Leave) {
        if awaited?.trip == l.trip,
           awaited?.timeline.destination != l
               .destination { awaited?.name(l.destination) }
    }
    /// The reminder has gone.
    func forgetAwaited() {
        awaited = nil
    }

    /// Asks once for the times of that journey. (While its page is looked at that does it, `take`.)
    /// Returns false only when an attempted refresh failed.
    private func pollAwaited() async -> Bool {
        guard let a = awaited else { return true }
        let t = now().timeIntervalSince1970
        if let id = liveID, isOnShow, let own = timelines[id], a.isSame(as: own),
           a.canUse(own), own.isLiveTime(now: t) { return true }
        guard let q = a.timeline.question(now: t, isEarly: true) else { return true }
        // (the list has it too)
        let others = timelines.filter {
            $0.key != followedNow && a.hasRides(of: $0.value) && a.canUse($0.value)
        }.map { (id: $0.key, q: JourneyTimeline.LiveQuestion(journey: $0.value.journey.asked(), asks: q.asks)) }
        let batch = [q.journey] + others.map(\.q.journey)
        let answer = try? await engine.cachedRefresh(batch)
        let at = now()
        guard !Task.isCancelled, awaited?.trip == a.trip, awaited?.fromPublicPlan == a.fromPublicPlan,
              awaited?.timeline.journey.held == a.timeline.journey.held,
              awaited?.hasRides(of: a.timeline) == true else { return true }
        awaited?.take(answer, to: q, at: at)
        for (n, o) in others.enumerated() where o.id != followedNow {
            guard timelines[o.id]?.journey.asked() == o.q.journey else { continue }
            take(answer, to: o.q, n + 1, for: o.id, at: at)
        }
        return answer != nil
    }

    /// Puts the answer on a journey of the page, the `n`th of the question: the news of the chosen one are said while it is looked at, and its walks routed
    /// again.
    private func take(
        _ answer: Kante_V1_RefreshResponse?,
        to q: JourneyTimeline.LiveQuestion,
        _ n: Int = 0,
        for id: String,
        at: Date
    ) {
        guard var t = timelines[id] else { return }
        if id != liveID, beside[id] == nil { beside[id] = WalkWatch(t) }
        t.take(answer, to: q, n, at: at)
        timelines[id] = t
        if id == liveID {
            let riding = journey(id: id).map(isFollowed) == true ? followedRiding : []
            // (what the reminder's notification says is not said twice)
            let isOffSaid = awaited?.isSame(as: t) == true && isOffNotified(t), said = news?.changes(
                t.rides,
                now: at,
                isOffSaid: isOffSaid,
                aboard: { riding.contains($0) }
            ) ?? []
            if isOpen, !said.isEmpty { AccessibilityNotification.Announcement(said.joined(separator: " ")).post() }
        }
        awaited?.take(from: t)
        keepSaved(id)
        if id == liveID { rerouteBeside(id) }
    }
    /// (a saved journey that ends later now is kept for as long)
    private func keepSaved(_ id: String) {
        if let t = timelines[id] { saved.extend(t.toKeep(shown(t)), now: now()) }
    }

    /// The live times never wait for a walk: those are routed one round after the other, once more where something has moved meanwhile.
    private func rerouteBeside(_ id: String) {
        hasMoved = true
        guard walkTask == nil else { return }
        let round = liveRound
        walkTask = Task { [weak self] in
            while let self, round == liveRound {
                guard hasMoved else { return walkTask = nil }
                hasMoved = false
                await reroute(id)
                if round == liveRound { keepSaved(id) }
            }
        }
    }
    /// Waits for the walks that are routed again.
    func walked() async {
        await walkTask?.value
    }

    // MARK: Through the 3D stations

    private var walkOptions: Kante_V1_PlanOptions { result?.request.options ?? app.settings.settings.planOptions }

    private func stationAsk(_ i: Int, in t: JourneyTimeline) -> StationAsk? {
        let settings = app.settings.settings
        return JourneyStations(
            t,
            startIsChosen: plannedFrom.map { $0.kind != .currentLocation } ?? false,
            destination: (plannedTo ?? app.to)?.coordinate
        ).ask(forStep: i, options: walkOptions) { settings.stationPrefs(day: $0) }
    }

    /// Gives the walks of every journey the way of the stations' models (StationWay.swift): at once where it is known, so that a new plan
    /// does not go back and forth; the rest is worked out beside the list, the chosen journey first.
    /// - Parameter again: also where a way is taken already, for its words.
    private func walkThroughStations(again: Bool = false) {
        stationTask?.cancel()
        let ids = Array(timelines.keys)
        for id in ids { takeStationWays(id, again: again) }
        let first = selected?.id,
            order = ids.filter { $0 == first } + all.map(\.id).filter { $0 != first && timelines[$0] != nil }
        stationTask = Task { [weak self] in
            for id in order {
                await self?.askStationWays(id, again: again)
                if Task.isCancelled { return }
            }
        }
    }

    /// The directions through a station are written once, in the language of then.
    func languageChanged() {
        walkThroughStations(again: true)
    }

    /// The ways of one journey's walks that are not known yet, and then on it.
    private func askStationWays(_ id: String, again: Bool) async {
        guard let t = timelines[id], !isKeptByFollowed(id) else { return }
        let asks = Set(t.steps.indices.compactMap { t.steps[$0].isStations && !again ? nil : stationAsk($0, in: t) }
            .filter { stationWays[$0] == nil })
        guard !asks.isEmpty else { return }
        _ = await ways(asks)
        if Task.isCancelled { return }
        takeStationWays(id, again: again)
    }

    /// The ways for some walks: known already, being worked out, or asked for now. (Also for the trip that is followed, which keeps its own as
    /// it goes: Live/TrackingStore.swift.)
    func ways(_ asks: Set<StationAsk>) async -> [StationAsk: StationWay] {
        var out = stationWays.filter { asks.contains($0.key) }
        // (all of them are under way before the first is waited for)
        let coming = asks.subtracting(out.keys).map { ($0, way(for: $0)) }
        for (ask, task) in coming { out[ask] = await task.value }
        return out
    }
    /// One that was not to be had is asked for again the next time.
    private func way(for ask: StationAsk) -> Task<StationWay?, Never> {
        if let coming = comingWays[ask] { return coming }
        let stations = stations, engine = engine
        let task = Task { [weak self] in
            let way = await Self.find(ask, stations, engine)
            self?.comingWays[ask] = nil
            if let way { self?.stationWays[ask] = way }
            return way
        }
        comingWays[ask] = task
        return task
    }
    @concurrent private nonisolated static func find(
        _ ask: StationAsk,
        _ stations: StationWalks,
        _ engine: JourneyEngine
    ) async -> StationWay? {
        await StationWay.find(ask, stations: stations, street: engine.walk)
    }

    /// Puts the known ways on a journey's walks as they are now: one whose platform has moved since asks for another.
    private func takeStationWays(_ id: String, again: Bool = false) {
        guard var t = timelines[id], !isKeptByFollowed(id) else { return }
        var taken: [Int] = []
        for i in t.steps.indices where t.steps[i].isFoot && (again || !t.steps[i].isStations) {
            guard let ask = stationAsk(i, in: t), let way = stationWays[ask] else { continue }
            t.takeStationWay(way, for: i, speed: Double(walkOptions.walkSpeed))
            taken.append(i)
        }
        if taken.isEmpty { return }
        settle(taken, of: id, in: &t)
    }

    private func settle(_ steps: [Int], of id: String, in t: inout JourneyTimeline) {
        t.applyLiveTimes(now: now().timeIntervalSince1970)
        timelines[id] = t
        awaited?.take(from: t)
        if id == liveID { for i in steps { walks?.took(i, in: t) } }
        takeWalks(of: t, for: id)
    }
    /// The map and the trip that is followed take the journey itself.
    private func takeWalks(of t: JourneyTimeline, for id: String) {
        func isNew(_ j: Journey) -> Bool {
            t.journey.engineWalks.keys
                .contains { j.parts.indices.contains($0) && j.parts[$0].walk != t.journey.parts[$0].walk }
        }
        func take(_ j: inout Journey) {
            for (p, _) in t.journey.engineWalks { if let w = t.journey.parts[p].walk { j.setWalk(
                w,
                part: p
            ) } }
        }
        if let k = result?.list.firstIndex(where: { $0.id == id }), isNew(result!.list[k]) { take(&result!.list[k]) }
        if let j = onboardJourney, j.id == id, isNew(j) { take(&onboardJourney!) }
    }
    private func isKeptByFollowed(_ id: String) -> Bool {
        followedID != nil && followedShown == id
    }

    /// Routes the walks again whose platforms or time have changed: inside a 3D station by its model, else by the engine. The engine stands in
    /// where the model takes too long, until it comes.
    private func reroute(_ id: String) async {
        guard let t = timelines[id], let due = walks?.due(t), !due.isEmpty else { return }
        let asks = Set(due.compactMap { stationAsk($0, in: t) }), before = liveRound
        if !asks.isEmpty {
            // (a model that is not on the phone yet may take minutes: the engine's walk stands until the station's way comes)
            let coming = Task { [weak self] in _ = await self?.ways(asks) }
            let inTime: Void? = await Within.seconds(stationS) { await coming.value }
            guard before == liveRound else { return }
            if inTime == nil {
                Task { [weak self] in
                    await coming.value
                    guard let self, before == liveRound else { return }
                    takeStationWays(id)
                }
            }
        }
        // (two platforms can share one spot: the way to the old one goes all the same, and the engine is asked where the model has no way)
        for i in due { timelines[id]?.steps[i].isStations = false }
        takeStationWays(id)
        let rest = due.filter { timelines[id]?.steps[$0].isStations != true }
        guard !rest.isEmpty, let known = timelines[id] else { return }
        let options = walkOptions, engine = engine, round = liveRound
        let asked = Dictionary(uniqueKeysWithValues: rest.compactMap { i in
            known.walkRequest(i, options: options).map { (
                i,
                $0
            ) }
        })
        let answers = await withTaskGroup(of: (Int, Kante_V1_Walk?).self) { group in
            for (i, r) in asked { group.addTask { (i, try? await engine.walk(r)) } }
            var out: [(Int, Kante_V1_Walk?)] = []
            for await x in group { out.append(x) }
            return out
        }
        guard round == liveRound, var t = timelines[id] else { return }
        // (a station's own way that came meanwhile stays, and a walk whose platform has moved again is another one)
        for (i, w) in answers where !t.steps[i].isStations {
            guard let ask = asked[i] else { continue }
            let fit = t.fit(i, asked: ask, in: known, now: t.walkRequest(i, options: options))
            guard fit != .drop else { continue }
            walks?.answered(i, w, in: &t, speed: Double(options.walkSpeed))
            // (there is another time for the change since it was asked for)
            if fit == .again { walks?.askAgain(i) }
        }
        settle([], of: id, in: &t)
    }

    /// Keeps the journey on show for when there is no signal on coming back; called as the app goes away.
    func keepCopy() {
        guard phase == .loaded, let t = timeline else { return }
        // (on foot there is nothing to keep, and the one before is not this trip's)
        if let data = JourneyCopy(t, now: now())?.data { defaults.set(data, forKey: JourneyCopy.key) }
        else { defaults.removeObject(forKey: JourneyCopy.key) }
    }

    // MARK: Links and saved journeys

    /// Opens a link to a shared journey; false where it is none.
    @discardableResult
    func open(link url: URL) async -> Bool {
        await open(link: url, isAgain: false, isAutomatic: false)
    }
    /// - Parameter isAgain: what they look at stays: the journeys, or another page by now
    @discardableResult
    private func open(link url: URL, isAgain: Bool, isAutomatic: Bool) async -> Bool {
        guard SharedJourney.isLink(url) else { return false }
        guard let trip = LinkTrip(link: url, now: now()) else { say(SharedJourney.Message.unreadable); return true }
        clear()
        // (the names of its places are not known yet, and the trip before is over)
        (app.from, app.to, via, query, tripPreferences) = (nil, nil, nil, TimeQuery(), nil)
        let started = generation
        link = url
        self.isAutomatic = isAutomatic
        if !isAgain { app.path = [.journeys] }
        phase = .loading
        do {
            let s = try await trip.journey(engine.reverse)
            try Task.checkCancellation()
            guard started == generation else { return true }
            guard let s else { noLink(); return true }
            if trip.rides != nil { open(shared: s, isAgain: isAgain, isAutomatic: isAutomatic) } else {
                self.trip(s)
                plan(keepSelection: false, back: nil, isAutomatic: isAutomatic)
                say(SharedJourney.Message.older, nil)
            }
        } catch {
            guard started == generation else { return true }
            // (another link was opened meanwhile, which may have left the journeys alone)
            if Task.isCancelled { closeLink() } else if (error as? KanteError)?.reason == .refused { noLink() } else {
                let text = await failure(error)
                if started == generation { fail(text, canRetry: (error as? KanteError)?.canRetry != false) }
            }
        }
        return true
    }
    private func closeLink() {
        (phase, link) = (.idle, nil)
        for page in AppPage.allCases where app.paths[page] == [.journeys] { app.paths[page] = [] }
    }
    private func noLink() {
        closeLink()
        say(SharedJourney.Message.unreadable)
    }

    func open(shared s: SharedJourney) {
        open(shared: s, isAgain: false, isAutomatic: false)
    }
    private func open(shared s: SharedJourney, isAgain: Bool, isAutomatic: Bool) {
        forgetLink()
        trip(s)
        shared = s
        linkKey = tripKey
        if !isAgain { app.path = [.journeys] }
        plan(keepSelection: false, back: nil, isAutomatic: isAutomatic)
    }

    /// Opens a saved journey: its exact rides, or the others of its trip where they are not offered any more.
    func open(saved e: SavedJourney) {
        open(kept: e.j)
    }
    /// - Parameter picked: the time that was picked for its trip; without one its own
    private func open(kept j: SharedJourney, at picked: TimeQuery? = nil, isBehind: Bool = false) {
        forgetLink()
        trip(j)
        if let picked { query = picked }
        restoring = j
        linkKey = tripKey
        if !isBehind { app.path = [.journeys] }
        plan()
    }

    /// Opens the very journey that Ski day speaks of, over its page: back from it leads there. One on foot is planned as any trip.
    func open(planned s: SharedJourney) {
        forgetLink()
        trip(s)
        if !s.rides.isEmpty { restoring = s }
        linkKey = tripKey
        // (journeys that were open under the page are gone from the planner now)
        app
            .path = (app.path.lastIndex(where: \.isSkiDay).map { app.path[...$0].filter { !$0.isTrip } } ?? []) +
            [.journeys]
        plan()
        // (from where they are: it goes on from there, not from where they were)
        let started = generation
        Task { await settled(); if started == generation { startsHere() } }
    }

    /// A journey as it can be found again once the app was ended: for a reminder, and for the one that is followed. From where it starts, the walk
    /// to its first stop with it (a saved one, which may be opened anywhere, is from that stop).
    /// - Parameter followed: the trip it is for: its ends, whatever is on the page. (On from a vehicle the page still says where the trip began.)
    func keepable(_ t: JourneyTimeline, of followed: FollowedTrip? = nil) -> SharedJourney {
        var s = shown(t, of: followed)
        s.description = t.description
        return s
    }
    enum Reopened { case found(Journey), gone, unanswered }
    /// The followed journey is brought back by itself (`goOn`, next): no page is opened or left for it. Who asked for it looks what is open once it is there.
    @ObservationIgnored var staysBehind = false
    /// Finds it again and opens it. `.unanswered`: the engine was not reached, or
    /// they are on another trip meanwhile.
    /// - Parameters:
    ///   - picked: the time that was picked for its trip; without one its own
    ///   - kept: it is shown as it was kept where the planner has it no more (a ride of it is cancelled, say) or does not answer
    func reopen(
        _ s: SharedJourney,
        at picked: TimeQuery? = nil,
        orShow kept: KeptJourney? = nil,
        isBehind: Bool = false
    ) async -> Reopened {
        hasKept = kept != nil
        defer { hasKept = false }
        open(kept: s, at: picked, isBehind: isBehind)
        // (another plan may have taken its place: a refresh, a changed setting)
        var waited = -1
        while phase == .loading, waited != generation { waited = generation; await settled() }
        guard app.to?.id == s.to.place.id,
              app.originID == s.from.place.id
        else { return .unanswered } // (a kept start may be where they are by now, `startsHere`)
        // (the engine's word; after a refresh, which does not look for it, the one with its rides)
        if phase == .loaded,
           let j = result?.shared ?? all.first(where: { $0.ridesKey == s.rides })
        {
            startsHere()
            return .found(j)
        }
        if let kept, phase != .idle, app.paths.everywhere.contains(.journeys),
           let j = await show(kept, of: s) { return .found(j) }
        return phase == .loaded || phase == .noRoute ? .gone : .unanswered
    }
    /// The followed journey goes on after the app was ended, as it was kept: with the ways of its walks, and without asking anybody. (Its live times
    /// come as ever, and the others of its trip once their list is opened.) One kept by an earlier version is looked for.
    func goOn(_ k: KeptTrip) async -> Reopened {
        let isBehind = staysBehind
        staysBehind = false
        guard let plan = k.plan else { return await reopen(k.journey, at: k.asked) }
        clear()
        trip(k.journey)
        if let own = k.trip { put(own) }
        // (the time they picked, not when this one leaves: it is one of the list for that)
        if let asked = k.asked { query = asked }
        // (nothing is planned as its page opens)
        (planKey, phase) = (wantedKey, .loading)
        if !isBehind { app.path = [.journeys] }
        let started = generation
        if let j = await show(plan, of: k.journey, isBehind: isBehind) { return .found(j) }
        // (they are on another trip meanwhile)
        guard started == generation else { return .unanswered }
        return await reopen(k.journey, at: k.asked, isBehind: isBehind)
    }
    /// Puts a kept journey in its place in the list, or alone where there is no list, and opens it.
    private func show(_ kept: KeptJourney, of s: SharedJourney, isBehind: Bool = false) async -> Journey? {
        let started = generation, to = app.to?.shownName ?? JourneyEnd.shown(s.to.title)
        func known() -> AwaitedJourney? {
            awaited
                .flatMap { $0.timeline.destination == to && $0.timeline.journey.ridesKey == kept.rides ? $0 : nil }
        }
        var t = kept.isWithLive ? nil : known()?.timeline
        if t == nil {
            t = await Self.timeline(of: kept, to: to)
            // (a reminder of the same journey may have heard something since)
            if kept.isWithLive, let own = t, let reminder = known() {
                var a = AwaitedJourney(trip: reminder.trip, reminder.timeline)
                a.take(from: own)
                t = a.timeline
            }
        }
        guard started == generation, var t, let own = app.to, let from = app.origin else { return nil }
        t.keepPrivate()
        let j = t.journey
        if var r = result, phase == .loaded {
            guard let merged = JourneyPlanning.reconcile(r, old: all, aliases: aliases, keep: j) else { return nil }
            r.list = merged.list
            aliases = merged.rows.aliases
            show(r, timelines: timelines.merging([j.id: t]) { $1 }, selected: merged.rows.selected)
        } else {
            (plannedFrom, plannedTo, plannedOwn, plannedVia, plannedArriveBy) = (
                from,
                own,
                (from, own, via),
                via,
                query.arriveBy
            )
            // (the list says from when it is, and is asked for as soon as they come to it, however short they were away)
            (answers, answeredAt, isListKept, isPaged) = (answers + 1, kept.at, true, false)
            copy = nil
            let request = Kante_V1_PlanRequest.with {
                ($0.options, $0.arriveBy) = (walkOptions, query.arriveBy)
                if query.arriveBy, let by = query.date { $0.time = by.kanteSeconds }
            }
            let restored = PlanResult(list: [j], best: j, request: request)
            flow.restore(restored, allowed: false)
            show(restored, timelines: [j.id: t], selected: j.id)
            phase = .loaded
        }
        if !isBehind { app.showJourneys([.journeys, .journeyDetail(j.id)]) }
        startsHere()
        return j
    }

    private func trip(_ s: SharedJourney) {
        (app.from, app.to, via, query) = (s.from.place, s.to.place, s.via, s.query)
        // (those were the trip's before)
        tripPreferences = nil
    }

    /// The journey on show, to be found again: with the trip's own ends, also while an add-on covers a part of it (`trip()` of apps/web/src/app/state.ts).
    /// - Parameter followed: the trip it is for. The page may be on another one, whose time is none of its.
    private func shown(_ t: JourneyTimeline, of followed: FollowedTrip? = nil) -> SharedJourney {
        if let followed, journey(id: t.journey.id) == nil {
            return t.shown(
                from: followed.from ?? JourneyEnd(title: JourneyEnd.mapCentre, at: app.here),
                to: followed.to,
                arriveBy: false
            )
        }
        var s = t.shown(
            from: plannedOwn.map { JourneyEnd($0.from) } ?? JourneyEnd(title: JourneyEnd.mapCentre, at: app.here),
            to: plannedOwn.map { JourneyEnd($0.to) } ?? JourneyEnd(title: t.destination, at: app.here),
            arriveBy: plannedArriveBy
        )
        // (it leaves the trip's own start before the valley)
        if let d = detour, d.from != nil,
           !plannedArriveBy
        { s.at = d.wayS.map { s.at - Int($0) } ?? query.date.map { min(
            s.at,
            Int($0.timeIntervalSince1970)
        ) } ?? s.at }
        if let followed { (s.from, s.to) = (t.boarded ?? followed.from ?? s.from, followed.to) }
        return s
    }

    /// The journey on show as it is saved; nil on foot, and once it is long over.
    var draft: SavedJourneyDraft? { selected.flatMap { draft(of: $0) } }
    private func draft(of j: Journey) -> SavedJourneyDraft? {
        guard phase == .loaded, let t = timelines[j.id], !t.rides.isEmpty else { return nil }
        let d = t.toKeep(shown(t))
        return SavedJourneyLog.isOver(arr: d.arr, now: now()) ? nil : d
    }
    var isSaved: Bool { selected.flatMap(isSaved) ?? false }
    /// Whether a journey is saved; nil where it cannot be.
    func isSaved(_ j: Journey) -> Bool? {
        draft(of: j).map { saved.find($0, now: now()) != nil }
    }
    /// Saves the journey on show, or removes it.
    func toggleSaved() {
        if let j = selected { toggleSaved(j) }
    }
    func toggleSaved(_ j: Journey) {
        guard let d = draft(of: j) else { return }
        // (it says nothing when it removes one)
        if let text = saved.toggle(d, now: now()) { say(
            text,
            text == SavedJourneyLog.Message.saved ? .success : .warning
        ) } else { Haptics.play(.toggle(false)) }
    }

    // MARK: Joining a friend's trip

    /// A friend's journey can be joined while it is under way or to come, and does not go by a via.
    var canJoin: Bool {
        guard phase == .loaded, join == nil, via == nil, let t = timeline, !t.rides.isEmpty else { return false }
        return now().timeIntervalSince1970 < t.end
    }

    /// Plans again from where the traveller is (or a start they pick) onto the rides of the journey on show.
    func joinTrip() {
        guard canJoin, let t = timeline else { return }
        let back = shared ?? shown(t), wasShared = shared != nil
        let here = app.location.location
            .map { GuidanceMath.distance($0.coordinate, back.from.coordinate) > 500 } ?? false
        forgetLink()
        join = Join(friend: t.journey, back: back, wasShared: wasShared, needsStart: !here)
        (app.from, app.to, query) = (nil, back.to.place, JourneyTrip.joinQuery(t.journey))
        app.path = [.journeys]
        if here { linkKey = tripKey }
        plan()
    }

    /// Back to the journey that was to be joined.
    func leaveJoin() {
        guard let j = join else { return }
        if j.wasShared { return open(shared: j.back) }
        forgetLink()
        trip(j.back)
        if j.back.from.isSenders { app.from = nil }
        restoring = j.back
        linkKey = tripKey
        app.path = [.journeys]
        plan()
    }
    func showAllMeetings() {
        join?.all = true
    }

    /// Whether the search for a start opens by itself now.
    func asksForStart() -> Bool {
        guard let j = join, j.needsStart, !j.askedForStart else { return false }
        join?.askedForStart = true
        return true
    }

    /// The traveller has picked where they start, "Your location" (`app.from` is nil) as well: `plan()` no longer waits for it.
    func startPicked() {
        guard join?.needsStart == true else { return }
        join?.needsStart = false
        linkKey = tripKey
    }

    #if DEBUG
        /// Shows a state as if the engine had left it at that (scenes).
        func pretend(_ p: Phase) {
            clear()
            task?.cancel()
            canRetry = true
            phase = p
        }

        /// Shows an answer as if the engine had given it `ago` seconds before (scenes).
        func pretend(_ answer: Kante_V1_PlanResponse, ago: Double) async {
            var answer = answer
            answer.choice.offers = answer.journeys.map { j in .with { $0.id = j.id } }
            answer.choice.best = answer.journeys.first { !$0.legs.contains(where: \.ride.cancelled) }?.id ?? ""
            guard let from = app.origin, let to = app.to,
                  let r = JourneyPlanning.chosen(answer, request: .init()) else { return }
            clear()
            let lines = await Self.timelines(r.list, to: to.shownName, via: nil, extraMin: 0)
            (plannedFrom, plannedTo, plannedOwn) = (from, to, (from, to, nil))
            // (as if pages had been added: a list this old is not asked for again as it opens)
            (answeredAt, isListKept, isPaged, planKey) = (now().addingTimeInterval(-ago), false, true, wantedKey)
            flow.restore(r, allowed: false)
            show(r, timelines: lines, selected: r.best.id)
            phase = .loaded
        }
        /// "More" as long as it loads (scenes).
        func pretendMore() {
            guard var shown = result else { return }
            shown.later = "scene"
            flow.restore(shown, allowed: false)
            _ = flow.page(earlier: false, allowed: false)
        }
    #endif

    // MARK: Sharing and the fare

    /// The text of a journey and its link (none where a link cannot say it): from the stop it boards at where it starts where the traveller is.
    func share(_ journey: Journey) -> ShareItems? {
        timelines[journey.id].map { share($0) }
    }
    /// - Parameter followed: the trip it is for, where it is the one under way
    func share(_ t: JourneyTimeline, of followed: FollowedTrip? = nil) -> ShareItems {
        share(t.forAll(shown(t, of: followed)))
    }
    /// The same for the journey of the link that was opened, when it is not offered any more.
    func shareShared() -> ShareItems? {
        shared.map { share($0.namedForAll()) }
    }
    private func share(_ s: SharedJourney) -> ShareItems {
        ShareItems(text: s.shareText(now: now()), link: s.link)
    }

    /// IDs and ride keys can be reused by a private plan. Only the current public answer grants access.
    struct PublicAccess: Encodable {
        var publicPlan: Bool, current: Bool, held: Bool
        var allowsFormation: Bool { Rules.ask(.privacy, ["access": self]) == true }
    }

    func publicAccess(_ j: Journey) -> PublicAccess {
        let current = flow.publicTrip && journeys
            .contains { $0.id == j.id && $0.fromPublicPlan && $0.ridesKey == j.ridesKey }
        return PublicAccess(publicPlan: j.fromPublicPlan, current: current,
                            held: isListKept || j.api.legs.contains(where: \.ride.onboard))
    }

    private func automaticFare(_ j: Journey) -> Bool {
        Rules.ask(.fares, ["automatic": publicAccess(j)]) == true
    }

    /// Asks for the standard fare of a journey, once a plan: `fares` has it where it is certain. Where the network failed it is asked for again the next
    /// time, once it is back at the latest (the page's task).
    func loadFare(_ journey: Journey) async {
        let key = journey.ridesKey
        guard !key.isEmpty, automaticFare(journey) else { return }
        // (one that was asked for before the network went may still fail)
        if let before = fareTasks[key] {
            await before.value
            if Task.isCancelled || !automaticFare(journey) { return }
        }
        guard fares[key] == nil else { return }
        if fareTasks[key] == nil, fareless.insert(key).inserted {
            fareTasks[key] = Task { [weak self, fetch] in
                do {
                    // Recheck the live plan for both network requests, including after a retry.
                    let request: @Sendable (URLRequest) async throws -> Data? = { [weak self] call in
                        guard await self?.automaticFare(journey) == true else { return nil }
                        return try await fetch(call)
                    }
                    if let fare = try await FareQuote.ask(journey, fetch: request) {
                        self?.fares[key] = fare
                        self?.fareless
                            .remove(key) // (`fares` has room for so many: one that had to go is asked for again)
                    }
                } catch { self?.fareless.remove(key) }
                self?.fareTasks[key] = nil
            }
        }
        await fareTasks[key]?.value
    }

    nonisolated static let fetch: @Sendable (URLRequest) async throws -> Data? = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        return (response as? HTTPURLResponse).map { (200 ..< 300).contains($0.statusCode) } == true ? data : nil
    }
}

extension JourneyEngine {
    init(_ kante: KanteClient) {
        self.init(
            known: { kante.knownMeta },
            ready: { await kante.ready() },
            plan: { try await kante.plan($0) },
            planLink: { try await kante.plan($0, linked: true) },
            localPlan: { try await kante.plan($0, localOnly: true) },
            walk: { try await kante.planWalk($0) },
            cachedTrip: { try await kante.cachedTrip($0) },
            reverse: { try await kante.reverse($0) },
            newsOfTrip: { try await kante.cachedTrip($0, liveOnly: true) },
            cachedRefresh: { try await kante.refresh($0) }
        )
    }
}
