import Foundation

/// The indoor router's inputs and outputs (station-route.ts in the web app; stations3d/SCHEMA.md, "Router").
nonisolated extension StationRouter {
    typealias XY = Station3D.XY
    typealias XYL = Station3D.XYL

    /// A platform or stop edge: a stop id and / or a platform name ("7", "7A-D", "Kante H").
    struct StopRef: Encodable, Hashable, Sendable {
        var uic: String?
        /// Compared by `platformKey`; sectors in it ("7A-D", "7 B") are aimed at.
        var ref: String
        /// "B" or "A-D": aim at these sectors of the platform instead of the whole platform.
        var sector: String?
        /// A point on this platform to aim at (a coach door): the nearest point of its walkway within 9 m.
        var at: XY?
        init(uic: String? = nil, ref: String, sector: String? = nil, at: XY? = nil) {
            self.uic = uic; self.ref = ref; self.sector = sector; self.at = at
        }
    }

    /// Where a route starts or ends.
    enum Endpoint: Hashable, Sendable {
        /// A platform (the whole of it, or the sectors / point it names); `fallback` is used when the model has no
        /// such stop.
        case stop(StopRef, fallback: XY? = nil, level: Double? = nil, number: Double? = nil)
        case node(Int)
        /// Already matched to a walkable edge. Do not project onto a parallel path or another floor again.
        case matched(edge: Int, share: Double)
        case entrance(String)
        /// A free position, on a level when it is known (else outdoor street level is preferred).
        case position(XY, level: Double?)
        /// A bay without a name: that stop's nearest to a place, no further from it than `tolerance` metres. `number`: that of its floor.
        case bay(XY, uic: String, tolerance: Double, number: Double?)
    }

    /// The journey settings the router reads; the stricter ones imply the others (wheelchair → stepFree → the rest).
    struct Prefs: Encodable, Hashable, Sendable {
        var stepFree = false
        var fewerStairs = false
        var noEscalators = false
        var wheelchair = false
        var walkKmh = 4.7
        /// The day closures are evaluated for, "YYYY-MM-DD"; nil = today in Switzerland.
        var day: String?
        /// Its time counts for a journey: only from the stops that are meant, not from another place near them.
        var timed = false
        init(stepFree: Bool = false, fewerStairs: Bool = false, noEscalators: Bool = false, wheelchair: Bool = false,
             walkKmh: Double = 4.7, day: String? = nil)
        {
            self.stepFree = stepFree; self.fewerStairs = fewerStairs; self.noEscalators = noEscalators
            self.wheelchair = wheelchair; self.walkKmh = walkKmh; self.day = day
        }
    }

    enum StepKind: String, Decodable, Sendable {
        case walk, stairs, escalator, ramp, elevator, arrive
        /// On the level: not a way up or down.
        var isWalk: Bool { self == .walk || self == .arrive }
    }
    enum Turn: String, Decodable,
        Sendable { case left, right, bearLeft = "bear-left", bearRight = "bear-right", straight, around }
    enum Relaxed: String, Decodable, Sendable { case wheelchair, stepFree, noEscalators }

    struct Step: Hashable, Sendable {
        var kind: StepKind
        /// Indices into the route's points: the step covers points[from] … points[to].
        var from: Int
        var to: Int
        var level: Double
        var toLevel: Double
        /// "up" / "down" for a change of level.
        var dir: String?
        /// Metres, rounded.
        var len: Int
        var seconds: Int
        var text: String
        var turn: Turn?
        /// What a walk goes through or along, or where a level change arrives ("platform 7", "the underpass").
        var place: String?
        /// This step breaks a preference (see `Route.relaxed`).
        var warn = false
        /// On the arrive step: the sectors aimed at, "B" or "A–D".
        var sector: String?
    }

    /// A closure that matters for a route.
    struct ClosureInfo: Decodable, Hashable, Sendable {
        var what: String
        var kind: String?
        var name: String?
        var ref: String?
        var mode: String?
        var note: String?
        var from: String?
        var until: String?
    }

    /// Where on a whole platform the route was taken to start or end: "from the stairs at sector B".
    struct Assumed: Hashable, Decodable, Sendable {
        var sector: String?
        var xy: XY
        var text: String
    }

    struct Route: Sendable {
        var points: [XYL]
        var nodes: [Int]
        /// Metres.
        var length: Int
        var seconds: Int
        /// Consecutive, covering all points; the last one is the arrive step.
        var steps: [Step]
        /// Metres from the start at each point (stairs and ramps along the slope, lifts 0).
        var dists: [Double]
        /// Graph edge for each piece points[i] → points[i + 1] (-1: none).
        var edges: [Int]
        var fromDist: Double
        var toDist: Double
        /// Its line lies on the floors as one walks there: nothing is to be made smoother.
        var isLaid = false
        /// The graph's own points of a line that is laid, and which of `points` each is beside: the filter's guesses are on the graph.
        var graph: [(point: XYL, index: Int)] = []
        var same = false
        var relaxed: [Relaxed] = []
        var closed: [ClosureInfo] = []
        var incomplete = false
        var throughClosed = false
        var blocked = false
        var fromAssumed: Assumed?
        var toAssumed: Assumed?
        var notice: String?
        var fromStop: Station3D.Stop?
        var toStop: Station3D.Stop?
        var fromSectors: [String]?
        var toSectors: [String]?
        var fromAt = false
        var toAt = false

        /// The point that many metres along the route (clamped). At a lift (two points at one x, y) the later one.
        func point(at m: Double) -> XYL {
            guard let first = points.first else { return XYL(0, 0, 0) }
            guard m > 0 else { return first }
            if m >= dists[dists.count - 1] { return points[points.count - 1] }
            var lo = 0, hi = dists.count - 1
            while hi - lo > 1 { let mid = (lo + hi) >> 1; if dists[mid] <= m { lo = mid } else { hi = mid } }
            let seg = dists[hi] - dists[lo], t = seg > 0 ? (m - dists[lo]) / seg : 0
            let p = points[lo], q = points[hi]
            return XYL(p.x + t * (q.x - p.x), p.y + t * (q.y - p.y), p.level + t * (q.level - p.level))
        }

        /// Metres along the route where a step starts.
        func distance(ofStep i: Int) -> Double {
            guard steps.indices.contains(i) else { return 0 }
            return dists[steps[i].from]
        }
    }

    struct SectorTime: Hashable, Sendable, Decodable {
        private enum CodingKeys: CodingKey { case name, seconds, length, via, warn }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            seconds = try c.decode(Int.self, forKey: .seconds)
            length = try c.decode(Int.self, forKey: .length)
            via = try c.decodeIfPresent(String.self, forKey: .via)
            warn = try c.decodeIfPresent(Bool.self, forKey: .warn) ?? false
        }
        var name: String
        var seconds: Int
        var length: Int
        /// The first level change used: "stairs", "escalator", "ramp", "elevator" or nil.
        var via: String?
        var warn = false
    }

    struct SectorTimes: Decodable, Hashable, Sendable {
        /// The sector with the best route for these preferences.
        var best: String
        var sectors: [SectorTime]
        var spreadSeconds: Int
    }
}

nonisolated extension StationRouter.Endpoint: Encodable {
    private enum Key: CodingKey { case node, entrance, stop, xy, level, number, edge, s, uic, tolerance }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .node(let n): try c.encode(n, forKey: .node)
        case .matched(let edge, let share):
            try c.encode(edge, forKey: .edge)
            try c.encode(share, forKey: .s)
        case .entrance(let name): try c.encode(name, forKey: .entrance)
        case .stop(let ref, let xy, let level, let number):
            try c.encode(ref, forKey: .stop)
            try c.encodeIfPresent(xy, forKey: .xy)
            try c.encodeIfPresent(level, forKey: .level)
            try c.encodeIfPresent(number, forKey: .number)
        case .position(let xy, let level):
            try c.encode(xy, forKey: .xy)
            try c.encodeIfPresent(level, forKey: .level)
        case .bay(let xy, let uic, let tolerance, let number):
            try c.encode(xy, forKey: .xy)
            try c.encode(uic, forKey: .uic)
            try c.encode(tolerance, forKey: .tolerance)
            try c.encodeIfPresent(number, forKey: .number)
        }
    }
}
