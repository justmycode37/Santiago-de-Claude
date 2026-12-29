import CoreLocation
import Foundation

// Being there already: on the platform or at the stop of the next ride, wherever along it. The rule is every app's own (engine/rust/crates/rules/src/boarding.rs); what is said, whether to hurry, the
// line on the map and the way asked for anew all go by this one answer (docs/live.md).

/// The answers so far, and what the rule keeps of them.
nonisolated struct BoardingPlace: Sendable {
    struct Fix: Encodable { var at: Double, p: [Double], acc: Double, speed: Double? }
    struct Question: Encodable {
        var state: String? = nil, key: String, now: Double
        var axis: [[Double]], rail: Bool, others: [[Double]], own: [Double]?, came: [[Double]], walkEnd: [Double]?,
            left: Double, climbs: Bool, matched: Bool, onPlatform: Bool,
            elsewhere: Bool, fix: Fix?
    }
    private struct Answer: Decodable { var state: String, there: Bool, fits: Bool, other: Bool }

    private var state: String?, key: String?
    /// The ride at whose place they are.
    private(set) var ride: Int?
    /// The ride at whose place they stand by good fixes, though it is not sure yet that they are there: the station may still have them on the last stairs. Nobody is told to hurry then.
    private(set) var fits: Int?
    /// The ride whose place it is not: they stand at another stop of the same name.
    private(set) var other: Int?

    /// - Parameter before: the fixes until now. Where the place is a new one (they have just pressed Start, or found another way) they may stand there for long.
    mutating func look(_ q: Question, ride n: Int, before: [Fix]) {
        if key != q.key {
            reset()
            key = q.key
            if !q.matched {
                for f in before {
                    var then = q
                    (then.fix, then.now) = (f, f.at)
                    ask(then, n)
                }
            }
        }
        ask(q, n)
    }
    private mutating func ask(_ q: Question, _ n: Int) {
        var q = q
        q.state = state
        guard let a = Rules.ask("boarding", q, as: Answer.self) else { reset(); return }
        (state, ride, fits, other) = (a.state, a.there ? n : nil, a.fits ? n : nil, a.other ? n : nil)
    }
    mutating func reset() {
        (state, ride, fits, other, key) = (nil, nil, nil, nil, nil)
    }
}

nonisolated extension TrackTuning {
    /// So far (km) a train's platform may go on past the point its ride begins at, and another stop.
    static let platformOnKm = 0.2, stopOnKm = 0.05
}

