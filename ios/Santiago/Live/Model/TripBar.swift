import Foundation

/// The trip on one line, by time (src/app/pill.ts `barLayout`): its rides in their colours, what lies between them as dots. Each part is
/// at least so wide that it can be told apart; the rest is shared out by time.
nonisolated struct TripBar: Sendable, Equatable {
    struct Part: Sendable, Equatable {
        /// The ride's line; nil: a walk or a wait.
        var line: ShownLine?
        var from: Double, to: Double
        var x0 = 0.0, x1 = 0.0
    }
    private(set) var parts: [Part] = []
    let start: Double, end: Double

    static let pad = 10.0, rideWidth = 26.0, betweenWidth = 16.0, endWidth = 17.0

    init(_ t: JourneyTimeline, width: Double) {
        (start, end) = (t.start, max(t.start, t.end))
        var at = start, mins: [Double] = [], rides = 0
        for s in t.steps where s.kind == .ride {
            guard let n = s.ride, let a = s.t0, let b = s.t1 else { continue }
            let from = max(at, a), to = max(from, b)
            if from > at || rides > 0 { parts.append(Part(from: at, to: from)); mins.append(rides > 0 ? Self.betweenWidth : Self.endWidth) }
            parts.append(Part(line: t.rides[n].line, from: from, to: to))
            mins.append(Self.rideWidth)
            (at, rides) = (to, rides + 1)
        }
        if end > at || rides == 0 { parts.append(Part(from: at, to: max(at, end))); mins.append(Self.endWidth) }
        let widths = Self.share(max(0, width - 2 * Self.pad), parts.map { $0.to - $0.from }, mins)
        var x = Self.pad
        for i in parts.indices { (parts[i].x0, x) = (x, x + widths[i]); parts[i].x1 = x }
    }

    /// Shares `length` out by weight, none below its least width; all narrower alike where they do not fit.
    static func share(_ length: Double, _ weights: [Double], _ mins: [Double]) -> [Double] {
        let least = mins.reduce(0, +)
        guard least < length else { return mins.map { least > 0 ? $0 * length / least : 0 } }
        var fixed = Set<Int>()
        while true {
            let free = weights.indices.filter { !fixed.contains($0) }, weight = free.reduce(0) { $0 + weights[$1] }
            let left = length - fixed.reduce(0) { $0 + mins[$1] }
            let out = weights.indices.map { fixed.contains($0) ? mins[$0] : weight > 0 ? weights[$0] / weight * left : left / Double(free.count) }
            let low = free.filter { out[$0] < mins[$0] }
            if low.isEmpty { return out }
            fixed.formUnion(low)
        }
    }

    /// Where a share of the trip's time (0…1) is.
    func x(at share: Double) -> Double {
        guard let first = parts.first, let last = parts.last else { return Self.pad }
        let t = start + min(1, max(0, share)) * (end - start), p = parts.first { t <= $0.to } ?? last
        if share <= 0 { return first.x0 }
        return p.to > p.from ? p.x0 + (p.x1 - p.x0) * min(1, max(0, (t - p.from) / (p.to - p.from))) : p.x1
    }
}
