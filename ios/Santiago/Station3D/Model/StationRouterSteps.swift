import Foundation

/// The words of the station router: the names of places and the steps ("Take the escalator down to the underpass").
nonisolated extension StationRouter {
    static func levelShort(_ l: Double) -> String {
        let i = Int(jsRound(l))
        return i < 0 ? "−\(-i)" : String(i)
    }

    private static let generic = #"^(the )?(underpass|subway|overpass|platforms?|platform level|terrace level|concourse level|mezzanine level|gallery level|shopping level|upper deck|lower deck|concourse|hall|station hall|main hall|ticket hall|passage|passageway|tunnel|footbridge|bridge|mezzanine|gallery|basement|lower level|upper level|lower floor|upper floor|ground floor|first floor|shops|mall|shopping centre|car park|parking|bus station|tram stop|forecourt|square|station square|terrace|deck|roof|east wing|west wing|main underpass|east underpass|west underpass|north underpass|south underpass)$"#
    private static let genericTail = #"^[A-ZÄÖÜ][\w-]*\s+(deck|terrace|hall|underpass|overpass|passage|concourse|gallery|footbridge|mezzanine)$"#

    private static func matches(_ s: String, _ pattern: String, caseInsensitive: Bool = false) -> Bool {
        s.range(of: pattern, options: caseInsensitive ? [.regularExpression, .caseInsensitive] : .regularExpression) != nil
    }

    private static func articledOne(_ name: String, first: Bool) -> String {
        let n = name.trimmingCharacters(in: .whitespaces), low = n.lowercased()
        if let r = low.range(of: #"^level\s*(-?\d+)$"#, options: .regularExpression) {
            let num = low[r].replacingOccurrences(of: #"[^-\d]"#, with: "", options: .regularExpression)
            return "level \(levelShort(Double(num) ?? 0))"
        }
        if matches(low, #"^(street|ground|track|platform) level$"#) { return low }
        if matches(low, generic) {
            let bare = low.hasPrefix("the ") ? String(low.dropFirst(4)) : low
            return (first ? "the " : "") + bare
        }
        if first && !n.contains(",") && matches(n, genericTail) { return "the " + n }
        return n
    }

    /// A name as it reads after "to" / "through": "Underpass" → "the underpass", "Level -3" → "level −3".
    static func articled(_ name: String) -> String {
        let parts = name.trimmingCharacters(in: .whitespaces).components(separatedBy: " and ").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 1 { return articledOne(parts[0], first: true) }
        let firstGeneric = matches(parts[0].lowercased(), generic)
        return parts.enumerated().map { i, p in
            if i == 0 { return articledOne(p, first: true) }
            return matches(p.lowercased(), generic) ? articledOne(p, first: !firstGeneric) : articledOne(p, first: false)
        }.joined(separator: " and ")
    }

    /// The name of the nearest whole level as it reads in a sentence: "the underpass", "level −3".
    static func levelName(_ model: Station3D.Model, _ level: Double) -> String {
        if let l = model.levelInfo(level), !l.name.isEmpty { return articled(l.name) }
        return "level \(levelShort(level))"
    }

    static func nounFor(_ mode: String?) -> String {
        switch mode {
        case "train", "cable", "cableway", "rack", "funicular": return "Platform"
        case "boat", "ship": return "Pier"
        default: return "Bay"
        }
    }

    static func cap(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    static func normName(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: #"[^0-9a-zà-ÿ]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    static func fmtDist(_ m: Double) -> String {
        jsRound(m / 10) >= 100 ? String(format: "%.1f km", jsRound(m / 100) / 10) : "\(max(10, Int(jsRound(m / 10)) * 10)) m"
    }

    private static func isStationName(_ P: Prepared, _ name: String) -> Bool {
        let n = normName(name)
        if P.stationNames.contains(n) { return true }
        let base = normName(P.model.name)
        guard !base.isEmpty else { return false }
        let suffixes = ["bahnhof", "hauptbahnhof", "hbf", "bhf", "station", "gare", "stazione"]
        return suffixes.contains { n == "\(base) \($0)" }
    }

    /// What a stretch of a route is called. `key`: the same place has the same key.
    struct Place {
        var key: String
        var kind: String
        var text: String
        var prep: String
    }

    private static func placeObj(_ kind: String, _ text: String, _ prep: String) -> Place {
        Place(key: text.isEmpty ? "" : "T" + text.lowercased(), kind: kind, text: text, prep: prep)
    }
    private static func usefulName(_ P: Prepared, _ n: String) -> Bool {
        !n.trimmingCharacters(in: .whitespaces).isEmpty && !isStationName(P, n)
    }
    private static func isSquare(_ s: String) -> Bool { matches(s, #"(platz|place|square|plaza|piazza|hof)$"#, caseInsensitive: true) }

    private static func platformPlace(_ A: Station3D.Area, _ keys: [String]) -> Place? {
        let refs = platformRefs(A)
        guard !refs.isEmpty, refs.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return nil }
        let k = keys.first { !$0.isEmpty && refs.contains($0) }
        var p = placeObj("platform", "platform \(k ?? refs.joined(separator: "/"))", "along")
        p.key = "P" + refs.joined(separator: "/")
        return p
    }
    private static func areaPlace(_ P: Prepared, _ A: Station3D.Area) -> Place? {
        guard usefulName(P, A.name) else { return nil }
        let prep = A.kind == .plaza || isSquare(A.name) ? "across" : A.kind == .platform ? "along" : "through"
        return placeObj(A.kind == .plaza ? "plaza" : A.kind == .platform ? "platform" : "floor", articled(A.name), prep)
    }
    private static func edgePlace(_ P: Prepared, _ e: Int) -> Place? {
        guard e >= 0 else { return nil }
        let name = P.model.graph.edges[e].name
        guard usefulName(P, name) else { return nil }
        return placeObj("edge", articled(name), isSquare(name) ? "across" : "along")
    }
    private static func levelPlace(_ model: Station3D.Model, _ lv: Double) -> Place? {
        let lr = jsRound(lv)
        if lr == 0 || abs(lv - lr) > 0.15 { return nil }
        guard let l = model.levelInfo(lr), !l.name.isEmpty else { return nil }
        let n = l.name.trimmingCharacters(in: .whitespaces)
        if matches(n, #"^level\s*-?\d+$"#, caseInsensitive: true) || matches(n, #"^(street|ground|track|platform) level$"#, caseInsensitive: true) { return nil }
        return placeObj("level", articled(l.name), matches(l.name, #"(deck|terrace|square|platz|plaza)$"#, caseInsensitive: true) ? "across" : "through")
    }

    /// Where a walk piece is: a platform; indoors the named area, then the edge's name; outdoors the street first.
    private static func placeOf(_ P: Prepared, _ p: XYL, _ q: XYL, _ edge: Int, _ keys: [String]) -> Place {
        let lv = (p.level + q.level) / 2, x = (p.x + q.x) / 2, y = (p.y + q.y) / 2
        let list = areasAt(P, x, y, lv)
        for A in list where A.kind == .platform { if let pp = platformPlace(A, keys) { return pp } }
        var named: Place?
        for A in list { named = areaPlace(P, A); if named != nil { break } }
        let ep = edgePlace(P, edge)
        let outdoor = edge >= 0 && P.model.graph.edges[edge].outdoor
        return (outdoor ? ep ?? named : named ?? ep) ?? levelPlace(P.model, lv) ?? placeObj("", "", "")
    }

    private struct WalkStart { var firstPlatform: Place?; var edgeName: Place?; var firstArea: Place? }

    private static func arrivalPlace(_ P: Prepared, _ pt: XYL, _ next: WalkStart?, _ keys: [String]) -> Place {
        let list = areasAt(P, pt.x, pt.y, pt.level)
        for A in list where A.kind == .platform { if let pp = platformPlace(A, keys) { return pp } }
        if let pk = P.platNodes[nodeKey(pt)] {
            let sorted = pk.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
            let k = keys.first { !$0.isEmpty && sorted.contains($0) }
            var p = placeObj("platform", "platform \(k ?? sorted.joined(separator: "/"))", "along")
            p.key = "P" + sorted.joined(separator: "/")
            return p
        }
        if let fp = next?.firstPlatform { return fp }
        for A in list { if let ap = areaPlace(P, A) { return ap } }
        if list.isEmpty, let fa = next?.firstArea { return fa }
        if let en = next?.edgeName { return en }
        if let l = P.model.levelInfo(pt.level), !l.name.isEmpty { return placeObj("level", articled(l.name), "through") }
        return placeObj("level", "level \(levelShort(pt.level))", "through")
    }

    private static func turnOf(_ deg: Double) -> Turn {
        let a = abs(deg)
        if a < 30 { return .straight }
        if a > 150 { return .around }
        if a < 60 { return deg > 0 ? .bearLeft : .bearRight }
        return deg > 0 ? .left : .right
    }
    static func turnWords(_ t: Turn) -> String {
        switch t {
        case .left: return "Turn left"
        case .right: return "Turn right"
        case .bearLeft: return "Bear left"
        case .bearRight: return "Bear right"
        case .around: return "Turn around"
        case .straight: return "Keep straight on"
        }
    }
    static func sectorText(_ names: [String]) -> String {
        names.count == 1 ? "sector \(names[0])" : "sectors \(names[0])–\(names[names.count - 1])"
    }
    static func sectorShort(_ names: [String]) -> String {
        names.count == 1 ? names[0] : "\(names[0])–\(names[names.count - 1])"
    }

    private struct Run { var kind: String; var dir: String?; var a: Int; var b: Int; var len: Double }

    struct StepContext {
        var toStop: Station3D.Stop?
        var fromStop: Station3D.Stop?
        var label: String
        var toSectors: [String]?
    }

    static func buildSteps(_ P: Prepared, _ pts: [XYL], _ segs: [Seg], _ ctx: StepContext) -> [Step] {
        let minFrag = 10.0, minPlace = 15.0, minTurn = 20.0
        func segDir(_ s: Seg) -> String? {
            if s.kind == "walk" { return nil }
            let dl = s.l1 - s.l0
            if abs(dl) > 1e-6 { return dl > 0 ? "up" : "down" }
            if abs(s.dz) > 0.2 { return s.dz > 0 ? "up" : "down" }
            return nil
        }
        // 1. runs of one kind and direction
        var runs: [Run] = []
        for (i, s) in segs.enumerated() {
            let d = segDir(s)
            if var r = runs.last, r.kind == s.kind, r.dir == d {
                r.b = i + 1; r.len += s.len; runs[runs.count - 1] = r
            } else { runs.append(Run(kind: s.kind, dir: d, a: i, b: i + 1, len: s.len)) }
        }
        // 2. tiny walk fragments join a level change next to them (a landing between two flights joins both)
        var changed = true
        while changed {
            changed = false
            for i in runs.indices {
                let r = runs[i]
                if r.kind != "walk" || r.len >= minFrag || runs.count == 1 { continue }
                let p: Run? = i > 0 ? runs[i - 1] : nil, n: Run? = i + 1 < runs.count ? runs[i + 1] : nil
                if let p, let n, p.kind == n.kind, p.dir == n.dir {
                    runs.replaceSubrange((i - 1)...(i + 1), with: [Run(kind: p.kind, dir: p.dir, a: p.a, b: n.b, len: p.len + r.len + n.len)])
                } else if var p {
                    p.b = r.b; p.len += r.len; runs[i - 1] = p; runs.remove(at: i)
                } else if var n {
                    n.a = r.a; n.len += r.len; runs[i + 1] = n; runs.remove(at: i)
                } else { continue }
                changed = true
                break
            }
        }
        // 3. split long walks where the place changes or the path bends clearly
        let targetKey = ctx.toStop.map { platformKey($0.ref) } ?? ""
        let fromKey = ctx.fromStop.map { platformKey($0.ref) } ?? ""
        let half = segs.reduce(0) { $0 + $1.len } / 2
        var acc0 = 0.0
        let place: [Place?] = segs.enumerated().map { i, s in
            let keys = acc0 < half ? [fromKey, targetKey] : [targetKey, fromKey]
            acc0 += s.len
            return s.kind == "walk" ? placeOf(P, pts[i], pts[i + 1], s.edge, keys) : nil
        }
        func heading(_ i: Int, back: Bool, _ limit: (Int, Int), win: Double = 10) -> Double {
            var d = 0.0, j = i
            let x = pts[i].x, y = pts[i].y
            var px = x, py = y
            while true {
                let k = back ? j - 1 : j
                if k < limit.0 || k >= limit.1 { break }
                let s = segs[k]
                if s.kind == "elevator" { break }
                j = back ? j - 1 : j + 1
                px = pts[j].x; py = pts[j].y
                d += s.hlen
                if d >= win { break }
            }
            if d < min(2, win) { return .nan }
            return back ? atan2(y - py, x - px) : atan2(py - y, px - x)
        }
        var out: [Run] = []
        for r in runs {
            if r.kind != "walk" { out.append(r); continue }
            var parts: [(key: String, a: Int, b: Int, len: Double)] = []
            for i in r.a..<r.b {
                let k = place[i]?.key ?? ""
                if let last = parts.last, last.key == k { parts[parts.count - 1].b = i + 1; parts[parts.count - 1].len += segs[i].len }
                else { parts.append((k, i, i + 1, segs[i].len)) }
            }
            while parts.count > 1 {
                var mi = -1
                for (i, p) in parts.enumerated() where p.len < minPlace && (mi < 0 || p.len < parts[mi].len) { mi = i }
                if mi < 0 { break }
                let p = parts[mi]
                let into: Int
                if mi == 0 { into = 1 } else if mi == parts.count - 1 { into = mi - 1 } else { into = parts[mi - 1].len >= parts[mi + 1].len ? mi - 1 : mi + 1 }
                parts[into].a = min(parts[into].a, p.a); parts[into].b = max(parts[into].b, p.b); parts[into].len += p.len
                parts.remove(at: mi)
                var i = 1
                while i < parts.count {
                    if parts[i].key == parts[i - 1].key { parts[i - 1].b = parts[i].b; parts[i - 1].len += parts[i].len; parts.remove(at: i) } else { i += 1 }
                }
            }
            for p in parts {
                var start = p.a, along = 0.0
                let total = (p.a..<p.b).reduce(0.0) { $0 + segs[$1].len }
                var acc = 0.0
                var cut: [Int] = []
                var i = p.a + 1
                while i < p.b {
                    acc += segs[i - 1].len
                    if acc - along < minTurn || total - acc < minTurn { i += 1; continue }
                    let h1 = heading(i, back: true, (p.a, p.b)), h2 = heading(i, back: false, (p.a, p.b))
                    if h1.isNaN || h2.isNaN { i += 1; continue }
                    let a = abs(angleDiff(h1, h2)) * 180 / .pi
                    if a < 45 { i += 1; continue }
                    var bi = i, ba = a, acc2 = acc
                    var j = i + 1
                    while j < p.b && acc2 + segs[j - 1].len - acc <= 10 {
                        acc2 += segs[j - 1].len
                        if total - acc2 < minTurn { break }
                        let g1 = heading(j, back: true, (p.a, p.b)), g2 = heading(j, back: false, (p.a, p.b))
                        let aj = abs(angleDiff(g1, g2)) * 180 / .pi
                        if aj > ba { ba = aj; bi = j }
                        j += 1
                    }
                    var accAtBi = acc
                    for jj in i..<bi { accAtBi += segs[jj].len }
                    cut.append(bi)
                    along = accAtBi; acc = accAtBi; i = bi + 1
                }
                cut.append(p.b)
                for c in cut {
                    let len = (start..<c).reduce(0.0) { $0 + segs[$1].len }
                    out.append(Run(kind: "walk", dir: nil, a: start, b: c, len: len))
                    start = c
                }
            }
        }
        // (each length from the running total, as the web counts it: sums of the pieces round differently)
        var sums = [0.0]
        for s in segs { sums.append(sums[sums.count - 1] + s.len) }
        runs = out.map { r in Run(kind: r.kind, dir: r.dir, a: r.a, b: r.b, len: sums[r.b] - sums[r.a]) }

        // 4. text
        var steps: [Step] = []
        func sumT(_ r: Run) -> Double { (r.a..<r.b).reduce(0.0) { $0 + segs[$1].time } }
        func bestPlace(_ r: Run) -> Place? {
            // the longest; of equals the one that comes first
            var m: [(place: Place, len: Double)] = []
            for i in r.a..<r.b {
                guard let p = place[i] else { continue }
                if let k = m.firstIndex(where: { $0.place.key == p.key }) { m[k].len += segs[i].len } else { m.append((p, segs[i].len)) }
            }
            var best: (place: Place, len: Double)?
            for x in m where best == nil || x.len > best!.len { best = x }
            return best?.place
        }
        func walkStart(_ r: Run?) -> WalkStart? {
            guard let r, r.kind == "walk" else { return nil }
            var d = 0.0
            var ws = WalkStart()
            var i = r.a
            while i < segs.count && segs[i].kind == "walk" && d < 60 {
                if d < 10, ws.firstPlatform == nil, let p = place[i], p.kind == "platform", !p.text.isEmpty { ws.firstPlatform = p }
                if i == r.a, let p = place[i], p.kind == "floor" || p.kind == "plaza", !p.text.isEmpty { ws.firstArea = p }
                if ws.edgeName == nil { ws.edgeName = edgePlace(P, segs[i].edge) }
                d += segs[i].len
                i += 1
            }
            return ws
        }
        let lastWalk: Int = {
            for i in stride(from: runs.count - 1, through: 0, by: -1) where runs[i].kind == "walk" { return i == runs.count - 1 ? i : -1 }
            return -1
        }()
        let endPt = pts[pts.count - 1]
        let arriveSector = ctx.toSectors.flatMap { $0.isEmpty ? nil : $0 }
        var lastPlaceText: String?
        for (ri, r) in runs.enumerated() {
            let from = r.a, to = r.b
            let level = pts[from].level, toLevel = pts[to].level
            var st = Step(kind: StepKind(rawValue: r.kind) ?? .walk, from: from, to: to, level: level, toLevel: toLevel, dir: r.dir,
                          len: Int(jsRound(r.len)), seconds: Int(jsRound(sumT(r))), text: "")
            if segs[r.a..<r.b].contains(where: \.warn) { st.warn = true }
            var turn: Turn?
            if ri > 0 && r.kind != "elevator" && runs[ri - 1].kind != "elevator" {
                let pr = runs[ri - 1]
                let h1 = heading(from, back: true, (pr.a, pr.b))
                let h2 = heading(from, back: false, r.kind == "walk" ? (r.a, r.b) : (r.a, r.a + 1), win: r.kind == "walk" ? 10 : 0.3)
                if !h1.isNaN && !h2.isNaN { turn = turnOf(angleDiff(h1, h2) * 180 / .pi) }
            }
            st.turn = turn
            if r.kind == "walk" {
                let pl = bestPlace(r)
                var tail = ""
                if let pl, !pl.text.isEmpty {
                    st.place = pl.text
                    let prevWalk = ri > 0 && runs[ri - 1].kind == "walk"
                    if !(prevWalk && lastPlaceText == pl.text) { tail = " \(pl.prep.isEmpty ? "" : pl.prep + " ")\(pl.text)" }
                }
                if ri == lastWalk, let arriveSector, let pl, pl.kind == "platform" {
                    let s0 = pts[from]
                    if hypot(endPt.x - s0.x, endPt.y - s0.y) > 12 { tail += " to \(sectorText(arriveSector))" }
                }
                let d = fmtDist(r.len)
                if turn == .straight && ri > 0 && runs[ri - 1].kind == "walk" { st.text = "Keep straight on for \(d)\(tail)" }
                else if let turn, turn != .straight { st.text = "\(turnWords(turn)) and walk \(d)\(tail)" }
                else { st.text = "Walk \(d)\(tail)" }
                lastPlaceText = pl.flatMap { $0.text.isEmpty ? nil : $0.text }
            } else {
                let noun = ["stairs": "the stairs", "escalator": "the escalator", "ramp": "the ramp", "elevator": "the lift"][r.kind] ?? "the way"
                var dest = ""
                if jsRound(level) != jsRound(toLevel) {
                    let ap = arrivalPlace(P, pts[to], walkStart(ri + 1 < runs.count ? runs[ri + 1] : nil), [targetKey])
                    dest = " to \(ap.text)"
                    st.place = ap.text
                }
                let verb = r.kind == "stairs" && jsRound(level) == jsRound(toLevel) && r.len < 6 ? "take the steps" : "take \(noun)"
                let dir = r.dir.map { " \($0)" } ?? ""
                let pre = turn == .left || turn == .right || turn == .around ? "\(turnWords(turn!)) and " : ""
                st.text = cap("\(pre)\(verb)\(dir)\(dest)")
                lastPlaceText = nil
            }
            steps.append(st)
        }
        // 5. arrive
        let last = pts.count - 1
        var label = ctx.label
        if let arriveSector { label += ", \(sectorText(arriveSector))" }
        var arrive = Step(kind: .arrive, from: last, to: last, level: pts[last].level, toLevel: pts[last].level, dir: nil, len: 0, seconds: 0, text: label)
        if let arriveSector { arrive.sector = sectorShort(arriveSector) }
        steps.append(arrive)
        return steps
    }
}
