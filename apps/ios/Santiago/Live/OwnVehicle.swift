import CoreLocation
import Foundation
import Observation

/// The vehicle the traveller is in: which it is, where the phone has it, and where in it they sit (`OwnTracker`; docs/live.md). It is fed with the fixes the app gets anyway and with the vehicles the map has: nobody is told where the phone is.
@Observable
final class OwnVehicle {
    /// `tripID|serviceDate`, once that is clear.
    private(set) var id: String?

    @ObservationIgnored private let map: MapModel
    @ObservationIgnored private let clock: EngineClock
    @ObservationIgnored private let layout: VehicleLayout
    @ObservationIgnored private(set) var tracker = OwnTracker()
    @ObservationIgnored private var last: OwnRide.Now?
    @ObservationIgnored private var era = AppClock.shared.era
    @ObservationIgnored private var said = OwnTimes()
    @ObservationIgnored private var steady = OwnClock()
    /// They go in a vehicle, or no longer: only then its place is worth better fixes (`LocationNeed.vehicle`).
    @ObservationIgnored var goes: (Bool) -> Void = { _ in }
    /// Their steps have said that they are out of it: who follows a trip is to know at once. At its next look, up to a second later, the dot and the camera would have been back at the last fix, kilometres away below ground.
    @ObservationIgnored var walkedOff: () -> Void = {}
    @ObservationIgnored private var sense = RideSense()
    /// Writes down what the tracker is told, where its owner has turned that on.
    @ObservationIgnored private let rides = RideRecorder.shared
    /// It was put elsewhere: it fades out where it was and in where it is (`VehicleMotion.Shown.change`).
    @ObservationIgnored private var fade: (since: Double, was: VehicleMotion.Shown, isEntry: Bool)?

    init(map: MapModel, clock: EngineClock, layout: VehicleLayout) {
        (self.map, self.clock, self.layout) = (map, clock, layout)
        map.carriedPlace = { [weak self] in self?.place(ahead: $0) }
        map.forgotten = { [weak self] in self?.reset() }
        // (what is recorded begins with a tracker that knows nothing: gone through again, it comes to the same)
        rides.begins = { [weak self] in
            guard let self else { return }
            beginAnew()
            rides.note(.plan(tracker.plan), at: now())
        }
        rides.comes = { [weak self] on in
            guard let self else { return }
            rides.note(.isInFront(on), at: now())
        }
    }

    func take(_ l: CLLocation) {
        guard var fix = LiveFix(l) else { return }
        // (the app has gone on at another time: what was is of the old one)
        if era != AppClock.shared.era { era = AppClock.shared.era; reset() }
        // (its time as the engine's clock has it)
        let now = now()
        fix.time += (now - AppClock.now.timeIntervalSince1970) * 1000
        sense.take(fix)
        // (what the map answers is written down with it: gone through again there is none)
        var asked = RideLog.Asked()
        let isOn = rides.isOn
        tracker.take(
            fix,
            stands: { [bodies = layout.bodies] id, way, length, stop in
                let at = way.stands(at: stop, length: length, bodies: bodies)
                if isOn { asked.stands.append((id, stop, at)) }
                return at
            },
            shown: { [layout] id in
                guard let s = layout.shown[id] else { return nil }
                let at = (seq: s.hop.nextSeq, share: s.hop.standing ? 1 : s.f)
                if isOn { asked.shown.append((id, at.seq, at.share)) }
                return at
            },
            dot: map.shownPlace()
        )
        rides.note(.fix(fix, asked), at: now)
        look()
    }
    /// The phone has counted so many steps, up to then.
    private func step(_ n: Int, _ up: Double?, _ at: Date) {
        let t = now() + min(0, at.timeIntervalSince(AppClock.now))
        rides.note(.steps(n, up: up), at: t)
        let wasIn = tracker.ride != nil
        tracker.step(n, up: up, at: t)
        look()
        if wasIn, tracker.ride == nil { walkedOff() }
    }
    @ObservationIgnored private let steps = StepWatch()
    /// Where the vehicle they are in stands, or has just stood.
    var stands: (id: String, seq: Int)? { tracker.stands(at: now()) }
    /// Time goes by, also out of sight and where no fix comes: below ground its stop comes near by its times alone, and the steps are to be heard from then on.
    func goOn() {
        guard tracker.ride != nil else { return }
        let t = now()
        _ = tracker.show(at: t)
        listenForSteps(t)
    }
    private func listenForSteps(_ t: Double) {
        steps.run(tracker.isNearExit(at: t)) { [weak self] in self?.step($0, $1, $2) }
    }
    /// They have got off where their journey says.
    var gotOff: OwnTracker.GotOff? { tracker.gotOff }

