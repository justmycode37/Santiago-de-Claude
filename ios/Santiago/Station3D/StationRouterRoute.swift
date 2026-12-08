import Foundation

nonisolated extension StationRouter {
    // MARK: - route

    /// The quickest walk from one endpoint to the other; nil when an endpoint cannot be found, or the two are not
    /// connected even ignoring closures.
    static func route(_ model: Station3D.Model, from: Endpoint, to: Endpoint, prefs: Prefs = Prefs()) -> Route? {
        guard let pl = plan(model, from, to, prefs) else { return nil }
        let P = pl.P, S = pl.S, Q = pl.Q, r = pl.r
        var pts = r.pts
        let segs = r.segs
        let incomplete = pl.incomplete
        let dc = incomplete ? Q.wanted : r.dstCand, sc = r.srcCand
        let toStop = stopOf(model, dc), fromStop = stopOf(model, sc)
        let same = !incomplete && segs.isEmpty
        let still = segs.isEmpty
        var label = endLabel(model, dc) ?? "Arrive"
        if still { pts = [pts[0], pts[0]] }
        if incomplete { label = "As close as the route can get" }
        if same {
            let k1 = fromStop.map { platformKey($0.ref) } ?? "", k2 = toStop.map { platformKey($0.ref) } ?? ""
            if let toStop, fromStop == nil || k1 == k2 {
                let noun = nounFor(toStop.mode)
                label = !toStop.ref.isEmpty ? "Stay \(noun == "Platform" ? "on" : "at") \(noun.lowercased()) \(toStop.ref)" : "You are at \(toStop.name.isEmpty ? "the stop" : toStop.name)"
            } else if let toStop {
                label = nounFor(toStop.mode) == "Platform" ? "\(label) is across the same platform" : "\(label) is at the same stop"
            } else {
                label = "You are at \(label == "Arrive" ? "the destination" : label)"
            }
        }
        let steps: [Step]
        if still {
            steps = [Step(kind: .arrive, from: 0, to: 1, level: pts[0].level, toLevel: pts[1].level, dir: nil, len: 0, seconds: 0, text: label)]
        } else {
            steps = buildSteps(P, pts, segs, StepContext(toStop: incomplete ? nil : toStop, fromStop: fromStop, label: label,
                                                        toSectors: incomplete ? nil : dc?.sectors))
        }
        var dists = [0.0]
        var length = 0.0, seconds = 0.0
        for s in segs { length += s.len; seconds += s.time; dists.append((length * 100).rounded() / 100) }
        if still { dists.append(0) }
        func rd(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        var out = Route(points: pts.map { XYL(rd($0.x), rd($0.y), rd($0.level)) }, nodes: r.nodes, length: Int(length.rounded()),
                        seconds: Int(seconds.rounded()), steps: steps, dists: dists, edges: still ? [-1] : segs.map(\.edge),
                        fromDist: rd(sc?.dist ?? 0), toDist: 0)
        if incomplete, let w = Q.wantedPoint {
            out.toDist = rd(hypot(pts[pts.count - 1].x - w.x, pts[pts.count - 1].y - w.y))
        } else { out.toDist = rd(dc?.dist ?? 0) }
        out.same = same
        if !same, let sc, sc.onPlatform, let si = sc.stop {
            var fa = assumed(P, model.stops[si], pts[0], segs, atStart: true)
            // name the sector the way sectorTimes does, when the start is at that sector
            if let sec = fa.sector, case .stop(let ref, _, _) = from,
               let st = sectorTimes(model, from: .stop(StopRef(uic: ref.uic, ref: platformKey(model.stops[si].ref))), to: to, prefs: prefs),
               st.best != sec, sectorDist(P, platformKey(model.stops[si].ref), st.best, pts[0]) <= 25 {
                fa.text = fa.text.replacingOccurrences(of: "sector \(sec)", with: "sector \(st.best)")
                fa.sector = st.best
            }
            out.fromAssumed = fa
        }
        if !same && !incomplete, let dc, dc.onPlatform, let si = dc.stop {
            out.toAssumed = assumed(P, model.stops[si], pts[pts.count - 1], segs, atStart: false)
        }
        if sc?.stop != nil { out.fromStop = fromStop }
        if dc?.stop != nil { out.toStop = toStop }
        out.fromSectors = sc?.sectors
        if !incomplete { out.toSectors = dc?.sectors }
        out.fromAt = sc?.at ?? false
        out.toAt = !incomplete && (dc?.at ?? false)
        var sentences: [String] = []
        var relaxed: [Relaxed] = []
        if r.used & (V_WCF | V_STEEP) != 0 || (S.wheel && r.used & (V_STAIRS | V_ESC) != 0) { relaxed.append(.wheelchair) }
        if S.stepFree && r.used & (V_STAIRS | V_ESC) != 0 { relaxed.append(.stepFree) }
        if S.noEsc && r.used & V_ESC != 0 { relaxed.append(.noEscalators) }
        if !relaxed.isEmpty {
            out.relaxed = relaxed
            var what: [String] = []
            if r.used & V_STAIRS != 0 { what.append("stairs") }
            if r.used & V_ESC != 0 { what.append("an escalator") }
            if r.used & V_WCF != 0 { what.append("a part marked not suitable for wheelchairs") }
            if r.used & V_STEEP != 0 { what.append("a steep slope") }
            let lead = S.wheel ? "No wheelchair-accessible way here" : S.stepFree ? "No step-free way here" : "No way here without escalators"
            sentences.append("\(lead): this route has \(what.joined(separator: " and ")).")
        }
        if !pl.closures.isEmpty {
            out.closed = pl.closures
            let said = pl.closures.filter { c in
                !(c.what == "stop" && c.note == nil && pl.closures.contains { a in a.what == "area" && (a.ref ?? "").split(separator: "/").map(String.init).contains(platformKey(c.ref)) })
            }
            var seen = Set<String>()
            let texts = said.map(closureSentence).filter { seen.insert($0).inserted }
            sentences.append(contentsOf: texts.prefix(2))
            if incomplete { sentences.append("This route goes as close as it can.") }
            if pl.through { sentences.append("The way out goes through the closed part.") }
        }
        out.incomplete = incomplete
        out.throughClosed = pl.through
        if !sentences.isEmpty { out.notice = sentences.joined(separator: " ") }
        return out
    }

    struct Plan {
        var P: Prepared
        var S: Settings
        var Q: Query
        var r: Walked
        var closures: [ClosureInfo]
        var incomplete: Bool
        var through: Bool
    }

    static func plan(_ model: Station3D.Model, _ from: Endpoint, _ to: Endpoint, _ prefs: Prefs) -> Plan? {
        guard !model.graph.nodes.isEmpty else { return nil }
        let P = prepare(model)
        let S = Settings(prefs)
        let C = P.closed(on: S.day)
        let src = resolve(P, from, day: S.day), dst = resolve(P, to, day: S.day)
        guard !src.isEmpty, !dst.isEmpty else { return nil }
        var closures: [ClosureInfo] = []
        var seenSrc = Set<Int>(), seenKey = Set<String>()
        func addClosure(_ c: ClosureInfo, id: Int?) {
            if let id, !seenSrc.insert(id).inserted { return }
            let key = c.note.map { "\(c.what == "stop" || c.what == "entrance" ? c.what + (c.ref ?? "") + (c.name ?? "") : "way")|\($0)" }
                ?? "\(c.what)|\(c.kind ?? "")|\(c.name ?? "")|\(c.ref ?? "")|\(c.until ?? "")"
            if !seenKey.insert(key).inserted { return }
            closures.append(c)
        }
        for c in [src[0], dst[0]] {
            if c.closedStop, let si = c.stop {
                let s = model.stops[si]
                addClosure(ClosureInfo(what: "stop", name: s.name, ref: s.ref, mode: s.mode, note: s.closed?.note, from: s.closed?.from, until: s.closed?.until), id: nil)
            }
            if c.closedEntrance, let ei = c.entrance {
                let en = model.entrances[ei]
                addClosure(ClosureInfo(what: "entrance", name: en.name, note: en.closed?.note, from: en.closed?.from, until: en.closed?.until), id: nil)
            }
        }
        var Q = Query(P, S, C.any ? C.mask : nil, src, dst)
        var arcs = forward(Q)
        var incomplete = false
        if C.any {
            let Q0 = Query(P, S, nil, src, dst)
            guard let arcs0 = forward(Q0) else { return nil }
            var blocking: [Int] = []
            for a in arcs0.arcs {
                let e = Q0.edge(a)
                if e >= 0 && C.mask[e] { blocking.append(contentsOf: C.by[e] ?? []) }
            }
            if arcs == nil {
                incomplete = true
                let seen = reachable(Q)
                let target = dst[0].point
                var best = -1, bd = Double.infinity
                for v in 0..<P.N where seen[v] {
                    let p = P.nodes[v]
                    let d = hypot(p.x - target.x, p.y - target.y) + 15 * abs(p.level - target.level)
                    if d < bd { bd = d; best = v }
                }
                let startNodes = Set(src.map { $0.node ?? -1 })
                if best < 0 || startNodes.contains(best) {
                    Q = Q0; arcs = arcs0; incomplete = false
                    Q.through = true
                } else {
                    let near = [End(node: best, point: P.nodes[best])]
                    let Qn = Query(P, S, C.mask, src, near)
                    guard let a = forward(Qn) else { return nil }
                    Qn.wantedPoint = target
                    Qn.wanted = dst[0]
                    Q = Qn; arcs = a
                }
            }
            for si in blocking {
                let s = P.closeSrc[si]
                addClosure(ClosureInfo(what: s.what, kind: s.kind, name: s.name.isEmpty ? nil : s.name, ref: s.ref?.isEmpty == false ? s.ref : nil,
                                       note: s.closure.note, from: s.closure.from, until: s.closure.until), id: si)
            }
        } else if arcs == nil { return nil }
        guard let found = arcs else { return nil }
        let r = reconstruct(Q, found.arcs)
        return Plan(P: P, S: S, Q: Q, r: r, closures: closures, incomplete: incomplete, through: Q.through)
    }

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    static func fmtDay(_ s: String?) -> String {
        guard let d = Station3D.Closure.validDay(s), let m = Int(d.dropFirst(5).prefix(2)), let day = Int(d.suffix(2)), (1...12).contains(m) else { return "" }
        return "\(day) \(months[m - 1])"
    }

    static func closureSentence(_ o: ClosureInfo) -> String {
        if let note = o.note?.trimmingCharacters(in: .whitespaces), !note.isEmpty {
            return note.range(of: #"[.!?]$"#, options: .regularExpression) != nil ? note : note + "."
        }
        let thing = ["stairs": "the stairs", "escalator": "the escalator", "elevator": "the lift", "ramp": "the ramp"][o.kind ?? ""]
        let what: String
        switch o.what {
        case "stop": what = o.ref.map { !$0.isEmpty ? "\(nounFor(o.mode)) \($0)" : "This stop" } ?? "This stop"
        case "entrance": what = o.name.map { "The entrance \($0)" } ?? "This entrance"
        case "area": what = o.name ?? (o.ref.map { "Platform \($0)" } ?? "Part of the station")
        default:
            if let thing { what = cap(thing) + (o.name.map { " \($0)" } ?? "") + (o.what == "edge" ? " on the way" : "") }
            else { what = o.name ?? "A passage on the way" }
        }
        let are = o.kind == "stairs" && (o.what == "connector" || o.what == "edge") ? "are" : "is"
        let until = o.until.map { ", reopens on \(fmtDay($0))" } ?? ""
        return "\(what) \(are) closed\(until)."
    }

    static func endLabel(_ model: Station3D.Model, _ c: End?) -> String? {
        guard let c else { return nil }
        if let s = stopOf(model, c) { return !s.ref.isEmpty ? "\(nounFor(s.mode)) \(s.ref)" : (s.name.isEmpty ? nil : s.name) }
        var en = c.entrance.map { model.entrances[$0] }
        if en == nil, let n = c.node { en = model.entrances.first { $0.node == n } }
        if let en { return en.name.isEmpty ? "Exit" : en.name }
        return nil
    }

    static func stopOf(_ model: Station3D.Model, _ c: End?) -> Station3D.Stop? {
        guard let c else { return nil }
        if let si = c.stop { return model.stops[si] }
        if let n = c.node { return model.stops.first { $0.node == n } }
        return nil
    }

    /// Metres from a point to a sector's stretch of platform (its span, else its sign).
    static func sectorDist(_ P: Prepared, _ key: String, _ name: String, _ pt: XYL) -> Double {
        var d = Double.infinity
        for sp in P.model.sectorSpans where platformKey(sp.ref) == key && sp.name == name { d = min(d, lineDist(pt.x, pt.y, [sp.a, sp.b])) }
        for s in sectorsOf(P.model, key) where s.name == name {
            let xy = s.xy ?? P.nodes[s.node!].xy
            d = min(d, hypot(xy.x - pt.x, xy.y - pt.y))
        }
        return d
    }

    /// "from the stairs at sector B", "to the lift", "from sector A".
    static func assumed(_ P: Prepared, _ stop: Station3D.Stop, _ pt: XYL, _ segs: [Seg], atStart: Bool) -> Assumed {
        let model = P.model
        let key = platformKey(stop.ref)
        var sector: String?
        var bd = Double.infinity
        for sp in model.sectorSpans where platformKey(sp.ref) == key {
            let d = lineDist(pt.x, pt.y, [sp.a, sp.b])
            if d < bd { bd = d; sector = sp.name }
        }
        if sector == nil || bd > 30 {
            sector = nil; bd = .infinity
            for s in sectorsOf(model, key) {
                let xy = s.xy ?? P.nodes[s.node!].xy
                let d = hypot(xy.x - pt.x, xy.y - pt.y)
                if d < bd { bd = d; sector = s.name }
            }
        }
        var conn: String?
        var d = 0.0
        for s in atStart ? segs : segs.reversed() {
            if s.kind != "walk" { conn = s.kind; break }
            d += s.len
            if d > 15 { break }
        }
        let nouns = ["stairs": "the stairs", "escalator": "the escalator", "ramp": "the ramp", "elevator": "the lift"]
        let pre = atStart ? "from" : "to"
        let noun = nounFor(stop.mode) == "Platform" ? "platform" : "stop"
        let text: String
        if let c = conn, let w = nouns[c] { text = "\(pre) \(w)\(sector.map { " at sector \($0)" } ?? "")" }
        else if let sector { text = "\(pre) sector \(sector)" }
        else { text = atStart ? "from the end of the \(noun) nearest your way" : "to the end of the \(noun) you reach first" }
        return Assumed(sector: sector, xy: XY((pt.x * 100).rounded() / 100, (pt.y * 100).rounded() / 100), text: text)
    }

    // MARK: - Sector times

    /// For each sector of a platform the walk from there to `to` (one backward search from the destination).
    static func sectorTimes(_ model: Station3D.Model, from: Endpoint, to: Endpoint, prefs: Prefs = Prefs()) -> SectorTimes? {
        guard case .stop(let ref, _, _) = from else { return nil }
        let P = prepare(model)
        let S = Settings(prefs)
        let C = P.closed(on: S.day)
        let key = platformKey(ref.ref)
        let plat = resolve(P, .stop(StopRef(uic: ref.uic, ref: key)), day: S.day)
        guard let p0 = plat.first, let si = p0.stop else { return nil }
        let level = model.stops[si].level
        let secs = sectorsOf(model, key)
        guard !secs.isEmpty else { return nil }
        var cands: [End] = [], names: [String] = []
        for s in secs {
            if let aim = sectorAim(P, key, .list([s.name.uppercased()]), level, C.any ? C.mask : nil) { cands.append(aim); names.append(s.name) }
        }
        guard !cands.isEmpty else { return nil }
        let dst = resolve(P, to, day: S.day)
        guard !dst.isEmpty else { return nil }
        let Q = Query(P, S, C.any ? C.mask : nil, cands, dst)
        let (g, nxt) = backward(Q)
        var out: [(SectorTime, Double)] = []
        for ci in cands.indices {
            var best = -1, bv = Double.infinity
            for a in Q.sOut where Q.vCs[a - Q.B] == ci && g[a] < .infinity {
                let v = Q.trans(-1, a) + g[a]
                if v < bv { bv = v; best = a }
            }
            guard best >= 0 else { continue }
            var arcs: [Int] = []
            var a = best
            while a >= 0 { arcs.append(a); a = nxt[a] }
            let r = reconstruct(Q, arcs)
            let length = r.segs.reduce(0) { $0 + $1.len }, seconds = r.segs.reduce(0) { $0 + $1.time }
            let conn = r.segs.first { $0.kind != "walk" }
            out.append((SectorTime(name: names[ci], seconds: Int(seconds.rounded()), length: Int(length.rounded()), via: conn?.kind, warn: r.used != 0), bv))
        }
        guard var best = out.first else { return nil }
        for e in out where e.1 < best.1 - 1e-6 || (abs(e.1 - best.1) <= 1e-6 && e.0.seconds < best.0.seconds) { best = e }
        let secsList = out.map(\.0.seconds)
        return SectorTimes(best: best.0.name, sectors: out.map(\.0), spreadSeconds: (secsList.max() ?? 0) - (secsList.min() ?? 0))
    }
}
