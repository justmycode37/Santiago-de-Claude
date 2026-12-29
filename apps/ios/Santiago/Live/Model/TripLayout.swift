import CoreLocation
import Foundation

// A journey laid end to end for following it (apps/web/src/app/tracking.ts `stepLine`, `tripLayout`, `guessedKm`, `snapBoth`): each step
// with its line, measured along its length, and where a position is on it.

/// A part of a walk that is behind the traveller, from before it was asked again from where they were.
nonisolated struct WalkedPiece: Sendable {
    var coordinates: [CLLocationCoordinate2D]
    /// The level at each point, where it is known.
    var levels: [Double] = []
    /// No way is mapped there: a straight line.
    var guess = false
    var lengthKm: Double { LiveGeo.lengthKm(coordinates) }
    /// One for each point; the street's where none is known.
    var allLevels: [Double] {
        levels.count == coordinates.count ? levels : coordinates.map { _ in 0 }
    }

    /// Who comes past a place again has gone round: what is drawn behind them is one line from there on, without the loop. `near` metres is the same place, on the same level (two passages side by side are not: a wall of one's own is between them), and a loop is `least` metres long.
    static func withoutLoops(_ all: [WalkedPiece], near: Double = 2.5, least: Double = 18) -> [WalkedPiece] {
        guard let end = all.last?.coordinates.last, let top = all.last?.allLevels.last else { return all }
        var gone = 0.0
        let whole = all.reduce(0) { $0 + $1.lengthKm } * 1000
        for (k, p) in all.enumerated() {
            let levels = p.allLevels
            for i in p.coordinates.indices.dropFirst() {
                let a = p.coordinates[i - 1], b = p.coordinates[i], q = LiveGeo.project(end, onSegment: a, b),
                    len = LiveGeo.distM(a, b)
                defer { gone += len }
                // (nor a corner they came round just now)
                guard q.d < near, whole - gone - q.t * len > least, abs(levels[i - 1] - top) < 0.6,
                      abs(levels[i] - top) < 0.6 else { continue }
                let at = CLLocationCoordinate2D(
                    latitude: a.latitude + q.t * (b.latitude - a.latitude),
                    longitude: a.longitude + q.t * (b.longitude - a.longitude)
                )
                var cut = p
                (cut.coordinates, cut.levels) = (
                    Array(p.coordinates[..<i]) + [at, end],
                    Array(levels[..<i]) + [top, top]
                )
                return Array(all[..<k]) + [cut]
            }
        }
        return all
    }
}

/// A GPS position on the trip.
nonisolated struct TripSnap: Sendable, Equatable {
    /// What it was chosen by: metres off the line, and what speaks against it (going back, boarding early).
    var cost: Double
    /// Metres off the line.
    var d: Double
    var i: Int
    /// Km into the step's line, and into the whole trip.
    var kmIn: Double
    var km: Double
    /// On a stretch where no way is mapped: nobody knows how far along it you are, `walkedKmIn` is what is surely behind you.
    var walkedKmIn: Double?
    var guess: Bool { walkedKmIn != nil }
    var place: StepPlace { StepPlace(i: i, kmIn: kmIn) }
}

