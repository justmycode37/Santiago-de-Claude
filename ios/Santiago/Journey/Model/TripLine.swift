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
        let rides = t.lineRides.map { i in (line: t.rides[t.steps[i].ride!].line, start: t.steps[i].t0!, end: t.steps[i].t1!) }
        self.init(departure: t.start, arrival: t.end, late: t.arrivesLate, rides: rides)
    }

    /// The time that a share (0…1) of the trip stands for (`TripFollower.share`: GPS and the vehicle know better than the clock how far
    /// along you are).
    func time(at share: Double) -> Double { departure + min(1, max(0, share)) * (arrival - departure) }
}

// MARK: - What a tap on it is for

nonisolated extension TripLine {
    /// A stretch that is tapped as one: a ride, or a way between with room enough of its own.
    struct Target: Equatable, Sendable { var from: CGFloat, to: CGFloat, isRide: Bool, parts: [Int] }
    /// A finger's width.
    static let finger: CGFloat = 44

    /// From one edge to the other: ways too short for a finger go to the rides beside them, and a short ride takes from the ways, or is one with
    /// the ride beside it (`barTargets` of src/geom2d.ts).
    func targets(in spans: [Span], width: CGFloat) -> [Target] {
        var t = spans.enumerated().map { Target(from: $1.from, to: $1.to, isRide: parts[$0].line != nil, parts: [$0]) }
        guard !t.isEmpty else { return [] }
        (t[0].from, t[t.count - 1].to) = (0, width)
        func size(_ i: Int) -> CGFloat { t[i].to - t[i].from }
        func dissolve(_ i: Int) {
            let g = t[i], hasLeft = i > 0, hasRight = i < t.count - 1
            if hasLeft { t[i - 1].to = hasRight ? (g.from + g.to) / 2 : g.to }
            if hasRight { t[i + 1].from = hasLeft ? (g.from + g.to) / 2 : g.from }
            t.remove(at: i)
        }
        while true {
            if t.count > 1, let gap = t.indices.first(where: { !t[$0].isRide && size($0) < Self.finger }) {
                dissolve(gap)
                continue
            }
            guard let r = t.indices.filter({ t[$0].isRide && size($0) < Self.finger }).min(by: { size($0) < size($1) }) else { break }
            let beside = [r - 1, r + 1].filter(t.indices.contains)
            if let gap = beside.filter({ !t[$0].isRide }).min(by: { size($0) > size($1) }) {
                let need = Self.finger - size(r)
                if size(gap) - need < Self.finger { dissolve(gap) } else if gap < r { t[gap].to -= need; t[r].from -= need } else { t[gap].from += need; t[r].to += need }
            } else if let other = beside.filter({ t[$0].isRide }).min(by: { size($0) < size($1) }) {
                let first = min(r, other)
                t[first].to = t[first + 1].to
                t[first].parts += t[first + 1].parts
                t.remove(at: first + 1)
            } else { break }
        }
        return t
    }

    /// What a stretch does: it goes along with the vehicle of a ride, or shows a step on the map.
    struct Control: Equatable, Sendable {
        enum Use: Equatable, Sendable { case ride(step: Int), step(Int) }
        var from: CGFloat, to: CGFloat, use: Use
    }

    /// The line from edge to edge, by what a tap there does (`start` of src/app/pill.ts, the click on `jBar`). On a stretch with several rides it is the one
    /// the map goes along with, else the first that is not over; on a way between, the step under way at that time.
    /// - Parameters:
    ///   - at: where the traveller is, as a time
    ///   - followed: the ride the map goes along with, counted from the first (0)
    func controls(on t: JourneyTimeline, in spans: [Span], width: CGFloat, at now: Double, followed: Int?) -> [Control] {
        let rides = t.lineRides, order = parts.indices.filter { parts[$0].line != nil }
        var out: [Control] = []
        for z in targets(in: spans, width: width) {
            if z.isRide {
                let part = z.parts.first { order.firstIndex(of: $0) == followed } ?? z.parts.first { parts[$0].end > now } ?? z.parts[z.parts.count - 1]
                out.append(Control(from: z.from, to: z.to, use: .ride(step: rides[order.firstIndex(of: part)!])))
                continue
            }
            let p = parts[z.parts[0]], s = spans[z.parts[0]]
            func x(_ time: Double) -> CGFloat { s.from + (s.to - s.from) * (time - p.start) / (p.end - p.start) }
            func time(_ x: CGFloat) -> Double { s.to > s.from ? p.start + (p.end - p.start) * min(1, max(0, (x - s.from) / (s.to - s.from))) : p.start }
            let turns = (t.steps.compactMap(\.t0) + [arrival - 1]).filter { $0 > p.start && $0 < p.end }.map(x).filter { $0 > z.from && $0 < z.to }
            let edges = [z.from] + turns.sorted() + [z.to]
            for (a, b) in zip(edges, edges.dropFirst()) where b > a {
                let at = time((a + b) / 2), step = at >= arrival - 1 ? t.steps.count - 1 : t.step(at: at)
                if let last = out.last, last.use == .step(step), last.to == a { out[out.count - 1].to = b } else { out.append(Control(from: a, to: b, use: .step(step))) }
            }
        }
        return out
    }
}

nonisolated extension JourneyTimeline {
    /// The steps that are the rides of its line, in order.
    var lineRides: [Int] { steps.indices.filter { steps[$0].kind == .ride && steps[$0].ride != nil && steps[$0].t0 != nil && steps[$0].t1 != nil } }
    /// The last step that has begun by then.
    func step(at time: Double) -> Int { steps.indices.last { i in steps[i].t0.map { $0 <= time } == true } ?? 0 }

    /// How many minutes later than in the timetable it arrives (below 0: earlier), wherever that is said: over the steps, on the bar, on the
    /// Lock Screen. (Not against `journey.arr`: that has the delay known when it was planned.)
    var arrivesLate: Int { rides.last?.to.lateMinutes(arrival: true) ?? 0 }
}
