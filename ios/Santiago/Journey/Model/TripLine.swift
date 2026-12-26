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

    // MARK: As it is drawn

    /// So much is free on both sides of the line, for the marks at its ends.
    static let pad: CGFloat = 6
    /// What is drawn on `width` points (`drawBarArt`), in points from the leading edge.
    struct Art: Equatable, Sendable {
        struct Ride: Equatable, Sendable { var part: Int, from: CGFloat, to: CGFloat }
        var spans: [Span]
        /// The rides' lines, a little shorter than their parts where they change.
        var rides: [Ride] = []
        /// A round end at each stop where they get on or off, and where the trip ends.
        var stops: [CGFloat] = []
        /// The ways between, dotted.
        var dots: [CGFloat] = []
    }
    func art(width: CGFloat) -> Art {
        var art = Art(spans: spans(width: max(0, width - Self.pad * 2)).map { Span(from: $0.from + Self.pad, to: $0.to + Self.pad) })
        for (n, s) in art.spans.enumerated() {
            let isFirst = n == 0, isLast = n == parts.count - 1
            if parts[n].line != nil {
                let from = isFirst ? s.from : s.from + 4, to = max(from, isLast ? s.to : s.to - 4)
                art.rides.append(.init(part: n, from: from, to: to))
                if !isFirst { art.stops.append(from) }
                if !isLast { art.stops.append(to) }
            } else {
                let from = s.from + (isFirst ? 10 : 6), to = s.to - (isLast ? 10 : 6), count = max(1, Int(max(0, to - from) / 8) + 1)
                art.dots += (0..<count).map { (from + to) / 2 + (CGFloat($0) - CGFloat(count - 1) / 2) * 8 }
            }
        }
        if let end = art.spans.last { art.stops.append(end.to) }
        return art
    }
    /// Where the traveller is on it: at its edge before the trip, and past it afterwards.
    func here(at time: Double, in art: Art, width: CGFloat) -> CGFloat { time <= departure ? 0 : time >= arrival ? width : place(of: time, in: art.spans) }
    /// The dot of where they are is there on the way, and with a position already at its start.
    func showsTraveller(at time: Double, isByPosition: Bool) -> Bool { time < arrival && (isByPosition || time > departure) }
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
    func time(at share: Double) -> Double { departure + min(1, max(0, share)) * (arrival - departure) }
}

nonisolated extension JourneyTimeline {
    /// How many minutes later than in the timetable it arrives (below 0: earlier), wherever that is said: over the steps, on the bar, on the
    /// Lock Screen. (Not against `journey.arr`: that has the delay known when it was planned.)
    var arrivesLate: Int { rides.last?.to.lateMinutes(arrival: true) ?? 0 }
}