nonisolated struct TripLayout: Sendable {
    struct Step: Sendable {
        var line: LiveLine
        /// How many of the line's points are walked pieces: positions are looked for after them.
        var walkedPoints = 0
        /// The stretches (km) where no way is mapped.
        var guesses: [(from: Double, to: Double)] = []
        /// A ride's stops, km along the line.
        var stops: [Double] = []
    }

    private(set) var steps: [Step] = []
    private(set) var lens: [Double] = []
    /// Where each step starts, km into the trip.
    private(set) var km0: [Double] = []
    private(set) var total = 0.0

    init(_ t: JourneyTimeline, walked: [Int: [WalkedPiece]] = [:]) {
        steps = t.steps.indices.map { Self.step(t.steps[$0], walked: walked[$0] ?? []) }
        for s in steps {
            lens.append(s.line.lengthKm)
            km0.append(total)
            total += s.line.lengthKm
        }
    }

    private static func step(_ st: JourneyStep, walked: [WalkedPiece]) -> Step {
        if st.kind == .ride {
            let line = LiveLine(st.path)
            return Step(line: line, stops: st.stopAt.map { line.cum.indices.contains($0) ? line.cum[$0] : 0 })
        }
        let before = walked.flatMap(\.coordinates)
        var points = before + st.lines.flatMap { $0 }
        if points.isEmpty, st.kind == .change, let at = st.on ?? st.off { points = [at] }
        var out = Step(line: LiveLine(points), walkedPoints: before.count)
        var at = before.count
        for l in st.lines {
            let base = at, last = base + l.count - 1
            at += l.count
            guard l.count > 1 else { continue }
            let cum = out.line.cum
            guard st.routed, let p = st.parts,
                  !p.approximate else { out.guesses.append((cum[base], cum[last])); continue }
            let (a, b) = routedSpan(p, count: l.count)
            if a > 0 { out.guesses.append((cum[base], cum[base + a])) }
            if b < l.count - 1 { out.guesses.append((cum[base + b], cum[last])) }
        }
        return out
    }

    /// The part of a walk's line that is a mapped way, as places in it.
    static func routedSpan(_ p: WalkParts, count n: Int) -> (Int, Int) {
        let a = p.approxTo.map { $0 < n - 1 ? $0 : 0 } ?? 0
        return (a, p.approxFrom.map { $0 >= a && $0 < n ? $0 : n - 1 } ?? n - 1)
    }

    /// A walk's line in its mapped and guessed pieces.
    static func pieces(_ st: JourneyStep) -> [WalkedPiece] {
        st.lines.flatMap { l -> [WalkedPiece] in
            guard l.count > 1 else { return [] }
            guard st.routed, let p = st.parts, !p.approximate else { return [WalkedPiece(coordinates: l, guess: true)] }
            let (a, b) = routedSpan(p, count: l.count),
                levels = st.lines.count == 1 && p.levels.count == l.count ? p.levels.map { $0 ?? 0 } : []
            return [(0, a, true), (a, b, false), (b, l.count - 1, true)].filter { $0.1 > $0.0 }.map { WalkedPiece(
                coordinates: Array(l[$0.0 ... $0.1]),
                levels: levels.isEmpty ? [] : Array(levels[$0.0 ... $0.1]),
                guess: $0.2
            ) }
        }
    }

    /// Where the trip's line ends.
    var end: CLLocationCoordinate2D? { steps.last { !$0.line.isEmpty }?.line.points.last }

    // MARK: A position on it

    struct Reach { var lo = -Double.infinity; var hi: Double }

    /// Puts a position on the trip. `best`: within reach, not going back nor boarding early where it can be helped; `free`: where the
    /// position is nearest the line, wherever that is. `weight`: how much the metres off the line count (less on coarse GPS).
    func snap(
        _ p: CLLocationCoordinate2D,
        ref: Double,
        now: Double,
        times: [JourneyStep],
        reach: Reach? = nil,
        weight: Double = 1
    ) -> (best: TripSnap?, free: TripSnap?) {
        var best: TripSnap?, free: TripSnap?
        for (i, s) in steps.enumerated() where !s.line.isEmpty {
            let cs = s.line.points, cum = s.line.cum, st = times[i], start = km0[i]
            let early = st.kind == .ride && st.t0.map { now < $0 - 60 } == true ? 150.0 : 0
            func consider(_ d: Double, _ kmIn: Double, walked: Double? = nil, reachOnly: Bool = false) {
                let km = start + kmIn, out = reach.map { max(0, $0.lo - km, km - $0.hi) } ?? 0
                let c = d * weight + early + (km < ref ? (ref - km) * 500 : (km - ref) * 20) +
                    (out > 0 ? 1000 + out * 2000 : 0)
                if best == nil || c < best!.cost { best = TripSnap(
                    cost: c,
                    d: d,
                    i: i,
                    kmIn: kmIn,
                    km: km,
                    walkedKmIn: walked
                ) }
                let near = d + early + abs(km - ref) * 2
                if !reachOnly, free == nil || near < free!.cost { free = TripSnap(
                    cost: near,
                    d: d,
                    i: i,
                    kmIn: kmIn,
                    km: km,
                    walkedKmIn: walked
                ) }
            }
            if cs.count == 1 { consider(LiveGeo.distKm(p, cs[0]) * 1000, 0); continue }
            let first = min(s.walkedPoints, cs.count - 1), k0 = cum[first], nearEnd = LiveGeo.distKm(
                p,
                cs[cs.count - 1]
            ) < 0.025
            func walked(_ k: Double) -> Double? {
                s.guesses.first { k >= $0.from && k <= $0.to && (k > $0.from || $0.from == k0) }
                    .map { nearEnd ? k : $0.from }
            }
            for j in first ..< (cs.count - 1) {
                let q = LiveGeo.project(p, onSegment: cs[j], cs[j + 1]), k = cum[j] + q.t * (cum[j + 1] - cum[j])
                consider(q.d, k, walked: walked(k))
                // (the nearest place of a long stretch may be out of reach, and some of the stretch not)
                guard let reach else { continue }
                let s0 = start + cum[j], s1 = start + cum[j + 1], kk = start + k, lo = max(s0, reach.lo), hi = min(
                    s1,
                    reach.hi
                )
                if lo > hi || (kk >= lo && kk <= hi) || s1 <= s0 { continue }
                let kc = min(hi, max(lo, kk)), t = (kc - s0) / (s1 - s0), kin = kc == s0 ? cum[j] : kc - start,
                    a = cs[j], b = cs[j + 1]
                let at = CLLocationCoordinate2D(
                    latitude: a.latitude + (b.latitude - a.latitude) * t,
                    longitude: a.longitude + (b.longitude - a.longitude) * t
                )
                consider(LiveGeo.distKm(p, at) * 1000, kin, walked: walked(kin), reachOnly: true)
            }
        }
        return (best, free)
    }
}
