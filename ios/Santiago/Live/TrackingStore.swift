import CoreLocation
import MapKit
import Observation
import SwiftUI
import UIKit

/// Following a journey (src/app/tracking.ts, walk-reroute.ts, follow-cam.ts): from "Start" until the traveller stops, each GPS fix is
/// filtered and snapped onto the trip, the rides' own trips are asked for every 30 s (live times, platforms, where the vehicle is), a
/// walk the traveller has left is asked again from where they are, and the map follows them, turned the way they face.
///
/// The journey is copied when tracking starts (`TripPlan`): the planner may plan again meanwhile; this keeps its own live times.
@Observable
final class TrackingStore {
    // MARK: What the screen reads

    private(set) var journeyID: String?
    private(set) var plan: TripPlan?
    /// Where GPS has you on the trip, nil before it has said or while the trip is not under way.
    private(set) var track: TrackState?
    /// Where you are shown: GPS, else (a while without a fix on board) the vehicle, else the clock.
    private(set) var place: TripPlace?
    private(set) var status: TripStatus?
    /// Unix seconds, moved on every second.
    private(set) var now = Date().timeIntervalSince1970
    /// Where the filtered GPS puts you.
    private(set) var position: CLLocationCoordinate2D?
    /// The map follows you; false once you have moved it (and "Back to where you are" says so).
    private(set) var following = true
    /// A walk was rerouted: its lines as now (by step index), drawn over the planned ones.
    private(set) var rerouted: [Int: [CLLocationCoordinate2D]] = [:]
    /// The plan's lines changed (a reroute): the version the tracker measures on.
    private(set) var version = 0
    /// GPS is not available (denied or restricted): the trip is followed by its timetable.
    var gpsOff: Bool { !app.location.isAuthorized }

    var isTracking: Bool { journeyID != nil }

    // MARK: Internals

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let live: LiveVehiclesStore
    /// The engine's clock (shared with the vehicles): the times of the trip are the engine's.
    @ObservationIgnored private let clock: EngineClock
    @ObservationIgnored private var tracker = TripTracker()
    @ObservationIgnored private var filter = GpsFilter()
    @ObservationIgnored private var course = CourseTracker()
    @ObservationIgnored private var reroute = WalkReroute()
    @ObservationIgnored private var trips: [String: FetchedTrip] = [:]
    @ObservationIgnored private var lastFix: LiveFix?
    @ObservationIgnored private var lastFixAt = Date.distantPast
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var tripsTask: Task<Void, Never>?
    @ObservationIgnored private var walkTask: Task<Void, Never>?
    @ObservationIgnored private var lastTripsFetch = Date.distantPast
    @ObservationIgnored private var lastCameraHeading: Double?
    @ObservationIgnored private var lastCameraMove = Date.distantPast
    /// What the camera was last put at.
    @ObservationIgnored private var lastCamera: (centre: CLLocationCoordinate2D, distance: Double)?
    /// The first move of a session (or "Back to where you are") may take the camera from where the traveller left it.
    @ObservationIgnored private var takeCamera = true
    /// Counts the sessions: an answer for an earlier one is not for this one.
    @ObservationIgnored private var session = 0
    /// Background location and the awake screen are on (only while the trip is under way and not arrived for good).
    @ObservationIgnored private var keepingAwake = false
    @ObservationIgnored private var alerted: Set<String> = []
    @ObservationIgnored private var shownKm: [Int: Double] = [:]

    static let tripsEvery = 30.0
    static let tickSeconds = 1.0

    init(app: AppModel, live: LiveVehiclesStore, clock: EngineClock = EngineClock()) {
        self.app = app
        self.live = live
        self.clock = clock
    }

    // MARK: Session

