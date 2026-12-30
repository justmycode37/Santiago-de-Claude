import CoreLocation
import Foundation

// The first steps of a walk (apps/web/src/walk-start.ts): which end of the bus to head for when getting off, and that it goes straight on.
// Both say nothing unless the stop's own record, the way and the fixes leave no doubt.

nonisolated enum WalkCues {
    enum BusEnd: String, Sendable { case front, back }

    /// The point so many metres along a walk that starts at street level on a mapped way; nil where it is shorter or leaves the street.
    static func start(_ w: WalkParts, atLeast metres: Double) -> ((Double) -> CLLocationCoordinate2D)? {
        let cs = w.coordinates
        guard !w.approximate, !w.noPath, w.approxTo == nil, cs.count > 1,
              (w.levels.first ?? nil) ?? 0 == 0 else { return nil }
        var pts = [cs[0]], length = 0.0
        for i in 1 ... min(w.approxFrom ?? cs.count - 1, cs.count - 1) where length < metres {
            if w.levels.indices.contains(i), w.levels[i] ?? 0 != 0 { return nil }
            length += LiveGeo.distM(pts[pts.count - 1], cs[i])
            pts.append(cs[i])
        }
        guard length >= metres else { return nil }
        let cum = LiveGeo.cumKm(pts)
        return { LiveGeo.pointAt(pts, cum, km: $0 / 1000) }
    }

    /// Which end of the bus the walk goes on from; `edges`: the boarding points of the stop, with the bearing buses leave them in.
    static func busExit(_ trip: Kante_V1_Trip, arrival: Kante_V1_StopCall, edges: [PlatformEdge],
                        walk: WalkParts) -> BusEnd?
    {
        let q = arrival.quay
        guard !trip.cancelled, trip.line.mode == .bus, !arrival.skipped,
              !Station.changed(from: arrival.plannedLabel, to: q.label), !q.id.isEmpty, q.precision == .edge,
              q.hasPos,
              !(q.hasLevel && q.level != 0), let i = trip.calls.firstIndex(where: { $0.seq == arrival.seq }), i > 0,
              i + 1 < trip.calls.count else { return nil }
        let before = trip.calls[i - 1], at = trip.calls[i], after = trip.calls[i + 1]
        guard before.quay.hasPos, after.quay.hasPos, !before.skipped, !after.skipped, !at.skipped,
              !Station.changed(from: at.plannedLabel, to: at.quay.label),
              at.quay.id == q.id, at.quay.precision == .edge, at.quay.hasPos else { return nil }
        let stop = q.pos.coordinate
        guard LiveGeo.distM(at.quay.pos.coordinate, stop) <= 3 else { return nil }
        let near = edges.filter { LiveGeo.distM($0.coordinate, stop) <= 5 }
        guard near.count == 1, let edge = near.first, edge.recordedBearing, let bearing = edge.bearing,
              (0 ..< 360).contains(bearing), edge.level ?? 0 == 0,
              edge.ref.isEmpty || q.label.isEmpty || edge.key == QuayText.key(q.label) else { return nil }
        let from = before.quay.pos.coordinate, to = after.quay.pos.coordinate
        guard LiveGeo.distM(from, stop) > 40, LiveGeo.distM(stop, to) > 40, LiveGeo.turn(
                  LiveGeo.bearing(from, stop),
                  bearing
              ) <= 45,
              LiveGeo.turn(LiveGeo.bearing(stop, to), bearing) <= 45,
              let point = start(walk, atLeast: 17) else { return nil }
        let p0 = point(0), p7 = point(7), p17 = point(17)
        guard LiveGeo.distM(edge.coordinate, p0) <= 8, LiveGeo.distM(p0, p17) >= 13,
              LiveGeo.distM(p0, p7) >= 5 else { return nil }
        let early = LiveGeo.bearing(p0, p7), later = LiveGeo.bearing(p0, p17),
            front = LiveGeo.turn(bearing, later) < 90,
            axis = front ? bearing : bearing + 180
        guard LiveGeo.turn(axis, LiveGeo.bearing(stop, p7)) <= 45, LiveGeo.turn(axis, early) <= 35, LiveGeo.turn(
            axis,
            later
        ) <= 25, LiveGeo.turn(early, later) <= 28 else { return nil }
        return front ? .front : .back
    }

    /// They have set out the right way, `metres` into the walk, and it goes straight on. `now` in ms, as the fixes' times.
    static func continuesStraight(_ w: WalkParts, metres: Double, fixes: [LiveFix], now: Double) -> Bool {
        guard metres >= 12, metres <= 35, fixes.count >= 3, let point = start(w, atLeast: metres + 15),
              let z = fixes.last,
              now - z.time <= 5000, now >= z.time, LiveGeo.distM(z.coordinate, point(metres)) <= 7 else { return false }
        let course = LiveGeo.bearing(point(0), point(metres))
        for m in [7, metres, metres + 7, metres + 15] {
            let a = point(max(0, m - 7)), b = point(m)
            if LiveGeo.distM(a, b) < 6 || LiveGeo.turn(course, LiveGeo.bearing(a, b)) > 20 { return false }
        }
        var middle = false, last = 0.0
        for f in fixes.reversed() {
            let age = (z.time - f.time) / 1000, d = LiveGeo.distM(f.coordinate, z.coordinate)
            if age > 30 || !(f.accuracy > 0 && f.accuracy <= 10) || (f.speed ?? 0) > 3 || d < last - 3 || LiveGeo.distM(
                f.coordinate,
                point(max(0, metres - d))
            ) > 7 { return false }
            last = max(last, d)
            if d >= 4, d <= metres - 4 { middle = true } else if middle, age >= 5, d >= max(
                                                                     12,
                                                                     f.accuracy + z.accuracy
                                                                 ),
                                                                 LiveGeo.distM(
                                                                     f.coordinate,
                                                                     point(0)
                                                                 ) <= 7
            {
                return d / age <= 2.8 && LiveGeo
                    .turn(course, LiveGeo.bearing(f.coordinate, z.coordinate)) <= 25 && (z.speed ?? 1) >= 0.6
                    && (z.course.map { LiveGeo.turn(course, $0) <= 35 } ?? true)
            }
        }
        return false
    }
}
