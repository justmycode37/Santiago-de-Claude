import CoreLocation
import Foundation

// Getting off a long train: its line ends at one point of the platform, the walk starts there, and the coach may stand 150 m further along.
// Whoever is on that platform is on the way (`TripFollower.toPlatform` has the same for the platform a ride leaves from), as on the web
// (apps/web/src/app/arrival-platform.ts).

nonisolated extension TrackTuning {
    /// So far (km) past the end of its line a train's platform is taken to go on, and so near (km) its axis a walk is still on the platform.
    static let platformAheadKm = 0.2, platformSideKm = 0.03
    /// From this long before the train is there until this long after they were last on it (s); and so far (km) along the walk past the
    /// platform they have left it.
    static let alightS = 300.0, leftPlatformKm = 0.03
}

nonisolated extension TripFollower {
    /// The platform a train arrives at.
    struct Arrival {
        /// Its axis: the last of the train's line, and as far straight on.
        var axis: LiveLine
        /// Where the line ends on it, km.
        var endKm: Double
    }

    /// Of the ride of step `r`; nil where that is no train (a bus is no longer than what a position may be off).
    func arrival(_ r: Int) -> Arrival? {
        guard trip.steps.indices.contains(r), trip.steps[r].kind == .ride,
              ride(r).line.mode == .train else { return nil }
        let line = layout.steps[r].line, len = line.lengthKm, first = max(0, len - T.platformAheadKm)
        guard let end = line.points.last, let from = line.point(atKm: first), let near = line.point(atKm: max(
            0,
            len - T.platformAheadKm / 2
        )) else { return nil }
        let (e, n) = LiveGeo.xy(end, from: near), l = hypot(e, n), ahead = T.platformAheadKm * 1000
        guard l > 1 else { return nil }
        let own = zip(line.points, line.cum).filter { $0.1 > first }.map(\.0)
        return Arrival(
            axis: LiveLine([from] + own + [LiveGeo.offset(end, east: e / l * ahead, north: n / l * ahead)]),
            endKm: len - first
        )
    }

    /// The first part of the walk after ride step `r` that is on its platform: which of the line's points, at least one.
    private func platformPart(ofWalk i: Int, _ a: Arrival) -> Range<Int>? {
        guard trip.steps.indices.contains(i), trip.steps[i].isFoot, case let s = layout.steps[i],
              !s.line.isEmpty else { return nil }
        let first = min(s.walkedPoints, s.line.points.count - 1)
        let rest = s.line.points[(first + 1)...]
            .prefix { a.axis.project($0).map { $0.d <= T.platformSideKm * 1000 } ?? false }
        return first ..< (first + 1 + rest.count)
    }

    /// They stand on the platform their train has come to, further along than its line or their walk says; nil: they do not, or have been on
    /// their way from it already. `snap`: on the walk where that is nearest along the platform, once the train is due; nil: there is none yet. `isSame`:
    /// the next train leaves from this platform too, and they are as good as at it (`atStopKm`); `isFlat`: no stairs or lift on the walk.
    func onArrivalPlatform(_ s: TripSnap, _ here: CLLocationCoordinate2D, within tol: Double,
                           now: Double) -> (snap: TripSnap?, d: Double, isSame: Bool, isFlat: Bool)?
    {
        let r = trip.steps[s.i].kind == .ride ? s.i : s.i - 1
        // (on the walk already, they do not go back to the train as they come along the platform past the end of its line)
        let isOff = s.i == r && track?.i == r + 1
        guard s.d > 30 || isOff, r >= 0, !leftPlatform.contains(r), let t1 = trip.steps[r].t1, now >= t1 - T.alightS,
              now <= max(
                  t1,
                  rodeAt[r] ?? 0
              ) + T.alightS,
              let a = arrival(r), let q = a.axis.project(here, from: isOff ? 0 : a.endKm),
              q.d <= tol else { return nil }
        guard now >= t1, let part = platformPart(ofWalk: r + 1, a) else { return (nil, q.d, false, false) }
        let line = layout.steps[r + 1].line, on = LiveGeo.project(
            here,
            onto: Array(line.points[part]),
            Array(line.cum[part])
        )!
        let kmIn = part.count > 1 ? on.km : line.cum[part.lowerBound]
        let flat = trip.steps[r + 1].parts
            .map {
                $0.floors.isEmpty && $0.facts.stairsUp + $0.facts.stairsDown + $0.facts.escalators + $0.facts.lifts == 0
            } ??
            true
        let isNextTrain = trip.steps.indices.contains(r + 2) && trip.steps[r + 2].kind == .ride && ride(r + 2).line
            .mode == .train
        let same = flat && isNextTrain && part.upperBound == line.points.count && line.lengthKm - kmIn <= T.atStopKm
        return (TripSnap(cost: on.d, d: on.d, i: r + 1, kmIn: kmIn, km: layout.km0[r + 1] + kmIn), q.d, same, flat)
    }

    /// A fix on the way: when they were last on the train, and whether they have left its platform by their walk.
    mutating func noteArrival(_ s: TripSnap, now: Double) {
        if trip.steps[s.i].kind == .ride { rodeAt[s.i] = now; return }
        let r = s.i - 1
        guard r >= 0, !leftPlatform.contains(r), let a = arrival(r),
              let part = platformPart(ofWalk: s.i, a) else { return }
        if s.kmIn > layout.steps[s.i].line.cum[part.upperBound - 1] + T.leftPlatformKm { leftPlatform.insert(r) }
    }
}
