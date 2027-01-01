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
        /// The level of each point, where those of a walk are known.
        var levels: [Double?] = []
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
        let before = walked.flatMap(\.coordinates), levels = st.lines.count == 1 ? st.parts?.levels ?? [] : []
        var points = before + st.lines.flatMap { $0 }
        if points.isEmpty, st.kind == .change, let at = st.on ?? st.off { points = [at] }
        var out = Step(line: LiveLine(points), walkedPoints: before.count)
        if !levels.isEmpty { out.levels = walked.flatMap(\.allLevels) + levels }
        var at = 0
        for p in walked {
            if p.guess { out.guesses.append((out.line.cum[at], out.line.cum[at + p.coordinates.count - 1])) }
            at += p.coordinates.count
        }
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

    /// It as the rules measure on it. Sent once for each layout: the live times can change with every fix.
    func lines(_ trip: JourneyTimeline) -> [FollowWire.Line] {
        steps.indices.map { i in
            let step = steps[i], st = trip.steps[i]
            return .init(
                guesses: step.guesses.map { .init(a: $0.from, b: $0.to) },
                km: Array(step.line.cum.prefix(step.line.points.count)), // (one without a way has none)
                levels: step.levels,
                mode: st.kind == .ride ? (trip.rides[st.ride!].line.mode == .train ? .train : .local) : .foot,
                points: step.line.points.map(FollowWire.point),
                stops: step.stops,
                walked: step.walkedPoints
            )
        }
    }
}

nonisolated extension WalkedPiece {
    init(_ p: FollowWire.WalkedPiece) {
        self.init(coordinates: p.points.map { .init($0) }, levels: p.levels, guess: p.guess)
    }
}
