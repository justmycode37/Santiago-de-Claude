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
    /// Where on the journey they are, by GPS or else by the clock; whether it is GPS.
    private(set) var place: StepPlace?
    private(set) var isByPosition = false
    /// How far along the whole trip, 0…1.
    private(set) var share = 0.0
    private(set) var isArrived = false
    /// Live times and position are followed already (from half an hour before the start).
    private(set) var isLive = false
    private(set) var drawing = TripDrawing()
    /// "Looks like you're on the 12 to Bern".
    private(set) var offer: RideOfferText?
    /// "Have you been to …?", before a new way leaves the via out.
    private(set) var question: ViaQuestion?
    private(set) var isReplanning = false
    /// The journey that was followed when the app was ended: go on with it?
    private(set) var leftOff: KeptTrip?
    /// They wanted to, but it is not offered any more: its alarms are all that is left of it.
    private(set) var isGone = false

    struct ViaQuestion: Identifiable { var id: Int; var via: String; fileprivate var answer: (Bool) -> Void }

    var isTracking: Bool { journeyID != nil }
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
    /// The trip's destination: a new way goes there, whatever is on the sheet meanwhile.
    @ObservationIgnored private var to: AppPlace?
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
    @ObservationIgnored private let reopen: (SharedJourney) async -> JourneyStore.Reopened
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var arrivedAt: Double?
    @ObservationIgnored private var drawnVersion: Int?
    @ObservationIgnored private var tripAt = 0.0
    @ObservationIgnored private var said: Set<String> = []
    @ObservationIgnored private var cues: String?
    /// The trips near them that were asked for lately, by key.
    @ObservationIgnored private var near: [String: RideWatch.NearTrip] = [:]
    /// The app is out of sight.
    @ObservationIgnored private(set) var isHidden = false
    @ObservationIgnored private var keepsScreenOn = false { didSet { if keepsScreenOn != oldValue { StayAwake.set(keepsScreenOn, for: self) } } }

    /// - Parameter reopen: finds a kept journey again
    init(app: AppModel, live: LiveVehiclesStore, reminders: ReminderCenter, clock: EngineClock = EngineClock(), engine: JourneyEngine? = nil,
         defaults: UserDefaults = .standard, reopen: ((SharedJourney) async -> JourneyStore.Reopened)? = nil) {
        (self.app, self.live, self.reminders, self.clock, self.defaults) = (app, live, reminders, clock, defaults)
        self.engine = engine ?? JourneyEngine(app.kante)
        self.reopen = reopen ?? { await app.journeys.reopen($0) }
        camera = FollowCamera(app: app)
        reminders.heard = { [weak self] in self?.heard() }
        camera.here = { [weak self] in self?.cameraHere }
        camera.course = { [weak self] in self.flatMap { s in s.follower?.course.fresh(now: s.now * 1000) } }
    }

    /// The trip's clock.
    var now: Double { clock.now() }
    /// The rides a position has shown them on, and the first step whose boarding is still ahead.
    private(set) var riding: Set<Int> = []
    private(set) var firstUnboarded = 0
    private var settings: Settings { app.settings.settings }

    // MARK: Start and stop

    /// Whether a screen for journey `id` shows what is followed now.
    func follows(_ id: String) -> Bool { ids.contains(id) }

    /// Starts following a journey (the one followed already goes on as it was).
    func start(journeyID id: String) {
        guard !follows(id), let j = app.journeys.journey(id: id), let t = app.journeys.timelines[j.id] else { return }
        stop()
        session += 1
        anotherWayBy = wantsAnotherWay && leftOff == nil && !isResuming ? now + Self.findS : nil // (not for another one than that)
        (leftOff, isGone, isResuming, wantsAnotherWay) = (nil, false, false, false)
        if reminders.rules.leave?.isSnoozed == true { reminders.run(reminders.rules.dropLeave(of: t)) }
        to = app.to
        let options = TripFollower.Options(walkKmh: settings.walkKmh, plan: settings.planOptions, extraMin: settings.extraChangeMin)
        begin(TripFollower(t, options: options, destination: app.to?.coordinate, startsElsewhere: app.from != nil), id: j.id)
        ids.insert(id)
        for l in app.location.recentFixes { note(l) } // (where they are is known already)
        app.location.onFix = { [weak self] l in self?.fix(l) }
        app.location.start()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        tick()
        camera.start()
        Task { [reminders, wantsNotices] in
            if wantsNotices { await reminders.allow() }
            await reminders.removeStrays()
        }
    }
    /// What is said on the way is wanted, in one way or the other.
    private var wantsNotices: Bool { settings.tripNotice || settings.alightBuzz }

    /// Follows `f`, a journey just started or planned on from where they are.
    private func begin(_ f: TripFollower, id: String) {
        (follower, planned, watch) = (f, f.trip, WalkWatch(f.trip))
        ids.insert(id)
        journeyID = id
        app.journeys.followedID = id
        (drawnVersion, nextPoll, tripAt) = (nil, nil, 0)
        round += 1
        for name in ["trips", "look", "offer"] { tasks.cancel(name) }
        ride.replanned()
        trip = f.trip
        kept = KeptTrip(journey: app.journeys.keepable(f.trip), end: f.trip.end)
        kept?.keep(defaults)
    }

    // MARK: After the app was ended

    /// So long is a position waited for before another way is looked for.
    private static let findS = 10.0

    /// A journey is followed, or was when the app ended and is not over: the reminders are not the journeys' on show.
    var holdsTrip: Bool { isTracking || KeptTrip(defaults) != nil }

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
            case .found(let j): app.open(.tracking(j.id))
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
        (loop, follower, planned, watch, to, near) = (nil, nil, nil, nil, nil, [:])
        (ids, ride, arrivedAt, said, cues) = ([], RideWatch(), nil, [], nil)
        (journeyID, trip, guidance, place, offer, question) = (nil, nil, nil, nil, nil, nil)
        (share, isByPosition, isArrived, isLive, isReplanning, drawing) = (0, false, false, false, false, TripDrawing())
        (riding, firstUnboarded, anotherWayBy) = ([], 0, nil)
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
        if let ask = follower!.follow(now: now) { walk(ask) }
        if nextPoll.map({ ContinuousClock.now >= $0 }) ?? true { poll() }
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
        app.location.setHeading(!isHidden)
        keepsScreenOn = f.keepsScreenOn(now: now)

        let g = f.guidance(now: now, edges: edges), at = f.progress(now: now), step = place?.i
        if guidance != g { guidance = g }
        if place != at { place = at }
        set(\.isByPosition, f.activeTrack(now: now) != nil)
        set(\.isArrived, f.track?.arrived == true)
        set(\.isLive, f.isLive(now: now))
        set(\.riding, f.riding)
        set(\.firstUnboarded, f.firstUnboarded(now: now))
        set(\.share, (f.share(now: now) * 500).rounded() / 500)
        if drawnVersion != f.version, let planned { (drawnVersion, drawing.ways) = (f.version, f.mapWays(planned: planned)) }
        let p = f.mapProgress(now: now)
        if drawing.progress != p { drawing.progress = p }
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
        reminders.run(reminders.rules.syncStops(f, wanted: wantsNotices, now: now))
        reminders.run(reminders.rules.following(f.trip, journey: kept?.journey, isLive: f.isLive(now: now), wanted: wantsNotices, now: now))
        // (a ride is missed by the clock and their place too, without an answer of the engine)
        reminders.run(reminders.rules.changed(f, isHidden: isHidden, wanted: settings.tripNotice, now: now))
        if let g {
            tell(g, f)
            if settings.tripNotice { activity.show(f, g, now: now, isVisible: !isHidden) } else { activity.end() }
        }
        watchVehicles(f, now: now)
        lookForAnotherRide()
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
        if !on { app.location.setHeading(true) } // (also where the trip has ended out of sight)
        guard let f = follower else { return }
        if on { reminders.rules.hidden(f, now: now) } else {
            reminders.run(reminders.rules.shown())
            nextPoll = nil
            tick()
        }
    }

    // MARK: What is felt and read out

    /// Once per thing to do: a buzz and VoiceOver's word as their stop comes next, on trouble, on arriving; a tap as a walk's cue changes.
    private func tell(_ g: Guidance, _ f: TripFollower) {
        let isNext = TripReminders.isNext(g, hasAlarms: !reminders.isDenied, now: now)
        let key = isNext ? "alight|\(g.key)" : g.kind == .trouble || g.action == .arrived ? g.key : nil
        // (out of sight and with notifications off nothing can say it: kept until the app is back on screen)
        if let key, !(isNext && isHidden && reminders.isDenied), said.insert(key).inserted {
            // (in Low Power Mode the system lets nothing be felt)
            let isFelt = !isHidden && settings.alightBuzz && !ProcessInfo.processInfo.isLowPowerModeEnabled
            if isNext { reminders.run(reminders.rules.alight(f, g, isFelt: isFelt, now: now)) }
            if !isHidden {
                if !isNext || settings.alightBuzz { UINotificationFeedbackGenerator().notificationOccurred(g.action == .arrived ? .success : g.kind == .trouble ? .error : .warning) }
                AccessibilityNotification.Announcement(g.spoken).post()
            }
        }
        if g.kind != .trouble { said = said.filter { !$0.hasPrefix("off") } } // (off the route again: said again)
        if let cue = g.cue, cue != cues, !isHidden {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            AccessibilityNotification.Announcement(cue).post()
        }
        cues = g.cue
    }
    /// The alarm for their stop has sounded with the app on screen: no buzz for it as well once the position is back. (With a stop before
    /// theirs the buzz still comes, at that.)
    private func heard() {
        if let g = guidance, g.action == .alight { said.insert("alight|\(g.key)") }
    }

    /// The app's language was changed: what is booked, and the buttons, in the new one.
    func relabel() {
        reminders.relabel()
        if let f = follower { reminders.run(reminders.rules.syncStops(f, wanted: wantsNotices, isAnew: true, now: now)) }
    }

    // MARK: Live times

    /// Runs `work` for this journey, one of each name at a time.
    private func run(_ name: String, _ work: @escaping (_ isMine: @escaping () -> Bool) async -> Void) {
        let mine = (session: session, round: round)
        tasks.run(name) { [weak self] in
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
        let asks = f.trip.toAsk(now: now), engine = engine
        guard !asks.isEmpty else { return }
        run("trips") { [weak self] isMine in
            let answers = await Self.all(asks) { a in try? await engine.trip(.with { $0.id = a.trip; $0.date = a.date }) }
            guard isMine(), let self, follower != nil else { return }
            _ = follower!.took(answers.map { (ask: $0.0, trip: $0.1) }, now: now)
            update(isNews: true)
            await routeAgain(isMine)
        }
    }

    /// The walks that a moved platform or another time makes different.
    private func routeAgain(_ isMine: () -> Bool) async {
        guard let f = follower, let due = watch?.due(f.trip), !due.isEmpty else { return }
        let asks = f.walkRequests(due, now: now), version = f.version, engine = engine
        guard !asks.isEmpty else { return }
        let answers = await Self.all(asks.map(\.request)) { try? await engine.walk($0) }
        // (they left the way meanwhile, and are on another walk now)
        guard isMine(), follower?.version == version, watch != nil else { return }
        follower!.rewalked(zip(asks, answers).map { ($0.step, $1.1) }, watch: &watch!, now: now)
        update(isNews: true)
    }

    /// The walk from where they are, off the way.
    private func walk(_ ask: WalkAsk) {
        let mine = (session, round), engine = engine
        Task { [weak self] in
            var walk: Kante_V1_Walk?, refused = false
            do { walk = try await engine.walk(ask.request) } catch { refused = (error as? KanteError)?.reason == .refused }
            guard let self, (session, round) == mine, follower != nil else { return }
            if follower!.answered(ask, walk: walk, refused: refused, now: now) {
                watch?.took(ask.step, in: follower!.trip)
                if !isHidden { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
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
        guard let f = follower, app.to == nil || app.to == to else { return }
        switch ride.check(f, isHidden: isHidden, now: now) {
        case .look(let l): run("look") { [weak self] isMine in await self?.look(l, isMine) }
        case .plan(let p):
            run("offer") { [weak self] isMine in
                guard let self else { return }
                let offer = try? await planOn(p)
                guard isMine(), let f = follower else { return }
                ride.planned(p, offer?.journey, on: f, now: now)
                showOffer()
            }
        case nil: break
        }
        showOffer()
    }
    private func showOffer() { if !isPretending, offer != ride.offer?.words { offer = ride.offer?.words } }

    private func planOn(_ p: RideWatch.Proposal) async throws -> JourneyStore.OnboardOffer? {
        if app.to != to { app.to = to }
        return try await app.journeys.planOnboard(p.trip, at: Date(timeIntervalSince1970: p.at), lastSeq: p.match.lastSeq, nextSeq: p.match.nextSeq)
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
        guard let o = ride.take(), let f = follower else { return }
        showOffer()
        ask(f.isViaDone(onBoard: true, now: now)) { [weak self] gone in self?.take(o, isViaDone: gone) }
    }
    private func take(_ o: RideWatch.Offer, isViaDone: Bool) {
        guard follower != nil, !ride.isTaking else { return }
        let wasReplanning = isReplanning
        (ride.isTaking, isReplanning) = (true, false)
        if isViaDone { app.journeys.via = nil }
        let engine = engine
        findWay { [weak self] isMine in
            // (the journeys "Replan" has asked for must not come on top of this one)
            if wasReplanning { await self?.app.journeys.settled() }
            guard isMine() else { return }
            var p = o.proposal
            if let fresh = try? await engine.trip(.with { $0.id = p.trip.tripID; $0.date = p.trip.serviceDate }), let self { (p.trip, p.at) = (fresh, now) }
            var offer: JourneyStore.OnboardOffer?, isDown = false
            do { offer = try await self?.planOn(p) } catch { isDown = (error as? KanteError)?.reason != .refused }
            guard isMine(), let self, let f = follower else { return }
            ride.isTaking = false
            guard let offer, RideWatch.isSensible(offer.journey, p.match, trip: p.key, on: f, now: now) else {
                app.journeys.say(isDown ? RideOfferText.failed : RideOfferText.tooLate((offer?.journey.rides.first?.line ?? ShownLine(p.trip.line, to: p.trip.headsign)).label))
                return
            }
            app.journeys.say(RideOfferText.done)
            app.journeys.showOnboard(offer)
            goOn(offer.journey.id)
        }
    }

    // MARK: Another way

    /// "Replan": from where they are, leaving now. The journey followed stays until another one is there.
    func replan() {
        guard let f = follower, !isReplanning else { return }
        ask(f.isViaDone(now: now)) { [weak self] gone in self?.replan(isViaDone: gone) }
    }
    private func replan(isViaDone: Bool) {
        guard let f = follower, let journeyID, !isReplanning else { return }
        (isReplanning, ride.isTaking) = (true, false)
        findWay { [weak self] isMine in
            guard let self else { return }
            let journeys = app.journeys, at = f.surePlace(now: now)
            if app.to != to { app.to = to }
            journeys.replan(journeyID, place: at.place, here: at.here, isViaDone: isViaDone)
            await journeys.settled()
            guard isMine() else { return }
            isReplanning = false
            if journeys.wentBack { return } // (it has said so)
            if journeys.phase == .loaded, let id = journeys.selected?.id { goOn(id) } else { journeys.say(JourneyTrip.Message.stays) }
        }
    }

    /// The same traveller on another journey.
    func goOn(_ id: String) {
        guard let f = follower, let t = app.journeys.timelines[id] else { return }
        said = []
        reminders.run(reminders.rules.dropLeave(of: f.trip))
        begin(f.on(t), id: id)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        tick()
    }

    static let askS = 10.0
    /// Asks whether they have been at the via where that may be so; no answer is no.
    private func ask(_ isNeeded: Bool, then: @escaping (Bool) -> Void) {
        // (an earlier question is of a choice they have changed)
        asked += 1
        question = nil
        guard isNeeded, let via = follower?.trip.via else { return then(false) }
        let id = asked, answer: (Bool) -> Void = { [weak self] yes in
            guard let self, question?.id == id else { return }
            question = nil
            then(yes)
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

    private var cameraHere: FollowCamera.Here? {
        let now = now
        guard let f = follower, f.isLive(now: now), f.hasPosition(now: now), let p = f.shownPosition(now: now) else { return nil }
        var here = FollowCamera.Here(position: p)
        guard let h = f.heading(now: now), let t = f.track else { return here }
        (here.onRide, here.bearing) = (h.onRide, h.bearing)
        let st = f.trip.steps[t.i]
        if h.onRide, let a = st.depAt?.coordinate, let b = st.arrAt?.coordinate { here.span = (LiveGeo.distM(a, b), st.stopAt.count) }
        return here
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
