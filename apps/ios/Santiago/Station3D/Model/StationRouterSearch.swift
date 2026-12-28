import Foundation

/// The search of the station router: Dijkstra over directed edges (arcs 2e: a → b, 2e + 1: b → a) plus virtual arcs
/// out of the start S and into the end T for points on edges.
nonisolated extension StationRouter {
    struct Settings {
        var wheel: Bool
        var stepFree: Bool
        var fewer: Bool
        var noEsc: Bool
        /// Walking speed in m/s, and its ratio to the default speed.
        var v: Double
        var scale: Double
        var active: UInt8
        var day: String

        init(_ p: Prefs) {
            wheel = p.wheelchair
            stepFree = wheel || p.stepFree
            fewer = stepFree || p.fewerStairs
            noEsc = stepFree || p.noEscalators
            let kmh = p.walkKmh.isFinite && p.walkKmh > 0 ? p.walkKmh : Time.walkKmh
            v = kmh / 3.6
            scale = kmh / Time.walkKmh
            var a: UInt8 = 0
            if stepFree { a |= V_STAIRS }
            if noEsc { a |= V_ESC }
            if wheel { a |= V_WCF | V_STEEP }
            active = a
            day = Station3D.Closure.validDay(p.day) ?? StationRouter.today()
        }
    }

    /// Seconds and steering cost of a whole edge in one direction.
    static func edgeCost(_ P: Prepared, _ e: Int, _ fwd: Bool, _ S: Settings) -> (Double, Double) {
        let k = P.kind[e], L = P.L[e], dz = fwd ? P.dz[e] : -P.dz[e], h = abs(dz)
        var time = 0.0, extra = 0.0
        if k == WALK || k == RAMP {
            var g = P.incl[e]
            g = g.isFinite ? (fwd ? g : -g) : 0
            var f = exp(-3.5 * abs(g + 0.05)) / exp(-3.5 * 0.05)
            f = min(1.15, max(0.3, f))
            time = L / (S.v * f)
            if g > 0.02 { extra += Time.climbEffort * g * L }
        } else if k == STAIRS {
            let vert = (dz >= 0 ? Time.stairsUpVert : Time.stairsDownVert) * S.scale
            time = h / vert + max(0, L - h * Time.stairsRun) / S.v
            if h < 0.05 { time = L / S.v }
            extra += h * (dz >= 0 ? Time.stairsUpEffort : Time.stairsDownEffort)
            if S.fewer { extra += (Time.fewerStairsFactor - 1) * time }
        } else if k == ESC {
            let hl = max(L, h * Time.escalatorSlope)
            time = hypot(hl, h) / Time.escalatorSpeed
        } else if k == LIFT {
            time = Time.liftPerEdge + h / Time.liftSpeed
        }
        return (time, extra)
    }

    static func changesLevel(_ P: Prepared, _ e: Int) -> Bool {
        abs(P.dz[e]) > 0.5 || P.kind[e] == LIFT
    }

    /// One search.
    final class Query {
        let P: Prepared
        let S: Settings
        let closed: [Bool]?
        let src: [End]
        let dst: [End]
        let B: Int
        let SN: Int
        let TN: Int
        var vF: [Int] = [], vT: [Int] = [], vE: [Int] = [], vS0: [Double] = [], vS1: [Double] = [], vCs: [Int] = [],
            vCd: [Int] = []
        var extraOut: [Int: [Int]] = [:], extraIn: [Int: [Int]] = [:]
        var sOut: [Int] = [], tIn: [Int] = []
        var nA = 0
        var bCost: [Double], bTime: [Double]
        var through = false
        var wantedPoint: XYL?
        var wanted: End?

        init(_ P: Prepared, _ S: Settings, _ closed: [Bool]?, _ src: [End], _ dst: [End]) {
            self.P = P; self.S = S; self.closed = closed; self.src = src; self.dst = dst
            B = 2 * P.E; SN = P.N; TN = P.N + 1
            bCost = .init(repeating: 0, count: B); bTime = .init(repeating: 0, count: B)
            for e in 0 ..< P.E where P.ok[e] {
                let f = StationRouter.edgeCost(P, e, true, S), r = StationRouter.edgeCost(P, e, false, S)
                bTime[2 * e] = f.0; bCost[2 * e] = f.0 + f.1
                bTime[2 * e + 1] = r.0; bCost[2 * e + 1] = r.0 + r.1
            }
            for (ci, c) in src.enumerated() {
                if let n = c.node { addV(SN, n, -1, 0, 0, ci, -1) } else {
                    addV(SN, P.EB[c.edge], c.edge, c.s, 1, ci, -1)
                    if !P.oneway[c.edge] { addV(SN, P.EA[c.edge], c.edge, c.s, 0, ci, -1) }
                }
            }
            for (ci, c) in dst.enumerated() {
                if let n = c.node { addV(n, TN, -1, 0, 0, -1, ci) } else {
                    addV(P.EA[c.edge], TN, c.edge, 0, c.s, -1, ci)
                    if !P.oneway[c.edge] { addV(P.EB[c.edge], TN, c.edge, 1, c.s, -1, ci) }
                }
            }
            for (ai, a) in src.enumerated() {
                for (bi, b) in dst.enumerated() where a.node == nil && b.node == nil && a.edge == b.edge {
                    if b.s >= a.s || !P.oneway[a.edge] { addV(SN, TN, a.edge, a.s, b.s, ai, bi) }
                }
            }
            nA = B + vF.count
        }

        private func addV(_ from: Int, _ to: Int, _ e: Int, _ s0: Double, _ s1: Double, _ cs: Int, _ cd: Int) {
            if e >= 0, closed?[e] ?? false { return }
            let id = B + vF.count
            vF.append(from); vT.append(to); vE.append(e); vS0.append(s0); vS1.append(s1); vCs.append(cs); vCd.append(cd)
            if from == SN { sOut.append(id) } else { extraOut[from, default: []].append(id) }
            if to == TN { tIn.append(id) } else { extraIn[to, default: []].append(id) }
        }

        func edge(_ id: Int) -> Int {
            id < B ? id >> 1 : vE[id - B]
        }
        func fwd(_ id: Int) -> Bool {
            id < B ? (id & 1) == 0 : vS1[id - B] >= vS0[id - B]
        }
        func frac(_ id: Int) -> Double {
            id < B ? 1 : abs(vS1[id - B] - vS0[id - B])
        }
        func to(_ id: Int) -> Int {
            id < B ? ((id & 1) != 0 ? P.EA[id >> 1] : P.EB[id >> 1]) : vT[id - B]
        }
        func from(_ id: Int) -> Int {
            id < B ? ((id & 1) != 0 ? P.EB[id >> 1] : P.EA[id >> 1]) : vF[id - B]
        }
        func kind(_ id: Int) -> UInt8 {
            let e = edge(id); return e < 0 ? NONE : P.kind[e]
        }
        func usable(_ id: Int) -> Bool {
            let e = edge(id); return !(e >= 0 && (closed?[e] ?? false))
        }
        func cost(_ id: Int) -> Double {
            if id < B { return bCost[id] }
            let e = vE[id - B]
            return e < 0 ? 0 : frac(id) * bCost[2 * e + (fwd(id) ? 0 : 1)]
        }
        func time(_ id: Int) -> Double {
            if id < B { return bTime[id] }
            let e = vE[id - B]
            return e < 0 ? 0 : frac(id) * bTime[2 * e + (fwd(id) ? 0 : 1)]
        }
        private func head(_ id: Int) -> Double {
            let e = edge(id)
            if e < 0 || P.L[e] * frac(id) < 0.3 { return .nan }
            return fwd(id) ? P.hd[e] : P.hd[e] + .pi
        }
        func mask(_ id: Int) -> UInt8 {
            let e = edge(id); return e < 0 ? 0 : P.vmask[e]
        }
        private func tmask(_ id: Int) -> UInt8 {
            let e = edge(id); return e < 0 ? 0 : P.tmask[e]
        }
        private func runKind(_ id: Int) -> UInt8 {
            let k = kind(id)
            return k == WALK && (tmask(id) & V_STAIRS) != 0 ? STAIRS : k
        }

        /// The cost (or with `real`, only the real seconds) of going on from arc i (-1: the start) into arc o.
        func trans(_ i: Int, _ o: Int, real: Bool = false) -> Double {
            let ki = i < 0 ? NONE : kind(i), ko = kind(o)
            if ko == NONE { return 0 }
            var t = 0.0, c = 0.0
            let eo = edge(o)
            let ro = runKind(o), ri = i < 0 ? NONE : runKind(i)
            if ro != ri && ro != WALK {
                if ro == ESC { t += Time.escalatorBoard }
                if ro == LIFT { t += Time.liftWait }
                if StationRouter.changesLevel(P, eo) || ro != ko { c += Time.levelChange }
                if ro == STAIRS && S.fewer { c += Time.fewerStairsEntry }
            }
            if real { return t }
            let nm = tmask(o) & ~(i < 0 ? 0 : tmask(i)) & S.active
            if nm != 0 {
                if nm & V_STAIRS != 0 { c += Time.vStairs }
                if nm & V_ESC != 0 { c += Time.vEscalator }
                if nm & V_WCF != 0 { c += Time.vWheelchair }
                if nm & V_STEEP != 0 { c += Time.vSteep }
            }
            if i >= 0 && ki != LIFT && ko != LIFT {
                let h1 = head(i), h2 = head(o)
                if !h1.isNaN && !h2.isNaN {
                    let a = abs(StationRouter.angleDiff(h1, h2)) * 180 / .pi
                    if a > Time.turnFrom { c += Time.turnMax * (a - Time.turnFrom) / (180 - Time.turnFrom) }
                }
                let ei = edge(i)
                if ki == WALK && ko == WALK && P.outdoor[ei] != P.outdoor[eo] { c += Time.outdoorSwitch }
            }
            return c + t
        }

        func uturn(_ a: Int, _ b: Int) -> Bool {
            let ea = edge(a), eb = edge(b)
            return eb >= 0 && eb == ea && fwd(b) != fwd(a)
        }

        func outsOf(_ v: Int) -> [Int] {
            (v < P.N ? P.outs[v] : []) + (extraOut[v] ?? [])
        }
        func insOf(_ v: Int) -> [Int] {
            (v < P.N ? P.ins[v] : []) + (extraIn[v] ?? [])
        }
    }

    /// A min-heap of ids by cost.
    struct Heap {
        private var k: [Double] = [], v: [Int] = []
        var isEmpty: Bool { k.isEmpty }
        mutating func push(_ key: Double, _ val: Int) {
            var i = k.count
            k.append(key); v.append(val)
            while i > 0 {
                let p = (i - 1) >> 1
                if k[p] <= key { break }
                k[i] = k[p]; v[i] = v[p]; i = p
            }
            k[i] = key; v[i] = val
        }
        mutating func pop() -> (Double, Int) {
            let top = (k[0], v[0])
            let lk = k.removeLast(), lv = v.removeLast()
            let n = k.count
            if n > 0 {
                var i = 0
                while true {
                    var c = 2 * i + 1
                    if c >= n { break }
                    if c + 1 < n && k[c + 1] < k[c] { c += 1 }
                    if k[c] >= lk { break }
                    k[i] = k[c]; v[i] = v[c]; i = c
                }
                k[i] = lk; v[i] = lv
            }
            return top
        }
    }

    /// Forward Dijkstra from S to T → the arcs and their cost, or nil.
    static func forward(_ Q: Query) -> (arcs: [Int], cost: Double)? {
        var dist = [Double](repeating: .infinity, count: Q.nA)
        var prev = [Int](repeating: -1, count: Q.nA)
        var heap = Heap()
        for a in Q.sOut {
            let d = Q.trans(-1, a) + Q.cost(a)
            if d < dist[a] { dist[a] = d; heap.push(d, a) }
        }
        var goal = -1
        while !heap.isEmpty {
            let (d, a) = heap.pop()
            if d > dist[a] { continue }
            let v = Q.to(a)
            if v == Q.TN { goal = a; break }
            for b in Q.outsOf(v) {
                if !Q.usable(b) || Q.uturn(a, b) { continue }
                let nd = d + Q.trans(a, b) + Q.cost(b)
                if nd < dist[b] { dist[b] = nd; prev[b] = a; heap.push(nd, b) }
            }
        }
        guard goal >= 0 else { return nil }
        var arcs: [Int] = []
        var a = goal
        while a >= 0 { arcs.append(a); a = prev[a] }
        return (arcs.reversed(), dist[goal])
    }

    /// Backward Dijkstra from T: g[a] = cost from arc a (its start) to the end, nxt[a] = the arc after it.
    static func backward(_ Q: Query) -> (g: [Double], nxt: [Int]) {
        var g = [Double](repeating: .infinity, count: Q.nA)
        var nxt = [Int](repeating: -1, count: Q.nA)
        var heap = Heap()
        for t in Q.tIn { let c = Q.cost(t); if c < g[t] { g[t] = c; heap.push(c, t) } }
        while !heap.isEmpty {
            let (d, b) = heap.pop()
            if d > g[b] { continue }
            let v = Q.from(b)
            if v == Q.SN { continue }
            for a in Q.insOf(v) {
                if !Q.usable(a) || Q.uturn(a, b) { continue }
                let nd = Q.cost(a) + Q.trans(a, b) + d
                if nd < g[a] { g[a] = nd; nxt[a] = b; heap.push(nd, a) }
            }
        }
        return (g, nxt)
    }

    /// The nodes reachable from S through usable arcs.
    static func reachable(_ Q: Query) -> [Bool] {
        var seen = [Bool](repeating: false, count: Q.P.N + 2)
        var stack: [Int] = []
        for a in Q.sOut { let v = Q.to(a); if v < Q.P.N && !seen[v] { seen[v] = true; stack.append(v) } }
        while let v = stack.popLast() {
            for b in Q.P.outs[v] where Q.usable(b) {
                let w = Q.to(b)
                if !seen[w] { seen[w] = true; stack.append(w) }
            }
        }
        return seen
    }

    /// One piece of a route, pts[i] → pts[i + 1].
    struct Seg {
        var kind: String
        var edge: Int
        /// Along the slope / in plan, metres.
        var len: Double
        var hlen: Double
        var time: Double
        var dz: Double
        var l0: Double
        var l1: Double
        var outdoor: Bool
        var warn: Bool
    }

    struct Walked {
        var pts: [XYL]
        var segs: [Seg]
        var nodes: [Int]
        var used: UInt8
        var srcCand: End?
        var dstCand: End?
    }

    /// Arcs → points, pieces and what the steps need.
    static func reconstruct(_ Q: Query, _ arcs: [Int]) -> Walked {
        let P = Q.P, B = Q.B
        func pointOn(_ e: Int, _ s: Double) -> XYL {
            let pa = P.nodes[P.EA[e]], pb = P.nodes[P.EB[e]]
            return XYL(pa.x + s * (pb.x - pa.x), pa.y + s * (pb.y - pa.y), pa.level + s * (pb.level - pa.level))
        }
        func fromPoint(_ id: Int) -> XYL {
            if id < B { return P.nodes[Q.from(id)] }
            let j = id - B
            if Q.vE[j] >= 0 { return pointOn(Q.vE[j], Q.vS0[j]) }
            return Q.vF[j] == Q.SN ? Q.src[Q.vCs[j]].point : P.nodes[Q.vF[j]]
        }
        func toPoint(_ id: Int) -> XYL {
            if id < B { return P.nodes[Q.to(id)] }
            let j = id - B
            if Q.vE[j] >= 0 { return pointOn(Q.vE[j], Q.vS1[j]) }
            return Q.vT[j] == Q.TN ? Q.dst[Q.vCd[j]].point : P.nodes[Q.vT[j]]
        }
        func same(_ p: XYL,
                  _ q: XYL) -> Bool
        {
            abs(p.x - q.x) < 1e-6 && abs(p.y - q.y) < 1e-6 && abs(p.level - q.level) < 1e-6
        }
        var pts: [XYL] = [], segs: [Seg] = [], nodesOut: [Int] = []
        var used: UInt8 = 0
        var pending = 0.0
        for (i, a) in arcs.enumerated() {
            let p0 = fromPoint(a), p1 = toPoint(a)
            if pts.isEmpty { pts.append(p0) }
            let toN = Q.to(a), fromN = Q.from(a)
            if nodesOut.isEmpty && fromN < P.N { nodesOut.append(fromN) }
            if toN < P.N && nodesOut.last != toN { nodesOut.append(toN) }
            let t = Q.trans(i > 0 ? arcs[i - 1] : -1, a, real: true) + Q.time(a)
            used |= Q.mask(a) & Q.S.active
            if same(pts[pts.count - 1], p1) { pending += t; continue }
            let e = Q.edge(a), k = Q.kind(a)
            let hl = hypot(p1.x - p0.x, p1.y - p0.y)
            let dzs = P.zf(p1.level) - P.zf(p0.level)
            let flat = e >= 0 ? P.L[e] * Q.frac(a) : hl
            let len = k == LIFT ? 0 : (k == WALK && abs(dzs) < 0.05) ? flat : hypot(flat, dzs)
            segs.append(Seg(
                kind: kindNames[Int(k == NONE ? WALK : k)],
                edge: e,
                len: len,
                hlen: hl,
                time: t + pending,
                dz: dzs,
                l0: p0.level,
                l1: p1.level,
                outdoor: e >= 0 ? P.outdoor[e] : false,
                warn: (Q.mask(a) & Q.S.active) != 0
            ))
            pending = 0
            pts.append(p1)
        }
        if pending > 0, !segs.isEmpty { segs[segs.count - 1].time += pending }
        let first = arcs.first ?? -1, last = arcs.last ?? -1
        let sc = first >= B ? Q.src[Q.vCs[first - B]] : Q.src.first
        let dc = last >= B ? Q.dst[Q.vCd[last - B]] : Q.dst.first
        return Walked(pts: pts, segs: segs, nodes: nodesOut, used: used, srcCand: sc, dstCand: dc)
    }
}
