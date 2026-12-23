import CoreGraphics
import Foundation

/// A trip as one slim line, for the bar at the top while it is under way (`barLayout` of src/app/pill.ts): its rides and what lies
/// between them, each as long as it takes, but never too short to be seen.
nonisolated struct TripLine: Equatable, Sendable {
    struct Part: Equatable, Sendable {
        /// nil: a walk, a change or a wait.
        var line: ShownLine?
        var start: Double
        var end: Double
    }
    /// A part's place on the line, in points from its leading edge.
    struct Span: Equatable, Sendable { var from: CGFloat; var to: CGFloat }

    private(set) var parts: [Part] = []
    /// Unix seconds, live.
    var departure: Double
    var arrival: Double
    /// The arrival is a minute or more later than planned.
    var isLate = false

    /// - Parameter rides: with their live times, in order
    init(departure: Double, arrival: Double, isLate: Bool = false, rides: [(line: ShownLine, start: Double, end: Double)]) {
        (self.departure, self.isLate) = (departure, isLate)
        var at = departure
        for r in rides {
            let a = max(at, r.start), b = max(a, r.end)
            if a > at || !parts.isEmpty { parts.append(Part(line: nil, start: at, end: a)) }
            parts.append(Part(line: r.line, start: a, end: b))
            at = b
        }
        self.arrival = max(arrival, at)
        if self.arrival > at || rides.isEmpty { parts.append(Part(line: nil, start: at, end: self.arrival)) }
    }

    /// How wide each part is on a line of `width` points: by its time, the shortest ones at least so that they can be seen.
    func spans(width: CGFloat) -> [Span] {
        var least = parts.enumerated().map { n, p -> CGFloat in p.line != nil ? 26 : n == 0 || n == parts.count - 1 ? 17 : 16 }
        let all = least.reduce(0, +)
        var widths = least, fixed = Set<Int>()
        if all >= width {
            least = least.map { $0 * width / all }
            widths = least
        } else {
            while true {
                let free = parts.indices.filter { !fixed.contains($0) }
                let seconds = free.reduce(0) { $0 + parts[$1].end - parts[$1].start }, room = width - fixed.reduce(0) { $0 + least[$1] }
                for i in free { widths[i] = seconds > 0 ? room * (parts[i].end - parts[i].start) / seconds : room / CGFloat(free.count) }
                let short = free.filter { widths[$0] < least[$0] }
                if short.isEmpty { break }
                for i in short { widths[i] = least[i] }
                fixed.formUnion(short)
            }
        }
        var x: CGFloat = 0
        return widths.map { w in defer { x += w }; return Span(from: x, to: x + w) }
    }

    /// Where a time is on the line.
    func place(of time: Double, in spans: [Span]) -> CGFloat {
        guard let first = spans.first, let last = spans.last, spans.count == parts.count else { return 0 }
        if time <= departure { return first.from }
        guard let i = parts.firstIndex(where: { time <= $0.end }) else { return last.to }
        let p = parts[i], s = spans[i]
        return p.end > p.start ? s.from + (s.to - s.from) * max(0, time - p.start) / (p.end - p.start) : s.to
    }
}

nonisolated extension TripLine {
    /// The trip that is being followed, with its live times.
    init?(_ plan: TripPlan) {
        guard let first = plan.firstTime, let last = plan.lastTime else { return nil }
        let rides = plan.steps.filter(\.isRide).compactMap { s -> (line: ShownLine, start: Double, end: Double)? in
            guard let line = s.shown, let a = s.departs ?? s.t0, let b = s.arrives ?? s.t1 else { return nil }
            return (line, a, b)
        }
        self.init(departure: first, arrival: last, isLate: (plan.steps.last(where: \.isRide)?.rideTo?.delayArrMin ?? 0) >= 1, rides: rides)
    }

    /// The time on the trip that a place on it stands for: GPS and the vehicle know better than the clock how far along you are.
    static func time(of place: TripPlace?, on plan: TripPlan, now: Double) -> Double {
        guard let place, plan.steps.indices.contains(place.i), plan.lens.indices.contains(place.i) else { return now }
        let s = plan.steps[place.i], length = plan.lens[place.i]
        if place.ended { return plan.lastTime ?? now }
        guard let a = s.t0, let b = s.t1 else { return now }
        return a + (b - a) * (length > 0 ? min(1, max(0, place.kmIn / length)) : 1)
    }
}
