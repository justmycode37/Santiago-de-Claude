import Accessibility
import CoreLocation
import Observation
import UIKit

/// Following a journey (docs/live.md): from "Start" until they stop, arrive, or it is long over. It brings `TripFollower` the fixes, the
/// clock and the engine's answers, and hands on what comes of it: the words for the screens, the followed journey for the sheet and the
/// map, the reminders, the Live Activity.
@Observable
final class TrackingStore {
    // MARK: What the screens read

    private(set) var journeyID: String?
    /// The journey as it is now: live times, rerouted walks.
    private(set) var trip: JourneyTimeline?
    /// What to do now.
    private(set) var guidance: Guidance?
    @ObservationIgnored private let hills = HillWatch()
    /// The journey no longer works: another way is offered. (`guidance` changes with every metre: buttons that read it would be built again as often.)
    private(set) var wantsReplan = false
    /// Where on the journey they are, by GPS or else by the clock; whether it is GPS.
    private(set) var place: StepPlace?
    private(set) var isByPosition = false
    /// How far along the whole trip, 0…1.
    private(set) var share = 0.0
    private(set) var isArrived = false
    /// The live times shown are old: without a network, in a tunnel, or because nothing has come for a while.
    private(set) var stale: StaleTimes?
    /// The step they are on. (`place` moves with every fix: a list of steps that read it would be built again every second.)
    private(set) var currentStep: Int?
    /// For the map: how far they are, and the walks that go another way than planned, by the journey's parts.
    private(set) var mapProgress: JourneyMapParts.Progress?
    private(set) var mapWays: [Int: JourneyMapParts.Moved] = [:]
    /// Those of them that start where the traveller was.
    private(set) var mapFromTraveller: Set<Int> = []
    /// "Looks like you're on the 12 to Bern".
    private(set) var offer: RideOfferText?
    /// "Have you been to …?", before a new way leaves a via out.
    private(set) var question: ViaQuestion?
    private(set) var isReplanning = false
    /// The journey that was followed when the app was ended: go on with it?
    private(set) var leftOff: KeptTrip?
    /// They wanted to, but it is not offered any more: its alarms are all that is left of it.
    private(set) var isGone = false

    struct StaleTimes: Equatable { var text: String, isOffline: Bool }
    struct ViaQuestion: Identifiable { var id: Int; var via: String; fileprivate var answer: (Bool) -> Void }

    var isTracking: Bool { journeyID != nil }
    /// On a ride of the journey that is followed.
    var isAboard: Bool { follower.flatMap { f in
        f.activeTrack(now: now).map { f.trip.steps[$0.i].kind == .ride && f.isBoarded(
            $0,
            now: now
        ) }
    } == true }
    /// Something is asked over the map (`TripQuestions`).
    var isAsking: Bool { leftOff != nil || question != nil || offer != nil }
    /// GPS is not available (denied or restricted): the trip is followed by its timetable.
    var gpsOff: Bool { !app.location.isAuthorized }
    /// The app may know only roughly where they are: a fix says nothing of the way.
    var gpsRough: Bool { app.location.isAuthorized && !app.location.isPrecise }
    let camera: FollowCamera

    // MARK: Internals

    @ObservationIgnored let app: AppModel
    @ObservationIgnored private let live: LiveVehiclesStore
    @ObservationIgnored private let reminders: ReminderCenter
    /// The engine's clock (shared with the vehicles): the times of the trip are the engine's.
    @ObservationIgnored private let clock: EngineClock
    @ObservationIgnored private let engine: JourneyEngine
    @ObservationIgnored private(set) var follower: TripFollower?
    @ObservationIgnored private let activity = TripActivity()
    @ObservationIgnored private var watch: WalkWatch?
    /// The journey as it was planned: what the map draws where nothing has moved.
    @ObservationIgnored private var planned: JourneyTimeline?
    /// The trip as it was started: a new way is planned from this, whatever is on the timetable page meanwhile.
    @ObservationIgnored private(set) var own: FollowedTrip?
    /// The one of the journey left off, for when that starts again: the page has it from a place, not from where they are.
    @ObservationIgnored private var resumed: (id: String, trip: FollowedTrip?, known: String?)?
    /// One that goes on by itself: whether they are on it at all say the first good fixes (`checks`), for at a start nobody knows yet where they are.
    @ObservationIgnored private var unchecked: (id: String, kept: KeptTrip)?
    @ObservationIgnored private var checks: KeptTrip.Check?
    /// The journeys followed since "Start": a screen of the first still shows the one planned on from it.
    @ObservationIgnored private var ids: Set<String> = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let tasks = OneByOne()
    @ObservationIgnored private var nextPoll: ContinuousClock.Instant?
    /// When the live times were asked for that have come, or have not, by now.
    @ObservationIgnored private var askedAt = -Double.infinity
    /// Counts the sessions: an answer for an earlier one is not for this one.
    @ObservationIgnored private var session = 0
    /// Counts the journeys followed, also those planned on from another: an answer for the one before is not for this one.
    @ObservationIgnored private var round = 0
    @ObservationIgnored private let defaults: UserDefaults
    /// The followed trip as it changes and the rides they were seen on, for the widget "Next trip" (`OutsideJourneys`); nil: none is any more.
    @ObservationIgnored var tellOutside: (JourneyTimeline?, Set<Int>) -> Void = { _, _ in }
    /// The followed journey as it is kept on the device; from its start on, for the sheet may be on another trip later.
    @ObservationIgnored private var kept: KeptTrip?
    /// What of the journey was last kept: it is kept again as soon as something of that is another.
    @ObservationIgnored private var keptState: KeptState?
    /// The journey left off is being looked for. Ending it, or starting another one, ends that too.
    @ObservationIgnored private var isResuming = false
    /// It should be over, and is asked for once more before it is forgotten.
    @ObservationIgnored private var isHearing = false
    /// "Find another way" on a notification, with the app ended: as soon as the journey is followed again …
    @ObservationIgnored private var wantsAnotherWay = false
    /// … and they are found, or at this time.
    @ObservationIgnored private var anotherWayBy: Double?
    @ObservationIgnored private let online: () -> Bool
    @ObservationIgnored var network = NetworkWatch()
    @ObservationIgnored private let reopen: (KeptTrip) async -> JourneyStore.Reopened
    @ObservationIgnored private let motion: MotionAccess
    @ObservationIgnored private let stationWays: (Set<StationAsk>) async -> [StationAsk: StationWay]
    /// So long a walk with a moved platform waits for the station's own way (s); then it has the engine's until that comes.
    @ObservationIgnored var stationS = 4.0
    /// Those that wait for a station's way after that.
    @ObservationIgnored private var lateWays: [Task<Void, Never>] = []
    /// Live times have come that the walks have not been looked at for.
    @ObservationIgnored private var hasMoved = false
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var arrivedAt: Double?
    @ObservationIgnored private var drawnVersion: Int?
    @ObservationIgnored private var tripAt = 0.0
    @ObservationIgnored private var toldAt = -Double.infinity
    @ObservationIgnored private var feel = TripFeel()
    /// The trips near them that were asked for lately, by key.
    @ObservationIgnored private var near: [String: (trip: Kante_V1_Trip, at: Double)] = [:]
    /// The offer that was planned last, by its number, and its vehicle; the one they are in instead of the planned one; the trip that an offer they have taken goes
    /// on with.
    @ObservationIgnored private var proposed: (id: Int, key: String, words: RideOfferText)?
    @ObservationIgnored private var swapped: String?
    @ObservationIgnored private var taking: FollowedTrip?
    /// The app is out of sight.
    @ObservationIgnored private(set) var isHidden = false
    @ObservationIgnored private(set) var keepsScreenOn = false { didSet { if keepsScreenOn != oldValue { StayAwake.set(
        keepsScreenOn,
        for: self
    ) } } }

    /// - Parameters:
    ///   - reopen: brings a kept journey back
    ///   - stationWays: the ways through the 3D stations
    ///   - online: whether the phone has a network
    ///   - motion: whether the phone's sensors may be read, for the level they are on in a station
    init(
        app: AppModel,
        live: LiveVehiclesStore,
        reminders: ReminderCenter,
        clock: EngineClock = EngineClock(),
        engine: JourneyEngine? = nil,
        defaults: UserDefaults = .standard,
        reopen: ((KeptTrip) async -> JourneyStore.Reopened)? = nil,
        stationWays: ((Set<StationAsk>) async -> [StationAsk: StationWay])? = nil,
        online: (() -> Bool)? = nil,
        motion: MotionAccess = .phone
    ) {
        (self.app, self.live, self.reminders, self.clock, self.defaults, self.motion) = (
            app,
            live,
            reminders,
            clock,
            defaults,
            motion
        )
        self.engine = engine ?? JourneyEngine(app.kante)
        self.reopen = reopen ?? { await app.journeys.goOn($0) }
        self.stationWays = stationWays ?? { await app.journeys.ways($0) }
        self.online = online ?? { app.journeys.isOnline }
        camera = FollowCamera(app: app)
        reminders.heard = { [weak self] in self?.heard() }
        reminders.allowed = { [weak self] in self?.bookAnew() }
        reminders.getsOff = { [weak self] in if self?.settings.alightBuzz == true { Haptics.play(.getOff) } }
        app.journeys.pinNamed = { [weak self] in self?.namePins() }
        // (in the vehicle they are in they are where that is drawn)
        camera.here = { [weak self] in
            guard let self, let f = follower else { return nil }
            let here = f.here(now: now)
            guard let place = live.own.place() else { return here }
            var own = here ?? .init(position: place)
            (own.position, own.onRide, own.isOld) = (place, true, false)
            return own
        }
        live.own.walkedOff = { [weak self] in
            guard let self else { return }
            update()
        }
        camera.vehicle = { [weak self] in self?.live.carried() }
        camera.place = { [weak self] in self.flatMap { s in s.follower?.hereByClock(now: s.now) } }
        camera
            .course = { [weak self] in self.flatMap { s in
                s.follower?.course.fresh(now: AppClock.now.timeIntervalSince1970 * 1000)
            } }
    }

