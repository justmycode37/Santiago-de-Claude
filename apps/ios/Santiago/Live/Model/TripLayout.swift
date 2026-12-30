import CoreLocation
import Foundation

// The lines as drawn. Rust matches positions to these same cumulative distances.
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
nonisolated struct TripSnap: Sendable, Equatable, Decodable {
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

    // Send the immutable geometry once per layout. Live departure times can change on every fix.
    struct Geometry: Encodable {
        var start: Double, mode: String, points: [[Double]], walked: Int, guesses: [[Double]]
        var stops: [Double], levels: [Double?]
    }
    func geometry(_ trip: JourneyTimeline) -> [Geometry] {
        steps.indices.map { i in
            let step = steps[i], st = trip.steps[i]
            let mode = st.kind == .ride ? (trip.rides[st.ride!].line.mode == .train ? "train" : "local") : "foot"
            let points = zip(step.line.points, step.line.cum).map { p, km in [p.latitude, p.longitude, km] }
            return Geometry(start: km0[i], mode: mode, points: points, walked: step.walkedPoints,
                            guesses: step.guesses.map { [$0.from, $0.to] }, stops: step.stops,
                            levels: st.lines.count == 1 ? st.parts?.levels ?? [] : [])
        }
    }
}
