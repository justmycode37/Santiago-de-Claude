import CoreLocation
import Foundation

/// Local geometry for the live position matcher.
/// StationRouterSearch asks kante-ways for the walk.
nonisolated enum StationRouter {
    static let WALK: UInt8 = 0, STAIRS: UInt8 = 1, ESC: UInt8 = 2, RAMP: UInt8 = 3, LIFT: UInt8 = 4, NONE: UInt8 = 5
    static func kindCode(_ s: String) -> UInt8 {
        switch s {
        case "stairs", "steps": return STAIRS
        case "escalator": return ESC
        case "ramp": return RAMP
        case "elevator", "lift": return LIFT
        default: return WALK
        }
    }
    static func platformKey(_ p: String?) -> String {
        Station.platform(p)?.key ?? ""
    }

    // MARK: - Dates

    /// Today in Switzerland, "YYYY-MM-DD".
    static func today() -> String {
        swissDay(AppClock.now)
    }
    static func swissDay(_ d: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Zurich") ?? .current
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 2000, c.month ?? 1, c.day ?? 1)
    }

    // MARK: - Geometry

    static func inRing(_ x: Double, _ y: Double, _ ring: [XY]) -> Bool {
        var inside = false
        var j = ring.count - 1
        for i in 0 ..< ring.count {
            let xi = ring[i].x, yi = ring[i].y, xj = ring[j].x, yj = ring[j].y
            if (yi > y) != (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi { inside.toggle() }
            j = i
        }
        return inside
    }

    static func segDist(_ x: Double, _ y: Double, _ a: XY, _ b: XY) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
        let t = l2 > 1e-12 ? max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / l2)) : 0
        return hypot(x - (a.x + t * dx), y - (a.y + t * dy))
    }

    static func lineDist(_ x: Double, _ y: Double, _ line: [XY]) -> Double {
        if line.count == 1 { return hypot(x - line[0].x, y - line[0].y) }
        var best = Double.infinity
        for i in 1 ..< max(1, line.count) { best = min(best, segDist(x, y, line[i - 1], line[i])) }
        return best
    }

    // MARK: - Prepared model (cached per model)

    struct PArea {
        var area: Station3D.Area
        var level: Int
        var box: (Double, Double, Double, Double)
        var prio: Int
    }

    final class Prepared: @unchecked Sendable {
        let model: Station3D.Model
        let nodes: [XYL]
        let N: Int, E: Int
        var nz: [Double] = []
        var EA: [Int] = [], EB: [Int] = []
        var kind: [UInt8] = [], L: [Double] = []
        var outdoor: [Bool] = [], ok: [Bool] = []
        var outs: [[Int]] = [], ins: [[Int]] = []
        var comp: [Int] = []
        var main = -1
        var areas: [PArea] = []
        var platKeys: [[String]?] = []
        /// By node: which nodes one gets to without another level. A platform between tracks is one by itself.
        var flat: [Int] = []
        /// What takes one up and down without a step: lifts and escalators.
        var lifts: [Int] = []
        let rules: StationRules?
        private let lock = NSLock()
        private var closedCache: [String: Set<Int>] = [:]

        init(_ model: Station3D.Model) {
            self.model = model
            rules = model.rules ?? StationRules.open(model)
            nodes = model.graph.nodes
            N = nodes.count
            E = model.graph.edges.count
        }

        /// Its edges that are closed.
        func closed(on day: String) -> Set<Int> {
            if let c = lock.withLock({ closedCache[day] }) { return c }
            let c = rules?.closures(on: day).edges ?? []
            lock.withLock {
                if closedCache.count > 16 { closedCache.removeAll() }
                closedCache[day] = c
            }
            return c
        }
    }

    private static let prepLock = NSLock()
    /// (each holds its station's model: as many as a journey with two or three changes goes through)
    nonisolated(unsafe) private static var prepCache = RecentValues<Prepared>(limit: 4)

    static func prepare(_ model: Station3D.Model) -> Prepared {
        // (one that did not come from the loader has no number: its stops tell it from another of the same size)
        let which = model.rules.map { "\($0.id)" } ?? model.stops.map(\.id).joined(separator: ",")
        let id = "\(model.key)|\(model.built)|\(model.graph.nodes.count)|\(model.graph.edges.count)|\(model.solid == nil ? "" : "floor")|\(which)"
        if let P = prepLock.withLock({ prepCache[id] }) { return P }
        let P = build(model)
        prepLock.withLock { prepCache[id] = P }
        return P
    }
    /// Lets go of the prepared graphs, but for that of a station (its model's key). One that is needed again is made again.
    static func letGo(keeping key: String? = nil) {
        prepLock.withLock { prepCache.letGo { id in key.map { id.hasPrefix("\($0)|") } ?? false } }
    }

    private static func build(_ model: Station3D.Model) -> Prepared {
        let P = Prepared(model)
        let nodes = P.nodes, edges = model.graph.edges, N = P.N, E = P.E
        P.nz = nodes.map { model.z($0.level) }
        P.EA = .init(repeating: 0, count: E); P.EB = .init(repeating: 0, count: E)
        P.kind = .init(repeating: 0, count: E); P.L = .init(repeating: 0, count: E)
        P.outdoor = .init(repeating: false, count: E); P.ok = .init(
            repeating: false,
            count: E
        )
        P.outs = .init(repeating: [], count: N); P.ins = .init(repeating: [], count: N)
        var parent = Array(0 ..< N)
        func find(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for e in 0 ..< E {
            let ed = edges[e], a = ed.a, b = ed.b
            guard a >= 0, a < N, b >= 0, b < N, a != b else { continue }
            P.ok[e] = true
            P.EA[e] = a; P.EB[e] = b
            let k = kindCode(ed.kind)
            P.kind[e] = k
            let geo = hypot(nodes[b].x - nodes[a].x, nodes[b].y - nodes[a].y)
            if k == LIFT { P.L[e] = 0 } else if let l = ed.len, l.isFinite, l >= 0 { P.L[e] = l } else { P.L[e] = geo }
            P.outdoor[e] = ed.outdoor
            P.outs[a].append(2 * e); P.ins[b].append(2 * e)
            if !ed.oneway { P.outs[b].append(2 * e + 1); P.ins[a].append(2 * e + 1) }
            parent[find(a)] = find(b)
        }
        // the main connected part: the one with the stops, else the biggest
        P.comp = (0 ..< N).map { find($0) }
        if let st0 = model.stops.first(where: { $0.node >= 0 && $0.node < N }) { P.main = P.comp[st0.node] }
        else {
            var size: [Int: Int] = [:]
            for c in P.comp { size[c, default: 0] += 1 }
            P.main = size.max { $0.value < $1.value }?.key ?? -1
        }
        // areas with boxes, for names of places
        P.areas = model.areas.filter { $0.ring.count >= 3 && $0.kind != .room }.map { a in
            var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
            for p in a.ring { x0 = min(x0, p.x); x1 = max(x1, p.x); y0 = min(y0, p.y); y1 = max(y1, p.y) }
            let prio = a.kind == .platform ? 0 : a.kind == .floor ? 1 : a.kind == .plaza ? 2 : 3
            return PArea(area: a, level: Int(jsRound(a.level)), box: (x0, y0, x1, y1), prio: prio)
        }
        P.flat = Array(repeating: -1, count: N)
        for n in 0 ..< N where P.flat[n] < 0 {
            var open = [n]
            P.flat[n] = n
            while let v = open.popLast() {
                for x in P.outs[v] + P.ins[v] {
                    let e = x >> 1, u = P.EA[e] == v ? P.EB[e] : P.EA[e]
                    if P.flat[u] < 0, abs(nodes[u].level - nodes[v].level) < 0.3,
                       P.kind[e] == WALK { P.flat[u] = n; open.append(u) }
                }
            }
        }
        P.lifts = (0 ..< E).filter { P.ok[$0] && ["elevator", "escalator"].contains(model.graph.edges[$0].kind) }
        // the platform each edge lies on
        P.platKeys = .init(repeating: nil, count: E)
        for e in 0 ..< E where P.ok[e] {
            let pa = nodes[P.EA[e]], pb = nodes[P.EB[e]]
            if let A = areasAt(P, (pa.x + pb.x) / 2, (pa.y + pb.y) / 2, (pa.level + pb.level) / 2)
                .first(where: { $0.kind == .platform })
            {
                P.platKeys[e] = platformRefs(A)
            }
        }
        return P
    }

    /// Areas containing (x, y) on that floor (whole level ± 0.3), best first: platform, floor, plaza, other.
    static func areasAt(_ P: Prepared, _ x: Double, _ y: Double, _ level: Double) -> [Station3D.Area] {
        let lr = jsRound(level)
        guard abs(level - lr) <= 0.3 else { return [] }
        var out: [PArea] = []
        for A in P.areas where A.level == Int(lr) {
            let b = A.box
            if x < b.0 || x > b.2 || y < b.1 || y > b.3 { continue }
            if !inRing(x, y, A.area.ring) { continue }
            if A.area.holes.contains(where: { $0.count >= 3 && inRing(x, y, $0) }) { continue }
            out.append(A)
        }
        return out.sorted { $0.prio < $1.prio }.map(\.area)
    }

    static func platformRefs(_ area: Station3D.Area) -> [String] {
        Station.refs(area.refs)
    }

    static func sectorsOf(_ model: Station3D.Model, _ key: String) -> [Station3D.Sector] {
        // (a sector is where it says, else at its node: there has to be one)
        let nodes = model.graph.nodes.indices
        return model.sectors
            .filter { s in platformKey(s.ref) == key && (s.xy != nil || s.node.map { nodes.contains($0) } == true) }
            .sorted { $0.name < $1.name }
    }

}
