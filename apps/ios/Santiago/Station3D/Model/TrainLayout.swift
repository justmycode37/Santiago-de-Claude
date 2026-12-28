import Foundation

/// Where a train stands at a platform of a station model (apps/web/src/train-layout.ts): each coach on the track as a stretch
/// along the platform, from the sectors the formation gives each coach and the platform's sectors in the model. The
/// formation says which sectors a coach is in, not where in them, so the coaches are laid end to end at their real
/// lengths and the whole train is slid along to where it fits the sectors best. Without coaches, the stretch of the
/// sectors the timetable gives the train is filled with coaches of a usual length.
nonisolated struct TrainLayout: Sendable {
    typealias XY = Station3D.XY
    enum Kind: String, Sendable { case train, tram, bus }

    struct Sector: Sendable { var name: String; var s0: Double; var s1: Double; var a: XY; var b: XY; var mid: XY }
    struct Car: Sendable {
        var coach: TrainCoach?
        /// Index into the coaches given; `TrainLayout.filler + k` for a train laid out without its formation; -1: a part
        /// of a tram or bus.
        var idx: Int
        var s0: Double
        var s1: Double
        var a: XY
        var b: XY
        var noseA = false
        var noseB = false
    }

    static let coachM = 26.5
    static let filler = 1000
    static let oneSectorM = 50.0
    static let trackNearM = 14.0

    var kind = Kind.train
    var ref: String
    var level: Double
    var sectors: [Sector]
    var cars: [Car]
    /// Unit vector from the track towards the platform.
    var side: XY
    /// The platform edge as a polyline (s = metres from its first point) and the offset to the track at each point.
    fileprivate var edge: [XY]
    fileprivate var acc: [Double]
    fileprivate var off: [XY]
    /// Where the train stands is a guess (no track found, or no sectors): no door is planned from it.
    var guessed: Bool
    var approx: Bool
    /// Narrow gauge: a single-deck regional train.
    var narrow: Bool

    private func seg(_ s: Double) -> Int {
        var i = 0
        while i < edge.count - 2 && acc[i + 1] < s { i += 1 }
        return i
    }
    /// The point on the track at s.
    func at(_ s: Double) -> XY {
        let i = seg(s), L = max(acc[i + 1] - acc[i], 1e-9), t = (s - acc[i]) / L
        let p = edge[i] + (edge[i + 1] - edge[i]) * t
        let o = off[i] + (off[i + 1] - off[i]) * max(0, min(1, t))
        return p + o
    }
    /// The platform edge's direction at s.
    func dir(_ s: Double) -> XY {
        let i = seg(s), d = edge[i + 1] - edge[i], l = d.length
        return l > 0 ? d / l : XY(1, 0)
    }

    // MARK: - Doors

    static let doorInM = 2.9
    static let noseDoorM = 4.4
    static let doorSideM = 2.6

    /// A coach door: where along the platform, the spot on the platform in front of it and inside the coach.
    struct Door: Hashable, Sendable { var s: Double; var xy: XY; var inside: XY; var sector: String? }

    /// The doors of coach `idx` (none for a locomotive or a van).
    func doors(of idx: Int) -> [Door] {
        guard let car = cars.first(where: { $0.idx == idx }) else { return [] }
        if car.coach == nil && car.idx < TrainLayout.filler { return [] }
        if let c = car.coach, c.kind == .loco || c.kind == .luggage || c.kind == .other { return [] }
        let L = car.s1 - car.s0
        let ia = car.noseA ? TrainLayout.noseDoorM : TrainLayout.doorInM,
            ib = car.noseB ? TrainLayout.noseDoorM : TrainLayout.doorInM
        let at = L > ia + ib + 2 ? [car.s0 + ia, car.s1 - ib] : [(car.s0 + car.s1) / 2]
        return at.map { s in
            let p = self.at(s)
            let sec = sectors.first { s >= min($0.s0, $0.s1) && s <= max($0.s0, $0.s1) }
            return Door(s: s, xy: p + side * TrainLayout.doorSideM, inside: p, sector: sec?.name)
        }
    }

    // MARK: - Layout

    private static func nearestOn(_ line: [XY], _ p: XY) -> (q: XY, d: Double, end: Bool) {
        var best = (q: line[0], d: Double.infinity, end: false)
        let n = line.count - 1
        for i in 0 ..< max(0, n) {
            let a = line[i], ab = line[i + 1] - a
            let L2 = max(ab.x * ab.x + ab.y * ab.y, 1e-9)
            let raw = ((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / L2, t = max(0, min(1, raw))
            let q = a + ab * t, d = (p - q).length
            if d < best.d { best = (q, d, (i == 0 && raw < 0) || (i == n - 1 && raw > 1)) }
        }
        return best
    }

    private static func dedupe(_ pts: [XY]) -> [XY] {
        pts.enumerated().filter { i, p in i == 0 || (p - pts[i - 1]).length > 0.05 }.map(\.element)
    }

    private static func trackDir(_ line: [XY], _ q: XY) -> XY {
        var best = 0, bd = Double.infinity
        for i in 0 ..< max(0, line.count - 1) {
            let d = nearestOn([line[i], line[i + 1]], q).d
            if d < bd { bd = d; best = i }
        }
        let d = line[best + 1] - line[best]
        return d / max(d.length, 1e-9)
    }

    private static func tracksOf(_ model: Station3D.Model, _ key: String,
                                 _ level: Double?) -> (tagged: [Station3D.Track], all: [Station3D.Track])
    {
        let all = model.tracks
            .filter {
                $0.line.count >= 2 && $0
                    .kind != "tram" &&
                    (level == nil || StationRouter.jsRound($0.level) == StationRouter.jsRound(level!))
            }
        return (all.filter { $0.ref != nil && StationRouter.platformKey($0.ref) == key }, all)
    }

    private static func nearestTrack(_ model: Station3D.Model, _ key: String,
                                     _ p: XY) -> (q: XY, d: Double, line: [XY])?
    {
        func pick(_ ts: [Station3D.Track], _ within: Double) -> (q: XY, d: Double, line: [XY])? {
            var best: (q: XY, d: Double, line: [XY])?
            for t in ts { let n = nearestOn(t.line, p); if n.d < within && (best == nil || n.d < best!.d) { best = (
                n.q,
                n.d,
                t.line
            ) } }
            return best
        }
        let (tagged, all) = tracksOf(model, key, nil)
        return pick(tagged, trackNearM * 2) ?? pick(all, trackNearM)
    }

    private static func platformTracks(_ model: Station3D.Model, _ key: String, _ level: Double,
                                       _ E: [XY]) -> [Station3D.Track]
    {
        let (tagged, all) = tracksOf(model, key, level)
        let own = tagged.filter { t in E.contains { nearestOn(t.line, $0).d < trackNearM * 2 } }
        if !own.isEmpty { return own }
        var best: Station3D.Track?
        var bd = trackNearM
        for t in all {
            let d = E.map { nearestOn(t.line, $0).d }.min() ?? .infinity
            if d < bd { bd = d; best = t }
        }
        return best.map { [$0] } ?? []
    }

    private typealias Edge = (pts: [XY], secs: [(name: String, s0: Double, s1: Double)])

    /// The platform edge as a polyline with its sectors along it.
    private static func edgeOf(_ model: Station3D.Model, _ key: String) -> Edge? {
        let spans = model.sectorSpans.filter { StationRouter.platformKey($0.ref) == key }
        if !spans.isEmpty {
            var rest = spans
            func isStart(_ s: Station3D.SectorSpan) -> Bool {
                !rest.contains { o in !(o.a == s.a && o.b == s.b && o.name == s.name) && (o.b - s.a).length < 1 }
            }
            var chain: [Station3D.SectorSpan] = []
            var cur: Station3D.SectorSpan? = rest.first(where: isStart) ?? rest.first
            while let c = cur {
                chain.append(c)
                if let i = rest
                    .firstIndex(where: { $0.a == c.a && $0.b == c.b && $0.name == c.name }) { rest.remove(at: i) }
                let end = c.b
                cur = rest.first { ($0.a - end).length < 1 }
            }
            chain.append(contentsOf: rest)
            var pts: [XY] = [], secs: [(name: String, s0: Double, s1: Double)] = []
            var s = 0.0
            for sp in chain {
                let line = (sp.line?.count ?? 0) >= 2 ? sp.line! : [sp.a, sp.b]
                if let last = pts.last { s += (line[0] - last).length }
                let s0 = s
                for (i, p) in line.enumerated() { if i > 0 { s += (p - line[i - 1]).length }; pts.append(p) }
                secs.append((sp.name, s0, s))
            }
            let clean = dedupe(pts)
            guard clean.count >= 2 else { return nil }
            return (clean, secs)
        }
        let marks = model.sectors.filter { StationRouter.platformKey($0.ref) == key && $0.xy != nil }
        guard !marks.isEmpty else { return nil }
        if marks.count == 1 {
            let m = marks[0], xy = m.xy!
            guard let t = nearestTrack(model, key, xy) else { return nil }
            let d = trackDir(t.line, t.q)
            return ([xy - d * (oneSectorM / 2), xy + d * (oneSectorM / 2)], [(m.name, 0, oneSectorM)])
        }
        let mid = marks.reduce(XY.zero) { $0 + $1.xy! } / Double(marks.count)
        let end = marks.max { ($0.xy! - mid).length < ($1.xy! - mid).length }!
        let order = marks.sorted { ($0.xy! - end.xy!).length < ($1.xy! - end.xy!).length }
        let c = order.map { $0.xy! }
        let g0 = (c[0] - c[1]) * 0.5, g1 = (c[c.count - 1] - c[c.count - 2]) * 0.5
        let pts = [c[0] + g0] + c + [c[c.count - 1] + g1]
        var acc = [0.0]
        for i in 1 ..< pts.count { acc.append(acc[i - 1] + (pts[i] - pts[i - 1]).length) }
        let last = order.count - 1
        let secs = order.enumerated().map { i, m in
            (
                m.name,
                i == 0 ? acc[0] : (acc[i] + acc[i + 1]) / 2,
                i == last ? acc[i + 2] : (acc[i + 1] + acc[i + 2]) / 2
            )
        }
        return (pts, secs)
    }

    /// For a platform without sectors: the stretch of its track along its walkway, as one unnamed span.
    private static func lineOfStop(_ model: Station3D.Model, _ key: String) -> Edge? {
        guard let stop = model.stops.first(where: { $0.mode == "train" && StationRouter.platformKey($0.ref) == key })
        else { return nil }
        let ns = stop.nodes.compactMap { $0 >= 0 && $0 < model.graph.nodes.count ? model.graph.nodes[$0].xy : nil }
        guard ns.count >= 2 else { return nil }
        let (tagged, all) = tracksOf(model, key, stop.level)
        var line: [XY]?
        var bd = trackNearM * 2
        for t in tagged.isEmpty ? all : tagged {
            let d = nearestOn(t.line, stop.xy).d
            if d < bd { bd = d; line = t.line }
        }
        guard let line else { return nil }
        var acc = [0.0]
        for i in 1 ..< line.count { acc.append(acc[i - 1] + (line[i] - line[i - 1]).length) }
        func sOf(_ p: XY) -> Double {
            var best = Double.infinity, s = 0.0
            for i in 0 ..< (line.count - 1) {
                let n = nearestOn([line[i], line[i + 1]], p)
                if n.d < best { best = n.d; s = acc[i] + (n.q - line[i]).length }
            }
            return s
        }
        let ss = ns.map(sOf), s0 = ss.min()!, s1 = ss.max()!
        if s1 - s0 < 20 { return nil }
        func at(_ s: Double) -> XY {
            var i = 0
            while i < line.count - 2 && acc[i + 1] < s { i += 1 }
            let L = max(acc[i + 1] - acc[i], 1e-9)
            return line[i] + (line[i + 1] - line[i]) * ((s - acc[i]) / L)
        }
        let inner = line.indices.filter { acc[$0] > s0 && acc[$0] < s1 }.map { line[$0] }
        let pts = dedupe([at(s0)] + inner + [at(s1)])
        guard pts.count >= 2 else { return nil }
        return (pts, [(name: "", s0: 0, s1: s1 - s0)])
    }

    /// Lays a train along platform `ref`. `coaches`: the formation at this stop (nil: not known, the train fills
    /// `sectors`); `approx`: without sectors in the model, along the platform's own line (a guess, for drawing only);
    /// `around` / `maxLen`: without coaches, only that much of the stretch, nearest `around`.
    static func layout(
        _ model: Station3D.Model,
        ref: String,
        coaches: [TrainCoach]?,
        sectors: [String] = [],
        approx: Bool = false,
        around: XY? = nil,
        maxLen: Double? = nil
    ) -> TrainLayout? {
        let key = StationRouter.platformKey(ref)
        var edge = edgeOf(model, key)
        let isApprox = edge == nil && approx
        if edge == nil && isApprox { edge = lineOfStop(model, key) }
        guard let edge, edge.pts.count >= 2 else { return nil }
        let stop = model.stops.first { $0.mode == "train" && StationRouter.platformKey($0.ref) == key }
        let level = stop?.level ?? 0
        let E = edge.pts
        var acc = [0.0]
        for i in 1 ..< E.count { acc.append(acc[i - 1] + (E[i] - E[i - 1]).length) }
        let used = platformTracks(model, key, level, E), lines = used.map(\.line)
        func normal(_ i: Int) -> XY {
            let d = E[min(E.count - 1, i + 1)] - E[max(0, i - 1)], l = max(d.length, 1e-9)
            return XY(-d.y / l, d.x / l)
        }
        let offs: [XY?] = E.enumerated().map { i, p in
            var best: (q: XY, d: Double, end: Bool)?
            for l in lines { let n = nearestOn(l, p); if best == nil || n.d < best!.d { best = n } }
            guard let best, !best.end, best.d <= trackNearM * 2 else { return nil }
            let n = normal(i), k = (best.q.x - p.x) * n.x + (best.q.y - p.y) * n.y
            return n * k
        }
        let found = offs.compactMap { $0 }
        let guessed = found.isEmpty || isApprox
        let narrow = used.contains { $0.kind == "narrow_gauge" }
        let mean = found.isEmpty ? XY.zero : found.reduce(XY.zero, +) / Double(found.count)
        let off = offs.map { $0 ?? mean }
        var L = TrainLayout(ref: ref, level: level, sectors: [], cars: [], side: .zero, edge: E, acc: acc, off: off,
                            guessed: guessed, approx: isApprox, narrow: narrow)
        if mean.length > 0.3 { L.side = mean / -mean.length } else {
            let d = L.dir(acc[acc.count - 1] / 2)
            L.side = XY(-d.y, d.x)
        }
        let secByName = Dictionary(edge.secs.map { ($0.name.uppercased(), $0) }, uniquingKeysWith: { _, b in b })
        L.sectors = edge.secs.map { s in Sector(
            name: s.name,
            s0: s.s0,
            s1: s.s1,
            a: L.at(s.s0),
            b: L.at(s.s1),
            mid: L.at((s.s0 + s.s1) / 2)
        ) }
        let lo = edge.secs.map(\.s0).min() ?? 0, hi = edge.secs.map(\.s1).max() ?? 0
        func span(_ names: [String]) -> (Double, Double)? {
            if isApprox { return (lo, hi) }
            let ss = names.compactMap { secByName[$0.uppercased()] }
            guard !ss.isEmpty else { return nil }
            return (ss.map(\.s0).min()!, ss.map(\.s1).max()!)
        }
        var cars: [Car] = []
        let cs = coaches ?? []
        let target = cs.map { span($0.sectors) }
        if isApprox && !cs.isEmpty {
            let total = cs.reduce(0) { $0 + $1.length }
            var u = (lo + hi) / 2 - total / 2
            for (i, c) in cs.enumerated() {
                let p = u; u += c.length
                cars.append(Car(coach: c, idx: i, s0: p, s1: u, a: L.at(p), b: L.at(u)))
            }
        } else if !cs.isEmpty && target.contains(where: { $0 != nil }) {
            var U: [Double] = [], mids: [Double] = []
            var u = 0.0
            for c in cs { U.append(u); mids.append(u + c.length / 2); u += c.length }
            let total = u
            let pairs: [(Double, Double)] = cs.indices
                .compactMap { i in target[i].map { (mids[i], ($0.0 + $0.1) / 2) } }
            let mu = pairs.reduce(0) { $0 + $1.0 } / Double(pairs.count),
                mc = pairs.reduce(0) { $0 + $1.1 } / Double(pairs.count)
            let cov = pairs.reduce(0) { $0 + ($1.0 - mu) * ($1.1 - mc) }
            let sgn: Double = cov < 0 ? -1 : 1
            var s0 = pairs.reduce(0) { $0 + $1.1 - sgn * $1.0 } / Double(pairs.count)
            let a = min(s0, s0 + sgn * total), b = max(s0, s0 + sgn * total)
            if total <= hi - lo { if a < lo { s0 += lo - a } else if b > hi { s0 -= b - hi } }
            for (i, c) in cs.enumerated() {
                let p = s0 + sgn * U[i], q = s0 + sgn * (U[i] + c.length)
                cars.append(Car(coach: c, idx: i, s0: min(p, q), s1: max(p, q), a: L.at(min(p, q)), b: L.at(max(p, q))))
            }
        } else {
            var st = span(sectors)
            if let s = st, isApprox {
                let mid = (s.0 + s.1) / 2, half = min(
                    around != nil && maxLen != nil ? .infinity : 160,
                    max(10, (s.1 - s.0) / 2 - 6)
                )
                st = (mid - half, mid + half)
            }
            if let s = st, let around, let maxLen, s.1 - s.0 > maxLen {
                var best = Double.infinity, sa = (s.0 + s.1) / 2
                for i in 0 ..< (E.count - 1) {
                    let n = nearestOn([E[i], E[i + 1]], around)
                    if n.d < best { best = n.d; sa = acc[i] + (n.q - E[i]).length }
                }
                let c = max(s.0 + maxLen / 2, min(s.1 - maxLen / 2, sa))
                st = (c - maxLen / 2, c + maxLen / 2)
            }
            guard let s = st else { return L }
            let n = max(2, Int(((s.1 - s.0) / coachM).rounded())), len = (s.1 - s.0) / Double(n)
            for i in 0 ..< n {
                let p = s.0 + Double(i) * len, q = p + len
                cars.append(Car(coach: nil, idx: filler + i, s0: p, s1: q, a: L.at(p), b: L.at(q)))
            }
        }
        cars.sort { $0.s0 < $1.s0 }
        for i in cars.indices where cars[i].coach?.kind == .loco { cars[i].noseA = true; cars[i].noseB = true }
        if let f = cars.indices.first, cars[f].coach?.kind != .loco { cars[f].noseA = true }
        if let l = cars.indices.last, cars[l].coach?.kind != .loco { cars[l].noseB = true }
        L.cars = cars
        if isApprox { L.sectors = [] }
        return L
    }

    // MARK: - Trams and buses

    /// Metres of each part of the vehicle, back to front.
    private static let trams = [9.0, 9, 9, 9], buses = [11.0, 7]
    /// How far a bus stands from its pole.
    private static let kerbM = 1.7

    /// A tram or a bus at its stop: its front at the end of the stop's edge (or at the pole), pointing the way it goes.
    /// Nil when the way it goes or where the stop is is not known. `at`: where the stop is by the timetable.
    static func atStop(
        _ model: Station3D.Model,
        kind: Kind,
        uic: String,
        ref: String,
        at local: XY?,
        heading: Double?,
        level: Double? = nil
    ) -> TrainLayout? {
        let stops = model.stops.filter { $0.uic == uic && $0.mode != "train" }
        let stop = stops.first { !ref.isEmpty && StationRouter.platformKey($0.ref) == StationRouter.platformKey(ref) }
            ?? (local.flatMap { l in stops.min { ($0.xy - l).length < ($1.xy - l).length } } ?? stops.first)
        guard let pole = stop?.xy ?? local, let heading else { return nil }
        let level = stop?.level ?? level ?? 0, h = XY(sin(heading * .pi / 180), cos(heading * .pi / 180))
        var best: (q: XY, d: Double, line: [XY])?
        if kind == .tram {
            for t in model.tracks
                where (t.kind == "tram" || t.kind == "light_rail") && abs(t.level - level) < 0.6 && t.line.count >= 2
            {
                let n = nearestOn(t.line, pole)
                if n.d < (best?.d ?? 12) { best = (n.q, n.d, t.line) }
            }
        }
        let d = best.map { trackDir($0.line, $0.q) } ?? h
        let dir = best != nil && d.x * h.x + d.y * h.y < 0 ? d * -1 : d
        let parts = kind == .tram ? trams : buses, L = parts.reduce(0, +)
        let along = (stop?.nodes ?? []).compactMap { n -> Double? in
            guard model.graph.nodes.indices.contains(n) else { return nil }
            let p = model.graph.nodes[n].xy - pole
            return p.x * dir.x + p.y * dir.y
        }
        let far = along.count > 1 && along.max()! - along.min()! >= 10 ? along.max()! : 0
        let front = (best?.q ?? pole + XY(-h.y, h.x) * kerbM) + dir * far, back = front - dir * L
        var out = TrainLayout(
            kind: kind,
            ref: ref,
            level: level,
            sectors: [],
            cars: [],
            side: XY(dir.y, -dir.x),
            edge: [back, front],
            acc: [0, L],
            off: [.zero, .zero],
            guessed: best == nil && kind == .tram,
            approx: false,
            narrow: false
        )
        var s = 0.0
        for (i, m) in parts.enumerated() {
            out.cars.append(Car(coach: nil, idx: -1, s0: s, s1: s + m, a: back + dir * s, b: back + dir * (s + m),
                                noseA: kind == .tram && i == 0, noseB: kind == .tram && i == parts.count - 1))
            s += m
        }
        return out
    }
}
