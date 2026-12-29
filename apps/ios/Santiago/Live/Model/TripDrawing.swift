import CoreLocation
import Foundation

/// The followed journey for the map, by the journey's parts (`Journey.parts`, what the map draws): where the traveller is, and the
/// walks that go another way than planned.
nonisolated extension TripFollower {
    /// In steps of 10 m: the line behind them need not be drawn anew for less.
    func mapProgress(now: Double) -> JourneyMapParts.Progress? {
        guard var p = progress(now: now) else { return nil }
        if let t = activeTrack(now: now), t.i == p.i, let sure = t.snap.walkedKmIn { p.kmIn = sure }
        let km = trip.steps[p.i].isStations ? min(p.kmIn, layout.lens[p.i]) : (min(p.kmIn, layout.lens[p.i]) * 100)
            .rounded() / 100
        if let part = trip.part(ofStep: p.i) { return .init(step: part, km: km) }
        // (a change that is no walk: at the start of what follows)
        return trip.steps.indices[p.i...].lazy.compactMap(trip.part(ofStep:)).first.map { .init(step: $0, km: 0) }
    }

    /// The walks whose line has moved since the journey was planned.
    func mapWays(planned: JourneyTimeline) -> [Int: JourneyMapParts.Moved] {
        var out: [Int: JourneyMapParts.Moved] = [:]
        for (i, st) in trip.steps.enumerated() where st.isFoot && planned.steps.indices.contains(i) {
            let line = layout.steps[i].line.points, was = planned.steps[i].lines.flatMap { $0 }
            guard line.count > 1, let part = trip.part(ofStep: i) else { continue }
            if line.count != was.count || zip(line, was).contains(where: { !$0.isSame(as: $1) }) { out[part] = .init(
                line: line,
                behind: layout.steps[i].walkedPoints,
                pastLevels: walked[i]?.flatMap(\.allLevels) ?? [],
                walk: mapWalk(i, part)
            ) }
        }
        return out
    }
    /// Walk `i` as the engine or the station's model has it now, with its levels and stairs: its own from where they left the way, else the journey's.
    private func mapWalk(_ i: Int, _ part: Int) -> Kante_V1_Walk? {
        let st = trip.steps[i], line = st.lines.flatMap { $0 }
        guard let w = st.reroute != nil ? st.walks.last : trip.journey.parts[part].walk else { return nil }
        let own = Polyline.decode(w.geometry)
        return own.count == line.count && zip(own, line).allSatisfy { $0.isSame(as: $1) } ? w : nil
    }
    /// The walks that start where the traveller was, not at a ride.
    var mapFromTraveller: Set<Int> {
        Set(trip.steps.indices.filter { trip.steps[$0].reroute != nil }.compactMap(trip.part(ofStep:)))
    }
}