    /// The trip's clock.
    var now: Double { clock.now() }
    /// The rides a position has shown them on, and the first step whose boarding is still ahead.
    private(set) var riding: Set<Int> = []
    private(set) var firstUnboarded = 0
    private var settings: Settings { app.settings.settings }
    /// How they walk and change, by the settings as they are now.
    private var walking: TripFollower.Options { .init(
        walkKmh: settings.walkKmh,
        plan: settings.planOptions,
        extraMin: settings.extraChangeMin
    ) }

    // MARK: Start and stop

    /// Whether a screen for journey `id` shows what is followed now. (The journey can have another id on the list by now: its live times gave it one.)
    func follows(_ id: String) -> Bool {
        ids
            .contains(id) || (isTracking && app.journeys.journey(id: id).map(app.journeys.isFollowed) == true)
    }
    /// "Start" on journey `j` of the list: the trip's page as it is where it is followed already, else it is followed from now on. Where that ends another trip they
    /// are asked first, on the journey's own page (`EndFollowing`).
    func open(_ j: Journey) {
        if let journeyID, app.journeys.isFollowed(j) { return app.showGuide(journeyID) }
        guard isTracking, !isArrived else { return openInstead(j) }
        if !app.paths.everywhere.contains(.journeyDetail(j.id)) { app.open(.journeyDetail(j.id)) }
        wantsStart = j.id
    }
    /// The one under way, as it is named there: "Zürich HB · 07:58 – 08:57".
    var underWay: String? {
        guard let trip, let own else { return nil }
        return "\(JourneyEnd.shown(own.to.title)) · \(SwissTime.clock(UInt32(max(0, trip.start)))) – \(SwissTime.clock(UInt32(max(0, trip.end))))"
    }
    /// The journey that waits for the answer.
    var wantsStart: String?
    /// Whatever is followed: it ends as the page of this one opens.
    func openInstead(_ j: Journey) {
        wantsStart = nil
        Haptics.play(.start)
        app.open(.tracking(j.id))
    }

    /// Starts following a journey (the one followed already goes on as it was).
    func start(journeyID id: String) {
        guard !follows(id), let j = app.journeys.journey(id: id), let t = app.journeys.timelines[j.id] else { return }
        stop()
        session += 1
        anotherWayBy = wantsAnotherWay && leftOff == nil && !isResuming ? now + Self
            .findS : nil // (not for another one than that)
        (leftOff, isGone, isResuming, isHearing, wantsAnotherWay, feel) = (nil, false, false, false, false, TripFeel())
        if !reminders.isDenied { feel.remember(t, alarms: reminders.rules, now: now) }
        reminders.run(reminders.rules.dropSnoozed(of: t))
        own = (resumed?.id == id ? resumed?.trip : nil) ?? app.journeys.followed(id)
        let known = resumed?.id == id ? resumed?.known : nil
        resumed = nil
        begin(TripFollower(t, options: walking, destination: own?.to.coordinate,
                           startsElsewhere: own?.startsHere == false, kept: known), id: j.id)
        (checks, unchecked) = (unchecked?.id == id ? (unchecked?.kept).map { .init($0) } : nil, nil)
        ids.insert(id)
        app.location.onFix = { [weak self] l in self?.fix(l) }
        app.location.start()
        asksSince = wantsNotices ? round : nil
        tick(app.location.recentFixes.compactMap(LiveFix.init)) // (where they are is known already)
        camera.start()
        Task { [weak self, reminders, wantsNotices, motion, round] in
            if wantsNotices { await reminders.allow() }
            if let self, asksSince == round { asksSince = nil; update() }
            // (now, and never on their way through the station)
            if t.changesLevel { await motion.ask() }
            await reminders.removeStrays()
        }
    }
    /// Whether notifications may be shown is being asked, for this round: iOS keeps none that is booked before the answer.
    @ObservationIgnored private var asksSince: Int?
    /// What is said on the way is wanted, in one way or the other.
    var wantsNotices: Bool { settings.tripNotice || settings.alightBuzz }

