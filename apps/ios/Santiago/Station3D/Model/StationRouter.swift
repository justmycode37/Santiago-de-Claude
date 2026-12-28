import CoreLocation
import Foundation

/// The indoor router for the station 3D models: the quickest walk through a model's graph, with step-by-step
/// instructions. A port of the web app's `apps/web/src/station-route.ts` (its header documents the time model):
///
/// - real seconds: walking at `walkKmh` with Tobler's slope factor; stairs by their rise (0.34 m/s up, 0.45 m/s down);
///   escalators 2 s to step on, then 0.6 m/s along the slope; lifts 30 s wait, then 2 s + 1 s per metre;
/// - steering costs that are not time: +5 s a change of level, effort on stairs, turns, switching indoor/outdoor;
///   `fewerStairs` makes each flight cost 3 × its time + 90 s;
/// - preferences that forbid something are hard (stairs 10000 s, escalators 8000 s, wheelchair 5000 s, steep 3000 s a
///   run), so a route breaks them only when nothing else connects, and says so (`Route.relaxed`).
///
/// The search runs over directed edges (Dijkstra on arcs), so that a lift's wait, the level-change cost and turns can
/// depend on how you arrived.
nonisolated enum StationRouter {
    // MARK: Constants (station-route.ts TIME)
    enum Time {
        static let walkKmh = 4.7
        static let stairsUpVert = 0.34, stairsDownVert = 0.45, stairsRun = 1.7
        static let escalatorSpeed = 0.6, escalatorBoard = 2.0, escalatorSlope = 1.73
        static let liftWait = 30.0, liftPerEdge = 2.0, liftSpeed = 1.0
        static let levelChange = 5.0
        static let stairsUpEffort = 2.0, stairsDownEffort = 0.8, climbEffort = 0.5
        static let turnFrom = 40.0, turnMax = 3.0
        static let outdoorSwitch = 2.0
        static let fewerStairsFactor = 3.0, fewerStairsEntry = 90.0
        static let steepIncline = 0.08
        static let vStairs = 10000.0, vEscalator = 8000.0, vWheelchair = 5000.0, vSteep = 3000.0
        static let snapNear = 25.0
    }

    static let WALK: UInt8 = 0, STAIRS: UInt8 = 1, ESC: UInt8 = 2, RAMP: UInt8 = 3, LIFT: UInt8 = 4, NONE: UInt8 = 5
    static let kindNames = ["walk", "stairs", "escalator", "ramp", "elevator", "none"]
    static func kindCode(_ s: String) -> UInt8 {
        switch s {
        case "stairs", "steps": return STAIRS
        case "escalator": return ESC
        case "ramp": return RAMP
        case "elevator", "lift": return LIFT
        default: return WALK
        }
    }
    static let V_STAIRS: UInt8 = 1, V_ESC: UInt8 = 2, V_WCF: UInt8 = 4, V_STEEP: UInt8 = 8
    static let atMaxM = 9.0

    // MARK: - platformKey

    private static let pkPrefix = #"^(GLEIS|GL\.|GL|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON|PLATFORM|TRACK|BAY|PIER)\s*(?=\S)"#

    /// The comparable form of a platform / stop edge name: "Gleis 7" → "7", "7A-D" → "7", "Kante H" → "H", "K 1" → "K1".
    static func platformKey(_ p: String?) -> String {
        let s = stripPrefix(p)
        if let r = s.range(of: #"^\d+"#, options: .regularExpression) { return String(s[r]) }
        return s.replacingOccurrences(of: #"[^0-9A-Z]"#, with: "", options: .regularExpression)
    }

    private static func stripPrefix(_ p: String?) -> String {
        var s = (p ?? "").uppercased().trimmingCharacters(in: .whitespaces)
        let rest = s.replacingOccurrences(of: pkPrefix, with: "", options: .regularExpression)
        if rest != s,
           rest
               .range(of: "[0-9A-Z]", options: .regularExpression) !=
               nil { s = rest.trimmingCharacters(in: .whitespaces) }
        return s
    }

    /// The sectors a ref names: "7A-D" → range A…D, "7 B" → [B], "7BC" → [B, C]; "7" / "K1" → nil.
    enum SectorSpec: Equatable { case range(String, String), list([String]) }
    static func refSectors(_ ref: String?) -> SectorSpec? {
        let s = stripPrefix(ref)
        let pattern = #"^(\d+)\s*(?:SEKTOREN|SEKTOR|SECTORS|SECTOR|SECT\.?)?\s*([A-Z](?:\s*[-–—]\s*[A-Z])?|[A-Z](?:\s*[,/]?\s*[A-Z])*)$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r2 = Range(m.range(at: 2), in: s) else { return nil }
        let t = s[r2].replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        let chars = Array(t)
        if chars.count == 3, "-–—".contains(chars[1]) { return .range(String(chars[0]), String(chars[2])) }
        return .list(t.replacingOccurrences(of: #"[,/]"#, with: "", options: .regularExpression).map(String.init))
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

    static func angleDiff(_ a: Double, _ b: Double) -> Double {
        var d = b - a
        while d > .pi { d -= 2 * .pi }
        while d <= -.pi { d += 2 * .pi }
        return d
    }

    // MARK: - Prepared model (cached per model)

    struct PArea {
        var area: Station3D.Area
        var level: Int
        var box: (Double, Double, Double, Double)
        var prio: Int
    }

    struct ClosureSource {
        var what: String
        var closure: Station3D.Closure
        var kind: String?
        var name: String
        var ref: String?
        var uic: String?
        var mode: String?
        var edges: [Int]
    }

    struct ClosedOn {
        var mask: [Bool]
        var by: [Int: [Int]]
        var any: Bool
    }

    final class Prepared: @unchecked Sendable {
        let model: Station3D.Model
        let nodes: [XYL]
        let N: Int, E: Int
        var nz: [Double] = []
        var EA: [Int] = [], EB: [Int] = []
        var kind: [UInt8] = [], L: [Double] = [], dz: [Double] = [], hd: [Double] = [], incl: [Double] = []
        var outdoor: [Bool] = [], oneway: [Bool] = [], ok: [Bool] = []
        var vmask: [UInt8] = [], tmask: [UInt8] = []
        var outs: [[Int]] = [], ins: [[Int]] = []
        var comp: [Int] = []
        var main = -1
        var areas: [PArea] = []
        var platKeys: [[String]?] = []
        /// By node: which nodes one gets to without another level. A platform between tracks is one by itself.
        var flat: [Int] = []
        /// What takes one up and down without a step: lifts and escalators.
        var lifts: [Int] = []
        var closeSrc: [ClosureSource] = []
        var stopNodes: [[Int]] = []
        var platNodes: [String: [String]] = [:]
        var stationNames: Set<String> = []
        private let lock = NSLock()
        private var closedCache: [String: ClosedOn] = [:]

        init(_ model: Station3D.Model) {
            self.model = model
            nodes = model.graph.nodes
            N = nodes.count
            E = model.graph.edges.count
        }

        func zf(_ level: Double) -> Double {
            model.z(level)
        }

        func closed(on day: String) -> ClosedOn {
            if let c = lock.withLock({ closedCache[day] }) { return c }
            var mask = [Bool](repeating: false, count: E)
            var by: [Int: [Int]] = [:]
            var any = false
            for (si, s) in closeSrc.enumerated() where s.closure.active(on: day) {
                for e in s.edges { mask[e] = true; any = true; by[e, default: []].append(si) }
            }
            let c = ClosedOn(mask: mask, by: by, any: any)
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
        let id = "\(model.key)|\(model.built)|\(model.graph.nodes.count)|\(model.graph.edges.count)"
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
        P.kind = .init(repeating: 0, count: E); P.L = .init(repeating: 0, count: E); P.dz = .init(
            repeating: 0,
            count: E
        )
        P.hd = .init(repeating: .nan, count: E); P.incl = .init(repeating: .nan, count: E)
        P.outdoor = .init(repeating: false, count: E); P.oneway = .init(repeating: false, count: E); P.ok = .init(
            repeating: false,
            count: E
        )
        P.vmask = .init(repeating: 0, count: E)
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
            P.dz[e] = P.nz[b] - P.nz[a]
            P.hd[e] = geo > 0.3 ? atan2(nodes[b].y - nodes[a].y, nodes[b].x - nodes[a].x) : .nan
            P.outdoor[e] = ed.outdoor
            P.oneway[e] = ed.oneway
            var s = Double.nan
            let inc = ed.incline ?? 0
            let hasInc = inc.isFinite && inc != 0
            if abs(P.dz[e]) > 0.05 && (k == RAMP || k == WALK) {
                let mag = hasInc ? abs(inc) : P.L[e] > 0.5 ? abs(P.dz[e]) / P.L[e] : 1
                s = (P.dz[e] < 0 ? -1 : 1) * mag
            } else if hasInc { s = inc }
            P.incl[e] = s
            var m: UInt8 = 0
            if k == STAIRS { m |= V_STAIRS }
            if k == ESC { m |= V_ESC }
            if ed.wheelchair == false { m |= V_WCF }
            if (k == RAMP || k == WALK) && s.isFinite && abs(s) > Time.steepIncline + 1e-9 { m |= V_STEEP }
            P.vmask[e] = m
            P.outs[a].append(2 * e); P.ins[b].append(2 * e)
            if !P.oneway[e] { P.outs[b].append(2 * e + 1); P.ins[a].append(2 * e + 1) }
            parent[find(a)] = find(b)
        }
        // landings: a short walk between two flights carries their mask (stairs – landing – stairs is one run)
        P.tmask = P.vmask
        var nodeMask = [UInt8](repeating: 0, count: N)
        for e in 0 ..< E where P.ok[e] && (P.kind[e] == STAIRS || P.kind[e] == ESC) {
            nodeMask[P.EA[e]] |= P.vmask[e]; nodeMask[P.EB[e]] |= P.vmask[e]
        }
        for e in 0 ..< E where P.ok[e] && P.kind[e] == WALK && P.L[e] < 8 {
            let common = nodeMask[P.EA[e]] & nodeMask[P.EB[e]] & (V_STAIRS | V_ESC)
            if common != 0 { P.tmask[e] |= common }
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
        P.closeSrc = closureSources(P)
        P.stopNodes = model.stops.map { computeStopNodes(P, $0) }
        // platform refs at each stop node
        for (si, s) in model.stops.enumerated() {
            let k = platformKey(s.ref)
            guard k.allSatisfy(\.isNumber), !k.isEmpty else { continue }
            for n in P.stopNodes[si] {
                let key = nodeKey(nodes[n])
                if !(P.platNodes[key]?.contains(k) ?? false) { P.platNodes[key, default: []].append(k) }
            }
        }
        P.stationNames = Set(([model.name] + model.stops.map(\.name)).filter { !$0.isEmpty }.map(normName))
        return P
    }

    static func nodeKey(_ p: XYL) -> String {
        func r2(_ v: Double) -> Double {
            jsRound(v * 100) / 100
        }
        return "\(r2(p.x)),\(r2(p.y)),\(r2(p.level))"
    }

    private static func closureSources(_ P: Prepared) -> [ClosureSource] {
        var src: [ClosureSource] = []
        let model = P.model, nodes = P.nodes
        func edgesOf(_ test: (Int) -> Bool) -> [Int] {
            (0 ..< P.E).filter { P.ok[$0] && test($0) }
        }
        for (e, ed) in model.graph.edges.enumerated() {
            if let c = ed.closed { src.append(ClosureSource(
                what: "edge",
                closure: c,
                kind: kindNames[Int(P.kind[e])],
                name: ed.name,
                edges: [e]
            )) }
        }
        for c in model.connectors {
            guard let cl = c.closed else { continue }
            var es: [Int] = []
            if c.kind == "elevator", let xy = c.xy {
                let lv = c.levels
                let at: (Int) -> Bool = { n in
                    hypot(nodes[n].x - xy.x, nodes[n].y - xy.y) < 2.5 &&
                        (lv.isEmpty || lv.contains { abs($0 - nodes[n].level) < 0.3 })
                }
                es = edgesOf { P.kind[$0] == LIFT && at(P.EA[$0]) && at(P.EB[$0]) }
            } else if c.line.count >= 2 {
                let k = kindCode(c.kind)
                let lvs = c.line.map(\.level)
                let lo = (lvs.min() ?? 0) - 0.15, hi = (lvs.max() ?? 0) + 0.15
                let line = c.line.map(\.xy)
                let near: (Int) -> Bool = { n in nodes[n].level >= lo && nodes[n].level <= hi && lineDist(
                    nodes[n].x,
                    nodes[n].y,
                    line
                ) < 1.5 }
                es = edgesOf { P.kind[$0] == k && near(P.EA[$0]) && near(P.EB[$0]) }
            }
            src.append(ClosureSource(what: "connector", closure: cl, kind: c.kind, name: c.name, edges: es))
        }
        for a in model.areas {
            guard let cl = a.closed, a.ring.count >= 3 else { continue }
            let lv = a.level
            let inside: (XYL) -> Bool = { p in
                abs(p.level - lv) <= 0.3 && inRing(p.x, p.y, a.ring) && !a.holes.contains { $0.count >= 3 && inRing(
                    p.x,
                    p.y,
                    $0
                ) }
            }
            let es = edgesOf { inside(nodes[P.EA[$0]]) || inside(nodes[P.EB[$0]]) }
            src.append(ClosureSource(
                what: "area",
                closure: cl,
                kind: a.kind.rawValue,
                name: a.name,
                ref: a.refs.joined(separator: "/"),
                edges: es
            ))
        }
        for en in model.entrances {
            guard let cl = en.closed, en.node >= 0, en.node < P.N else { continue }
            let es = edgesOf { (P.EA[$0] == en.node || P.EB[$0] == en.node) && !P.outdoor[$0] }
            src.append(ClosureSource(what: "entrance", closure: cl, name: en.name, edges: es))
        }
        return src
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
        let keys = Set(area.refs.map(platformKey).filter { !$0.isEmpty })
        return keys.sorted { a, b in
            let ia = Int(a) ?? 0, ib = Int(b) ?? 0
            return ia != ib ? ia < ib : a < b
        }
    }

    /// Every graph node along a stop's platform: stop.nodes, else the nodes in its platform areas, else stop.node.
    private static func computeStopNodes(_ P: Prepared, _ s: Station3D.Stop) -> [Int] {
        let ok: (Int) -> Bool = { $0 >= 0 && $0 < P.N }
        if s.nodes.contains(where: ok) {
            var seen = Set<Int>(), out: [Int] = []
            for n in s.nodes where ok(n) && seen.insert(n).inserted { out.append(n) }
            return out
        }
        var ns: [Int] = []
        let key = platformKey(s.ref)
        let lvl = s.level
        if !key.isEmpty {
            let plats = P.areas
                .filter {
                    $0.area.kind == .platform && abs(Double($0.level) - lvl) < 0.3 && platformRefs($0.area)
                        .contains(key)
                }
            if !plats.isEmpty {
                for n in 0 ..< P.N {
                    let p = P.nodes[n]
                    if abs(p.level - lvl) > 0.3 || P.comp[n] != P.comp[ok(s.node) ? s.node : n] { continue }
                    for A in plats {
                        let b = A.box
                        if p.x < b.0 || p.x > b.2 || p.y < b.1 || p.y > b
                            .3 || !inRing(p.x, p.y, A.area.ring) { continue }
                        if A.area.holes.contains(where: { $0.count >= 3 && inRing(p.x, p.y, $0) }) { continue }
                        ns.append(n)
                        break
                    }
                }
            }
        }
        if ok(s.node) && !ns.contains(s.node) { ns.insert(s.node, at: 0) }
        return ns
    }

    // MARK: - Endpoints

    /// A place on the graph a route can start or end at: a node, or a point on an edge (s = 0…1 from a to b).
    struct End {
        var node: Int?
        var edge = -1
        var s = 0.0
        var point: XYL
        var dist = 0.0
        var stop: Int?
        var closedStop = false
        var onPlatform = false
        var entrance: Int?
        var closedEntrance = false
        var sectors: [String]?
        var at = false
    }

    struct EdgePoint { var edge: Int; var s: Double; var point: XYL; var dist: Double; var score = 0.0 }

    /// The nearest point on an open edge to (x, y): on the given level (another floor only when nothing on this one is
    /// within ~30 m), else street level outdoors first. Far from everything: only a street-level outdoor walk.
    static func snapToGraph(
        _ P: Prepared,
        _ x: Double,
        _ y: Double,
        _ level: Double?,
        closed: [Bool]?,
        filter: ((Int) -> Bool)? = nil
    ) -> EdgePoint? {
        let hasLevel = level.map(\.isFinite) ?? false
        func usable(_ e: Int) -> Bool {
            P.ok[e] && P.kind[e] != LIFT && !(closed?[e] ?? false) && (filter?(e) ?? true)
        }
        func onEdge(_ e: Int) -> EdgePoint {
            let pa = P.nodes[P.EA[e]], pb = P.nodes[P.EB[e]]
            let dx = pb.x - pa.x, dy = pb.y - pa.y, l2 = dx * dx + dy * dy
            var t = l2 > 1e-9 ? ((x - pa.x) * dx + (y - pa.y) * dy) / l2 : 0
            t = max(0, min(1, t))
            let px = pa.x + t * dx, py = pa.y + t * dy
            return EdgePoint(
                edge: e,
                s: t,
                point: XYL(px, py, pa.level + t * (pb.level - pa.level)),
                dist: hypot(x - px, y - py)
            )
        }
        func street(_ e: Int,
                    _ c: EdgePoint) -> Bool
        {
            P.kind[e] == WALK && P.outdoor[e] && abs(c.point.level) <= 0.6 && P
                .platKeys[e] == nil
        }
        var best: EdgePoint?, bestStreet: EdgePoint?, bestOut: EdgePoint?, bestWalk: EdgePoint?
        for e in 0 ..< P.E where usable(e) {
            var c = onEdge(e)
            let lv = c.point.level
            var score = c.dist
            if hasLevel, let level {
                let dl = abs(lv - level)
                if dl > 0.26 { score += 30 * dl }
                if P.kind[e] != WALK { score += 3 }
            } else {
                if street(e, c) { score += 0 }
                else if P.outdoor[e] && P.kind[e] == WALK { score += P.platKeys[e] != nil ? 6 : 15 + 10 * abs(lv) }
                else if abs(lv) < 0.26 && P.kind[e] == WALK { score += P.platKeys[e] != nil ? 6 : 3 }
                else { score += 25 + 10 * abs(lv) }
                if P.kind[e] != WALK { score += 8 }
            }
            if P.comp[P.EA[e]] != P.main { score += 50 }
            c.score = score
            if best == nil || score < best!.score { best = c }
            if street(e, c) && (bestStreet == nil || c.dist < bestStreet!.dist) { bestStreet = c }
            if P.outdoor[e] && P.kind[e] == WALK && (bestOut == nil || c.dist < bestOut!.dist) { bestOut = c }
            if P.kind[e] == WALK && (bestWalk == nil || c.dist < bestWalk!.dist) { bestWalk = c }
        }
        guard let b = best else { return nil }
        if filter != nil || b.dist <= Time.snapNear { return b }
        return bestStreet ?? bestOut ?? bestWalk ?? b
    }

    static func sectorsOf(_ model: Station3D.Model, _ key: String) -> [Station3D.Sector] {
        // (a sector is where it says, else at its node: there has to be one)
        let nodes = model.graph.nodes.indices
        return model.sectors
            .filter { s in platformKey(s.ref) == key && (s.xy != nil || s.node.map { nodes.contains($0) } == true) }
            .sorted { $0.name < $1.name }
    }

    /// The point to aim at for some sectors of a platform: the sector's node (one sector), else the middle of the
    /// range snapped onto that platform's edges.
    static func sectorAim(_ P: Prepared, _ key: String, _ spec: SectorSpec?, _ level: Double?,
                          _ closed: [Bool]?) -> End?
    {
        let all = sectorsOf(P.model, key)
        guard !all.isEmpty, let spec else { return nil }
        let chosen: [Station3D.Sector]
        switch spec {
        case .range(let a0, let b0):
            let (a, b) = a0 <= b0 ? (a0, b0) : (b0, a0)
            chosen = all.filter { $0.name.uppercased() >= a && $0.name.uppercased() <= b }
        case .list(let l):
            chosen = all.filter { l.contains($0.name.uppercased()) }
        }
        guard let first = chosen.first, let last = chosen.last else { return nil }
        let names = chosen.map(\.name)
        if chosen.count == 1, let n = first.node, n >= 0, n < P.N {
            return End(node: n, point: P.nodes[n], sectors: names)
        }
        func xyOf(_ s: Station3D.Sector) -> XY {
            s.xy ?? P.nodes[s.node!].xy
        }
        let mx = (xyOf(first).x + xyOf(last).x) / 2, my = (xyOf(first).y + xyOf(last).y) / 2
        let lv = level ?? 0
        var c = snapToGraph(P, mx, my, lv, closed: closed) { e in
            (P.platKeys[e]?.contains(key) ?? false) && abs(P.nodes[P.EA[e]].level - lv) < 0.3
        }
        if c == nil || c!.dist > 25 {
            c = snapToGraph(P, mx, my, lv, closed: closed) { e in
                P.kind[e] == WALK && abs(P.nodes[P.EA[e]].level - lv) < 0.3
            }
        }
        guard let c, c.dist <= 25 else { return nil }
        return End(edge: c.edge, s: c.s, point: c.point, sectors: names)
    }

    /// Every place on the graph an endpoint can mean on that day (open ones first); empty when it is unknown.
    static func resolve(_ P: Prepared, _ ep: Endpoint, day: String) -> [End] {
        let model = P.model
        let closed = P.closed(on: day).mask
        let nodeOk: (Int) -> Bool = { $0 >= 0 && $0 < P.N }
        func fromNode(_ n: Int) -> End {
            End(node: n, point: P.nodes[n])
        }
        func fromXY(_ xy: XY, _ level: Double?, keepDist: Bool) -> End? {
            guard let s = snapToGraph(P, xy.x, xy.y, level, closed: closed) else { return nil }
            return End(edge: s.edge, s: s.s, point: s.point, dist: keepDist ? s.dist : 0)
        }
        func openFirst(_ list: [End], _ test: (End) -> Bool) -> [End] {
            let open = list.filter { !test($0) }
            return open.isEmpty ? list : open
        }
        var fallback: (XY, Double?)?
        switch ep {
        case .stop(let ref, let fb, let level):
            if let fb { fallback = (fb, level) }
            let key = platformKey(ref.ref)
            let sec = refSectors(ref.ref)
            let stops = model.stops
            var pool = Array(stops.indices)
            if let uic = ref.uic, !uic.isEmpty {
                pool = stops.indices.filter { stops[$0].uic == uic }
                if pool.isEmpty && !key.isEmpty { pool = Array(stops.indices) }
            }
            var c = pool.filter { key.isEmpty || platformKey(stops[$0].ref) == key }
            if c.isEmpty && !key.isEmpty && !key.allSatisfy(\.isNumber) {
                c = pool.filter { i in
                    let k = platformKey(stops[i].ref)
                    return !k.isEmpty && !k.allSatisfy(\.isNumber) && (k.hasPrefix(key) || key.hasPrefix(k))
                }
            }
            var out: [End] = []
            var seen = Set<Int>()
            for si in c {
                let s = stops[si]
                let isClosed = s.closed?.active(on: day) ?? false
                let ns = P.stopNodes[si]
                if !ns.isEmpty {
                    for n in ns where seen.insert(n).inserted {
                        var e = fromNode(n); e.stop = si; e.closedStop = isClosed; e.onPlatform = ns.count > 1
                        out.append(e)
                    }
                } else if var e = fromXY(s.xy, s.level, keepDist: false) {
                    e.stop = si; e.closedStop = isClosed
                    out.append(e)
                }
            }
            out = openFirst(out) { $0.closedStop }
            if let first = out.first, let at = ref.at, !key.isEmpty {
                let lv = model.stops[first.stop!].level
                let c = snapToGraph(P, at.x, at.y, lv, closed: closed) { e in
                    (P.platKeys[e]?.contains(key) ?? false) && abs(P.nodes[P.EA[e]].level - lv) < 0.3
                }
                if let c, c.dist <= atMaxM {
                    var e = End(
                        edge: c.edge,
                        s: c.s,
                        point: c.point,
                        stop: first.stop,
                        closedStop: first.closedStop,
                        at: true
                    )
                    if let sector = ref.sector { e.sectors = [sector.uppercased()] }
                    else if sec != nil,
                            key.allSatisfy(\.isNumber) { e.sectors = sectorAim(P, key, sec, lv, closed)?.sectors }
                    return [e]
                }
            }
            let secSpec = ref.sector != nil ? refSectors("\(key.isEmpty ? "0" : key) \(ref.sector!)") : sec
            if let first = out.first, secSpec != nil, !key.isEmpty, key.allSatisfy(\.isNumber) {
                if var aim = sectorAim(P, key, secSpec, model.stops[first.stop!].level, closed) {
                    aim.stop = first.stop; aim.closedStop = first.closedStop
                    out = [aim]
                }
            }
            if !out.isEmpty || fallback == nil { return out }
        case .node(let n):
            return nodeOk(n) ? [fromNode(n)] : []
        case .entrance(let name):
            let ents = model.entrances
            let want = name.trimmingCharacters(in: .whitespaces).lowercased()
            var c = ents.indices.filter { ents[$0].name.trimmingCharacters(in: .whitespaces).lowercased() == want }
            if c.isEmpty && !want.isEmpty { c = ents.indices.filter { ents[$0].name.lowercased().contains(want) } }
            var out: [End] = []
            for i in c {
                let en = ents[i]
                let isClosed = en.closed?.active(on: day) ?? false
                if nodeOk(en.node) {
                    var e = fromNode(en.node); e.entrance = i; e.closedEntrance = isClosed; out.append(e)
                } else if var e = fromXY(en.xy, en.level, keepDist: false) {
                    e.entrance = i; e.closedEntrance = isClosed; out.append(e)
                }
            }
            return openFirst(out) { $0.closedEntrance }
        case .matched(let e, let t):
            guard (0 ..< P.E).contains(e), P.ok[e], !closed[e], (0 ... 1).contains(t) else { return [] }
            let a = P.nodes[P.EA[e]], b = P.nodes[P.EB[e]]
            return [End(
                edge: e,
                s: t,
                point: XYL(a.x + t * (b.x - a.x), a.y + t * (b.y - a.y), a.level + t * (b.level - a.level))
            )]
        case .position(let xy, let level):
            fallback = (xy, level)
        }
        guard let (xy, level) = fallback else { return [] }
        // the timetable data's position of a stop without a number (stops[].at, within 3 m) is that stop
        var atStop: Int?
        var best = 3.0
        for (i, s) in model.stops.enumerated() where s.ref.isEmpty {
            guard let a = s.at else { continue }
            let d = hypot(a.x - xy.x, a.y - xy.y)
            if d <= best { best = d; atStop = i }
        }
        if let si = atStop {
            let s = model.stops[si]
            let isClosed = s.closed?.active(on: day) ?? false
            let ns = P.stopNodes[si]
            if !ns.isEmpty {
                return ns
                    .map { n in
                        var e = fromNode(n); e.stop = si; e.closedStop = isClosed; e.onPlatform = ns.count > 1; return e
                    }
            }
            if var e = fromXY(s.xy, s.level, keepDist: false) { e.stop = si; e.closedStop = isClosed; return [e] }
        }
        return fromXY(xy, level.flatMap { $0.isFinite ? $0 : nil }, keepDist: true).map { [$0] } ?? []
    }
}