nonisolated extension TripFollower {
    /// They stand where the ride of this step, or the one this walk goes to, is boarded.
    func isAtBoarding(_ i: Int) -> Bool {
        guard trip.steps.indices.contains(i), let n = boarding.ride else { return false }
        return n == (trip.steps[i].kind == .ride ? trip.steps[i].ride : trip.steps[i].nextRide)
    }

    /// So long ago (ms) a fix still says that they stand there.
    private static let standsMs = 45000.0
    /// The place the ride of step `r` is boarded at: another platform is another one.
    func boardingKey(_ r: Int) -> String? {
        guard trip.steps.indices.contains(r), trip.steps[r].kind == .ride,
              let n = trip.steps[r].ride else { return nil }
        return "\(n)|\(trip.rides[n].from.stopName)|\(trip.rides[n].from.quay.label)"
    }

    /// A look at whether they are there: on the walk to the ride of the next step, or on that step while it has not left.
    mutating func noteBoarding(_ s: TripSnap, _ here: LiveFix, fresh: Bool, now: Double) {
        let r = trip.steps[s.i].kind == .ride ? s.i : s.i + 1
        guard trip.steps.indices.contains(r), trip.steps[r].kind == .ride, let n = trip.steps[r].ride,
              s.i != r || !movedOff(r, kmIn: s.kmIn), !riding.contains(n),
              let key = boardingKey(r),
              let line = Optional(layout.steps[r].line), let stop = line.points.first else { boarding.reset(); return }
        let isRail = ride(r).line.mode == .train, quay = trip.rides[n].from.quay
        let on = min(isRail ? T.platformOnKm : T.stopOnKm, trip.platformKm(r, kms: layout.steps[r].stops))
        let axis = [stop] + zip(line.points, line.cum).filter { $0.1 > 0 && $0.1 < on }.map(\.0) +
            [line.point(atKm: on)].compactMap(\.self)
        func at(_ p: CLLocationCoordinate2D) -> [Double] {
            [p.longitude, p.latitude]
        }
        // (the station's model says which platform they are on, not a place along the walk)
        let match = isStationMatched(s.i, now: now) ? stationMatch : nil
        // (how far along their walk: below ground a fix does not say)
        let onWalk = track.flatMap { $0.i == s.i && $0.version == version && isBelow($0) ? $0.snap : nil } ?? s
        let own = PlatformPack.platformKey(quay.label), edges = otherEdges[n] ?? []
        let q = BoardingPlace.Question(
            key: key,
            now: now * 1000,
            axis: axis.map(at),
            rail: isRail,
            others: edges.filter { $0.key != own }.map { at($0.coordinate) },
            own: own.isEmpty ? nil : edges.first { $0.key == own }.map { at($0.coordinate) },
            came: arrival(before: r).map(at),
            walkEnd: r > 0 && trip.steps[r - 1].isFoot ? layout.steps[r - 1].line.points.last.map(at) : nil,
            left: s.i == r ? (hasWalked(to: r) ? 0 : layout.lens[r - 1] * 1000)
                : max(0, layout.lens[s.i] - onWalk.kmIn) * 1000 + onWalk.d,
            climbs: climbs(to: r, onWalk),
            matched: match != nil,
            onPlatform: match?.isThere == true,
            // (or on another level: in the passage below it a fix looks the same)
            elsewhere: match?.isElsewhere == true,
            fix: fresh ? .init(at: here.time, p: at(here.coordinate), acc: here.accuracy, speed: here.speed) : nil
        )
        // (in the train that has just brought them they did not stand there, nor had they left its platform)
        let since = max(here.time - Self.standsMs, (rodeAt.filter { $0.key < r }.values.max() ?? 0) * 1000)
        boarding.look(q, ride: n, before: recent.filter { $0.time < here.time && $0.time > since }
            .map { .init(at: $0.time, p: at($0.coordinate), acc: $0.accuracy, speed: $0.speed) })
    }

    /// Stairs, a ramp or a lift are ahead of them. (A fix through the roof may have them on the ride already, whose line passes over the walk.)
    private func climbs(to r: Int, _ s: TripSnap) -> Bool {
        if s.i != r { return trip.steps[s.i].climbs(from: s.kmIn - walkedKm(s.i)) }
        guard r > 0, let t = track, t.i == r - 1, trip.steps[r - 1].isFoot, !hasWalked(to: r) else { return false }
        return trip.steps[r - 1].climbs(from: t.kmIn - walkedKm(r - 1))
    }
    /// The walk to this ride is behind them, and not only passed over because its line comes by where they still stand.
    private func hasWalked(to r: Int) -> Bool {
        r == 0 || !trip.steps[r - 1].isFoot || track?.i == r - 1 && layout.lens[r - 1] - (track?.kmIn ?? 0) < 0.03
    }
    /// The platform of the train they change from, from its end back along its line.
    private func arrival(before r: Int) -> [CLLocationCoordinate2D] {
        guard r > 1, trip.steps[r - 1].kind != .ride, trip.steps[r - 2].kind == .ride, let n = trip.steps[r - 2].ride,
              let next = trip.steps[r].ride, !Self.isSamePlace(trip.rides[n].to, trip.rides[next].from)
        else { return [] }
        let line = layout.steps[r - 2].line, end = line.cum.last ?? 0
        return zip(line.points, line.cum).filter { $0.1 > end - T.platformOnKm }.map(\.0).reversed() +
            [line.point(atKm: max(0, end - T.platformOnKm))].compactMap(\.self)
    }
    /// The same platform of the same stop; where they have no names (or only one has), as good as the same point.
    private static func isSamePlace(_ a: Kante_V1_StopCall, _ b: Kante_V1_StopCall) -> Bool {
        guard a.uic == b.uic else { return false }
        if !a.quay.label.isEmpty, !b.quay.label.isEmpty { return a.quay.label == b.quay.label }
        return LiveGeo.distM(a.quay.pos.coordinate, b.quay.pos.coordinate) < 15
    }
}

nonisolated extension JourneyStep {
    /// Stairs, a ramp or a lift are still ahead on this walk, `km` along its line.
    func climbs(from km: Double) -> Bool {
        guard let p = parts else { return false }
        return changesLevel(from: km) ??
            (p.facts.stairsUp + p.facts.stairsDown + p.facts.escalators + p.facts.lifts > 0)
    }
    /// The same by the levels along its line; nil: it does not say them.
    func changesLevel(from km: Double) -> Bool? {
        guard let levels = parts?.levels, lines.count == 1, let line = lines.first, levels.count == line.count,
              levels.count > 1 else { return nil }
        let cum = LiveGeo.cumKm(line), k = cum.lastIndex { $0 <= max(0, km) } ?? 0
        return Set(levels[k...].map { $0 ?? 0 }).count > 1
    }
}
