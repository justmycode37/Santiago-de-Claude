import CoreLocation
import Foundation

/// A walk of a planned journey, drawn in the layout of a station that has no walking graph of its own
/// (station-route.ts `stationJourneyRoute`).
nonisolated struct StationJourneyWalk: Hashable, Sendable {
    struct Direction: Hashable, Sendable {
        var coords: [CLLocationCoordinate2D]
        var text: String
        /// "stairs", "lift", "escalator", "ramp"; nil on the flat.
        var connector: String?
        init(coords: [CLLocationCoordinate2D], text: String, connector: String? = nil) {
            self.coords = coords; self.text = text; self.connector = connector
        }
        static func == (a: Direction,
                        b: Direction) -> Bool
        {
            a.text == b.text && a.connector == b.connector && StationJourneyWalk.same(
                a.coords,
                b.coords
            )
        }
        func hash(into h: inout Hasher) {
            h.combine(text); h.combine(coords.count)
        }
    }
    struct Part: Hashable, Sendable {
        var coords: [CLLocationCoordinate2D]
        /// The level at each point, where it is known; empty: not known.
        var levels: [Double?] = []
        var directions: [Direction] = []
        /// Drawn as a straight line: not a way.
        var approx = false
        /// The straight line at its end starts at this point, the one at its start ends at that one.
        var approxFrom: Int?
        var approxTo: Int?
        init(
            coords: [CLLocationCoordinate2D],
            levels: [Double?] = [],
            directions: [Direction] = [],
            approx: Bool = false,
            approxFrom: Int? = nil,
            approxTo: Int? = nil
        ) {
            self.coords = coords; self.levels = levels; self.directions = directions; self.approx = approx; self
                .approxFrom = approxFrom; self.approxTo = approxTo
        }
        static func == (a: Part, b: Part) -> Bool {
            a.approx == b.approx && a.approxFrom == b.approxFrom && a.approxTo == b.approxTo && a.levels == b
                .levels && a.directions == b.directions && StationJourneyWalk.same(
                    a.coords,
                    b.coords
                )
        }
        func hash(into h: inout Hasher) {
            h.combine(coords.count); h.combine(levels); h.combine(directions)
        }
    }
    var parts: [Part]
    /// The walk leads to a train here (its last stretch in the station is shown), else from one (its first).
    var boarding: Bool

    private static func same(_ a: [CLLocationCoordinate2D], _ b: [CLLocationCoordinate2D]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
    }

    private struct Piece { var start: Station3D.XYL; var end: Station3D.XYL; var direction: Int? }
    private struct Pair: Hashable { var a, b, c, d: Double }

    /// The stretch of the walk inside the station (12 m around its extent), as a route.
    func route(in model: Station3D.Model, fallbackLevel: Double = 0) -> StationRouter.Route? {
        typealias XYL = Station3D.XYL
        let box = model.bbox
        func lerp(_ a: XYL, _ b: XYL, _ t: Double) -> XYL {
            XYL(
                a.x + t * (b.x - a.x),
                a.y + t * (b.y - a.y),
                a.level + t * (b.level - a.level)
            )
        }
        func clip(_ a: XYL, _ b: XYL) -> (start: XYL, end: XYL, exits: Bool)? {
            var lo = 0.0, hi = 1.0
            for (s, d, mn, mx) in [(a.x, b.x - a.x, box.x - 12, box.z + 12), (a.y, b.y - a.y, box.y - 12, box.w + 12)] {
                if d == 0 { if s < mn || s > mx { return nil }; continue }
                let t = (mn - s) / d, u = (mx - s) / d
                lo = max(lo, min(t, u)); hi = min(hi, max(t, u))
            }
            return hi <= lo ? nil : (lo == 0 ? a : lerp(a, b, lo), hi == 1 ? b : lerp(a, b, hi), hi < 1)
        }
        var directions: [Direction] = []
        var runs: [[Piece]] = [], run: [Piece] = []
        func endRun() {
            if !run.isEmpty { runs.append(run) }; run = []
        }
        for part in parts {
            let first = part.approxTo ?? 0, last = part.approxFrom ?? part.coords.count - 1
            if part.approx || last <= first { endRun(); continue }
            if first > 0 { endRun() }
            // (the piece of a direction, by its two points; a point alone is the last direction's that starts a piece there)
            var byEdge: [Pair: Int] = [:], byPoint: [Pair: Int] = [:]
            for d in part.directions {
                let id = directions.count
                directions.append(d)
                for i in d.coords.indices.dropLast() {
                    let a = d.coords[i], b = d.coords[i + 1]
                    byPoint[Pair(a: a.longitude, b: a.latitude, c: 0, d: 0)] = id
                    byEdge[Pair(a: a.longitude, b: a.latitude, c: b.longitude, d: b.latitude)] = id
                }
            }
            func levelAt(_ i: Int) -> Double? {
                i < part.levels.count ? part.levels[i] : nil
            }
            var level = (first ... last).lazy.compactMap(levelAt).first ?? run.last?.end.level ?? fallbackLevel
            func point(_ i: Int) -> XYL {
                level = levelAt(i) ?? level
                let p = model.toLocal(part.coords[i])
                return XYL(p.x, p.y, level)
            }
            var a = point(first)
            for i in first ..< last {
                let b = point(i + 1), seg = clip(a, b)
                a = b
                guard let seg else { endRun(); continue }
                if let prev = run.last?.end,
                   hypot(prev.x - seg.start.x, prev.y - seg.start.y) > 0.05 || abs(prev.level - seg.start.level) >
                   0.001 { endRun() }
                if hypot(seg.start.x - seg.end.x, seg.start.y - seg.end.y) > 0.01 || seg.start.level != seg.end.level {
                    let c = part.coords[i], n = part.coords[i + 1]
                    run.append(Piece(start: seg.start, end: seg.end,
                                     direction: byEdge[Pair(
                                         a: c.longitude,
                                         b: c.latitude,
                                         c: n.longitude,
                                         d: n.latitude
                                     )] ?? byPoint[Pair(a: c.longitude, b: c.latitude, c: 0, d: 0)]))
                }
                if seg.exits { endRun() }
            }
            if last < part.coords.count - 1 { endRun() }
        }
        endRun()
        guard let path = boarding ? runs.last : runs.first, !path.isEmpty else { return nil }
        let points = [path[0].start] + path.map(\.end)
        var dists = [0.0], steps: [StationRouter.Step] = [], seconds = 0.0
        var i = 0
        while i < path.count {
            let from = i, direction = path[i].direction
            let kind: StationRouter.StepKind = switch direction.flatMap({ directions[$0].connector }) {
            case "lift": .elevator
            case "stairs": .stairs
            case "ramp": .ramp
            case "escalator": .escalator
            default: .walk
            }
            repeat {
                let p = path[i]
                i += 1
                let dz = model.z(p.end.level) - model.z(p.start.level), flat = hypot(
                    p.end.x - p.start.x,
                    p.end.y - p.start.y
                )
                dists.append(dists[dists.count - 1] + (kind == .elevator ? 0 : hypot(flat, dz)))
            } while i < path.count && path[i].direction == direction
            let level = points[from].level, toLevel = points[i].level, len = dists[i] - dists[from]
            let s = kind == .elevator ? 15 : len / 1.3
            seconds += s
            let text = direction.map { directions[$0].text } ?? ""
            steps.append(.init(
                kind: kind,
                from: from,
                to: i,
                level: level,
                toLevel: toLevel,
                dir: toLevel == level ? nil : toLevel > level ? "up" : "down",
                len: Int(StationRouter.jsRound(len)),
                seconds: Int(StationRouter.jsRound(s)),
                text: text.isEmpty ? String(localized: "Follow the walking route") : text
            ))
        }
        let end = points.count - 1, level = points[end].level
        steps.append(.init(
            kind: .arrive,
            from: end,
            to: end,
            level: level,
            toLevel: level,
            dir: nil,
            len: 0,
            seconds: 0,
            text: String(localized: "Arrive at the end of the station walk")
        ))
        return .init(
            points: points,
            nodes: [],
            length: Int(StationRouter.jsRound(dists[end])),
            seconds: Int(StationRouter.jsRound(seconds)),
            steps: steps,
            dists: dists,
            edges: path.map { _ in -1 },
            fromDist: 0,
            toDist: 0
        )
    }
}