    /// - Parameter others: those that are not on the map, as while a journey is followed: they may be in one of them, and not in the one of their journey
    func know(_ all: [MapVehicle], others: [OwnTracker.Near] = []) {
        let now = now(), near = all
            .map { OwnTracker.Near(id: $0.id, hop: $0.hop, length: $0.make.length, isLive: $0.live) } + others
        rides.note(.know(near.filter(tracker.looksAt)), at: now)
        tracker.know(near, at: now)
        look()
    }
    func plan(_ p: OwnTracker.Plan?) {
        rides.note(.plan(p), at: now())
        tracker.plan(p)
        look()
    }
    /// The engine's clock, without the jumps that each of its answers brings.
    private func now(_ engine: Double? = nil) -> Double {
        let device = AppClock.now.timeIntervalSince1970
        return steady.now(engine ?? clock.now(device: device), device: device)
    }
    /// It is not clear which vehicle they are in: the ones around are to be told of, too.
    var isLooking: Bool { tracker.isLooking }
    /// They go somewhere in a vehicle, known or not (`OwnTracker.isGoing`).
    var isGoing: Bool { tracker.isGoing(at: now()) }
    /// The phone has it now, and not its times.
    var isSeen: Bool { tracker.ride?.isSeen(now()) == true }

    /// Who leads where a station has ways of its own: the vehicle while it goes, else the station, and then they are out of it (`OwnTracker.walks`).
    var isUnderWay: Bool { tracker.isUnderWay(at: now()) }
    func walks(steps: Int?) -> Bool {
        let now = now(), isOut = tracker.walks(at: now, steps: steps)
        if isOut { rides.note(.walks, at: now) }
        look()
        return isOut
    }

    /// The time was set to another one, or the app may not know where they are any more.
    func reset() {
        sense = RideSense()
        beginAnew()
    }
    private func beginAnew() {
        let plan = tracker.plan
        (tracker, said, steady) = (OwnTracker(), OwnTimes(), OwnClock())
        tracker.plan(plan)
        if rides.isOn { rides.note(.reset, at: now()) }
        look()
    }

    private func look() {
        let ride = tracker.ride
        if id != ride?.id {
            id = ride?.id
            (fade, last) = (nil, nil)
            layout.own = ride.map { r in (r.id, { [weak self] in self?.show($0, $1) }) }
        }
        carry()
        let t = now()
        listenForSteps(t)
        goes(sense.wants(isRiding: tracker.isGoing(at: t), at: t))
        if rides.isOn { rides.note(tracker.said(at: t), at: t, hasPlan: tracker.plan != nil) }
    }
    private func carry() {
        // (it changes by little, and seldom: half a metre is not seen)
        let to = tracker.ride.map { MapModel.Carried(vehicle: $0.id, metres: $0.seatDrawn, isEntering: $0.isEntering) }
        guard to?.vehicle != map.carried?.vehicle || to?.isEntering != map.carried?
            .isEntering || abs((to?.metres ?? 0) - (map.carried?.metres ?? 0)) > 0.5
        else { return }
        map.carried = to
    }

    /// It still comes to them, or fades out where it was: they are where the phone is, and not there.
    var isComing: Bool { fade != nil || tracker.ride?.isEntering == true }

    /// Where the traveller is in it, some seconds from now.
    func place(ahead s: Double = 0) -> CLLocationCoordinate2D? {
        // (only while the map has it: else the dot is where the fixes are)
        guard let r = tracker.ride, let last, layout.shown[r.id] != nil else { return nil }
        return tracker.place(at: 0, ahead: last.v * s)
    }

    /// When it is at its next stops, by where it is.
    func times(of id: String) -> [OwnRide.Times] {
        // (what is not sure stays as the engine has it; much later than anybody has said, it may be the next one of the line)
        let now = now()
        guard tracker.ride?.id == id else { return [] }
        if let on = tracker.show(at: now) { last = on }
        return said.take(tracker.times(at: now), of: id)
    }

    // MARK: On the map

    private func show(_ was: VehicleMotion.Shown?, _ tNow: Double) -> VehicleMotion.Shown? {
        let tNow = now(tNow)
        guard let now = tracker.show(at: tNow), let r = tracker.ride else { return nil }
        last = now
        guard let (hop, f, before) = r.way.hop(at: now.s, length: r.length, bodies: layout.bodies) else { return nil }
        var new = VehicleMotion.Shown(
            hop: hop,
            f: f,
            coordinate: VehicleMotion.point(hop, share: f, paths: layout.bodies.paths),
            speed: now.v,
            before: before
        )
        if now.jumped, fade == nil, let was,
           LiveGeo.distM(was.coordinate, new.coordinate) > VehicleMotion.beside
        { fade = (tNow, was, r.isEntering) }
        guard let on = fade else { return new }
        let c = tNow - on.since
        if c >= VehicleMotion.changeS || c < 0 { fade = nil; return new }
        if c < VehicleMotion.changeS / 2 {
            var old = on.was
            (old.change, old.speed) = (c, 0)
            return old
        }
        new = VehicleMotion.Shown(
            hop: hop,
            f: f,
            coordinate: new.coordinate,
            speed: now.v,
            before: before,
            change: c,
            // (as they get in the vehicle comes to them: the camera is with them already, and is not to go back to where it was drawn)
            left: on.isEntry || LiveGeo.distM(on.was.coordinate, new.coordinate) > VehicleMotion.far ? nil : on.was
                .coordinate
        )
        return new
    }
}
