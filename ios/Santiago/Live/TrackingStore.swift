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
    private(set) var mapWays: [Int: [CLLocationCoordinate2D]] = [:]
    /// "Looks like you're on the 12 to Bern".
    private(set) var offer: RideOfferText?
    /// "Have you been to …?", before a new way leaves a via out.
    private(set) var question: ViaQuestion?
    private(set) var isReplanning = false
    /// The vias they have changed to, until the way by them is there or it stays as it was.
    private(set) var comingVias: [JourneyVia]?
    /// What the trip goes through from here on, with a change that is still being planned.
    var vias: [JourneyVia] { comingVias ?? own?.vias ?? [] }
    /// The journey that was followed when the app was ended: go on with it?
    private(set) var leftOff: KeptTrip?
    /// They wanted to, but it is not offered any more: its alarms are all that is left of it.
    private(set) var isGone = false

    struct StaleTimes: Equatable { var text: String, isOffline: Bool }
    struct ViaQuestion: Identifiable { var id: Int; var via: String; fileprivate var answer: (Bool) -> Void }

    var isTracking: Bool { journeyID != nil }
    /// On a ride of the journey that is followed.
    var isAboard: Bool { follower.flatMap { f in f.activeTrack(now: now).map { f.trip.steps[$0.i].kind == .ride && f.isBoarded($0, now: now) } } == true }
    /// Something is asked over the map (`TripQuestions`).
    var isAsking: Bool { leftOff != nil || question != nil || offer != nil }
    /// GPS is not available (denied or restricted): the trip is followed by its timetable.
    var gpsOff: Bool { !app.location.isAuthorized }
    /// The app may know only roughly where they are: a fix says nothing of the way.
    var gpsRough: Bool { app.location.isAuthorized && !app.location.isPrecise }
    let camera: FollowCamera

    // MARK: Internals

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let live: LiveVehiclesStore
    @ObservationIgnored private let reminders: ReminderCenter
    /// The engine's clock (shared with the vehicles): the times of the trip are the engine's.
    @ObservationIgnored private let clock: EngineClock
    @ObservationIgnored private let engine: JourneyEngine
    @ObservationIgnored private(set) var follower: TripFollower?
    @ObservationIgnored private let activity = TripActivity()
    @ObservationIgnored private var watch: WalkWatch?
    @ObservationIgnored private var ride = RideWatch()
    /// The journey as it was planned: what the map draws where nothing has moved.
    @ObservationIgnored private var planned: JourneyTimeline?
    /// The trip as it was started: a new way is planned from this, whatever is on the timetable page meanwhile.
    @ObservationIgnored private(set) var own: FollowedTrip?
    /// The one of the journey left off, for when that starts again: the page has it from a place, not from where they are.
    @ObservationIgnored private var resumed: (id: String, trip: FollowedTrip)?
    /// The journeys followed since "Start": a screen of the first still shows the one planned on from it.
    @ObservationIgnored private var ids: Set<String> = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let tasks = OneByOne()
    @ObservationIgnored private var nextPoll: ContinuousClock.Instant?
    /// Counts the sessions: an answer for an earlier one is not for this one.
    @ObservationIgnored private var session = 0
    /// Counts the journeys followed, also those planned on from another: an answer for the one before is not for this one.
    @ObservationIgnored private var round = 0
    @ObservationIgnored private let defaults: UserDefaults
    /// The followed journey as it is kept on the device; from its start on, for the sheet may be on another trip later.
    @ObservationIgnored private var kept: KeptTrip?
    /// The journey left off is being looked for. Ending it, or starting another one, ends that too.
    @ObservationIgnored private var isResuming = false
    /// "Find another way" on a notification, with the app ended: as soon as the journey is followed again …
    @ObservationIgnored private var wantsAnotherWay = false
    /// … and they are found, or at this time.
    @ObservationIgnored private var anotherWayBy: Double?
    @ObservationIgnored private let online: () -> Bool
    @ObservationIgnored var network = NetworkWatch()
    @ObservationIgnored private let reopen: (SharedJourney) async -> JourneyStore.Reopened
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
    @ObservationIgnored private var feel = TripFeel()
    /// The trips near them that were asked for lately, by key.
    @ObservationIgnored private var near: [String: RideWatch.NearTrip] = [:]
    /// The app is out of sight.
    @ObservationIgnored private(set) var isHidden = false
    @ObservationIgnored private var keepsScreenOn = false { didSet { if keepsScreenOn != oldValue { StayAwake.set(keepsScreenOn, for: self) } } }

    /// - Parameters:
    ///   - reopen: finds a kept journey again
    ///   - stationWays: the ways through the 3D stations
    ///   - online: whether the phone has a network
    init(app: AppModel, live: LiveVehiclesStore, reminders: ReminderCenter, clock: EngineClock = EngineClock(), engine: JourneyEngine? = nil,
         defaults: UserDefaults = .standard, reopen: ((SharedJourney) async -> JourneyStore.Reopened)? = nil,
         stationWays: ((Set<StationAsk>) async -> [StationAsk: StationWay])? = nil, online: (() -> Bool)? = nil) {
        (self.app, self.live, self.reminders, self.clock, self.defaults) = (app, live, reminders, clock, defaults)
        self.engine = engine ?? JourneyEngine(app.kante)
        self.reopen = reopen ?? { await app.journeys.reopen($0) }
        self.stationWays = stationWays ?? { await app.journeys.ways($0) }
        self.online = online ?? { app.journeys.isOnline }
        camera = FollowCamera(app: app)
        reminders.heard = { [weak self] in self?.heard() }
        camera.here = { [weak self] in self.flatMap { s in s.follower?.here(now: s.now) } }
        camera.place = { [weak self] in self.flatMap { s in s.follower?.hereByClock(now: s.now) } }
        camera.course = { [weak self] in self.flatMap { s in s.follower?.course.fresh(now: s.now * 1000) } }
    }

    /// The trip's clock.
    var now: Double { clock.now() }
    /// The rides a position has shown them on, and the first step whose boarding is still ahead.
    private(set) var riding: Set<Int> = []
    private(set) var firstUnboarded = 0
    private var settings: Settings { app.settings.settings }
    /// How they walk and change, by the settings as they are now.
    var walking: TripFollower.Options { .init(walkKmh: settings.walkKmh, plan: settings.planOptions, extraMin: settings.extraChangeMin) }

    // MARK: Start and stop

    /// Whether a screen for journey `id` shows what is followed now. (The journey can have another id on the list by now: its live times gave it one.)
    func follows(_ id: String) -> Bool { ids.contains(id) || (isTracking && app.journeys.journey(id: id).map(app.journeys.isFollowed) == true) }
    /// "Start" on journey `j` of the list: the trip's page as it is where it is followed already, else it is followed from now on.
    func open(_ j: Journey) {
        if let journeyID, app.journeys.isFollowed(j) { app.showGuide(journeyID) } else { Haptics.play(.start); app.open(.tracking(j.id)) }
    }

    /// Starts following a journey (the one followed already goes on as it was).
    func start(journeyID id: String) {
        guard !follows(id), let j = app.journeys.journey(id: id), let t = app.journeys.timelines[j.id] else { return }
        stop()
        session += 1
        anotherWayBy = wantsAnotherWay && leftOff == nil && !isResuming ? now + Self.findS : nil // (not for another one than that)
        (leftOff, isGone, isResuming, wantsAnotherWay, feel) = (nil, false, false, false, TripFeel())
        reminders.run(reminders.rules.dropSnoozed(of: t))
        own = resumed?.id == id ? resumed?.trip : app.journeys.followed(id)
        resumed = nil
        begin(TripFollower(t, options: walking, destination: own?.to.coordinate, startsElsewhere: own?.startsHere == false), id: j.id)
        ids.insert(id)
        for l in app.location.recentFixes { note(l) } // (where they are is known already)
        app.location.onFix = { [weak self] l in self?.fix(l) }
        app.location.start()
        tick()
        camera.start()
        Task { [reminders, wantsNotices] in
            if wantsNotices { await reminders.allow() }
            await reminders.removeStrays()
        }
    }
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
        (follower, planned, watch) = (f, f.trip, WalkWatch(f.trip))
        ids.insert(id)
        journeyID = id
        app.journeys.followedID = id
        (drawnVersion, nextPoll, tripAt) = (nil, nil, 0)
        round += 1
        for name in ["trips", "walk", "walks", "stations", "look", "offer"] { tasks.cancel(name) }
        dropLateWays()
        ride.replanned()
        trip = f.trip
        kept = KeptTrip(journey: app.journeys.keepable(f.trip, of: own), end: f.trip.end, trip: own)
        kept?.keep(defaults)
        // (the planner may not have had the ways through the stations yet: its walks are this trip's own from here on)
        let walks = f.trip.steps.indices.filter { f.trip.steps[$0].isFoot && !f.trip.steps[$0].isStations }
        run("stations") { [weak self] isMine in await self?.goThroughStations(walks, isMine) }
        goRound()
    }

    // MARK: After the app was ended

    /// So long is a position waited for before another way is looked for.
    private static let findS = 10.0

    /// The app was started, or is back in front: a journey was followed when it ended, and is not over. Its alarms stay until they say whether it goes on.
    func lookBack() {
        guard !isTracking, !isResuming else { return }
        guard let k = leftOff ?? KeptTrip(defaults), k.isUnderWay(now: now) else { return forget() }
        if leftOff == nil { leftOff = k }
    }
    /// It goes on. Where it is not found, its alarms stay.
    /// - Parameter findsAnotherWay: with another way from where they are
    func resume(findsAnotherWay: Bool = false) {
        guard !isTracking else { return }
        if findsAnotherWay { wantsAnotherWay = true }
        guard !isResuming else { return }
        guard let k = leftOff ?? KeptTrip(defaults), k.isUnderWay(now: now) else { return forget() }
        (leftOff, isGone, isResuming) = (nil, false, true)
        Task {
            let found = await reopen(k.journey)
            guard isResuming else { return } // (ended, or another one started meanwhile)
            isResuming = false
            switch found {
            case .found(let j):
                resumed = k.trip.map { (j.id, $0) }
                app.open(.tracking(j.id))
            case .gone: (leftOff, isGone) = (k, true)
            case .unanswered: leftOff = k // (it can be tried again)
            }
        }
    }
    /// It is over for them: its alarms too.
    func forget() {
        guard !isTracking else { return }
        KeptTrip.forget(defaults)
        (leftOff, isGone, isResuming, wantsAnotherWay) = (nil, false, false, false)
        reminders.run(reminders.rules.stop())
        Task { [reminders] in await reminders.removeStrays() }
    }

    /// The journey is followed no more: background location and the reminders for getting off end, the map is the traveller's again.
    func stop() {
        guard journeyID != nil else { return }
        activity.end(hasArrived: arrivedAt != nil, tripEnd: trip?.end ?? 0, now: now)
        session += 1
        loop?.cancel()
        tasks.cancelAll()
        dropLateWays()
        (loop, follower, planned, watch, own, near) = (nil, nil, nil, nil, nil, [:])
        (ids, ride, arrivedAt, feel) = ([], RideWatch(), nil, TripFeel())
        (journeyID, trip, guidance, place, offer, question, stale) = (nil, nil, nil, nil, nil, nil, nil)
        (share, isByPosition, isArrived, isReplanning, wantsReplan) = (0, false, false, false, false)
        (currentStep, mapProgress, mapWays) = (nil, nil, [:])
        (riding, firstUnboarded, anotherWayBy, network, comingVias) = ([], 0, nil, NetworkWatch(), nil)
        forgetFocus()
        app.journeys.followedID = nil
        app.location.onFix = nil
        app.location.setTracking(.off)
        keepsScreenOn = false
        kept = nil
        KeptTrip.forget(defaults)
        reminders.run(reminders.rules.stop())
        live.watch(trips: nil)
        live.mineKey = nil
        camera.stop()
    }

    // MARK: Fixes and time

    private func fix(_ l: CLLocation) {
        note(l)
        update()
    }
    private func note(_ l: CLLocation) {
        guard var fix = LiveFix(l) else { return }
        // (its time as the trip's clock has it)
        fix.time += (now - AppClock.now.timeIntervalSince1970) * 1000
        if let ask = follower?.note(fix, now: now) { walk(ask) }
    }

    private func tick() {
        guard follower != nil else { return }
        follower!.options = walking // (step-free, say, chosen on the way counts at once)
        if let ask = follower!.follow(now: now) { walk(ask) }
        // (out of the tunnel: at once, or as soon as what was asked for in it has come to an end)
        let t = ContinuousClock.now
        network.look(isOnline: online(), at: t)
        if network.isDue(at: t) || nextPoll.map({ t >= $0 }) ?? true { poll() }
        update()
        if let by = anotherWayBy, let f = follower, gpsOff || now >= by || f.surePlace(now: now).here != nil {
            anotherWayBy = nil
            replan()
        }
    }

    /// Tells everybody what has come of the last fix, second or answer.
    private func update(isNews: Bool = false) {
        guard let f = follower, let journeyID else { return }
        let now = now
        if f.track?.arrived == true, f.arrivedForGood { arrivedAt = arrivedAt ?? now } else { arrivedAt = nil }
        if f.isOver(arrivedAt: arrivedAt, now: now) { return stop() }
        app.location.setTracking(f.gpsMode(isHidden: isHidden, isPrecise: app.location.isPrecise, now: now))
        keepsScreenOn = f.keepsScreenOn(isSaving: ProcessInfo.processInfo.isLowPowerModeEnabled, now: now)

        let g = f.guidance(now: now, edges: edges), at = f.progress(now: now), step = place?.i
        if guidance != g { guidance = g }
        set(\.wantsReplan, g?.replan == true)
        if place != at { place = at }
        if currentStep != at?.i { forgetFocus() }
        set(\.currentStep, at?.i)
        set(\.isByPosition, f.activeTrack(now: now) != nil)
        set(\.isArrived, f.track?.arrived == true)
        set(\.stale, staleTimes(f, now: now))
        set(\.riding, f.riding)
        set(\.firstUnboarded, f.firstUnboarded(now: now))
        set(\.share, (f.share(now: now) * 500).rounded() / 500)
        if drawnVersion != f.version, let planned { (drawnVersion, mapWays) = (f.version, f.mapWays(planned: planned)) }
        set(\.mapProgress, f.mapProgress(now: now))
        // (its times move with every fix on a rerouted walk: for the list every few seconds are enough)
        if isNews || step != at?.i || now - tripAt > 10 {
            tripAt = now
            trip = f.trip
            app.journeys.followedID = journeyID
            app.journeys.followed(f.trip)
            if let k = kept, abs(f.trip.end - k.end) >= 60 {
                kept?.end = f.trip.end
                kept?.keep(defaults)
            }
        }
        reminders.run(reminders.rules.syncStops(f, wanted: wantsNotices, isBlind: gpsOff, now: now))
        reminders.run(reminders.rules.following(f.trip, journey: kept?.journey, isLive: f.isLive(now: now), wanted: wantsNotices, now: now))
        tell(g, f)
        // (a ride is missed by the clock and their place too, without an answer of the engine)
        reminders.run(reminders.rules.changed(f, isHidden: isHidden, wanted: settings.tripNotice, now: now))
        if let g {
            if settings.tripNotice { activity.show(f, g, stale: stale?.text, now: now, isVisible: !isHidden) } else { activity.end() }
        }
        watchVehicles(f, now: now)
        lookForAnotherRide()
    }
    /// (while they are asked for the page waits with saying so, but what it says stays until they have come)
    private func staleTimes(_ f: TripFollower, now: Double) -> StaleTimes? {
        guard f.track?.arrived != true else { return nil }
        let isOffline = network.isOffline(at: .now)
        return f.trip.stale(now: Date(timeIntervalSince1970: now), offline: isOffline, asking: stale == nil && tasks.isRunning("trips")).map { StaleTimes(text: $0, isOffline: isOffline) }
    }
    private func set<V: Equatable>(_ key: ReferenceWritableKeyPath<TrackingStore, V>, _ v: V) { if self[keyPath: key] != v { self[keyPath: key] = v } }

    /// Which end of the bus to leave by is read from the stop's own boarding points.
    private func edges(_ stop: Kante_V1_StopCall) -> [PlatformEdge] {
        Int(stop.uic).flatMap { (app.stops as? StopStore)?.index?.pack.stop(uic: $0) }?.edges ?? []
    }

    /// The app goes out of sight, or comes back.
    func setHidden(_ on: Bool) {
        guard on != isHidden else { return }
        isHidden = on
        app.location.setInFront(!on)
        guard let f = follower else { return }
        if on { reminders.rules.hidden(f, now: now) } else {
            reminders.run(reminders.rules.shown())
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
        if let g = guidance, g.action == .alight { feel.heard(g) }
    }

    /// The app's language was changed: what is booked, and the buttons, in the new one.
    func relabel() {
        reminders.relabel()
        guard let f = follower else { return }
        reminders.run(reminders.rules.syncStops(f, wanted: wantsNotices, isAnew: true, isBlind: gpsOff, now: now))
        // (the directions through a station are written once, in the language of then; a walk from where they stood is the engine's)
        let walks = f.trip.steps.indices.filter { f.trip.steps[$0].isFoot && f.trip.steps[$0].reroute == nil }
        dropLateWays() // (in the language of then, as those under way)
        run("stations", isLater: true) { [weak self] isMine in await self?.goThroughStations(walks, isMine) }
    }

    // MARK: Live times

    /// Runs `work` for this journey, one of each name at a time.
    private func run(_ name: String, isLater: Bool = false, _ work: @escaping (_ isMine: @escaping () -> Bool) async -> Void) {
        let mine = (session: session, round: round)
        tasks.run(name, isLater: isLater) { [weak self] in
            await work { [weak self] in self?.session == mine.session && self?.round == mine.round && !Task.isCancelled }
        }
    }
    /// Looks for the journey to go on with, for this session: "Update route" and "Replan" lead to another journey themselves, and the later
    /// choice wins.
    private func findWay(_ work: @escaping (_ isMine: @escaping () -> Bool) async -> Void) {
        let mine = session
        tasks.run("way", isLater: true) { [weak self] in await work { [weak self] in self?.session == mine && !Task.isCancelled } }
    }

    private func poll() {
        guard let f = follower, !tasks.isRunning("trips") else { return }
        nextPoll = .now + .seconds(JourneyTimeline.pollS)
        network.asked(at: .now)
        let asks = f.trip.toAsk(now: now), engine = engine
        guard !asks.isEmpty else { return }
        run("trips") { [weak self] isMine in
            let answers = await Self.all(asks) { a in try? await engine.trip(.with { $0.id = a.trip; $0.date = a.date }) }
            guard isMine(), let self, follower != nil else { return }
            if answers.contains(where: { $0.1 != nil }) { network.answered() }
            _ = follower!.took(answers.map { (ask: $0.0, trip: $0.1) }, now: now)
            update(isNews: true)
            // (beside the live times: the next ones never wait for a walk)
            hasMoved = true
            run("walks") { [weak self] isMine in
                while let self, isMine(), hasMoved {
                    hasMoved = false
                    await routeAgain(isMine)
                }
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
        let current = Dictionary(uniqueKeysWithValues: was.walkRequests(asks.map(\.step), now: now).map { ($0.step, $0.request) })
        let still = zip(asks, answers).filter { a, _ in
            was.isSameWalk(a.step, as: f) && current[a.step]?.from == a.request.from && current[a.step]?.to == a.request.to
        }
        guard !still.isEmpty else { return }
        follower!.rewalked(still.map { (step: $0.step, walk: $1.1) }, watch: &watch!, now: now)
        // (there is another time for the change since it was asked for)
        for (a, _) in still where was.trip.steps[a.step].reroute == nil && current[a.step]?.limitS != a.request.limitS { watch!.askAgain(a.step) }
        relaid()
    }

    /// Gives the walks `steps` the stations' own ways where there are any, and says which have one now.
    /// - Parameter limit: So many seconds are waited for them: a model that is not on the phone yet may take minutes. They are taken
    ///   whenever they come, where the walk is still the one asked for.
    @discardableResult
    private func goThroughStations(_ steps: [Int], within limit: Double? = nil, _ isMine: @escaping () -> Bool) async -> Set<Int> {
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
    private func take(_ ways: [StationAsk: StationWay], for asks: [(step: Int, ask: StationAsk)], within limit: Double? = nil, _ isMine: @escaping () -> Bool) async -> Set<Int> {
        guard isMine(), follower != nil, watch != nil else { return [] }
        let inside = follower!.took(asks.compactMap { a in ways[a.ask].map { (a.step, a.ask, $0) } }, prefs: stationPrefs, watch: &watch!, now: now)
        if !inside.isEmpty { relaid() }
        // (walking speed, language or platform changed while it was asked for: the answer was for before, and it is asked for as it is now)
        guard let f = follower else { return inside }
        let others = asks.filter { a in f.stationAsk(a.step, prefs: stationPrefs).map { $0 != a.ask } ?? false }.map(\.step).filter { !inside.contains($0) }
        return others.isEmpty ? inside : inside.union(await goThroughStations(others, within: limit, isMine))
    }
    /// The trip's lines are others now: looks where they are on them, and tells everybody.
    private func relaid() {
        if let ask = follower?.follow(now: now) { walk(ask) }
        update(isNews: true)
    }

    /// The walk from where they are, off the way.
    private func walk(_ ask: WalkAsk) {
        let engine = engine
        run("walk", isLater: true) { [weak self] isMine in
            var walk: Kante_V1_Walk?, refused = false
            do { walk = try await engine.walk(ask.request) } catch { refused = (error as? KanteError)?.reason == .refused }
            guard isMine(), let self, follower != nil else { return }
            if follower!.answered(ask, walk: walk, refused: refused, now: now) {
                watch?.took(ask.step, in: follower!.trip)
                feel.rerouted()
            }
            update(isNews: true)
        }
    }

    /// Asks for all at once; the answers in the order of the questions.
    private static func all<Q: Sendable, A: Sendable>(_ qs: [Q], _ ask: @escaping @Sendable (Q) async -> A) async -> [(Q, A)] {
        await withTaskGroup(of: (Int, A).self) { group in
            for (i, q) in qs.enumerated() { group.addTask { (i, await ask(q)) } }
            var out: [Int: A] = [:]
            for await (i, a) in group { out[i] = a }
            return qs.indices.compactMap { i in out[i].map { (qs[i], $0) } }
        }
    }

    // MARK: Another vehicle than planned

    private func lookForAnotherRide() {
        guard let f = follower, let own else { return }
        switch ride.check(f, isHidden: isHidden, now: now) {
        case .look(let l): run("look") { [weak self] isMine in await self?.look(l, isMine) }
        case .plan(let p):
            run("offer") { [weak self] isMine in
                guard let self else { return }
                let offer = try? await planOn(p, own)
                guard isMine(), let f = follower else { return }
                ride.planned(p, offer?.journey, on: f, now: now)
                showOffer()
            }
        case nil: break
        }
        showOffer()
    }
    private func showOffer() { if !isPretending, offer != ride.offer?.words { offer = ride.offer?.words } }

    private func planOn(_ p: RideWatch.Proposal, _ trip: FollowedTrip) async throws -> JourneyStore.OnboardOffer? {
        try await app.journeys.planOnboard(p.trip, at: Date(timeIntervalSince1970: p.at), lastSeq: p.match.lastSeq, nextSeq: p.match.nextSeq, of: trip)
    }

    private func look(_ l: RideWatch.Look, _ isMine: () -> Bool) async {
        let engine = engine
        guard let around = try? await app.kante.vehicles(.with { $0.bbox = OnboardModel.box(around: l.center, half: l.half).proto }), isMine() else {
            if isMine() { ride.looked(nil, now: now) }
            return
        }
        let picks = NearVehicles.pick(around.vehicles, near: l.center, heading: l.heading), at = now
        near = near.filter { at - $0.value.at <= 60 }
        let keys = picks.vehicles.map { (id: $0.tripID, date: $0.serviceDate, key: $0.tripKey) }.filter { near[$0.key] == nil }
        let got = await Self.all(keys) { k in try? await engine.trip(.with { $0.id = k.id; $0.date = k.date }) }
        guard isMine() else { return }
        for (k, t) in got { if let t { near[k.key] = .init(trip: t, at: now) } }
        let trips = picks.vehicles.compactMap { near[$0.tripKey] }
        ride.looked((trips, picks.crowded, picks.vehicles.count - trips.count), now: now)
    }

    /// "No, keep the route".
    func keepRoute() { ride.dismiss(); showOffer() }

    /// "Update route": plans on from the vehicle they are on.
    func takeOffer() {
        guard comingVias == nil, let o = ride.take() else { return }
        showOffer()
        askViasDone({ f, n, now in f.isViaDone(n, onBoard: true, now: now) }) { [weak self] been in self?.take(o, been: been) }
    }
    private func take(_ o: RideWatch.Offer, been: Int) {
        guard follower != nil, let own, !ride.isTaking else { return }
        let wasReplanning = isReplanning
        (ride.isTaking, isReplanning) = (true, false)
        let engine = engine, next = own.dropping(been)
        findWay { [weak self] isMine in
            // (the journeys "Replan" has asked for must not come on top of this one)
            if wasReplanning { await self?.app.journeys.settled() }
            guard isMine() else { return }
            var p = o.proposal
            if let fresh = try? await engine.trip(.with { $0.id = p.trip.tripID; $0.date = p.trip.serviceDate }), let self { (p.trip, p.at) = (fresh, now) }
            var offer: JourneyStore.OnboardOffer?, isDown = false
            do { offer = try await self?.planOn(p, next) } catch { isDown = (error as? KanteError)?.reason != .refused }
            guard isMine(), let self, let f = follower else { return }
            ride.isTaking = false
            guard let offer, RideWatch.isSensible(offer.journey, p.match, trip: p.key, on: f, now: now) else {
                app.journeys.say(isDown ? RideOfferText.failed : RideOfferText.tooLate((offer?.journey.rides.first?.line ?? ShownLine(p.trip.line, to: p.trip.headsign)).label), isDown ? .failure : .warning)
                return
            }
            app.journeys.say(RideOfferText.done, nil) // (felt as the new trip goes on)
            app.journeys.showOnboard(offer, of: next)
            goOn(offer.journey.id, for: next)
        }
    }

    // MARK: Another way

    /// "Replan": from where they are, leaving now. The journey followed stays until another one is there.
    func replan() {
        guard follower != nil, !isReplanning else { return }
        askViasDone({ f, n, now in f.isViaDone(n, now: now) || f.isAtVia(n, now: now) }) { [weak self] been in self?.replan(been: been) }
    }
    private func replan(been: Int) {
        guard follower != nil, let own, !isReplanning else { return }
        (isReplanning, ride.isTaking) = (true, false)
        findWay { [weak self] isMine in
            guard let self, let f = follower else { return }
            let journeys = app.journeys, at = f.surePlace(now: now)
            let next = own.ahead(on: f.trip, place: at.place, here: at.here, been: been, now: now)
            journeys.replan(next, isFromHere: at.here != nil)
            await followPlanned(next, isMine)
            if isMine() { isReplanning = false }
        }
    }
    /// With the journey the page is planning.
    private func followPlanned(_ next: FollowedTrip, _ isMine: () -> Bool) async {
        let journeys = app.journeys
        await journeys.settled()
        guard isMine(), !journeys.wentBack else { return } // (it has said so)
        if journeys.phase == .loaded, let id = journeys.selected?.id { goOn(id, for: next) } else { journeys.say(JourneyTrip.Message.stays) }
    }

    // MARK: Another via

    /// A stop on the way more, after those still ahead. What they rode past is not gone back to for it.
    func addVia(_ place: JourneyEnd) {
        guard let f = follower else { return }
        var been = 0
        if comingVias == nil { while f.isViaDone(been, now: now) { been += 1 } }
        var left = Array(vias.dropFirst(been))
        guard left.count < JourneyVia.most else { return }
        let gone = vias.prefix(been).map(\.place.title).joined(separator: ", ")
        left.put(place, isMore: true)
        changeVias(left)
        if been > 0 { app.journeys.say(String(localized: "\(gone) is behind you, so it was taken off the trip.")) }
    }

    /// Goes on by other vias, or with other stays: from the vehicle they are on, else from where they are (without a position: where they got off
    /// last), leaving now; before they set out, from where and when the trip starts. The journey followed stays until another one is there, and
    /// with its vias where there is none. A later change wins.
    func changeVias(_ vias: [JourneyVia]) {
        guard follower != nil, let own, vias.isValid, vias != self.vias else { return }
        // (a question asked meanwhile was of the vias before)
        asked += 1
        let wasReplanning = isReplanning
        (question, isReplanning, ride.isTaking, comingVias) = (nil, true, false, vias)
        findWay { [weak self] isMine in
            guard let self, let f = follower else { return }
            var next = own
            next.vias = vias
            if let on = f.aboard(now: now) {
                // (the journeys that were asked for before must not come on top of this one)
                if wasReplanning { await app.journeys.settled() }
                await follow(aboard: on, next, isMine)
            } else {
                let begun = now >= f.trip.start, here = begun ? f.surePlace(now: now).here : nil
                if let here { next.starts(at: here) } else if begun, let stop = f.gotOffAt(now: now) {
                    (next.from, next.startsHere) = (JourneyEnd(title: stop.stopName, at: stop.quay.pos.coordinate, kanteID: stop.quay.stationID), false)
                }
                app.journeys.replan(next, isFromHere: here != nil, at: begun ? JourneyTimeQuery() : own.query ?? JourneyTimeQuery(), staysWithoutWay: true)
                await followPlanned(next, isMine)
            }
            if isMine() { (isReplanning, comingVias) = (false, nil) }
        }
    }
    /// With the best journey from on board their vehicle.
    private func follow(aboard on: TripFollower.Aboard, _ next: FollowedTrip, _ isMine: () -> Bool) async {
        let journeys = app.journeys
        var offer: JourneyStore.OnboardOffer?, why: String?
        do {
            let trip = try await engine.trip(.with { $0.id = on.trip; $0.date = on.date })
            offer = try await journeys.planOnboard(trip, at: Date(timeIntervalSince1970: now), lastSeq: on.lastSeq, nextSeq: on.nextSeq, of: next)
        } catch { why = JourneyTrip.Message.viaTrouble(error) }
        guard isMine(), follower != nil else { return }
        guard let offer else { return journeys.say(why ?? JourneyTrip.Message.stays, .warning) }
        journeys.showOnboard(offer, of: next)
        goOn(offer.journey.id, for: next)
    }

    /// The same traveller on another journey.
    /// - Parameter trip: what is left of the trip; nil: as it was
    func goOn(_ id: String, for trip: FollowedTrip? = nil) {
        guard let f = follower, let t = app.journeys.timelines[id] else { return }
        if let trip { own = trip }
        feel = TripFeel(.success)
        reminders.run(reminders.rules.dropLeave(of: f.trip))
        begin(f.on(t), id: id)
        tick()
    }

    static let askS = 10.0
    /// Asks whether they have been at the vias where that may be so, from the first up to one where they have not been; no answer is no. `then`
    /// gets at how many they have.
    private func askViasDone(from n: Int = 0, _ mayBe: @escaping (TripFollower, _ n: Int, _ now: Double) -> Bool, then: @escaping (Int) -> Void) {
        // (an earlier question is of a choice they have changed)
        asked += 1
        question = nil
        guard let f = follower, mayBe(f, n, now) else { return then(n) }
        let via = f.trip.vias[n], id = asked, answer: (Bool) -> Void = { [weak self] yes in
            guard let self, question?.id == id else { return }
            question = nil
            if yes { askViasDone(from: n + 1, mayBe, then: then) } else { then(n) }
        }
        question = ViaQuestion(id: id, via: via.place.title, answer: answer)
        AccessibilityNotification.Announcement(String(localized: "Have you been to \(via.place.title)?")).post()
        Task {
            try? await Task.sleep(for: .seconds(Self.askS))
            answer(false)
        }
    }
    func answerVia(_ yes: Bool) { question?.answer(yes) }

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
        if app.detent == .full { app.detent = .mid }
        if let n = f.direction, case let all = trip.directions(f.step), all.indices.contains(n), !all[n].coordinates.isEmpty {
            app.map.fit(all[n].coordinates, maxZoom: 18.5)
        } else if f.platform, let at = trip.steps[f.step].depAt?.coordinate {
            app.map.show(at, zoom: 18.5, takes: 0.7)
        } else { app.map.fit(trip.coordinates(ofStep: f.step), maxZoom: trip.nearest(ofStep: f.step)) }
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
        guard !isHidden, f.isLive(now: now), f.track?.arrived != true else { return live.watch(trips: nil) }
        let from = f.progress(now: now)?.i ?? 0
        let rides = f.trip.steps.indices.filter { $0 >= from && f.trip.steps[$0].kind == .ride }.prefix(2)
        let keys = Set(rides.compactMap { f.trip.vehicle(ofRide: f.trip.steps[$0].ride!, now: now) })
        let pts = rides.flatMap { f.trip.steps[$0].path }
        var box = pts.isEmpty ? nil : LiveBox(south: pts.map(\.latitude).min()!, west: pts.map(\.longitude).min()!, north: pts.map(\.latitude).max()!, east: pts.map(\.longitude).max()!)
        if box?.isAskable != true, let p = f.position ?? app.location.location?.coordinate {
            // (in steps, so that it is not asked for anew with every fix)
            let lat = (p.latitude * 20).rounded() / 20, lon = (p.longitude * 20).rounded() / 20
            box = LiveBox(south: lat - 0.12, west: lon - 0.18, north: lat + 0.12, east: lon + 0.18)
        }
        live.watch(trips: keys.isEmpty ? nil : keys, view: box)
        let mine = f.activeTrack(now: now).flatMap { t in f.trip.steps[t.i].kind == .ride && t.missed == nil && f.isBoarded(t, now: now) ? f.trip.vehicle(ofRide: f.trip.steps[t.i].ride!, now: now) : nil }
        if live.mineKey != mine { live.mineKey = mine }
    }

    #if DEBUG
    /// For the scene of the question.
    func pretendOffer() {
        isPretending = true
        offer = follower.map { RideOfferText($0.trip.journey, trip: Kante_V1_Trip(), on: $0, now: now) }
    }
    @ObservationIgnored private var isPretending = false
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