    /// Looks again every second, less often where nobody sees it and nothing happens yet.
    private func goRound() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(self?.pauseS ?? 1))
            }
        }
    }
    private var pauseS: Double {
        guard let f = follower, anotherWayBy == nil else { return 1 }
        return f.pauseS(isHidden: isHidden, alarms: reminders.rules.alarms, now: now)
    }

    /// Follows `f`, a journey just started or planned on from where they are.
    private func begin(_ f: TripFollower, id: String) {
        forgetFocus()
        (follower, planned, watch, checks) = (f, f.trip, WalkWatch(f.trip), nil)
        ids.insert(id)
        journeyID = id
        (app.journeys.followedID, app.journeys.followedTrip) = (id, own)
        (drawnVersion, nextPoll, tripAt, toldAt, askedAt) = (nil, nil, 0, -.infinity, -.infinity)
        round += 1
        leaveStation()
        for name in ["indoor", "trips", "walk", "walks", "stations", "look", "offer"] { tasks.cancel(name) }
        dropLateWays()
        (proposed, swapped) = (nil, nil)
        trip = f.trip
        kept = KeptTrip(
            journey: app.journeys.keepable(f.trip, of: own),
            end: f.trip.end,
            trip: own,
            asked: own.flatMap { app.journeys.asked(for: $0) } ?? kept?.asked
        )
        keep(f)
        // (the planner may not have had the ways through the stations yet: its walks are this trip's own from here on)
        let walks = f.trip.steps.indices.filter { f.trip.steps[$0].isFoot && !f.trip.steps[$0].isStations }
        run("stations") { [weak self] isMine in await self?.goThroughStations(walks, isMine) }
        goRound()
    }

    // MARK: After the app was ended

    /// What makes the followed journey another one to go on with.
    private struct KeptState: Equatable {
        var version: Int, minutes: [Int], troubles: [RideTrouble?], heard: Int

        init(_ f: TripFollower) {
            let rides = f.trip.rides
            version = f.version
            minutes = rides
                .flatMap { [$0.from.live(arrival: false), $0.to.live(arrival: true)].map { Int(($0 ?? 0) / 60) } }
            troubles = rides.map { $0.trouble() }
            heard = rides.reduce(0) { $0 + $1.live.count { $0.trip != nil } }
        }
    }
    /// Keeps the journey as it goes now, with its walks and live times: iOS may end the app at any time.
    private func keep(_ f: TripFollower) {
        guard kept != nil else { return }
        keptState = KeptState(f)
        kept?.end = f.trip.end
        kept?.known = f.kept
        KeptTrip.keep(defaults) { [kept = kept!, trip = f.trip] in
            var k = kept
            k.plan = KeptJourney(trip, withLive: true)
            return k
        }
    }

    /// How they got off the ride before this step, if they have just done so and the vehicle's tracker knows of it.
    func gotOff(before step: Int) -> OwnTracker.GotOff? {
        follower?.view?.passed == step - 1 ? live.own.gotOff : nil
    }

    /// So long is a position waited for before another way is looked for.
    private static let findS = 10.0
    /// Since when the app is in front, and how long a position may take to come from then on (s): while the phone was locked none was asked for, or only seldom.
    /// By a clock that only goes forward.
    @ObservationIgnored private var seenFrom: ContinuousClock.Instant?
    private static let wake = Duration.seconds(5)
    /// Where the last good position is of a time before the phone was locked, and another way would begin there: a new one may be about to come. Not in a tunnel, where
    /// none has come all the while the app was in front. (The answer to a notification comes before the app is.)
    private func newPosition(_ isMine: () -> Bool) async {
        guard let from = isHidden ? .now : seenFrom else { return }
        while isMine(), let f = follower,
              f.view?.onward.strayed != nil || f.trackingView(now: now)?.onward.start != nil,
              !gpsOff,
              !f.hasPosition(now: now), .now < from + Self.wake { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// The app was started, or is back in front: a journey was followed when it ended. Under way still, it goes on by itself; one that should be over is asked about, once the
    /// live times have been heard, and so is one kept by an earlier version, which has to be searched for.
    func lookBack() {
        guard !isTracking, !isResuming, !isHearing else { return }
        guard let k = leftOff ?? KeptTrip(defaults) else { return forget() }
        if k.isUnderWay(now: now) {
            guard leftOff == nil else { return }
            if k.plan != nil { resume(automatically: true) } else { leftOff = k }
            return
        }
        guard k.plan != nil else { return forget() }
        isHearing = true
        Task {
            let later = await heardOut(k)
            guard isHearing else { return } // (ended, or another one started meanwhile)
            isHearing = false
            guard !isResuming else { return }
            guard let later else { return forget() }
            later.keep(defaults)
            leftOff = later
        }
    }
    /// `k`, which should be over by what was heard last, with its times as they are now: the train may have become later while the app was closed.
    /// nil: it is over, or nobody says otherwise.
    private func heardOut(_ k: KeptTrip) async -> KeptTrip? {
        if k.isUnderWay(now: now) { return k }
        guard var t = await Self.timeline(of: k) else { return nil }
        let at = now
        if let q = t.question(now: at, isFollowed: true) {
            t.take(try? await engine.refresh([q.journey]), to: q, at: Date(timeIntervalSince1970: at))
        }
        guard t.end > now else { return nil }
        var k = k
        (k.end, k.plan) = (t.end, KeptJourney(t, withLive: true) ?? k.plan)
        return k
    }
    @concurrent private nonisolated static func timeline(of k: KeptTrip) async -> JourneyTimeline? {
        k.plan?
            .timeline(to: JourneyEnd.shown(k.journey.to.title))
    }
    @concurrent private nonisolated static func elsewhere(_ k: KeptTrip, _ fix: CLLocation,
                                                          at date: Date) async -> Bool
    {
        k.elsewhere(
            fix,
            at: date
        )
    }
    /// It goes on. Where it is not found, its alarms stay.
    /// - Parameter findsAnotherWay: with another way from where they are
    func resume(findsAnotherWay: Bool = false, automatically: Bool = false) {
        guard !isTracking else { return }
        if findsAnotherWay { wantsAnotherWay = true }
        guard !isResuming else { return }
        guard let k = leftOff ?? KeptTrip(defaults), k.plan != nil || k.isUnderWay(now: now) else { return forget() }
        (leftOff, isGone, isResuming, isHearing) = (nil, false, true, false)
        let asked = (app.from?.id, app.to?.id, app.journeys.query)
        Task {
            let later = await heardOut(k)
            guard isResuming else { return }
            guard let k = later else { return forget() }
            if automatically, let fix = app.location.location {
                let away = await Self.elsewhere(k, fix, at: AppClock.now)
                guard isResuming else { return }
                if away, !wantsAnotherWay { (isResuming, leftOff) = (false, k); return }
            }
            // Another trip has been opened, by a link or a widget: they are asked, there is one at a time.
            if automatically, !wantsAnotherWay, (app.path + app.mapPath).contains(where: \.isTrip) { (
                isResuming,
                leftOff
            ) = (false, k); return }
            // (nor is what they have put into the planner meanwhile written over)
            if automatically, !wantsAnotherWay, asked != (app.from?.id, app.to?.id, app.journeys.query) { (
                isResuming,
                leftOff
            ) = (false, k); return }
            app.journeys.staysBehind = automatically
            let found = await reopen(k)
            app.journeys.staysBehind = false
            guard isResuming else { return } // (ended, or another one started meanwhile)
            isResuming = false
            switch found {
            case .found(let j):
                resumed = (j.id, k.trip, k.known)
                if automatically, !wantsAnotherWay { unchecked = (j.id, k) }
                // Whatever is open by now, also what was opened in the meantime, stays in front, and the strip over it says that the journey goes on.
                if automatically, !wantsAnotherWay, !(app.path + app.mapPath).isEmpty { return start(journeyID: j.id) }
                if automatically { app.showJourneys([.journeys, .journeyDetail(j.id)]) }
                app.open(.tracking(j.id))
            case .gone: (leftOff, isGone) = (k, true)
            case .unanswered: leftOff = k // (it can be tried again)
            }
        }
    }
    /// It is over for them: its alarms too.
    func forget() {
        guard !isTracking else { return }
        tellOutside(nil, [])
        KeptTrip.forget(defaults)
        (leftOff, isGone, isResuming, isHearing, wantsAnotherWay) = (nil, false, false, false, false)
        reminders.run(reminders.rules.stop())
        Task { [reminders] in await reminders.removeStrays() }
    }

    /// The journey is followed no more: background location and the reminders for getting off end, the map is the traveller's again.
    func stop() {
        stop(keepsAlarms: false)
    }
    /// - Parameter keepsAlarms: those for getting off stay booked, for it is offered
    private func stop(keepsAlarms: Bool) {
        guard journeyID != nil else { return }
        activity.end(hasArrived: arrivedAt != nil, tripEnd: trip?.end ?? 0, now: now)
        tellOutside(nil, [])
        session += 1
        loop?.cancel()
        tasks.cancelAll()
        dropLateWays()
        (loop, follower, planned, watch, own, near, checks) = (nil, nil, nil, nil, nil, [:], nil)
        (ids, proposed, swapped, taking, arrivedAt, feel) = ([], nil, nil, nil, nil, TripFeel())
        (journeyID, trip, guidance, place, offer, question, stale) = (nil, nil, nil, nil, nil, nil, nil)
        (share, isByPosition, isArrived, isReplanning, wantsReplan) = (0, false, false, false, false)
        (currentStep, mapProgress, mapWays, mapFromTraveller) = (nil, nil, [:], [])
        leaveStation()
        (riding, firstUnboarded, anotherWayBy, network) = ([], 0, nil, NetworkWatch())
        forgetFocus()
        (app.journeys.followedID, app.journeys.followedTrip, app.journeys.followedRiding) = (nil, nil, [])
        app.location.onFix = nil
        app.location.setTracking(.off)
        keepsScreenOn = false
        (kept, keptState) = (nil, nil)
        KeptTrip.forget(defaults)
        if !keepsAlarms { reminders.run(reminders.rules.stop()) }
        live.watch(trips: nil)
        live.plan(nil)
        live.mineKey = nil
        plannedBy = nil
        camera.stop()
    }

    // MARK: Fixes and time

    private func fix(_ l: CLLocation) {
        check(l)
        update(fixes: LiveFix(l).map { [$0] } ?? [])
        camera.noted()
    }
    /// It went on by itself, and they are clearly somewhere else: it ends, and is offered instead. By two good fixes that agree (`KeptTrip.Check`): a single one may be wrong.
    /// Its alarms stay until they have answered, as in `resume`.
    private func check(_ l: CLLocation) {
        guard let k = checks?.kept, KeptTrip.isGood(l, at: AppClock.now) else { return }
        let mine = (session, round)
        Task {
            let isAway = await Self.elsewhere(k, l, at: AppClock.now)
            guard mine == (session, round), let id = journeyID, let answer = checks?.take(l, isAway: isAway),
                  answer != .open else { return }
            checks = nil
            guard answer == .elsewhere else { return }
            stop(keepsAlarms: true)
            for page in AppPage.allCases { app.paths[page].removeAll { $0 == .tracking(id) } }
            k.keep(defaults)
            leftOff = k
        }
    }
    /// Looks at where they are and what the clock says (every second or less often, `goRound`).
    /// - Parameter fixes: those that have come, by the phone's clock
    func tick(_ fixes: [LiveFix] = []) {
        guard follower != nil else { return }
        // (out of the tunnel: at once, or as soon as what was asked for in it has come to an end)
        let t = EngineClock.instant
        network.look(isOnline: online(), at: t)
        if network.isDue(at: t) || nextPoll.map({ t >= $0 }) ?? true { poll() }
        update(fixes: fixes)
        if let by = anotherWayBy, let f = follower, gpsOff || now >= by || f.surePlace(now: now).here != nil {
            anotherWayBy = nil
            replan()
        }
    }

    @ObservationIgnored private var hasAskedStops = false
    /// Which end of the bus to leave by, and which platforms are near, is read from the stops themselves.
    private func readEdges() {
        guard follower!.otherEdges.isEmpty, let stops = app.stops as? StopStore else { return }
        // (the stops may still be read, or nobody has asked for them yet: not kept as none)
        if stops.pack != nil {
            follower!.otherEdges = .init(uniqueKeysWithValues: follower!.trip.rides.enumerated().map {
                ($0.offset, edges($0.element.from))
            })
        } else if !hasAskedStops {
            hasAskedStops = true
            Task { [weak self] in
                guard await stops.load() == nil else { return }
                try? await Task.sleep(for: .seconds(30))
                self?.hasAskedStops = false
            }
        }
    }
    /// Tells the rules how things stand, with what has come: a fix, or an answer or a tap (`say`). Then does what they ask for, and shows everybody how it is now.
    /// - Parameter isStep: one of several each second: under half a metre it is drawn with the next second
    @discardableResult
    private func update(
        fixes: [LiveFix] = [], isNews: Bool = false, isOften: Bool = false, isStep: Bool = false,
        _ say: ((inout TripFollower, Double) -> FollowWire.Reply?)? = nil
    ) -> FollowWire.Reply? {
        guard follower != nil else { return nil }
        readEdges()
        live.own.goOn()
        let now = now, isCorrected = correct(now), version = follower!.version, was = follower!.track?.kmIn
        follower!.options = walking
        follower!.host = .init(
            offset: (now - AppClock.now.timeIntervalSince1970) * 1000, isSeen: !isHidden, offers: own != nil,
            alight: asksSince == nil ? wantsNotices : nil, rings: !reminders.isDenied, own: live.own.tracker.number
        )
        let reply = if let say { say(&follower!, now) } else { follower!.tell(fixes: fixes, now: now) }
        if follower!.version != version, let i = follower!.track?.i {
            watch?.took(i, in: follower!.trip)
            // (who walks against the way of a station has a new one every few steps: that is felt once)
            if !isOften || now - (ownWayAt ?? -.infinity) > 30 { feel.rerouted() }
            if isOften { ownWayAt = now }
        }
        if reply.map({ heed($0, now: now) }) != true, !isStep || isCorrected || isPast(was) {
            show(isNews: isCorrected || isNews, isOften: isOften && !isCorrected, now: now)
        }
        return reply
    }
    private func isPast(_ km: Double?) -> Bool {
        guard let km, let to = follower?.track?.kmIn else { return true }
        return abs(to - km) > 0.0005
    }
    /// Does what the rules ask for. True: everybody has been told by that.
    private func heed(_ reply: FollowWire.Reply, now: Double) -> Bool {
        reminders.run(reminders.rules.getOff(reply.alarms, follower!, now: now))
        // (else it is felt as the notification comes: `getsOff`)
        if reminders.isDenied, !isHidden, settings.alightBuzz, reply.alarms.contains(where: { $0.kind == .now }) {
            Haptics.play(.getOff)
        }
        if reply.lost { app.journeys.say(RideOfferText.failed, .failure) }
        if let ask = reply.walk { walk(ask) }
        if let l = reply.look { run("look", isLater: true) { [weak self] isMine in await self?.look(l, isMine) } }
        defer { if let p = reply.plan { plan(p) } }
        guard let r = reply.replace, let by = near[r.key],
              let n = follower!.trip.steps[r.step].ride else { return false }
        swapped = r.key
        follower!.ride(n, with: by.trip, at: by.at, now: now)
        // (what the trip says with this one)
        tasks.cancel("trips")
        poll()
        if !isHidden { app.journeys.say(RideOfferText.title(follower!.trip.rides[n].line, r.which), nil) }
        update(isNews: true)
        walksAgain()
        return true
    }
    /// Tells everybody how it is now.
    private func show(isNews: Bool, isOften: Bool, now: Double) {
        guard let f = follower, let journeyID else { return }
        if kept != nil, kept?.known != f.kept {
            kept?.known = f.kept
            KeptTrip.keep(defaults, known: f.kept)
        }
        arrivedAt = f.view?.settled == true ? arrivedAt ?? now : nil
        if f.isOver(arrivedAt: arrivedAt, askedAt: askedAt, now: now) { return stop() }
        app.location.setTracking(f.gpsMode(
            isHidden: isHidden,
            isPrecise: app.location.isPrecise,
            askedAt: askedAt,
            now: now
        ))
        keepsScreenOn = f.keepsScreenOn(isSaving: ProcessInfo.processInfo.isLowPowerModeEnabled, now: now)

        if asksSince == nil {
            sync(f, now: now)
            reminders.run(reminders.rules.following(
                f.trip,
                journey: kept?.journey,
                isLive: f.isLive(now: now),
                wanted: wantsNotices,
                now: now
            ))
        }
        var g = f.guidance(now: now, edges: edges)
        if let on = g { g?.isGetOff = TripReminders.isGetOff(f, on, now: now) }
        if let w = f.hillWalk(g, now: now) { g?.hill = hills.word(
            of: w.way,
            "\(journeyID)|\(w.step)|\(f.version)",
            app.map.world
        ) }
        let at = f.progress(now: now), step = place?.i
        if guidance != g { guidance = g }
        set(\.wantsReplan, g?.replan == true)
        if place != at { place = at }
        if currentStep != at?.i { forgetFocus() }
        set(\.currentStep, at?.i)
        followStation(f)
        set(\.isByPosition, f.activeTrack(now: now) != nil)
        set(\.isArrived, f.track?.arrived == true)
        set(\.stale, staleTimes(f, now: now))
        set(\.riding, f.riding)
        app.journeys.followedRiding = f.riding
        set(\.firstUnboarded, f.firstUnboarded(now: now))
        set(\.share, (f.share(now: now) * 500).rounded() / 500)
        if drawnVersion != f.version, let planned { (drawnVersion, mapWays, mapFromTraveller) = (
            f.version,
            f.mapWays(planned: planned),
            f.mapFromTraveller
        ) }
        set(\.mapProgress, f.mapProgress(now: now))
        // (its times move with every fix on a rerouted walk: for the list every few seconds are enough)
        if isNews || step != at?.i || now - tripAt > 10 {
            tripAt = now
            trip = f.trip
            app.journeys.followedID = journeyID
            app.journeys.followed(f.trip)
            // (a new way every few steps, for who walks against it, is no news to the widgets and to what is kept)
            if !isOften || now - toldAt > 10 {
                toldAt = now
                tellOutside(f.trip, f.riding)
                if let k = kept, abs(f.trip.end - k.end) >= 60 || keptState != KeptState(f) { keep(f) }
            }
        }
        tell(g, f)
        // (a ride is missed by the clock and their place too, without an answer of the engine)
        if asksSince == nil {
            reminders.run(reminders.rules.changed(f, isHidden: isHidden, wanted: settings.tripNotice, now: now))
        }
        if let g {
            if settings.tripNotice { activity.show(f, g, stale: stale?.text, now: now, isVisible: !isHidden) }
            else { activity.end() }
        }
        watchVehicles(f, now: now)
        showOffer()
    }
    /// (while they are asked for the page waits with saying so, but what it says stays until they have come)
    private func staleTimes(_ f: TripFollower, now: Double) -> StaleTimes? {
        var isOffline = network.isOffline(at: EngineClock.instant)
        #if DEBUG
            if isPretendingOffline { isOffline = true }
        #endif
        return f.trip.stale(
            now: Date(timeIntervalSince1970: now),
            offline: isOffline,
            asking: stale == nil && tasks.isRunning("trips"),
            arrived: f.track?.arrived == true
        ).map { StaleTimes(text: $0, isOffline: isOffline) }
    }
    private func set<V: Equatable>(_ key: ReferenceWritableKeyPath<TrackingStore, V>, _ v: V) {
        if self[keyPath: key] != v { self[keyPath: key] = v }
    }

    /// Which end of the bus to leave by is read from the stop's own boarding points.
    private func edges(_ stop: Kante_V1_StopCall) -> [PlatformEdge] {
        Int(stop.uic).flatMap { (app.stops as? StopStore)?.pack?.stop(uic: $0) }?.edges ?? []
    }

    /// The app goes out of sight, or comes back.
    func setHidden(_ on: Bool) {
        guard on != isHidden else { return }
        isHidden = on
        if !on { seenFrom = .now }
        app.location.setInFront(!on)
        guard let f = follower else { return }
        if on {
            // (they are looked for only on screen, and none is offered out of sight)
            for name in ["look", "offer"] { tasks.cancel(name) }
            reminders.rules.hidden(f, now: now)
            update()
            if let f = follower { keep(f) }
            KeptTrip.settle()
        } else {
            if !reminders.isDenied { feel.remember(f.trip, alarms: reminders.rules, now: now) }
            reminders.run(reminders.rules.shown())
            activity.mayAskAgain()
            nextPoll = nil
            goRound() // (it may be in a longer pause)
            tick()
        }
    }

    // MARK: What is felt and read out

    /// What has come up since the last look (`TripFeel`). Out of sight nothing is felt: a notification says it there.
    private func tell(_ g: Guidance?, _ f: TripFollower) {
        let said = feel.look(g, buzz: settings.alightBuzz, hasAlarms: !reminders.isDenied, isSeen: !isHidden, now: now)
        // (in Low Power Mode the system lets nothing be felt)
        let isFelt = !isHidden && settings.alightBuzz && !ProcessInfo.processInfo.isLowPowerModeEnabled
        if said.isAlight, let g { reminders.run(reminders.rules.alight(f, g, isFelt: isFelt, now: now)) }
        guard !isHidden else { return }
        if let h = said.haptic { Haptics.play(h) }
        for text in said.spoken { AccessibilityNotification.Announcement(text).post() }
    }
    /// The alarm for their stop has sounded with the app on screen: no buzz for it as well once the position is back. (With a stop before
    /// theirs the buzz still comes, at that.)
    private func heard() {
        if let g = guidance, g.action == .alight { feel.heard(g, now: now) }
    }

    /// The first notice of each ride to come (the second is `getOff`'s).
    private func sync(_ f: TripFollower, isAnew: Bool = false, now: Double) {
        reminders
            .run(reminders.rules.syncStops(f, wanted: wantsNotices, isAnew: isAnew, isBlind: gpsOff, now: now))
    }
    private func bookAnew() {
        guard let f = follower, asksSince == nil else { return }
        sync(f, isAnew: true, now: now)
        update { $0.tell(.init(rebook: true), now: $1) }
    }

    /// The app's language was changed: what is booked, and the buttons, in the new one.
    func relabel() {
        reminders.relabel()
        guard let f = follower else { return }
        bookAnew()
        // (the directions through a station are written once, in the language of then; a walk from where they stood is the engine's)
        let walks = f.trip.steps.indices.filter { f.trip.steps[$0].isFoot && f.trip.steps[$0].reroute == nil }
        dropLateWays() // (in the language of then, as those under way)
        run("stations", isLater: true) { [weak self] isMine in await self?.goThroughStations(walks, isMine) }
    }

    // MARK: Live times

    /// Runs `work` for this journey, one of each name at a time.
    private func run(
        _ name: String,
        isLater: Bool = false,
        _ work: @escaping (_ isMine: @escaping () -> Bool) async -> Void
    ) {
        let mine = (session: session, round: round)
        tasks.run(name, isLater: isLater) { [weak self] in
            await work { [weak self] in
                self?.session == mine.session && self?.round == mine.round && !Task.isCancelled
            }
        }
    }
    /// Looks for the journey to go on with, for this session: "Update route" and "Replan" lead to another journey themselves, and the later
    /// choice wins.
    private func findWay(_ work: @escaping (_ isMine: @escaping () -> Bool) async -> Void) {
        let mine = session
        tasks
            .run("way", isLater: true) { [weak self] in await work { [weak self] in
                self?.session == mine && !Task.isCancelled
            } }
    }

    private func poll() {
        guard let f = follower, !tasks.isRunning("trips") else { return }
        let started = EngineClock.instant, at = now
        network.asked(at: started)
        let refresh = engine.refresh
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard let q = f.trip.question(now: at, isFollowed: true) else {
            askedAt = at
            nextPoll = started + .seconds(f.trip.pollDelay(now: at, failed: false, lowPower: lowPower, followed: true))
            return
        }
        run("trips") { [weak self] isMine in
            let answer = try? await refresh([q.journey])
            guard isMine(), let self, follower != nil else { return }
            askedAt = at
            if answer != nil { network.answered() }
            // (by when it was asked for: the phone may have slept until the answer came, and then it asks again at once)
            let delay = follower!.trip.pollDelay(now: at, failed: answer == nil, lowPower: lowPower, followed: true)
            nextPoll = now - at > delay ? nil : started + .seconds(delay)
            _ = follower!.took(answer, to: q, at: at, now: now)
            follower!.correct(isSeen: live.own.isSeen, now: now) { self.live.own.times(of: $0) }
            update(isNews: true)
            walksAgain()
        }
    }
    // MARK: The vehicle they are in

    /// By what the vehicle of the ride was last told to the map, and when the times by its place were looked at last.
    @ObservationIgnored private var plannedBy: String?
    @ObservationIgnored private var correctedAt = -Double.infinity
    /// Seconds between two looks. Whether its times are other ones then is for the rules to say (`OwnPlan.isNews`).
    private static let looksS = 5.0

    /// The ride's times follow the vehicle they are in: when it arrives is known better from where it is than from what the engine heard last. - Returns: whether any is another one now
    private func correct(_ now: Double) -> Bool {
        // (off it, or it is not known any more: the engine's own times hold again)
        let id = live.own.id
        guard id != nil || follower?.trip.hasOwnTimes == true, now - correctedAt >= Self.looksS else { return false }
        correctedAt = now
        let times = id.map { live.own.times(of: $0) } ?? []
        guard follower?.trip.isNews(times, of: id) == true else { return false }
        follower?.correct(isSeen: live.own.isSeen, now: now) { $0 == id ? times : [] }
        return true
    }

    /// Tells the map of the vehicle of the ride under way, or of the next one: it is drawn whatever the answers have, and looked for first.
    /// - Parameter isOver: no ride is to come any more
    private func planVehicle(_ f: TripFollower, isOver: Bool = false, now: Double) {
        guard !isOver, let (n, k) = f.ownRide(live.own.id, now: now) else {
            if plannedBy != nil { plannedBy = nil; live.plan(nil) }
            return
        }
        let r = f.trip.rides[n], leg = r.legs[k], known = r.live[k].told
        let by = "\(leg.tripID)|\(leg.serviceDate)|\(known.map(OwnPlan.mark) ?? 0)"
        guard by != plannedBy, !leg.tripID.isEmpty else { return }
        plannedBy = by
        live.plan(OwnPlan(r, leg: k, trip: known))
    }

    /// (beside the live times: the next ones never wait for a walk)
    private func walksAgain() {
        hasMoved = true
        run("walks") { [weak self] isMine in
            while let self, isMine(), hasMoved {
                hasMoved = false
                await routeAgain(isMine)
            }
        }
    }

    /// The walks that a moved platform or another time makes different: inside a 3D station by its model, else by the engine.
    private func routeAgain(_ isMine: @escaping () -> Bool) async {
        guard let trip = follower?.trip, let due = watch?.due(trip), !due.isEmpty else { return }
        let inside = await goThroughStations(due, within: stationS, isMine)
        guard isMine(), let f = follower else { return }
        let asks = f.walkRequests(due.filter { !inside.contains($0) }, now: now), engine = engine
        guard !asks.isEmpty else { return }
        let answers = await Self.all(asks.map(\.request)) { try? await engine.walk($0) }
        guard isMine(), let was = follower, watch != nil else { return }
        // (one they have left meanwhile, that has the station's way by now, or whose platform has moved again is another walk)
        let current = Dictionary(uniqueKeysWithValues: was.walkRequests(asks.map(\.step), now: now).map { (
            $0.step,
            $0.request
        ) })
        let fits = Dictionary(uniqueKeysWithValues: asks.map { a in (
            a.step,
            was.trip.fit(a.step, asked: a.request, in: f.trip, now: current[a.step],
                         gone: !was.isSameWalk(a.step, as: f))
        ) })
        let still = zip(asks, answers).filter { a, _ in fits[a.step] != .drop }
        guard !still.isEmpty else { return }
        follower!.rewalked(still.map { (step: $0.step, walk: $1.1) }, watch: &watch!, now: now)
        // (there is another time for the change since it was asked for)
        for (a, _) in still where fits[a.step] == .again { watch!.askAgain(a.step) }
        update(isNews: true)
    }

    /// Gives the walks `steps` the stations' own ways where there are any, and says which have one now.
    /// - Parameter limit: So many seconds are waited for them: a model that is not on the phone yet may take minutes. They are taken
    ///   whenever they come, where the walk is still the one asked for.
    @discardableResult
    private func goThroughStations(_ steps: [Int], within limit: Double? = nil,
                                   _ isMine: @escaping () -> Bool) async -> Set<Int>
    {
        guard let f = follower else { return [] }
        let asks = steps.compactMap { i in f.stationAsk(i, prefs: stationPrefs).map { (step: i, ask: $0) } }
        guard !asks.isEmpty else { return [] }
        let wanted = Set(asks.map(\.ask)), stationWays = stationWays
        guard let limit else { return await take(stationWays(wanted), for: asks, isMine) }
        // (a task of its own, as the answer is wanted after the limit too: it is ended by hand)
        let asking = Task { await stationWays(wanted) }, ways = await Within.seconds(limit) { await asking.value }
        guard isMine() else { asking.cancel(); return [] }
        if let ways { return await take(ways, for: asks, within: limit, isMine) }
        lateWays.append(Task { [weak self] in
            let ways = await withTaskCancellationHandler { await asking.value } onCancel: { asking.cancel() }
            await self?.take(ways, for: asks, isMine)
        })
        return []
    }
    private func dropLateWays() {
        lateWays.forEach { $0.cancel() }
        lateWays = []
    }
    private var stationPrefs: (_ day: String?) -> StationRouter.Prefs {
        let settings = settings
        return { settings.stationPrefs(day: $0) }
    }
    @discardableResult
    private func take(
        _ ways: [StationAsk: StationWay],
        for asks: [(step: Int, ask: StationAsk)],
        within limit: Double? = nil,
        _ isMine: @escaping () -> Bool
    ) async -> Set<Int> {
        guard isMine(), follower != nil, watch != nil else { return [] }
        let inside = follower!.took(
            asks.compactMap { a in ways[a.ask].map { (a.step, a.ask, $0) } },
            prefs: stationPrefs,
            watch: &watch!,
            now: now
        )
        if !inside.isEmpty { update(isNews: true) }
        // (walking speed, language or platform changed while it was asked for: the answer was for before, and it is asked for as it is now)
        guard let f = follower else { return inside }
        let others = asks.filter { a in f.stationAsk(a.step, prefs: stationPrefs).map { $0 != a.ask } ?? false }
            .map(\.step).filter { !inside.contains($0) }
        return others.isEmpty ? inside : inside.union(await goThroughStations(others, within: limit, isMine))
    }
    /// While they walk at a station with a model: where they are on its ways, three times a second, and the way on from there (StationProgress.swift). The model was read
    /// for the journey already. Out of sight the sensors rest, and so does this.
    private func followStation(_ f: TripFollower) {
        let step = f.track
            .flatMap { !isHidden && !$0.arrived && $0.missed == nil && f.trip.steps[$0.i].isFoot ? $0.i : nil }
        guard step != walkingAt else { return }
        leaveStation()
        walkingAt = step
        let key = step.flatMap { JourneyStations(f.trip, destination: f.destination).ends(ofWalk: $0)?.key }
        set(\.stationKey, key)
        guard let i = step, let key else { return }
        run("indoor") { [weak self] isMine in
            var progress = StationProgress(), model: Station3D.Model?, askedAt = -Double.infinity
            while isMine() {
                // (its floors may come later than the model: a way worked out from then on is laid on them)
                let t = ProcessInfo.processInfo.systemUptime
                if model?.solid == nil, t - askedAt >= 10 {
                    askedAt = t
                    model = (try? await Station3DLoader.shared.model(key)) ?? model
                }
                if let model, isMine(),
                   let next = await self?.lookInside(progress, i, model, isMine) { progress = next }
                try? await Task.sleep(for: model == nil ? .seconds(10) : .milliseconds(330))
            }
        }
    }
    /// No walk is looked at any more.
    private func leaveStation() {
        tasks.cancel("indoor")
        (walkingAt, stationPlace) = (nil, nil)
        set(\.stationKey, nil)
        set(\.told, nil)
        set(\.justTold, nil)
    }
    /// Metres before its end from which a walk is left to GPS and the clock: they stand there, or board.
    private static let nearEnd = 12.0

    /// One look; nil: it is not for the station to say now.
    private func lookInside(_ progress: StationProgress, _ i: Int, _ model: Station3D.Model,
                            _ isMine: () -> Bool) async -> StationProgress?
    {
        // (one of the two says where they are: the vehicle they are in, or the station)
        guard !live.own.isUnderWay else { stationPlace = nil; return nil }
        guard let f = follower, let t = f.activeTrack(now: now), t.i == i, !t.arrived, t.missed == nil,
              let fix = f.stationFix(now: now),
              let ends = JourneyStations(f.trip, destination: f.destination).ends(ofWalk: i),
              ends.key == model.key else { stationIsOld(); return nil }
        let st = f.trip.steps[i], inM = (t.kmIn - f.walkedKm(i) - st.stationFromKm) * 1000
        // (on the street to the station, or to a place outside it)
        guard let parts = st.parts, st.walks.count <= 1, inM > -Self.nearEnd,
              st.isStations || ends.to.ref != nil else { stationPlace = nil; return nil }
        let cum = LiveGeo.cumKm(parts.coordinates), n = LiveGeo.segAt(cum, max(0, t.kmIn - f.walkedKm(i))),
            onWay = (parts.levels.indices.contains(n) ? parts.levels[n] : nil) ?? 0
        var to = ends.to, exitM = Double.infinity
        if let exit = st.stationExit {
            let c = exit.from.pos.coordinate
            to = .coordinate(latitude: c.latitude, longitude: c.longitude, level: 0)
            exitM = (cum.last ?? 0) * 1000 - LiveGeo.lengthKm(Polyline.decode(exit.geometry)) * 1000
            guard inM + st.stationFromKm * 1000 < exitM - Self.nearEnd else { stationPlace = nil; return nil }
        }
        var reading = await IndoorNavigator.shared.session?.reading(
            for: model.key,
            now: ProcessInfo.processInfo.systemUptime
        )
        #if DEBUG
            if let pretendedReading { reading = pretendedReading }
        #endif
        let floor = model.level(numbered: onWay, at: model.toLocal(fix.coordinate))
        let (next, news) = await progress.looked(
            .init(
                fix: fix,
                reading: reading,
                level: floor,
                from: ends.from,
                to: to,
                prefs: stationPrefs(st.t0.map { SwissTime.date(Date(timeIntervalSince1970: $0)) }),
                isShown: st.isStations && st.reroute == nil,
                isStations: st.isStations,
                leavesStreet: !st.isStations || st.stationExit != nil,
                told: told,
                now: now
            ),
            in: model
        )
        if let p = next.stairs { await IndoorNavigator.shared.session?.climbs(
            at: p,
            now: ProcessInfo.processInfo.systemUptime
        ) }
        let level = next.floor.map(model.levels.number)
        // (another walk, or none, by now)
        guard isMine(), walkingAt == i, follower?.version == f.version, follower?.track?.i == i else { return nil }
        guard news == nil || live.own.walks(steps: reading.flatMap { $0.counts ? $0.steps : nil })
        else { stationPlace = nil; return nil }
        if news != nil, let floor = next.floor, let p = next.last?.point.xy { stationPlace = .init(
            level: floor,
            coordinate: model.toCoordinate(p),
            accuracy: reading?.estimate.sigma,
            at: now
        ) }
        switch news {
        case .on(let m):
            // (on the platform it goes to they are there, however near its end)
            guard next.length - m > Self.nearEnd || next.isThere else { break }
            along(m, step: i, isThere: next.isThere, isElsewhere: next.isElsewhere, level: level)
        case .way(let way):
            guard update(isNews: true, isOften: true, {
                $0.stationWay(way, step: i, now: $1, isThere: next.isThere, isElsewhere: next.isElsewhere, level: level)
            }) != nil else { return nil }
        case nil: stationIsOld()
        }
        return next
    }
    /// So many metres along the station's part of the walk they are: about three times a second.
    func along(_ metres: Double, step i: Int, isThere: Bool = false, isElsewhere: Bool = false, level: Double? = nil) {
        update(isStep: true) {
            $0.stationAlong(metres, step: i, now: $1, isThere: isThere, isElsewhere: isElsewhere, level: level)
        }
    }
    /// Where they are at the station by that: the level of its model, the place on its ways, and to how many metres (nil: not known).
    private struct StationPlace { var level: Double, coordinate: CLLocationCoordinate2D, accuracy: Double?, at: Double }
    /// nil: it does not say. The dot on the map stands where the way begins, not where a fix through the roof has them.
    @ObservationIgnored private var stationPlace: StationPlace? { didSet { app.map.stands(
        inside: stationPlace?.coordinate,
        accuracy: stationPlace?.accuracy,
        level: stationPlace?.level ?? 0
    ) } }
    var stationLevel: Double? { stationPlace?.level }
    private func stationIsOld() {
        if let p = stationPlace,
           now - p.at >= TripFollower.stationHoldS { stationPlace = nil }
    }
    /// The station they walk through, if its ways are known.
    private(set) var stationKey: String?
    private(set) var told: StationProgress.Told?
    /// The level they have said just now: for a moment they are not asked again.
    private(set) var justTold: Double?
    private static let justS = 5.0
    /// They say which level they are on: the way goes on from there, near to where they were.
    func stands(on level: Double) {
        guard let walk = walkingAt else { return }
        let at = stationPlace?.coordinate ?? follower?.trackingView(now: now)?.dot.map { .init($0) }
        justTold = level
        Task { [weak self] in
            // (the sensors' filter first: else it would have them back on the level it took them to be on)
            await IndoorNavigator.shared.session?.here(level: level, near: at)
            guard let self, walkingAt == walk else { return }
            let n = (told?.n ?? 0) + 1
            told = .init(level: level, n: n)
            try? await Task.sleep(for: .seconds(Self.justS))
            if told?.n == n { set(\.justTold, nil) }
        }
    }

    /// When they last went another way than the one shown.
    @ObservationIgnored private var ownWayAt: Double?
    /// The walk that is looked at so.
    @ObservationIgnored private var walkingAt: Int?

    /// The walk from where they are, off the way.
    private func walk(_ ask: FollowWire.WalkAsk) {
        let engine = engine, request = follower!.walkRequest(ask)
        run("walk", isLater: true) { [weak self] isMine in
            var walk: Kante_V1_Walk?, refused = request == nil
            do { if let request { walk = try await engine.walk(request) } } catch {
                refused = (error as? KanteError)?.reason == .refused
            }
            guard isMine() else { return }
            self?.update(isNews: true) { $0.answered(ask, walk: walk, refused: refused, now: $1) }
        }
    }

    /// Asks for all at once; the answers in the order of the questions.
    private static func all<Q: Sendable, A: Sendable>(_ qs: [Q], _ ask: @escaping @Sendable (Q) async -> A) async -> [(
        Q,
        A
    )] {
        await withTaskGroup(of: (Int, A).self) { group in
            for (i, q) in qs.enumerated() { group.addTask { (i, await ask(q)) } }
            var out: [Int: A] = [:]
            for await (i, a) in group { out[i] = a }
            return qs.indices.compactMap { i in out[i].map { (qs[i], $0) } }
        }
    }

    // MARK: Another vehicle than planned

    private func look(_ l: FollowWire.Look, _ isMine: () -> Bool) async {
        let engine = engine, center = CLLocationCoordinate2D(l.center)
        guard let around = try? await app.kante.vehicles(.with { $0.bbox = OnboardModel.box(
            around: center,
            half: l.half
        ).proto }), isMine() else {
            if isMine() { update { $0.tell(.init(trips: .init(id: l.id)), now: $1) } }
            return
        }
        let picks = NearVehicles.pick(around.vehicles, near: center, heading: l.heading), at = now
        // (the one they are offered, or have taken, is needed until that is over)
        near = near.filter { at - $0.value.at <= 60 || $0.key == proposed?.key }
        let keys = picks.vehicles.map { (id: $0.tripID, date: $0.serviceDate, key: $0.tripKey) }
            .filter { near[$0.key].map { at - $0.at > 60 } != false }
        let got = await Self.all(keys) { k in try? await engine.trip(.with { $0.id = k.id; $0.date = k.date }) }
        guard isMine() else { return }
        for (k, t) in got { if let t { near[k.key] = (t, now) } }
        let trips = picks.vehicles.compactMap { near[$0.tripKey]?.trip }
        update { $0.tell(.init(trips: .init(crowded: picks.crowded || trips.count < picks.vehicles.count, id: l.id,
                                            trips: trips.map(FollowWire.Trip.init))), now: $1) }
    }
    private func showOffer() {
        guard !isPretending else { return }
        let id = follower?.view?.offer?.id
        set(\.offer, id == proposed?.id ? proposed?.words : nil)
    }

    /// The way on from the vehicle they are in.
    private func plan(_ p: FollowWire.Plan) {
        guard let on = near[p.key], let own else {
            update { $0.tell(.init(way: .init(id: p.id, missing: true)), now: $1) }
            return
        }
        guard !p.taking else { return take(p, on.trip, at: on.at, for: taking ?? own) }
        // (the rules wait for the last one they have asked for)
        run("offer", isLater: true) { [weak self] isMine in
            guard let self else { return }
            let (offer, isDown) = await planOn(p, on.trip, at: on.at, own)
            guard isMine(), let f = follower else { return }
            if let j = offer?.journey {
                let isTaken = swapped == p.key
                proposed = (p.id, p.key, .init(j, trip: on.trip, which: p.which, isTaken: isTaken, on: f, now: now))
            }
            answer(p, offer, isDown)
        }
    }
    @discardableResult
    private func answer(_ p: FollowWire.Plan, _ offer: JourneyStore.OnboardOffer?, _ isDown: Bool) -> FollowWire
        .Reply?
    {
        update { $0.tell(.init(way: .init(down: isDown, id: p.id, way: offer.map { .init($0.journey) })), now: $1) }
    }
    private func planOn(_ p: FollowWire.Plan, _ on: Kante_V1_Trip, at: Double,
                        _ trip: FollowedTrip) async -> (offer: JourneyStore.OnboardOffer?, isDown: Bool)
    {
        do {
            return try await (app.journeys.planOnboard(on, at: Date(timeIntervalSince1970: at), lastSeq: p.lastSeq,
                                                       nextSeq: p.nextSeq, of: trip), false)
        } catch { return (nil, (error as? KanteError)?.reason != .refused) }
    }

    /// "No, keep the route".
    func keepRoute() {
        update { $0.tell(.init(dismiss: true), now: $1) }
    }

    /// "Update route": plans on from the vehicle they are on.
    func takeOffer() {
        guard let id = follower?.view?.offer?.id,
              update({ $0.tell(.init(accept: .init(id: id)), now: $1) })?.accepted == true else { return }
        askVias(.init(onBoard: true)) { [weak self] been in
            guard let self, let own else { return }
            taking = own.after(been)
            update { $0.tell(.init(refresh: .init(id: id)), now: $1) }
        }
    }
    /// The offer they have taken, planned afresh.
    private func take(_ p: FollowWire.Plan, _ on: Kante_V1_Trip, at: Double, for next: FollowedTrip) {
        let wasReplanning = isReplanning
        isReplanning = false
        let engine = engine
        findWay { [weak self] isMine in
            // (the journeys "Replan" has asked for must not come on top of this one)
            if wasReplanning { await self?.app.journeys.settled() }
            guard isMine() else { return }
            let fresh = try? await engine.liveTrip(.with { $0.id = on.tripID; $0.date = on.serviceDate })
            guard let self else { return }
            let (offer, isDown) = await planOn(p, fresh ?? on, at: fresh == nil ? at : now, next)
            guard isMine(), let reply = answer(p, offer, isDown) else { return }
            if reply.install, let offer {
                app.journeys.say(RideOfferText.done, nil) // (felt as the new trip goes on)
                app.journeys.showOnboard(offer, of: next)
                goOn(offer.journey.id, for: next)
            } else if reply.rejected || reply.install {
                let line = offer?.journey.rides.first?.line ?? ShownLine(on.line, to: on.headsign)
                app.journeys.say(isDown ? RideOfferText.failed : RideOfferText.tooLate(line.label),
                                 isDown ? .failure : .warning)
            }
        }
    }

    // MARK: Another way

    /// "Replan": from the vehicle they are on, else from where they are, leaving now. The journey followed stays until another one is there.
    func replan() {
        guard follower != nil, !isReplanning else { return }
        update { $0.tell(.init(cancel: true), now: $1) } // (an offer they took goes with its question)
        askVias(.init(fromHere: true)) { [weak self] been in self?.replan(been: been) }
    }
    private func replan(been: Int) {
        guard follower != nil, let own, !isReplanning else { return }
        isReplanning = true
        findWay { [weak self] isMine in
            await self?.newPosition(isMine)
            guard isMine(), let self, let f = follower else { return }
            let at = f.surePlace(now: now)
            var next = own.ahead(on: f.trip, place: at.place, here: at.here, been: been, now: now)
            if let on = f.ridesOn(now: now) {
                (next.from, next.startsHere) = (own.from, own.startsHere)
                _ = await planOn(from: on, next, isMine)
            } else {
                let again = f.startAgain(now: now)
                if let again { (next.from, next.startsHere) = (again.from, false) }
                _ = await planAnew(next, isFromHere: at.here != nil || again?.isByPosition == true, isMine)
            }
        }
    }
    /// Plans this trip and goes on with it; false, and said so, where there is no way: the journey followed stays.
    private func planAnew(_ next: FollowedTrip, isFromHere: Bool, leaving: Double? = nil,
                          _ isMine: () -> Bool) async -> Bool
    {
        let journeys = app.journeys
        journeys.replan(next, isFromHere: isFromHere, leaving: leaving)
        await journeys.settled()
        guard isMine() else { return false }
        isReplanning = false
        if journeys.wentBack { return false } // (it has said so)
        guard journeys.phase == .loaded,
              let id = journeys.selected?.id else { journeys.say(JourneyTrip.Message.stays); return false }
        goOn(id, for: next, isAhead: leaving != nil)
        return true
    }

    // MARK: Other stops on the way

    /// The vias still to come, to be changed, and how many look done with.
    struct ViasAhead: Identifiable {
        /// Whose they are: with another journey or other vias they are no longer the ones to change.
        struct ID: Hashable {
            let journey: String?
            let vias: [JourneyVia]
        }
        let id: ID
        var vias: [JourneyVia], behind: Int
    }
    var viasID: ViasAhead.ID { .init(journey: journeyID, vias: own?.via?.unnamed.all ?? []) }
    func viasAhead() -> ViasAhead {
        let behind = follower.map { $0.viasBehind(onBoard: $0.aboard(now: now) != nil, now: now) } ?? 0
        return ViasAhead(id: viasID, vias: own?.after(behind).via?.all ?? [], behind: behind)
    }

    /// What stands where a pin was set is known by now (`JourneyStore.name`): the trip and the reminder to leave say so, whichever trip that is for,
    /// and nothing is planned again for it.
    private func namePins() {
        let journeys = app.journeys
        reminders.namePins { journeys.named($0) }
        if let l = reminders.rules.leave { journeys.nameAwaited(l) }
        guard let own, follower != nil else { return }
        let new = journeys.named(own)
        guard new != own else { return }
        (self.own, journeys.followedTrip) = (new, new)
        planned?.nameVias { journeys.named($0) }
        follower!.trip.nameVias { journeys.named($0) }
        trip = follower!.trip
        if let k = kept {
            kept!.trip = new
            (kept!.journey.from, kept!.journey.to, kept!.journey.via) = (
                journeys.named(k.journey.from),
                journeys.named(k.journey.to),
                journeys.named(k.journey.via)
            )
            keep(follower!)
        }
        update()
    }

    /// The trip goes on by these vias (`replanVia` of apps/web/src/app/pill.ts): from the vehicle they are on, else from where they are, without a position from the
    /// stop they got off at; one that has not begun leaves when it did. With no way on the journey stays as it was, with the vias it had.
    /// - Parameter behind: so many were not offered to be changed (`viasAhead`); one passed since is taken off too
    func changeVias(_ vias: [JourneyVia], behind: Int) {
        guard let f = follower, let own, !isReplanning else { return }
        // (a pin may have got its name while the list was open)
        let vias = vias.map { v in v.renamed { app.journeys.named($0) } }
        let old = own.via?.all ?? [], isAboard = f.aboard(now: now) != nil, been = max(
            behind,
            f.viasBehind(onBoard: isAboard, now: now)
        )
        let gone = old.prefix(been).map(\.place.title), here = old.indices.contains(been) ? old[been].place : nil
        update { $0.tell(.init(cancel: true), now: $1) }
        // (of one they are at, and leave in, they are asked: from so near the engine plans nothing through it)
        askVias(
            .init(among: vias.count > 1, fromHere: !isAboard && vias.contains { $0.place == here }),
            been: been
        ) { [weak self] n in
            self?.goOn(by: vias.without(Array(old.prefix(n).dropFirst(behind))), without: gone)
        }
    }
    private func goOn(by vias: [JourneyVia], without gone: [String]) {
        guard follower != nil, let changed = own?.by(vias), !isReplanning else { return }
        isReplanning = true
        findWay { [weak self] isMine in
            await self?.newPosition(isMine)
            guard isMine(), let self, let f = follower else { return }
            let at = f.surePlace(now: now), hasFound: Bool
            var next = changed.ahead(on: f.trip, place: at.place, here: at.here, now: now)
            if let on = f.aboard(now: now) {
                (next.from, next.startsHere) = (changed.from, changed.startsHere)
                hasFound = await planOn(from: on, next, isMine)
            } else if now < f.trip.start {
                hasFound = await planAnew(changed, isFromHere: false, leaving: f.trip.start, isMine)
            } else {
                let again = f.startAgain(now: now)
                if let again { (next.from, next.startsHere) = (again.from, false) }
                hasFound = await planAnew(next, isFromHere: at.here != nil || again?.isByPosition == true, isMine)
            }
            // (that one was left out as too close was said, and is more to know)
            if hasFound, !gone.isEmpty, trip?.journey.viaLeftOut == false { app.journeys.say(Self.isBehind(gone), nil) }
        }
    }
    /// From on board, past the stop passed last.
    private func planOn(from on: Aboard, _ next: FollowedTrip, _ isMine: () -> Bool) async -> Bool {
        let journeys = app.journeys, asked = Date(timeIntervalSince1970: now)
        var offer: JourneyStore.OnboardOffer?, refusal: String?
        do {
            let t = try await engine.trip(.with { $0.id = on.leg.tripID; $0.date = on.leg.serviceDate })
            guard isMine() else { return false }
            offer = try await journeys.planOnboard(t, at: asked, lastSeq: on.lastSeq, nextSeq: on.nextSeq, of: next)
        } catch { refusal = JourneyPlanner.viaRefusal(error) }
        guard isMine() else { return false }
        isReplanning = false
        guard let offer else { journeys.say(refusal ?? JourneyTrip.Message.stays); return false }
        journeys.showOnboard(offer, of: next)
        goOn(offer.journey.id, for: next)
        return true
    }
    /// "Bern, Rosengarten is behind you, so it was taken off the trip."
    static func isBehind(_ names: [String]) -> String {
        let all = names.formatted(.list(type: .and))
        return names
            .count == 1 ? String(localized: "\(all) is behind you, so it was taken off the trip.") :
            String(localized: "\(all) are behind you, so they were taken off the trip.")
    }

    /// The same traveller on another journey.
    /// - Parameters:
    ///   - trip: what is left of the trip; nil: as it was
    ///   - isAhead: it has not begun, and leaves from where it did
    func goOn(_ id: String, for trip: FollowedTrip? = nil, isAhead: Bool = false) {
        guard let f = follower, let t = app.journeys.timelines[id] else { return }
        if let trip { own = app.journeys.named(trip) }
        feel.goOn(from: f.trip, to: t)
        reminders.run(reminders.rules.dropLeave(of: f.trip))
        begin(f.on(t, isAhead: isAhead), id: id)
        tick()
    }

    static let askS = 10.0
    /// Asks whether they have been at each via where that may be so, from the first up to one they have not been to; `then` gets how many they
    /// have. No answer is no.
    private func askVias(_ asking: TimelineWire.Asking, been: Int = 0, then: @escaping (Int) -> Void) {
        // (an earlier question is of a choice they have changed)
        asked += 1
        question = nil
        guard let f = follower, let vias = f.trip.via?.all, been < vias.count, f.isViaDone(
            been,
            asking: asking,
            now: now
        ) else { return then(been) }
        let via = vias[been], next: (Bool) -> Void = { [weak self] yes in
            if yes { self?.askVias(asking, been: been + 1, then: then) } else { then(been) }
        }
        let id = asked, answer: (Bool) -> Void = { [weak self] yes in
            guard let self, question?.id == id else { return }
            question = nil
            next(yes)
        }
        question = ViaQuestion(id: id, via: via.place.title, answer: answer)
        AccessibilityNotification.Announcement(String(localized: "Have you been to \(via.place.title)?")).post()
        Task {
            try? await Task.sleep(for: .seconds(Self.askS))
            answer(false)
        }
    }
    func answerVia(_ yes: Bool) {
        question?.answer(yes)
    }

    /// "Next" on the Live Activity.
    func lookAhead() {
        guard let f = follower else { return }
        activity.lookAhead(from: guidance?.step ?? place?.i ?? 0, in: f)
        update()
    }

    // MARK: The map

    /// "Back to where you are" has something to go to.
    var canGoBack: Bool { isTracking && camera.state != .on && !gpsOff && !gpsRough }

    /// The step the map looks at in place of them.
    private(set) var focus: StepFocus?
    /// A step on the map; nil: the map comes back to the traveller.
    func look(at f: StepFocus?) {
        guard let trip else { return }
        focus = f
        guard let f else {
            app.journeys.focusedPart = nil
            if camera.state != .on { camera.start() }
            return
        }
        app.journeys.focusedPart = trip.part(ofStep: f.step)
        camera.pause()
        if app.detent == .large { app.detent = .half }
        if let n = f.direction, case let all = trip.directions(f.step), all.indices.contains(n),
           !all[n].coordinates.isEmpty
        {
            app.map.fit(all[n].coordinates, maxZoom: 18.5)
        } else if f.platform, let at = trip.steps[f.step].depAt?.coordinate {
            app.map.show(at, zoom: 18)
        } else { app.map.fit(trip.coordinates(ofStep: f.step), maxZoom: 17) }
    }
    /// The trip has gone on, or the map is somebody else's: it stays where it is.
    func forgetFocus() {
        guard focus != nil else { return }
        showWhole()
    }
    /// No part of the trip stands out on the map any more, whoever chose it ("Done" in a station's 3D view does too).
    func showWhole() {
        focus = nil
        app.journeys.focusedPart = nil
    }

    /// The vehicles of the ride under way and the next, at any zoom; the one they are on is ringed.
    private func watchVehicles(_ f: TripFollower, now: Double) {
        guard f.isLive(now: now),
              f.track?.arrived != true else { planVehicle(f, isOver: true, now: now); return live.watch(trips: nil) }
        let from = f.progress(now: now)?.i ?? 0
        let rides = f.trip.steps.indices.filter { $0 >= from && f.trip.steps[$0].kind == .ride }.prefix(2)
        // (out of sight too, where no vehicles are asked for: its place makes the times that are said there)
        planVehicle(f, now: now)
        guard !isHidden else { return live.watch(trips: nil) }
        let keys = Set(rides.compactMap { f.trip.vehicle(ofRide: f.trip.steps[$0].ride!, now: now) })
        // Both rides where the engine answers for so large a box; else the one under way comes first.
        var box = LiveBox.watched(rides.map { f.trip.steps[$0].path })
        if box == nil, let p = f.position ?? app.location.location?.coordinate {
            // (in steps, so that it is not asked for anew with every fix)
            let lat = (p.latitude * 20).rounded() / 20, lon = (p.longitude * 20).rounded() / 20
            box = LiveBox(south: lat - 0.12, west: lon - 0.18, north: lat + 0.12, east: lon + 0.18)
        }
        live.watch(trips: keys.isEmpty ? nil : keys, view: box)
        let mine = f.activeTrack(now: now)
            .flatMap { t in f.trip.steps[t.i].kind == .ride && t.missed == nil && f.isBoarded(
                t,
                now: now
            ) ? f.trip.vehicle(ofRide: f.trip.steps[t.i].ride!, now: now) : nil }
            ?? live.own.id.flatMap { keys.contains($0) ? $0 : nil }
        if live.mineKey != mine { live.mineKey = mine }
    }

    #if DEBUG
        /// For the scene of the question.
        func pretendOffer() {
            isPretending = true
            offer = follower.map { RideOfferText($0.trip.journey, trip: .init(), which: .another, on: $0, now: now) }
        }
        @ObservationIgnored private var isPretending = false
        /// What the sensors would say of somebody who walks through a station (a simulator has none).
        @ObservationIgnored var pretendedReading: StationProgress.Reading?
        /// As if in a tunnel.
        @ObservationIgnored var isPretendingOffline = false
        /// As if the app had been ended on the way; `isGone`: and the journey were not found again.
        func pretendLeftOff(isGone gone: Bool = false) {
            guard let k = kept else { return }
            let rules = reminders.rules
            stop()
            reminders.rules = rules
            (leftOff, isGone) = (k, gone)
            app.popToRoot()
        }
    #else
        private let isPretending = false
    #endif
}
