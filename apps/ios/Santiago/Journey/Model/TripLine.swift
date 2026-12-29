import CoreGraphics
import Foundation

/// A trip as one slim line, for the bar at the top while it is under way (`barLayout` of apps/web/src/app/pill.ts): its rides and what lies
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
    /// How many minutes later than planned it arrives; 0 on time or early.
    var late = 0

    /// - Parameter rides: with their live times, in order
    init(departure: Double, arrival: Double, late: Int = 0, rides: [(line: ShownLine, start: Double, end: Double)]) {
        (self.departure, self.late) = (departure, max(0, late))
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
        var least = parts.enumerated()
            .map { n, p -> CGFloat in p.line != nil ? 26 : n == 0 || n == parts.count - 1 ? 17 : 16 }
        let all = least.reduce(0, +)
        var widths = least, fixed = Set<Int>()
        if all >= width {
            least = least.map { $0 * width / all }
            widths = least
        } else {
            while true {
                let free = parts.indices.filter { !fixed.contains($0) }
                let seconds = free.reduce(0) { $0 + parts[$1].end - parts[$1].start },
                    room = width - fixed.reduce(0) { $0 + least[$1] }
                for i in free {
                    widths[i] = seconds > 0 ? room * (parts[i].end - parts[i].start) / seconds : room /
                        CGFloat(free.count)
                }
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
    /// A journey with its live times.
    init(_ t: JourneyTimeline) {
        let rides = t.steps.compactMap { s -> (line: ShownLine, start: Double, end: Double)? in
            guard s.kind == .ride, let n = s.ride, let a = s.t0, let b = s.t1 else { return nil }
            return (t.rides[n].line, a, b)
        }
        self.init(departure: t.start, arrival: t.end, late: t.arrivesLate, rides: rides)
    }

    /// The time that a share (0…1) of the trip stands for (`TripFollower.share`: GPS and the vehicle know better than the clock how far
    /// along you are).
    func time(at share: Double) -> Double {
        departure + min(1, max(0, share)) * (arrival - departure)
    }
}

nonisolated extension JourneyTimeline {
    /// How many minutes later than in the timetable it arrives (below 0: earlier), wherever that is said: over the steps, on the bar, on the
    /// Lock Screen. (Not against `journey.arr`: that has the delay known when it was planned.)
    var arrivesLate: Int { rides.last?.to.lateMinutes(arrival: true) ?? 0 }
}
