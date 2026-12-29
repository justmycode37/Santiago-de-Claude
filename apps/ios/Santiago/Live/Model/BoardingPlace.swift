import CoreLocation
import Foundation

// Being there already: on the platform or at the stop of the next ride, wherever along it. The rule is every app's own (engine/rust/crates/rules/src/boarding.rs); what is said, whether to hurry, the
// line on the map and the way asked for anew all go by this one answer (docs/live.md).

/// The answers so far, and what the rule keeps of them.
nonisolated struct BoardingPlace: Sendable {
    struct Fix: Encodable { var at: Double, p: [Double], acc: Double, speed: Double? }
    struct Question: Encodable {
        var state: String? = nil, key: String, now: Double
        var axis: [[Double]], rail: Bool, others: [[Double]], came: [[Double]], walkEnd: [Double]?,
            left: Double, climbs: Bool, onPlatform: Bool,
            elsewhere: Bool, fix: Fix?
    }
    private struct Answer: Decodable { var state: String, there: Bool }

    private var state: String?
    /// The ride at whose place they are.
    private(set) var ride: Int?

    mutating func look(_ q: Question, ride n: Int) {
        var q = q
        q.state = state
        guard let a = Rules.ask("boarding", q, as: Answer.self) else { (state, ride) = (nil, nil); return }
        (state, ride) = (a.state, a.there ? n : nil)
    }
    mutating func reset() {
        (state, ride) = (nil, nil)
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

    /// A look at whether they are there: on the walk to the ride of the next step, or on that step while it has not left.
    mutating func noteBoarding(_ s: TripSnap, _ here: LiveFix, fresh: Bool, now: Double) {
        let r = trip.steps[s.i].kind == .ride ? s.i : s.i + 1
        guard trip.steps.indices.contains(r), trip.steps[r].kind == .ride, let n = trip.steps[r].ride,
              s.i != r || !movedOff(r, kmIn: s.kmIn), !riding.contains(n),
              let line = Optional(layout.steps[r].line), let stop = line.points.first else { boarding.reset(); return }
        let isRail = ride(r).line.mode == .train, st = trip.steps[s.i], quay = trip.rides[n].from.quay
        let on = min(isRail ? T.platformOnKm : T.stopOnKm, trip.platformKm(r, kms: layout.steps[r].stops))
        let axis = [stop] + zip(line.points, line.cum).filter { $0.1 > 0 && $0.1 < on }.map(\.0) +
            [line.point(atKm: on)].compactMap(\.self)
        func at(_ p: CLLocationCoordinate2D) -> [Double] {
            [p.longitude, p.latitude]
        }
        // (the station's model says which platform they are on, not a place along the walk)
        let match = isStationMatched(s.i, now: now) ? stationMatch : nil
        let q = BoardingPlace.Question(
            key: "\(n)|\(trip.rides[n].from.stopName)|\(quay.label)",
            now: now * 1000,
            axis: axis.map(at),
            rail: isRail,
            others: (otherEdges[n] ?? []).filter { $0.key != PlatformPack.platformKey(quay.label) }
                .map { at($0.coordinate) },
            came: arrival(before: r).map(at),
            walkEnd: r > 0 && trip.steps[r - 1].isFoot ? layout.steps[r - 1].line.points.last.map(at) : nil,
            left: s
                .i == r ? (hasWalked(to: r) ? 0 : layout.lens[r - 1] * 1000) : max(0, layout.lens[s.i] - s.kmIn) *
                1000 +
                s
                .d,
            climbs: s.i != r && st.climbs(from: s.kmIn - walkedKm(s.i)),
            onPlatform: match?.isThere == true,
            // (or on another level: in the passage below it a fix looks the same)
            elsewhere: match?.isOffLevel == true,
            fix: fresh ? .init(at: here.time, p: at(here.coordinate), acc: here.accuracy, speed: here.speed) : nil
        )
        boarding.look(q, ride: n)
    }

    /// The walk to this ride is behind them, and not only passed over because its line comes by where they still stand.
    private func hasWalked(to r: Int) -> Bool {
        r == 0 || !trip.steps[r - 1].isFoot || track?.i == r - 1 && layout.lens[r - 1] - (track?.kmIn ?? 0) < 0.03
    }
    /// The platform of the train they change from, from its end back along its line.
    private func arrival(before r: Int) -> [CLLocationCoordinate2D] {
        guard r > 1, trip.steps[r - 1].kind != .ride, trip.steps[r - 2].kind == .ride, let n = trip.steps[r - 2].ride,
              trip.rides[n].to.quay.label != trip.rides[trip.steps[r].ride ?? n].from.quay.label
        else { return [] }
        let line = layout.steps[r - 2].line, end = line.cum.last ?? 0
        return zip(line.points, line.cum).filter { $0.1 > end - T.platformOnKm }.map(\.0).reversed() +
            [line.point(atKm: max(0, end - T.platformOnKm))].compactMap(\.self)
    }
}

private nonisolated extension JourneyStep {
    /// Stairs, a ramp or a lift are still ahead on this walk, `km` along its line.
    func climbs(from km: Double) -> Bool {
        guard let p = parts else { return false }
        let levels = p.levels
        guard lines.count == 1, let line = lines.first, levels.count == line.count, levels.count > 1 else {
            return p.facts.stairsUp + p.facts.stairsDown + p.facts.escalators + p.facts.lifts > 0
        }
        let cum = LiveGeo.cumKm(line), k = cum.lastIndex { $0 <= max(0, km) } ?? 0
        return Set(levels[k...].map { $0 ?? 0 }).count > 1
    }
}
