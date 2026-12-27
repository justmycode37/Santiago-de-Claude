import CoreLocation
import Foundation

/// The followed journey for the map, by the journey's parts (`Journey.parts`, what the map draws): where the traveller is, and the
/// walks that go another way than planned.
nonisolated extension TripFollower {
    /// In steps of 10 m: the line behind them need not be drawn anew for less.
    func mapProgress(now: Double) -> JourneyMapParts.Progress? {
        guard var p = progress(now: now) else { return nil }
        if let t = activeTrack(now: now), t.i == p.i, let sure = t.snap.walkedKmIn { p.kmIn = sure }
        let km = (min(p.kmIn, layout.lens[p.i]) * 100).rounded() / 100
        if let part = trip.part(ofStep: p.i) { return .init(step: part, km: km) }
        // (a change that is no walk: at the start of what follows)
        return trip.steps.indices[p.i...].lazy.compactMap(trip.part(ofStep:)).first.map { .init(step: $0, km: 0) }
    }

    /// The walks whose line has moved since the journey was planned.
    func mapWays(planned: JourneyTimeline) -> [Int: [CLLocationCoordinate2D]] {
        var out: [Int: [CLLocationCoordinate2D]] = [:]
        for (i, st) in trip.steps.enumerated() where st.isFoot && planned.steps.indices.contains(i) {
            let line = layout.steps[i].line.points, was = planned.steps[i].lines.flatMap { $0 }
            guard line.count > 1, let part = trip.part(ofStep: i) else { continue }
            if line.count != was.count || zip(line, was).contains(where: { !$0.isSame(as: $1) }) { out[part] = line }
        }
        return out
    }
    /// The walks that start where the traveller was, not at a ride.
    var mapFromTraveller: Set<Int> { Set(trip.steps.indices.filter { trip.steps[$0].reroute != nil }.compactMap(trip.part(ofStep:))) }
}
