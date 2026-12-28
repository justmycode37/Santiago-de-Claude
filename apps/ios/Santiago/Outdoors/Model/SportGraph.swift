import Foundation

// What the ski and the bike router share: the graph's points, its walks, the shortest way (Dijkstra) and the steps made of
// it (apps/web/src/extensions/sport-core.ts).

/// One step of a route.
nonisolated struct SportLeg: Hashable, Sendable {
    /// `way`: a run or a trail.
    enum Kind: Sendable { case way, lift, walk }
    var kind: Kind
    /// Its name or number, "" without one.
    var name: String
    /// A lift's kind.
    var liftKind: String?
    /// A run's or trail's difficulty as mapped; nil: not rated.
    var grade: Int?
    var metres: Double
    var seconds: Double
    var up = 0.0
    var down = 0.0
    var path: [SportPoint]
}

/// A way through an area: a route option.
nonisolated struct SportRoute: Hashable, Sendable {
    var seconds: Double
    var metres: Double
    var up = 0.0
    var down = 0.0
    var legs: [SportLeg]
    /// The hardest run or trail on it (`SkiGrade` or S0…S5).
    var hardest: Int

    var liftCount: Int { legs.count { $0.kind == .lift } }
    var usesWays: Bool { legs.contains { $0.kind == .way } }
}

nonisolated struct SportEdge: Sendable {
    var to: Int
    var s: Double
    var m: Double
    var dz = 0.0
    /// The lift, or the way after the lifts; −1: on foot.
    var f: Int
    /// A trail's difficulty; −1: none.
    var grade = -1
    /// Goes on from the lift piece before: part of its step.
    var goesOn = false
    var path: Path

    /// What it draws: the line between its two points, a lift's whole line, or nothing (the end of a lift it stands on).
    enum Path: Sendable { case line, lift(reversed: Bool), none }
}

/// The points of a graph, one per position, each with the one lift or way it is on (−2: several).
nonisolated struct SportVertices {
    private(set) var points: [SportPoint] = []
    private(set) var owner: [Int] = []
    private var ids: [SportPoint: Int] = [:]

    mutating func vertex(_ p: SportPoint, on f: Int) -> Int {
        if let i = ids[p] {
            if owner[i] != f { owner[i] = -2 }
            return i
        }
        ids[p] = points.count
        points.append(p)
        owner.append(f)
        return points.count - 1
    }
}

nonisolated enum SportGraph {
    /// Joins points of different lifts and ways within `joinM` of each other by a walk (OpenStreetMap seldom joins a run to the
    /// station it ends at). A walk leads to the copy of its point after `foot`, which has no walks of its own.
    static func addWalks(
        _ v: SportVertices,
        _ grid: SportGrid,
        into out: inout [[SportEdge]],
        foot: Int,
        edge: (_ i: Int, _ j: Int, _ m: Double) -> SportEdge
    ) {
        for i in v.points.indices {
            grid.near(v.points[i], SportGeo.joinM) { j, m in
                if j != i, v.owner[i] != v.owner[j] || v.owner[i] == -2 { out[i].append(edge(i, foot + j, m)) }
            }
        }
    }

    struct Reached { var best: [Double]; var from: [Int]; var via: [SportEdge?] }

    static func dijkstra(
        _ out: [[SportEdge]],
        from src: Int,
        to stop: Int = -1,
        allow: (SportEdge) -> Bool = { _ in true }
    ) -> Reached {
        var r = Reached(
            best: Array(repeating: .infinity, count: out.count),
            from: Array(repeating: -1, count: out.count),
            via: Array(repeating: nil, count: out.count)
        )
        var heap: [(s: Double, v: Int)] = [(0, src)]
        r.best[src] = 0
        while let (s, v) = heap.first {
            let last = heap.removeLast()
            if !heap.isEmpty {
                heap[0] = last
                var i = 0, l = 1
                while l < heap.count {
                    let m = l + 1 < heap.count && heap[l + 1].s < heap[l].s ? l + 1 : l
                    if heap[m].s >= heap[i].s { break }
                    heap.swapAt(m, i)
                    i = m
                    l = 2 * i + 1
                }
            }
            if s > r.best[v] { continue }
            if v == stop { break }
            for e in out[v] {
                let t = s + e.s
                if t >= r.best[e.to] || !allow(e) { continue }
                r.best[e.to] = t
                r.from[e.to] = v
                r.via[e.to] = e
                heap.append((t, e.to))
                var i = heap.count - 1
                while i > 0, heap[(i - 1) >> 1].s > heap[i].s {
                    heap.swapAt((i - 1) >> 1, i)
                    i = (i - 1) >> 1
                }
            }
        }
        return r
    }

    /// The steps of the way found from S to T: the edges on one lift or way are one step, and so are steps of the same kind and
    /// name after each other.
    static func legs(
        _ r: Reached,
        from S: Int,
        to T: Int,
        points: [SportPoint],
        lifts: [SportLift],
        make: (SportEdge, [SportPoint]) -> SportLeg
    ) -> [SportLeg] {
        var steps: [(from: Int, edge: SportEdge)] = []
        var v = T
        while v != S, let e = r.via[v] {
            steps.append((r.from[v], e))
            v = r.from[v]
        }
        var legs: [SportLeg] = [], last: Int?
        for (from, e) in steps.reversed() {
            let path: [SportPoint]
            switch e.path {
            case .line: path = [points[from], points[e.to]]
            case .none: path = [points[e.to]]
            case .lift(let reversed): path = reversed ? lifts[e.f].path.reversed() : lifts[e.f].path
            }
            if !legs.isEmpty, e.f == last || e.goesOn {
                join(
                    &legs[legs.count - 1],
                    metres: e.m,
                    seconds: e.s,
                    up: max(0, e.dz),
                    down: max(0, -e.dz),
                    path: path
                )
            } else {
                legs.append(make(e, path))
            }
            last = e.f
        }
        return merge(legs)
    }

    private static func join(
        _ leg: inout SportLeg,
        metres: Double,
        seconds: Double,
        up: Double,
        down: Double,
        path: [SportPoint]
    ) {
        leg.metres += metres
        leg.seconds += seconds
        leg.up += up
        leg.down += down
        leg.path += path.dropFirst()
    }

    private static func merge(_ legs: [SportLeg]) -> [SportLeg] {
        var out: [SportLeg] = []
        for l in legs {
            if let p = out.last, l.kind != .walk, l.kind == p.kind, !l.name.isEmpty, l.name == p.name,
               l.liftKind == p.liftKind, l.grade == p.grade
            {
                join(&out[out.count - 1], metres: l.metres, seconds: l.seconds, up: l.up, down: l.down, path: l.path)
            } else {
                out.append(l)
            }
        }
        return out
    }

    /// The quickest way for each difficulty, easiest first: a harder one only when it is a minute quicker than the easier one
    /// before it and takes harder ways than it.
    static func options(_ levels: [Int], solve: (Int) -> SportRoute?,
                        harder: (_ a: Int, _ b: Int) -> Bool) -> [SportRoute]
    {
        var out: [SportRoute] = []
        for max in levels {
            guard let r = solve(max) else { continue }
            if let last = out.last, !(r.seconds < last.seconds - 60 && harder(r.hardest, last.hardest)) { continue }
            out.append(r)
        }
        return out
    }
}
