import Foundation

/// A station's walking graph as the indoor position uses it (indoorloc.ts `ModelImpl`): edges in flat arrays, a grid to
/// find those near a place, heights of the floors, and the landmarks signs are matched with.
nonisolated final class IndoorModel: Sendable {
    typealias XY = Station3D.XY
    enum Kind: UInt8, Sendable { case walk, stairs, escalator, elevator, ramp }
    struct Place: Sendable { var e: Int; var s: Double }
    struct Hit: Sendable { var e: Int; var s: Double; var d: Double }
    struct Point { var x: Double; var y: Double; var z: Double; var li: Int }
    struct Landmark: Sendable {
        enum Kind: String, Sendable { case platform, sector, exit, passage, shop, amenity, prop }
        var li: Int
        var x: Double
        var y: Double
        var kind: Kind
        var text: String
        var extra = ""
        var group: String?
    }

    let raw: Station3D.Model
    let levels: [(id: Double, h: Double, sh: Double)]
    let x: [Double], y: [Double], z: [Double], li: [Int]
    let ea: [Int], eb: [Int], ek: [Kind], oneway: [Bool], indoor: [Bool], elen: [Double], ebear: [Double]
    /// The edges that leave a node, with the way along them.
    let out: [[(e: Int, d: Double)]]
    let landmarks: [Landmark]
    /// Which edge of the model each is.
    private let edges: [Int]
    private struct Cell: Hashable { var li: Int, x: Int, y: Int }
    private let grid: [Cell: [Int]]
    private static let cell = 10.0

    init(_ m: Station3D.Model, day: String? = nil) {
        raw = m
        let today = day ?? StationRouter.today()
        let levels = m.levels.sorted { $0.id < $1.id }.map { (id: $0.id, h: $0.z, sh: $0.sh ?? 0.5) }
        self.levels = levels
        let nodes = m.graph.nodes
        let x = nodes.map(\.x), y = nodes.map(\.y), z = nodes.map { Self.height($0.level, levels) },
            li = nodes.map { Self.floor(
                $0.level,
                levels
            ) }
        self.edges = m.graph.edges.indices.filter {
            let e = m.graph.edges[$0]
            return !(e.closed?.active(on: today) ?? false) && nodes.indices.contains(e.a) && nodes.indices.contains(e.b)
        }
        let edges = self.edges.map { m.graph.edges[$0] }
        var out = [[(e: Int, d: Double)]](repeating: [], count: nodes.count), grid: [Cell: [Int]] = [:]
        var ek: [Kind] = [], elen: [Double] = [], ebear: [Double] = []
        for (e, E) in edges.enumerated() {
            let a = E.a, c = E.b, dx = x[c] - x[a], dy = y[c] - y[a]
            let k: Kind = switch E
                .kind
            {
            case "stairs": .stairs; case "escalator": .escalator; case "elevator": .elevator; case "ramp": .ramp; default: .walk
            }
            ek.append(k)
            elen.append(max(
                0.05,
                k == .elevator ? 0.05 : hypot(E.len ?? hypot(dx, dy), k == .stairs || k == .ramp ? z[c] - z[a] : 0)
            ))
            ebear.append((atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360))
            out[a].append((e, 1))
            if !E.oneway { out[c].append((e, -1)) }
            Self.cells(
                li[a] == li[c] ? [li[a]] : [li[a], li[c]],
                min(x[a], x[c]),
                max(x[a], x[c]),
                min(y[a], y[c]),
                max(y[a], y[c])
            ) { grid[$0, default: []].append(e) }
        }
        self.x = x; self.y = y; self.z = z; self.li = li; self.ek = ek; self.elen = elen; self.ebear = ebear; self
            .out = out; self.grid = grid
        ea = edges.map(\.a); eb = edges.map(\.b); oneway = edges.map(\.oneway); indoor = edges.map { !$0.outdoor }
        landmarks = Self.landmarks(of: m, levels, today)
    }

    private static func cells(
        _ lis: [Int],
        _ x0: Double,
        _ x1: Double,
        _ y0: Double,
        _ y1: Double,
        _ fn: (Cell) -> Void
    ) {
        let gx = Int((x0 / cell).rounded(.down)) ... Int((x1 / cell).rounded(.down)),
            gy = Int((y0 / cell).rounded(.down)) ... Int((y1 / cell).rounded(.down))
        for l in lis { for i in gx { for j in gy { fn(Cell(li: l, x: i, y: j)) } } }
    }

    private static func height(_ level: Double, _ L: [(id: Double, h: Double, sh: Double)]) -> Double {
        guard let first = L.first, let last = L.last else { return level * 4.5 }
        guard let i = L.firstIndex(where: { level <= $0.id }), i > 0 else {
            let end = level <= first.id ? first : last
            return end.h + (level - end.id) * 4.5
        }
        return L[i - 1].h + (L[i].h - L[i - 1].h) * (level - L[i - 1].id) / (L[i].id - L[i - 1].id)
    }
    private static func floor(_ level: Double, _ L: [(id: Double, h: Double, sh: Double)]) -> Int {
        var b = 0
        for i in L.indices where abs(L[i].id - level) < abs(L[b].id - level) { b = i }
        return b
    }

    func floor(of level: Double) -> Int {
        Self.floor(level, levels)
    }
    func index(ofLevel id: Double) -> Int? {
        levels.firstIndex { $0.id == id }
    }

    /// The whole platform a place lies on, a guess every metre or so of its ways: who got off a train is somewhere along it, and nobody knows where. Empty: it lies on none.
    func platform(_ px: Double, _ py: Double, li: Int) -> [Place] {
        let g = StationRouter.prepare(raw)
        func refs(_ e: Int) -> [String]? {
            self.li[ea[e]] == li && self.li[eb[e]] == li ? g.platKeys[edges[e]] : nil
        }
        guard let on = near(px, py, li: li, r: Self.beside).first(where: { refs($0.e) != nil }).flatMap({ refs($0.e) })
        else { return [] }
        return ea.indices.filter { refs($0).map { !Set($0).isDisjoint(with: on) } == true }.flatMap { e in
            let n = max(1, Int(elen[e].rounded()))
            return (0 ..< n).map { Place(e: e, s: elen[e] * (Double($0) + 0.5) / Double(n)) }
        }
    }
    /// So near a platform's ways (m) a place is on it.
    private static let beside = 6.0

    func at(_ e: Int, _ s: Double) -> Point {
        let a = ea[e], c = eb[e], t = min(1, max(0, s / elen[e]))
        return Point(
            x: x[a] + (x[c] - x[a]) * t,
            y: y[a] + (y[c] - y[a]) * t,
            z: z[a] + (z[c] - z[a]) * t,
            li: t < 0.5 ? li[a] : li[c]
        )
    }

    private func project(_ e: Int, _ px: Double, _ py: Double) -> (d: Double, s: Double) {
        let a = ea[e], c = eb[e], dx = x[c] - x[a], dy = y[c] - y[a], l2 = dx * dx + dy * dy
        let t = l2 != 0 ? min(1, max(0, ((px - x[a]) * dx + (py - y[a]) * dy) / l2)) : 0
        return (hypot(x[a] + dx * t - px, y[a] + dy * t - py), t * elen[e])
    }

    /// The edges within `r` metres of a place, the nearest first; `li` nil: on any floor.
    func near(_ px: Double, _ py: Double, li: Int?, r: Double) -> [Hit] {
        var out: [Hit] = [], seen = Set<Int>()
        Self.cells(li.map { [$0] } ?? Array(levels.indices), px - r, px + r, py - r, py + r) { c in
            for e in grid[c] ?? [] where seen.insert(e).inserted {
                let p = project(e, px, py)
                if p.d <= r { out.append(Hit(e: e, s: p.s, d: p.d)) }
            }
        }
        return out.enumerated().sorted { ($0.element.d, $0.offset) < ($1.element.d, $1.offset) }.map(\.element)
    }

    func nearest(_ px: Double, _ py: Double, li: Int, r: Double) -> Hit? {
        for rr in [5, 15, r] {
            if let hit = near(px, py, li: li, r: rr)
                .first(where: { self.li[ea[$0.e]] == li || self.li[eb[$0.e]] == li }) { return hit }
        }
        return nil
    }

    /// Metres outside the station's extent.
    func outside(_ p: XY) -> Double {
        let b = raw.bbox
        return hypot(max(b.x - p.x, 0, p.x - b.z), max(b.y - p.y, 0, p.y - b.w))
    }

    private static func landmarks(
        of m: Station3D.Model,
        _ levels: [(id: Double, h: Double, sh: Double)],
        _ today: String
    ) -> [Landmark] {
        var out: [Landmark] = []
        func add(
            _ level: Double,
            _ p: XY,
            _ kind: Landmark.Kind,
            _ text: String,
            _ extra: String = "",
            group: String? = nil
        ) {
            out.append(Landmark(
                li: floor(level, levels),
                x: p.x,
                y: p.y,
                kind: kind,
                text: text,
                extra: extra,
                group: group
            ))
        }
        func open(_ c: Station3D.Closure?) -> Bool {
            !(c?.active(on: today) ?? false)
        }
        func centre(_ r: [XY]) -> XY {
            var a = 0.0, c = XY.zero
            for (i, p) in r.enumerated() {
                let q = r[(i == 0 ? r.count : i) - 1], f = q.x * p.y - p.x * q.y
                a += f
                c += (q + p) * f
            }
            return a != 0 ? c / (3 * a) : r[0]
        }
        let stops = m.stops.filter { !$0.ref.isEmpty && open($0.closed) },
            signs = m.props.filter { $0.kind == "sector-sign" }
        for s in stops { add(s.level, s.xy, .platform, s.ref, s.mode) }
        for p in signs {
            add(p.level, p.xy, .sector, "\(p.ref):\(p.name.filter { $0.isASCII && $0.isLetter })", p.mount)
        }
        if signs.isEmpty {
            for s in m.sectors { if let xy = s.xy { add(
                stops.first { $0.ref == s.ref }?.level ?? 0,
                xy,
                .sector,
                "\(s.ref):\(s.name)",
                "centre"
            ) } }
        }
        for e in m.entrances where !e.name.isEmpty && open(e.closed) { add(e.level, e.xy, .exit, e.name) }
        for (i, a) in m.areas.enumerated()
            where !a.name.isEmpty && a.kind != .platform && open(a.closed) && !a.ring.isEmpty
        {
            let c = centre(a.ring), kind: Landmark.Kind = a.kind == .room ? .shop : .passage
            var pts = [c]
            if kind == .passage {
                for v in a.ring {
                    let q = v + (c - v) / 3
                    if pts.count < 12, pts.allSatisfy({ hypot($0.x - q.x, $0.y - q.y) >= 25 }) { pts.append(q) }
                }
            }
            for q in pts { add(a.level, q, kind, a.name, a.kind.rawValue, group: "area:\(i)") }
        }
        for p in m.pois where !p.name.isEmpty { add(p.level, p.xy, .amenity, p.name, p.kind) }
        for p in m.props where ["clock", "ticket-machine", "meeting-point"].contains(p.kind) { add(
            p.level,
            p.xy,
            .prop,
            p.name,
            p.kind
        ) }
        return out
    }
}