    /// Starts following a journey (again: the same one goes on as it was).
    func start(journeyID id: String) {
        if journeyID == id { return }
        stop()
        session += 1
        lastTripsFetch = .distantPast
        guard let journey = app.journeys.journey(id: id) else { return }
        let name = app.journeys.plannedTo?.name ?? app.to?.name ?? ""
        plan = TripPlan(journey: journey, destinationName: name)
        journeyID = id
        following = true
        version = 0
        rerouted = [:]
        tracker.reset()
        filter.reset()
        course.reset()
        reroute.reset()
        trips = [:]
        alerted = []
        shownKm = [:]
        track = nil
        place = nil
        position = nil
        lastCameraHeading = nil
        takeCamera = true
        lastCamera = nil
        live.stopFollowing() // (one thing follows at a time)
        live.cameraTaken = true
        TrackNotifier.requestPermission()
        app.location.onFix = { [weak self] l in self?.noteFix(l) }
        app.location.start()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(Self.tickSeconds))
            }
        }
        tick()
    }

    /// Stops: the screen may stay awake no more, background location is off, the map is the traveller's again.
    func stop() {
        guard journeyID != nil else { return }
        loop?.cancel()
        tripsTask?.cancel()
        walkTask?.cancel()
        loop = nil
        tripsTask = nil
        walkTask = nil
        journeyID = nil
        plan = nil
        track = nil
        place = nil
        status = nil
        position = nil
        rerouted = [:]
        trips = [:]
        // the map the traveller gets back is north-up and flat again (where it follows them, tilted and turned)
        if following, let cam = app.camera.camera {
            withAnimation(.easeInOut(duration: 0.8)) {
                app.camera = .camera(MapCamera(centerCoordinate: cam.centerCoordinate, distance: cam.distance, heading: 0, pitch: 0))
            }
        }
        keepAwake(false)
        TrackNotifier.clear()
        app.location.onFix = nil
        live.watch(trips: nil)
        live.mineKey = nil
        live.cameraTaken = false
        tracker.reset()
    }

    /// Background location (and the screen awake) while the trip is under way, not before it starts or after you have arrived.
    private func keepAwake(_ on: Bool) {
        guard on != keepingAwake else { return }
        keepingAwake = on
        UIApplication.shared.isIdleTimerDisabled = on
        app.location.setTracking(on)
    }

    /// Takes the camera back (the traveller moved the map; "Back to where you are").
    func follow() {
        following = true
        takeCamera = true
        lastCamera = nil
        live.stopFollowing()
        live.cameraTaken = true
        lastCameraHeading = nil
        lastCameraMove = .distantPast
        moveCamera(animated: true)
    }

    /// "Replan": from where you are now, to the same destination. Tracking ends; the journeys planned again are shown.
    func replanFromHere() {
        stop()
        app.from = nil
        app.journeys.plan()
        app.path = [.journeys]
    }

    // MARK: A fix

    private func noteFix(_ location: CLLocation) {
        guard plan != nil, let fix = LiveFix(location) else { return }
        lastFix = fix
        lastFixAt = Date()
        course.note(fix)
        let est = filter.update(fix)
        guard est.taken || est.raw else { return }
        position = est.coordinate
        evaluate(est, fix: fix)
        refresh()
        if following { moveCamera(animated: true) }
    }

    private func evaluate(_ est: GpsEstimate, fix: LiveFix) {
        guard let plan else { return }
        var ctx = context(fixAgeMs: 0)
        let p = est.coordinate
        ctx.reroute = { [unowned self] snap, fresh, fixAt, tol in rerouteCheck(snap, fresh: fresh, fixAt: fixAt, tol: tol, p: p, fix: fix) }
        let before = track
        track = tracker.update(p, acc: est.accuracy, taken: fix, fixAt: fix.time, plan: plan, version: version, ctx: ctx)
        if let t = track, before?.i != t.i { shownKm[t.i] = nil }
    }

    private func context(fixAgeMs: Double) -> TrackContext {
        var c = TrackContext(now: now)
        guard let plan else { return c }
        let live = trips, clock = clock
        c.rideGone = { i in plan.steps.indices.contains(i) && TripVehicle.gone(plan.steps[i], trips: live, now: clock.now()) }
        c.hasForecast = { i in plan.steps.indices.contains(i) && TripVehicle.hasForecast(plan.steps[i], trips: live, now: clock.now()) }
        c.vehicleKm = { [self] i in plan.steps.indices.contains(i) ? vehicleKm(plan.steps[i]) : nil }
        c.fixAgeMs = fixAgeMs
        c.startsElsewhere = app.from != nil
        return c
    }

    /// Where the ride's vehicle is by the live data, km along its line.
    private func vehicleKm(_ step: TripStep) -> Double? {
        guard let plan else { return nil }
        return TripVehicle.place(step, plan: plan, trips: trips, now: now, engineNow: now)?.place.km
    }

    // MARK: Every second

    private func tick() {
        now = clock.now()
        if let plan { keepAwake(plan.isLive(now: now) && !tracker.arrivedForGood) }
        if Date().timeIntervalSince(lastTripsFetch) >= Self.tripsEvery { fetchTrips() }
        // GPS gone quiet: the place follows the clock and the vehicle (see `place`)
        refresh()
        updateWatching()
        if following, Date().timeIntervalSince(lastCameraMove) > 3 { moveCamera(animated: true) }
    }

    /// Recomputes what the screen shows from the plan, the fix and the clock.
    private func refresh() {
        guard let plan else { return }
        let ageMs = Date().timeIntervalSince(lastFixAt) * 1000
        var shown: TripPlace?
        if let t = track {
            shown = tracker.ridingPlace(t, plan: plan, ctx: context(fixAgeMs: ageMs), shownBefore: shownKm[t.i])
            if let s = shown, plan.steps[s.i].isRide { shownKm[s.i] = s.kmIn }
        } else {
            shown = plan.timeProgress(now: now) { [self] st, _ in TripVehicle.place(st, plan: plan, trips: trips, now: now, engineNow: now)?.place }
        }
        place = shown
        let live = trips, clock = clock
        status = TripStatusBuilder.status(plan: plan, track: track, now: now,
                                          rideGone: { TripVehicle.gone(plan.steps[$0], trips: live, now: clock.now()) },
                                          cancelled: { plan.steps.indices.contains($0) && plan.steps[$0].cancelled },
                                          walkKmh: app.settings.settings.walkKmh, extraChangeS: Double(app.settings.settings.extraChangeMin * 60), place: shown)
        alertIfNeeded()
    }

    // MARK: Trips

    /// Asks for the trips of the rides still ahead (and the one under way): their live times, platforms and vehicles.
    private func fetchTrips() {
        guard let plan, tripsTask == nil else { return }
        lastTripsFetch = Date()
        let from = place?.i ?? track?.i ?? 0
        let keys = Set(plan.steps.filter { $0.isRide && $0.index >= from }.flatMap(\.trips))
        guard !keys.isEmpty else { return }
        let kante = app.kante, mine = session
        tripsTask = Task { [weak self] in
            await withTaskGroup(of: (String, Kante_V1_Trip)?.self) { group in
                for key in keys {
                    group.addTask {
                        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
                        guard parts.count == 2 else { return nil }
                        var r = Kante_V1_TripRequest()
                        r.id = parts[0]
                        r.date = parts[1]
                        return (try? await kante.trip(r)).map { (key, $0) }
                    }
                }
                var got: [String: Kante_V1_Trip] = [:]
                for await one in group { if let one { got[one.0] = one.1 } }
                self?.took(got, session: mine)
            }
            if self?.session == mine { self?.tripsTask = nil }
        }
    }

    private func took(_ got: [String: Kante_V1_Trip], session mine: Int) {
        guard var plan, journeyID != nil, mine == session else { return }
        let at = clock.now()
        for (k, t) in got { trips[k] = FetchedTrip(trip: t, at: at) }
        plan = plan.applying(trips.mapValues(\.trip))
        self.plan = plan
        refresh()
    }

    /// The vehicles of the rides on the map: the one under way and the next, at any zoom; the one you are on is ringed.
    private func updateWatching() {
        guard let plan else { return }
        let from = place?.i ?? track?.i ?? 0
        let rides = plan.steps.filter { $0.isRide && $0.index >= from && !$0.cancelled }.prefix(2)
        let keys = Set(rides.flatMap(\.trips))
        var box: LiveBox?
        let pts = rides.flatMap(\.line.points)
        if !pts.isEmpty {
            box = LiveBox(south: pts.map(\.latitude).min()!, west: pts.map(\.longitude).min()!, north: pts.map(\.latitude).max()!, east: pts.map(\.longitude).max()!)
            if box?.isAskable != true, let p = position ?? app.location.location?.coordinate {
                box = LiveBox(south: p.latitude - 0.12, west: p.longitude - 0.18, north: p.latitude + 0.12, east: p.longitude + 0.18)
            }
        }
        live.watch(trips: keys.isEmpty ? nil : keys, view: box)
        if let t = track, plan.steps.indices.contains(t.i), plan.steps[t.i].isRide, !t.off, t.missed == nil {
            live.mineKey = TripVehicle.currentTrip(plan.steps[t.i], now: now)
        } else {
            live.mineKey = nil
        }
    }

    // MARK: A walk asked again

    /// Called by the tracker for a fix on or near a walk: says whether "Off the route" waits, and asks for the walk from here when
    /// the fixes off the way have made sure of it.
    private func rerouteCheck(_ s: TripSnap, fresh: Bool, fixAt: Double, tol: Double, p: CLLocationCoordinate2D, fix: LiveFix) -> Bool {
        guard let plan, plan.steps.indices.contains(s.i) else { return false }
        let step = plan.steps[s.i]
        let ageMs = Date().timeIntervalSince(lastFixAt) * 1000
        let eligible = WalkReroute.eligible(step: step, kmIn: s.kmIn, len: plan.lens[s.i], p: p, acc: fix.accuracy, fixAgeMs: ageMs,
                                            arrivedOrMissed: (track?.arrived ?? false) || track?.missed != nil)
        let nowMs = Date().timeIntervalSince1970 * 1000
        let input = WalkReroute.Input(step: s.i, version: version, p: p, acc: fix.accuracy, fixAt: fixAt, fresh: fresh, nowMs: nowMs, nearD: s.d,
                                      nearKm: s.kmIn, tol: tol, eligible: eligible, offAlready: track?.off ?? false)
        let out = reroute.noteFix(input)
        if let ask = out.ask { askWalk(ask, from: p, fixAt: fixAt) }
        return out.hold
    }

    /// `PlanWalk` from where you are to where the step leads: the boarding platform by its quay for a walk to a ride, else the
    /// destination; set out the way you go, within the time there is until the ride leaves.
    private func askWalk(_ c: WalkReroute.Candidate, from p: CLLocationCoordinate2D, fixAt: Double) {
        guard let plan, plan.steps.indices.contains(c.step), let goal = plan.steps[c.step].line.points.last else { reroute.dropped(); return }
        let step = plan.steps[c.step]
        let nowS = clock.now()
        var r = Kante_V1_WalkRequest()
        r.from.pos = Kante_V1_Coord(p)
        if let deg = course.walkCourse(fixAt: fixAt) { r.from.heading = Float(deg.rounded()) }
        r.to.pos = Kante_V1_Coord(goal)
        if !step.isFinal, let ride = plan.nextRide(after: step.index) {
            if let q = ride.stops.first?.quay, !q.isEmpty { r.to.quay = q }
            if let dep = ride.departs {
                let extra = step.kind == .change ? Double(app.settings.settings.extraChangeMin * 60) : 0
                r.limitS = Float(max(0, (dep - nowS - extra).rounded()))
            }
        }
        r.options = app.settings.settings.planOptions
        r.time = UInt32(nowS)
        let version = self.version, index = c.step, kante = app.kante, mine = session
        walkTask?.cancel()
        walkTask = Task { [weak self] in
            do {
                let w = try await kante.planWalk(r)
                guard !Task.isCancelled, self?.session == mine else { return }
                self?.rerouteAnswered(w, index: index, version: version, from: p)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self?.session == mine else { return }
                self?.rerouteFailed(error, from: p)
            }
        }
    }

    private func rerouteFailed(_ error: Error, from p: CLLocationCoordinate2D) {
        let nowMs = Date().timeIntervalSince1970 * 1000
        if let e = error as? KanteError, e.reason == .refused { reroute.refused(at: p, nowMs: nowMs) } else { reroute.failed(nowMs: nowMs) }
    }

    /// The answer is taken only for the walk as it was asked for, with you still on it, GPS recent and sure, and you on the new way.
    private func rerouteAnswered(_ w: Kante_V1_Walk, index: Int, version asked: Int, from p: CLLocationCoordinate2D) {
        guard var plan, version == asked, let t = track, t.i == index, !t.arrived, t.missed == nil, plan.steps.indices.contains(index),
              let fix = lastFix, Date().timeIntervalSince(lastFixAt) < 20, fix.accuracy > 0, fix.accuracy <= WalkRerouteTuning.maxAcc else {
            reroute.dropped()
            return
        }
        let path = Polyline.decode(w.geometry)
        guard WalkReroute.routeIsTaken(approximate: w.approximate, approxStart: w.hasApproxStart ? w.approxStart : nil), path.count >= 2 else {
            reroute.refused(at: p, nowMs: Date().timeIntervalSince1970 * 1000)
            return
        }
        let line = LiveLine(path)
        let here = position ?? p
        guard let near = line.project(here), near.d <= WalkRerouteTuning.enterTol(fix.accuracy) else { reroute.dropped(); return }
        plan.steps[index].line = line
        plan.steps[index].approximate = false
        if w.durationS > 0 { plan.steps[index].walkS = Double(w.durationS) }
        plan.layout()
        self.plan = plan
        rerouted[index] = path
        version += 1
        let km = plan.km0[index] + near.km
        tracker.rebased(to: TripSnap(cost: near.d, d: near.d, i: index, kmIn: near.km, km: km), version: version)
        track = tracker.track
        reroute.taken(nowMs: Date().timeIntervalSince1970 * 1000, fixAt: fix.time, step: index, kmIn: near.km, version: version)
        refresh()
    }

    // MARK: Prompts

    /// A buzz (or, with the app in the background, a notification), once, when you must get off (as the status line says), when a ride is missed or you are off the route, and on arriving.
    private func alertIfNeeded() {
        guard let plan, let alert = TrackAlert.next(track: track, status: status, plan: plan), alerted.insert(alert.key).inserted else { return }
        TrackNotifier.deliver(alert)
    }

    // MARK: The map following

    /// The camera on you: looking ahead, tilted, turned the way you face, as close as the pace says (on foot nearer than on a ride).
    private func moveCamera(animated: Bool) {
        guard following, let plan, let c = position ?? app.location.location?.coordinate else { return }
        // the traveller moved the map themselves: it is theirs until "Back to where you are" (setting the camera clears the flag)
        if !takeCamera, app.camera.positionedByUser { following = false; live.cameraTaken = false; return }
        takeCamera = false
        lastCameraMove = Date()
        let onRide = track.map { plan.steps.indices.contains($0.i) && plan.steps[$0.i].isRide && !$0.off && tracker.boarded($0, plan: plan, now: now) } ?? false
        let compass = app.location.heading.map { FollowCam.Heading(deg: $0, spread: 25) }
        let heading = FollowCam.heading(onRide: onRide, course: course.fresh(now: Date().timeIntervalSince1970 * 1000), compass: compass)
        var bearing: Double?
        if let t = track, plan.steps.indices.contains(t.i) { bearing = FollowCam.lineBearing(plan.steps[t.i].line, atKm: t.kmIn) }
        var turn = lastCameraHeading ?? 0
        var turns = false
        if let target = FollowCam.target(onRide: onRide, lineBearing: bearing, heading: heading) {
            if lastCameraHeading == nil || FollowCam.shouldTurn(current: turn, target: target.deg, deadband: target.deadband) { turn = target.deg; turns = true }
        }
        let distance = FollowCam.distance(onRide: onRide)
        // you are kept in the upper part, clear of the sheet: the camera looks at a point behind you
        let centre = LiveGeo.offset(c, east: -sin(turn * .pi / 180) * distance * 0.22, north: -cos(turn * .pi / 180) * distance * 0.22)
        guard FollowCam.shouldMove(from: lastCamera?.centre, to: centre, distance: distance, lastDistance: lastCamera?.distance, turns: turns) else { return }
        lastCameraHeading = turn
        lastCamera = (centre, distance)
        let camera = MapCamera(centerCoordinate: centre, distance: distance, heading: turn, pitch: FollowCam.pitch)
        if animated { withAnimation(.linear(duration: 1)) { app.camera = .camera(camera) } } else { app.camera = .camera(camera) }
    }
}
