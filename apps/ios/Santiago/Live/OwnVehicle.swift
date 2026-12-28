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
    /// It was put elsewhere: it fades out where it was and in where it is (`VehicleMotion.Shown.change`).
    @ObservationIgnored private var fade: (since: Double, was: VehicleMotion.Shown)?

    init(map: MapModel, clock: EngineClock, layout: VehicleLayout) {
        (self.map, self.clock, self.layout) = (map, clock, layout)
        map.carriedPlace = { [weak self] in self?.place(ahead: $0) }
        map.forgotten = { [weak self] in self?.reset() }
    }

    func take(_ l: CLLocation) {
        guard var fix = LiveFix(l) else { return }
        // (the app has gone on at another time: what was is of the old one)
        if era != AppClock.shared.era { era = AppClock.shared.era; reset() }
        // (its time as the engine's clock has it)
        fix.time += (now() - AppClock.now.timeIntervalSince1970) * 1000
        tracker.take(
            fix,
            stands: { [bodies = layout.bodies] in $0.stands(at: $2, length: $1, bodies: bodies) },
            shown: { [layout] id in
                layout.shown[id].map { s in s.hop.standing ? (s.hop.nextSeq, 1) : (s.hop.nextSeq, s.f) }
            }
        )
        look()
    }
    /// - Parameter others: those that are not on the map, as while a journey is followed: they may be in one of them, and not in the one of their journey
    func know(_ all: [MapVehicle], others: [OwnTracker.Near] = []) {
        tracker.know(
            all.map { .init(id: $0.id, hop: $0.hop, length: $0.make.length, isLive: $0.live) } + others,
            at: now()
        )
        look()
    }
    func plan(_ p: OwnTracker.Plan?) {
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
    /// The phone has it now, and not its times.
    var isSeen: Bool { tracker.ride?.isSeen(now()) == true }

    /// Who leads where a station has ways of its own: the vehicle while it goes, else the station, and then they are out of it (`OwnTracker.walks`).
    var isUnderWay: Bool { tracker.isUnderWay(at: now()) }
    func walks() -> Bool {
        let isOut = tracker.walks(at: now())
        look()
        return isOut
    }

    /// The time was set to another one, or the app may not know where they are any more.
    func reset() {
        let plan = tracker.plan
        (tracker, said, steady) = (OwnTracker(), OwnTimes(), OwnClock())
        tracker.plan(plan)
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
    }
    private func carry() {
        // (it changes by little, and seldom: half a metre is not seen)
        let to = tracker.ride.map { MapModel.Carried(vehicle: $0.id, metres: $0.seatDrawn) }
        guard to?.vehicle != map.carried?.vehicle || abs((to?.metres ?? 0) - (map.carried?.metres ?? 0)) > 0.5
        else { return }
        map.carried = to
    }

    /// Where the traveller is in it, some seconds from now.
    func place(ahead s: Double = 0) -> CLLocationCoordinate2D? {
        // (only while the map has it: else the dot is where the fixes are)
        guard let r = tracker.ride, let last, layout.shown[r.id] != nil else { return nil }
        return r.way.point(at: r.middle + r.seatDrawn + last.v * s)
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
        { fade = (
            tNow,
            was
        ) }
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
            left: LiveGeo.distM(on.was.coordinate, new.coordinate) > VehicleMotion.far ? nil : on.was.coordinate
        )
        return new
    }
}
