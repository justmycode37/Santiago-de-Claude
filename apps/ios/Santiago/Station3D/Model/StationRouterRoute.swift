import Foundation

nonisolated extension StationRouter {
    // MARK: - route

    /// The quickest walk from one endpoint to the other; nil when an endpoint cannot be found, or the two are not
    /// connected even ignoring closures.
    /// - Parameter isDrawn: with the line one walks on the floors (`crates/ways/src/shape.rs`); who only compares ways needs none.
    static func route(_ model: Station3D.Model, from: Endpoint, to: Endpoint, prefs: Prefs = Prefs(),
                      isDrawn: Bool = true) -> Route?
    {
        guard let pl = plan(model, from, to, prefs, isDrawn: isDrawn) else { return nil }
        let P = prepare(model), r = pl.r
        var pts = r.pts
        let segs = r.segs
        let incomplete = pl.incomplete
        let dc = r.dstCand, sc = r.srcCand
        let toStop = stopOf(model, dc), fromStop = stopOf(model, sc)
        let same = !incomplete && segs.isEmpty
        let still = segs.isEmpty
        let name = endLabel(model, dc)
        var label = name ?? String(localized: "Arrive")
        if still { pts = [pts[0], pts[0]] }
        if incomplete { label = String(localized: "As close as the route can get") }
        if same {
            let k1 = fromStop.map { platformKey($0.ref) } ?? "", k2 = toStop.map { platformKey($0.ref) } ?? ""
            if let toStop, fromStop == nil || k1 == k2 {
                label = !toStop.ref.isEmpty ? Berth(toStop.mode).stay(toStop.ref)
                    : toStop.name
                    .isEmpty ? String(localized: "You are at the stop") :
                    String(localized: "You are at \(toStop.name)")
            } else if let toStop {
                label = Berth(toStop.mode) == .platform ? String(localized: "\(label) is across the same platform") :
                    String(localized: "\(label) is at the same stop")
            } else {
                label = name
                    .map { String(localized: "You are at \($0)") } ?? String(localized: "You are at the destination")
            }
        }
        let steps: [Step]
        if still {
            steps = [Step(
                kind: .arrive,
                from: 0,
                to: 1,
                level: pts[0].level,
                toLevel: pts[1].level,
                dir: nil,
                len: 0,
                seconds: 0,
                text: label
            )]
        } else {
            steps = buildSteps(
                P,
                pts,
                segs,
                StepContext(toStop: incomplete ? nil : toStop, fromStop: fromStop, label: label,
                            toSectors: incomplete ? nil : dc?.sectors)
            )
        }
        var dists = [0.0]
        var length = 0.0
        for s in segs { length += s.len; dists.append(jsRound(length * 100) / 100) }
        if still { dists.append(0) }
        func rd(_ v: Double) -> Double {
            jsRound(v * 100) / 100
        }
        var out = Route(
            points: pts.map { XYL(rd($0.x), rd($0.y), rd($0.level)) },
            nodes: r.nodes,
            length: r.length,
            seconds: r.seconds,
            steps: steps,
            dists: dists,
            edges: still ? [-1] : segs.map(\.edge),
            fromDist: rd(sc?.dist ?? 0),
            toDist: 0
        )
        if incomplete, let w = dc?.point {
            out.toDist = rd(hypot(pts[pts.count - 1].x - w.x, pts[pts.count - 1].y - w.y))
        } else { out.toDist = rd(dc?.dist ?? 0) }
        out.same = same
        if !same, let sc, sc.onPlatform, let si = sc.stop {
            var fa = assumed(P, model.stops[si], pts[0], segs, atStart: true)
            // name the sector the way sectorTimes does, when the start is at that sector
            if let sec = fa.sector, case .stop(let ref, _, _) = from,
               let st = sectorTimes(
                   model,
                   from: .stop(StopRef(uic: ref.uic, ref: platformKey(model.stops[si].ref))),
                   to: to,
                   prefs: prefs
               ),
               st.best != sec, sectorDist(P, platformKey(model.stops[si].ref), st.best, pts[0]) <= 25
            {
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
        let relaxed = r.relaxed
        if !relaxed.isEmpty {
            out.relaxed = relaxed
            var h: Hindrances = []
            if r.used & V_STAIRS != 0 { h.insert(.stairs) }
            if r.used & V_ESC != 0 { h.insert(.escalator) }
            if r.used & V_WCF != 0 { h.insert(.unsuitable) }
            if r.used & V_STEEP != 0 { h.insert(.steep) }
            sentences.append(relaxedSentence(h, wheelchair: prefs.wheelchair, stepFree: prefs.stepFree))
        }
        if !r.closures.isEmpty {
            out.closed = r.closures
            let said = r.closures.filter { c in
                !(c.what == "stop" && c.note == nil && r.closures.contains { a in
                    a.what == "area" && (a.ref ?? "").split(separator: "/").map(String.init)
                        .contains(platformKey(c.ref))
                })
            }
            var seen = Set<String>()
            let texts = said.map(closureSentence).filter { seen.insert($0).inserted }
            sentences.append(contentsOf: texts.prefix(2))
            if incomplete { sentences.append(String(localized: "This route goes as close as it can.")) }
            if pl.through { sentences.append(String(localized: "The way out goes through the closed part.")) }
        }
        out.incomplete = incomplete
        out.throughClosed = pl.through
        out.blocked = pl.r.blocked
        if !sentences.isEmpty { out.notice = sentences.joined(separator: " ") }
        if !still, let shape = r.shape { out.lay(shape, segs) }
        return out
    }

    struct Plan {
        var r: Walked
        var incomplete: Bool { r.incomplete }
        var through: Bool { r.through }
    }

    static func plan(_ model: Station3D.Model, _ from: Endpoint, _ to: Endpoint, _ prefs: Prefs,
                     isDrawn: Bool = false) -> Plan?
    {
        ask(prepare(model), isDrawn && model.floor != nil ? "walk" : "route", from, to, prefs: prefs)?.route
            .map { Plan(r: $0) }
    }

    static func endLabel(_ model: Station3D.Model, _ c: End?) -> String? {
        guard let c else { return nil }
        if let s = stopOf(model, c) {
            return !s.ref.isEmpty ? Berth(s.mode).named(s.ref) : (s.name.isEmpty ? nil : s.name)
        }
        var en = c.entrance.map { model.entrances[$0] }
        if en == nil, let n = c.node { en = model.entrances.first { $0.node == n } }
        if let en { return en.name.isEmpty ? String(localized: "Exit") : en.name }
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
        for sp in P.model.sectorSpans where platformKey(sp.ref) == key && sp.name == name { d = min(
            d,
            lineDist(pt.x, pt.y, [sp.a, sp.b])
        ) }
        for s in sectorsOf(P.model, key) where s.name == name {
            let xy = s.xy ?? P.nodes[s.node!].xy
            d = min(d, hypot(xy.x - pt.x, xy.y - pt.y))
        }
        return d
    }

    /// "from the stairs at sector B", "to the lift", "from sector A": the web's words, for the checks against it.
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
        let noun = Berth(stop.mode) == .platform ? "platform" : "stop"
        let text: String
        if let c = conn, let w = nouns[c] { text = "\(pre) \(w)\(sector.map { " at sector \($0)" } ?? "")" }
        else if let sector { text = "\(pre) sector \(sector)" }
        else {
            text = atStart ? "from the end of the \(noun) nearest your way" :
                "to the end of the \(noun) you reach first"
        }
        return Assumed(sector: sector, xy: XY(jsRound(pt.x * 100) / 100, jsRound(pt.y * 100) / 100), text: text)
    }

    // MARK: - Sector times

    /// For each sector of a platform the walk from there to `to` (one backward search from the destination).
    static func sectorTimes(_ model: Station3D.Model, from: Endpoint, to: Endpoint,
                            prefs: Prefs = Prefs()) -> SectorTimes?
    {
        ask(prepare(model), "sectors", from, to, prefs: prefs)?.times
    }
}

nonisolated private extension StationRouter.Route {
    /// The line as it is walked in the place of the graph's. Steps, metres and edges keep their parts of it.
    mutating func lay(_ shape: StationRouter.Shape, _ segs: [StationRouter.Seg]) {
        guard shape.pts.count == shape.segs.count + 1, shape.pts.count > 1,
              shape.segs.allSatisfy(segs.indices.contains) else { return }
        // (where each segment begins on it, and how long it is there)
        var starts = Array(repeating: shape.pts.count - 1, count: segs.count + 1)
        var lengths = Array(repeating: 0.0, count: segs.count)
        for (k, s) in shape.segs.enumerated() {
            starts[s] = min(starts[s], k)
            lengths[s] += hypot(shape.pts[k + 1].x - shape.pts[k].x, shape.pts[k + 1].y - shape.pts[k].y)
        }
        for s in segs.indices.reversed() { starts[s] = min(starts[s], starts[s + 1]) }
        var along = [0.0], sum = 0.0
        for (k, s) in shape.segs.enumerated() {
            let own = hypot(shape.pts[k + 1].x - shape.pts[k].x, shape.pts[k + 1].y - shape.pts[k].y)
            let isLast = k + 1 == shape.segs.count || shape.segs[k + 1] != s
            sum += lengths[s] > 0 ? segs[s].len * own / lengths[s] : isLast ? segs[s].len : 0
            along.append((sum * 100).rounded() / 100)
        }
        graph = points.count == starts.count ? zip(points, starts).map { ($0, $1) } : []
        (points, dists, edges, isLaid) = (shape.pts, along, shape.segs.map { segs[$0].edge }, true)
        for i in steps.indices {
            steps[i].from = starts[min(steps[i].from, segs.count)]
            steps[i].to = starts[min(steps[i].to, segs.count)]
        }
    }
}
