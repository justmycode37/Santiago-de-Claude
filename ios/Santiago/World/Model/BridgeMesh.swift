import CoreLocation
import Foundation
import simd

/// The bridges of one square as triangles: a deck for each line of the survey, one body under those that lie side by side, and what it stands on.
///
/// Known are the deck's middle line with its height, its width, what runs on it and how the bridge is built. The rest is as plain as that: a slab of the usual thickness, round
/// piers or a wall down to the land at the usual distances, arches where the bridge is one of arches. Edges are round for the light as those of the houses are.
nonisolated struct BridgeMesh {
    /// 16 bytes; `BridgeShader` has the same.
    struct Vertex: BitwiseCopyable, Sendable {
        /// In `step` metres, round the square's middle.
        var x: Int16, y: Int16, z: Int16
        /// Centimetres to the right of the middle of what runs there (where a road gets wider: of its two sides), and from there to its edge.
        var beside: Int16
        var nx: Int8, ny: Int8, nz: Int8
        /// A `Way`, or `body`.
        var tone: UInt8
        var edge: UInt16
        /// Decimetres above the land.
        var high: Int16
    }
    static let body: UInt8 = 8

    let frame: LocalFrame
    /// Metres above the sea of the square's middle, and of a vertex's unit.
    private(set) var base = 0.0, step = 0.05
    private(set) var vertices: [Vertex] = [], indices: [UInt32] = []
    /// Metres round the square's middle, and above the sea: what it fills.
    private(set) var low = SIMD3<Double>(repeating: .infinity), high = SIMD3<Double>(repeating: -.infinity)
    var isEmpty: Bool { indices.isEmpty }

    /// Metres above the sea of the land at a place of Mercator's square.
    typealias Land = (_ x: Double, _ y: Double) -> Double?

    /// Metres from which on a bridge is drawn from further away than the others.
    static let long = 45.0

    private let index: BridgeIndex, land: Land, round: Int
    private var corners: [(p: SIMD3<Double>, n: SIMD3<Double>, tone: UInt8, beside: Double, edge: Double, high: Double)] = []

    /// - Parameters:
    ///   - isLong: the long ones, or the others
    ///   - round: how many straight pieces an arch is made of
    ///   - without: what something else stands for, the first eight digits of the ids
    init(_ index: BridgeIndex, _ key: TileKey, isLong: Bool, without: Set<UInt32> = [], round: Int = 10, land: @escaping Land) {
        let n = Double(1 << Int(key.level)), y = (Double(key.y) + 0.5) / n
        frame = LocalFrame(CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi, longitude: (Double(key.x) + 0.5) / n * 360 - 180))
        (self.index, self.land, self.round) = (index, land, round)
        guard let cell = index.cells[key] else { return }
        let file = index.file
        var gone: Set<Int> = []
        for i in cell.pieces where without.contains(file.pieces[Int(i)].id) { if let b = file.pieces[Int(i)].body { gone.insert(b) } }
        for i in cell.bodies where !gone.contains(Int(i)) {
            let b = file.bodies[Int(i)], line = Line(b.points.map { point(file.spines[$0]) }, b.points.map { SIMD2(Double(file.sides[$0].x), Double(file.sides[$0].y)) / 100 })
            guard (line.length >= Self.long) == isLong else { continue }
            let widest = line.sides.reduce(0.0) { max($0, $1.x + $1.y) }
            deck(line, b.goesOn, tone: Self.body, width: widest, thick: min(1.4, 0.45 + line.length * 0.03), under: true, sink: 0.25, stays: b.isFunicular)
            stand(line, b.structure, isPath: false, isRail: false, thick: min(1.4, 0.45 + line.length * 0.03) + 0.25, own: { file.pieces[$0].body == Int(i) })
        }
        let joints = BridgeJoints(index: index) { [frame] i in
            let p = file.pieces[i], half = Double(p.width) / 2 + Self.margin(p.way)
            func point(_ p: BridgeFile.Point) -> SIMD3<Double> { let m = frame.metres(BridgeFile.place(p)); return SIMD3(m.x, m.y, Double(p.z) / 100) }
            return BridgeJoints.Deck(line: Line(p.points.map { point(file.points[$0]) }, [SIMD2(half, half)]), half: half, sink: Self.sink(i, p.way))
        }
        for i in cell.pieces {
            let p = file.pieces[Int(i)]
            guard !without.contains(p.id) else { continue }
            let half = Double(p.width) / 2 + Self.margin(p.way), on = p.body.flatMap { gone.contains($0) ? nil : $0 }
            let line = Line(p.points.map { point(file.points[$0]) }, [SIMD2(half, half)])
            guard ((on.map { length(of: file.bodies[$0]) } ?? line.length) >= Self.long) == isLong else { continue }
            let thick = min(Self.thick(p.way), 0.25 + line.length * 0.04)
            // (on a body its edge goes down into that: they are not all of one height)
            // (where two of them meet they overlap: never at one height, or they would flicker; rails in a road stay on top)
            deck(line, p.goesOn, tone: p.way.rawValue, width: Double(p.width), thick: on == nil || p.way == .tram ? thick : 1.2, under: on == nil, sink: Self.sink(Int(i), p.way), stays: p.isFunicular || on.map { file.bodies[$0].isFunicular } ?? false,
                 ends: [joints.end(Int(i), 0), joints.end(Int(i), 1)])
            if on == nil { stand(line, p.structure, isPath: p.way == .path || p.way == .stairs, isRail: p.way == .rail || p.way == .narrow, thick: thick, own: { $0 == Int(i) }) }
        }
        pack()
    }

    private static func sink(_ i: Int, _ w: BridgeFile.Way) -> Double { w == .tram ? 0 : Double(i % 3) * 0.05 }
    /// Metres a deck is drawn wider on each side than it was measured.
    static func margin(_ w: BridgeFile.Way) -> Double {
        switch w { case .rail: 0.8; case .narrow: 0.6; case .motorway: 0.5; case .road: 0.45; case .lane: 0.35; case .path: 0.15; case .stairs: 0.1; case .tram: 0.3 }
    }
    private static func thick(_ w: BridgeFile.Way) -> Double {
        switch w { case .rail: 1.2; case .narrow: 1; case .motorway: 1.4; case .road: 1; case .lane: 0.7; case .path, .stairs: 0.4; case .tram: 0.3 }
    }

    /// Metres round the square's middle, and above the sea.
    private func point(_ p: BridgeFile.Point) -> SIMD3<Double> { let m = frame.metres(BridgeFile.place(p)); return SIMD3(m.x, m.y, Double(p.z) / 100) }
    private func length(of b: BridgeFile.Body) -> Double { Line(b.points.map { point(index.file.spines[$0]) }, [.zero]).length }
    private func ground(_ p: SIMD2<Double>) -> Double? { land(frame.x + p.x * frame.metre, frame.y - p.y * frame.metre) }

    // MARK: A line

    /// The middle line, and how far what lies on it reaches to the left and to the right.
    struct Line {
        var points: [SIMD3<Double>], sides: [SIMD2<Double>], along: [Double] = [0]
        var length: Double { along.last! }

        init(_ p: [SIMD3<Double>], _ s: [SIMD2<Double>]) {
            (points, sides) = ([p[0]], [s[0]])
            for i in p.indices.dropFirst() {
                let l = simd_distance(SIMD2(p[i].x, p[i].y), SIMD2(points.last!.x, points.last!.y))
                // (twice the same point has no direction)
                guard l > 0.05 else { continue }
                points.append(p[i])
                sides.append(s.count == 1 ? s[0] : s[i])
                along.append(along.last! + l)
            }
        }

        /// The place so many metres along it, its direction (of one metre) and its sides.
        func at(_ s: Double) -> (p: SIMD3<Double>, d: SIMD2<Double>, sides: SIMD2<Double>) {
            guard points.count > 1 else { return (points[0], SIMD2(1, 0), sides[0]) }
            var low = 0, up = points.count - 1
            while up - low > 1 { let m = (low + up) / 2; if along[m] <= s { low = m } else { up = m } }
            let t = min(1, max(0, (s - along[low]) / (along[up] - along[low]))), d = points[up] - points[low]
            return (points[low] + d * t, simd_normalize(SIMD2(d.x, d.y)), sides[low] + (sides[up] - sides[low]) * t)
        }

        /// The line without its first or last so many metres.
        /// - Returns: false when it is not that long
        mutating func cut(_ s: Double, atEnd: Bool) -> Bool {
            guard s > 0.01 else { return true }
            guard s < length - 0.5 else { return false }
            let to = atEnd ? length - s : s, new = at(to), keep = points.indices.filter { atEnd ? along[$0] < to - 0.05 : along[$0] > to + 0.05 }
            points = atEnd ? keep.map { points[$0] } + [new.p] : [new.p] + keep.map { points[$0] }
            sides = atEnd ? keep.map { sides[$0] } + [new.sides] : [new.sides] + keep.map { sides[$0] }
            measure()
            return true
        }
        /// Its first or last point is there now.
        mutating func move(_ p: SIMD3<Double>, atEnd: Bool) {
            points[atEnd ? points.count - 1 : 0] = p
            measure()
        }
        private mutating func measure() {
            along = [0]
            for i in points.indices.dropFirst() { along.append(along.last! + simd_distance(SIMD2(points[i].x, points[i].y), SIMD2(points[i - 1].x, points[i - 1].y))) }
        }
        /// As wide as this at its first or last point, and as before a little further on.
        mutating func widen(_ to: SIMD2<Double>, over: Double, atEnd: Bool) {
            guard simd_length(to - sides[atEnd ? sides.count - 1 : 0]) > 0.05 else { return }
            let from = min(over, length / 2), was = sides
            add([atEnd ? length - from : from])
            for i in sides.indices { let s = atEnd ? length - along[i] : along[i]; if s < from { sides[i] += (to - (atEnd ? was.last! : was[0])) * (1 - s / from) } }
        }

        /// The same line with points at these distances, too.
        mutating func add(_ at: [Double]) {
            for s in at where s > 0.05 && s < length - 0.05 {
                guard let i = along.firstIndex(where: { $0 >= s }), i > 0, along[i] - s > 0.05, s - along[i - 1] > 0.05 else { continue }
                let new = self.at(s)
                points.insert(new.p, at: i)
                sides.insert(new.sides, at: i)
                along.insert(s, at: i)
            }
        }
    }

    // MARK: The deck

    /// How much of the way from the land up to the deck there is so many metres from the end.
    static func eased(_ s: Double, _ length: Double) -> Double { let t = min(1, max(0, s / min(BridgeIndex.ease, max(1, length / 2)))); return t * t * (3 - 2 * t) }
    /// Metres the land and an end of a deck may differ for the deck to come down to it: beyond that it ends in a wall.
    static let most = 2.5
    /// Metres an end comes down or up, for so many it lies under the land. Up only a little: a bank may cover the end of a deck, but no road leaps up before it.
    static func comes(_ gap: Double) -> Double { abs(gap) < most ? min(gap, 0.6) : 0 }

    private mutating func deck(_ given: Line, _ goesOn: BridgeFile.Ends, tone: UInt8, width: Double, thick: Double, under: Bool, sink: Double, stays: Bool, ends: [BridgeJoints.End?] = [nil, nil]) {
        guard given.points.count > 1 else { return }
        var line = given, ends = ends
        // (up to where it opens into another one; and as wide as the next one where that goes on; some centimetres into it, or the land would shine through in single points)
        let into = 0.04
        for (e, end) in ends.enumerated() { switch end {
        case .mouth(let m): if !line.cut(m.from - into, atEnd: e == 1) { ends[e] = nil }
        case .on(let at, let out, let sides, _, let over):
            let end = e == 0 ? line.points.first! : line.points.last!
            guard line.cut(simd_dot(SIMD2(end.x - at.x, end.y - at.y), out), atEnd: e == 1) else { ends[e] = nil; continue }
            line.widen(sides, over: over, atEnd: e == 1)
            line.move(at + SIMD3(out.x * into, out.y * into, sink), atEnd: e == 1)
        case nil: break
        } }
        let whole = line.length, ease = min(BridgeIndex.ease, whole / 2), wide = width > 3
        var gaps = SIMD2<Double>.zero
        for e in 0..<2 where !stays && !(e == 0 ? goesOn.first : goesOn.last) {
            let end = e == 0 ? line.points.first! : line.points.last!
            guard let l = ground(SIMD2(end.x, end.y)) else { continue }
            let gap = Self.comes(l + 0.06 - end.z)
            if gap != 0 { gaps[e] = gap; let s = [0.25, 0.5, 0.75, 1].map { $0 * ease }; line.add(e == 0 ? s : s.map { whole - $0 }) }
        }
        let n = line.points.count
        for i in 0..<n {
            line.points[i].z += gaps.x * (1 - Self.eased(line.along[i], whole)) + gaps.y * (1 - Self.eased(whole - line.along[i], whole)) - sink
        }
        // Across: its underside, its side, its upper edge, and its top a little further in; the light goes round the edge.
        let rows = under && wide ? 8 : 6, first = corners.count, rim = (given.sides[0].x + given.sides[0].y - width) / 2
        for i in 0..<n {
            let p = line.points[i], a = line.points[max(0, i - 1)], b = line.points[min(n - 1, i + 1)]
            let da = simd_normalize(SIMD2(p.x - a.x, p.y - a.y)), db = simd_normalize(SIMD2(b.x - p.x, b.y - p.y))
            var d = i == 0 ? db : i == n - 1 ? da : simd_length(da + db) > 0.2 ? simd_normalize(da + db) : db, bent = i == 0 || i == n - 1 ? 1 : min(1.5, 1 / max(0.3, simd_dot(d, db)))
            // (cut as the one that goes on there is)
            if i == 0 || i == n - 1, case .on(_, let out, _, let far, _) = ends[i == 0 ? 0 : 1] { (d, bent) = (i == 0 ? -out : out, far) }
            // (as wide in a bend as before it)
            let out = SIMD2(d.y, -d.x) * bent, side = SIMD3(d.y, -d.x, 0), high = clear(p)
            let left = line.sides[i].x, right = line.sides[i].y, round = min(0.3, (left + right) / 6)
            func add(_ x: Double, _ down: Double, _ n: SIMD3<Double>) {
                // (what is painted along its edge stays there also where one side gets wider: it is as far from the middle of both sides)
                corners.append((SIMD3(p.x + out.x * x, p.y + out.y * x, p.z - down), n, tone, x + (left - right) / 2, max(0.1, (left + right) / 2 - rim), high - down))
            }
            if rows == 8 { add(-left + min(1, (left + right) / 6), thick, SIMD3(0, 0, -1)) }
            add(-left, rows == 8 ? thick * 0.6 : thick, simd_normalize(-side - SIMD3(0, 0, 0.35)))
            add(-left, 0, simd_normalize(-side + SIMD3(0, 0, 1)))
            add(-left + round, 0, SIMD3(0, 0, 1))
            add(right - round, 0, SIMD3(0, 0, 1))
            add(right, 0, simd_normalize(side + SIMD3(0, 0, 1)))
            add(right, rows == 8 ? thick * 0.6 : thick, simd_normalize(side - SIMD3(0, 0, 0.35)))
            if rows == 8 { add(right - min(1, (left + right) / 6), thick, SIMD3(0, 0, -1)) }
        }
        for i in 0..<n - 1 {
            for r in 0..<(under ? rows : rows - 1) { quad(first + i * rows + r, first + i * rows + (r + 1) % rows, first + (i + 1) * rows + r, first + (i + 1) * rows + (r + 1) % rows) }
        }
        for case .mouth(let m)? in ends { mouth(m, tone: tone, width: width, half: given.sides[0].x, thick: thick, under: under) }
        // Where nothing goes on it ends in a wall, down into the land also where that falls away beside it.
        for e in 0..<2 where !(e == 0 ? goesOn.first : goesOn.last) {
            let at = line.at(e == 0 ? 0 : whole), out = SIMD3(at.d.x, at.d.y, 0) * (e == 0 ? -1 : 1), side = SIMD3(at.d.y, -at.d.x, 0), k = corners.count
            let high = [-at.sides.x, 0, at.sides.y].map { clear(at.p + side * $0) }.max()!, deep = under ? max(thick * 0.6, high + 1.5) : 0.2
            for (x, down) in [(-at.sides.x, 0.0), (at.sides.y, 0.0), (-at.sides.x, deep), (at.sides.y, deep)] { corners.append((at.p + side * x - SIMD3(0, 0, down), out, Self.body, 0, 0, high - down)) }
            quad(k, k + 1, k + 2, k + 3)
        }
    }

    /// The last part of a deck, where it opens into another one: its edges are led round, and it goes in over that one's edge.
    private mutating func mouth(_ m: BridgeJoints.Mouth, tone: UInt8, width: Double, half: Double, thick: Double, under: Bool) {
        let n = m.left.count, first = corners.count, inner = 0.9, up = SIMD3(0.0, 0.0, 1.0)
        // (one side may stand still where the other still goes on straight)
        func way(_ l: [SIMD3<Double>], _ k: Int) -> SIMD2<Double> {
            func flat(_ i: Int) -> SIMD2<Double> { SIMD2(l[i].x, l[i].y) }
            let a = (0..<k).last { simd_distance(flat($0), flat(k)) > 0.02 } ?? k, b = (k..<n).first { simd_distance(flat($0), flat(k)) > 0.02 } ?? k, d = flat(b) - flat(a)
            return simd_length(d) > 0.001 ? simd_normalize(d) : SIMD2(1, 0)
        }
        for k in 0..<n {
            let l = m.left[k], r = m.right[k]
            // (it begins as the deck before it ends, or one would see between them)
            let across = simd_normalize(SIMD2(r.x - l.x, r.y - l.y)), straight = SIMD2(-across.y, across.x), dl = k == 0 ? straight : way(m.left, k), dr = k == 0 ? straight : way(m.right, k)
            let left = SIMD3(-dl.y, dl.x, 0), right = SIMD3(dr.y, -dr.x, 0), round = min(0.3, half / 3), hl = clear(l), hr = clear(r)
            func add(_ p: SIMD3<Double>, _ x: Double, _ down: Double, _ n: SIMD3<Double>, _ high: Double) { corners.append((p - SIMD3(0, 0, down), n, tone, x, width / 2, high - down)) }
            let deep = under ? thick * 0.6 : thick
            add(l - left, -half + 1, thick, -up, hl)
            add(l, -half, deep, simd_normalize(left - up * 0.35), hl)
            add(l, -half, 0, simd_normalize(left + up), hl)
            add(l - left * round, -half + round, 0, up, hl)
            add(l - left * inner, -half + inner, 0, up, hl)
            add(r - right * inner, half - inner, 0, up, hr)
            add(r - right * round, half - round, 0, up, hr)
            add(r, half, 0, simd_normalize(right + up), hr)
            add(r, half, deep, simd_normalize(right - up * 0.35), hr)
            add(r - right, half - 1, thick, -up, hr)
        }
        for k in 0..<n - 1 { for c in 0..<(under ? 10 : 9) where under || c > 0 { quad(first + k * 10 + c, first + k * 10 + (c + 1) % 10, first + (k + 1) * 10 + c, first + (k + 1) * 10 + (c + 1) % 10) } }
        // (over the other one's edge, and what is painted along that)
        let last = corners.count, steps = m.lip.count - 1
        for k in 0...steps {
            for q in [m.edge[k], m.lip[k]] { corners.append((q, up, tone, 0, width / 2, clear(q))) }
        }
        for k in 0..<steps { quad(last + k * 2, last + k * 2 + 1, last + k * 2 + 2, last + k * 2 + 3) }
    }

    /// Metres above the land.
    private func clear(_ p: SIMD3<Double>) -> Double { ground(SIMD2(p.x, p.y)).map { p.z - $0 } ?? 3 }
    private mutating func quad(_ a: Int, _ b: Int, _ c: Int, _ d: Int) { indices += [a, b, c, c, b, d].map(UInt32.init) }

    // MARK: What it stands on

    /// - Parameters:
    ///   - thick: metres from the middle line down to where it begins
    ///   - own: the pieces of this very bridge
    private mutating func stand(_ line: Line, _ structure: BridgeFile.Structure, isPath: Bool, isRail: Bool, thick: Double, own: (Int) -> Bool) {
        let l = line.length
        if structure == .dam { return walls(line, thick: thick) }
        guard l >= 9, line.points.count > 1 else { return }
        var most = 0.0
        for i in 1..<max(2, Int(l / 8)) { most = max(most, clear(line.at(Double(i) * 8).p) - thick) }
        let widest = line.sides.reduce(0.0) { max($0, $1.x + $1.y) }
        if structure == .arch, most > 3, !isPath || widest > 2 { return arches(line, most: most, isRail: isRail, wide: widest, thick: thick) }
        guard l >= 22, most > 3 else { return }
        var span = min(45, max(16, 14 + 0.7 * most))
        switch structure {
        // (a footbridge on ropes hangs from its ends)
        case .suspension: if isPath { return }; span = 140
        case .cable: span = 120
        case .truss: span = 50
        default: if isPath { span = max(18, span * 0.7) }
        }
        let n = Int((l / span).rounded())
        guard n > 1 else { return }
        for i in 1..<n { pier(line.at(l * Double(i) / Double(n)), thick: thick, isPath: isPath, own: own) }
    }

    /// A dam is closed: a wall down to the land on both sides, and at both ends.
    private mutating func walls(_ line: Line, thick: Double) {
        let n = max(1, Int((line.length / 4).rounded(.up)))
        func add(_ s: Double, _ x: Double, _ out: SIMD2<Double>) {
            let at = line.at(s), q = SIMD2(at.p.x, at.p.y) + SIMD2(at.d.y, -at.d.x) * x, top = at.p.z - thick + 0.2, floor = min(ground(q) ?? top - 3, top)
            corners.append((SIMD3(q.x, q.y, top), SIMD3(out.x, out.y, 0), Self.body, 0, 0, top - floor))
            corners.append((SIMD3(q.x, q.y, floor - 2.5), SIMD3(out.x, out.y, 0), Self.body, 0, 0, -2.5))
        }
        for isRight in [false, true] {
            let first = corners.count
            for k in 0...n { let s = line.length * Double(k) / Double(n), at = line.at(s); add(s, isRight ? at.sides.y - 0.3 : 0.3 - at.sides.x, SIMD2(at.d.y, -at.d.x) * (isRight ? 1 : -1)) }
            for k in 0..<n { quad(first + k * 2, first + k * 2 + 1, first + k * 2 + 2, first + k * 2 + 3) }
        }
        for s in [0, line.length] {
            let first = corners.count, at = line.at(s), out = at.d * (s == 0 ? -1 : 1)
            add(s, 0.3 - at.sides.x, out); add(s, at.sides.y - 0.3, out)
            quad(first, first + 1, first + 2, first + 3)
        }
    }

    private mutating func pier(_ at: (p: SIMD3<Double>, d: SIMD2<Double>, sides: SIMD2<Double>), thick: Double, isPath: Bool, own: (Int) -> Bool) {
        let wide = at.sides.x + at.sides.y, side = SIMD2(at.d.y, -at.d.x), middle = SIMD2(at.p.x, at.p.y) + side * (at.sides.y - at.sides.x) / 2, count = max(1, Int((wide / 11).rounded(.up)))
        for k in 0..<count {
            let q = middle + side * (Double(k) + 0.5 - Double(count) / 2) * wide / Double(count)
            guard let floor = ground(q), at.p.z - thick - floor > 2.5 else { continue }
            // (never through another deck)
            var isFree = true
            index.each(at: frame.place(q), room: 1.5) { s in if !own(s.piece), s.height < at.p.z - 1, s.height > floor + 1 { isFree = false } }
            guard isFree else { continue }
            let high = at.p.z - thick - floor, long = min(1.4, 0.35 + high * 0.03) * (isPath ? 0.55 : 1), across = max(long, isPath ? 0 : min(wide / Double(count) * 0.3, 2.6)), first = corners.count
            for i in 0..<8 {
                let a = Double(i) * .pi / 4, c = cos(a), s = sin(a), n = simd_normalize(SIMD2(c / across, s / long)), out = side * n.x + at.d * n.y
                let p = q + side * (c * across) + at.d * (s * long)
                // (a little into the deck, and well into the land)
                corners.append((SIMD3(p.x, p.y, at.p.z - thick + 0.2), SIMD3(out.x, out.y, 0), Self.body, 0, 0, high))
                corners.append((SIMD3(p.x, p.y, floor - 2.5), SIMD3(out.x, out.y, 0), Self.body, 0, 0, -2.5))
            }
            for i in 0..<8 { quad(first + i * 2, first + i * 2 + 1, first + (i + 1) % 8 * 2, first + (i + 1) % 8 * 2 + 1) }
        }
    }

    private mutating func arches(_ line: Line, most: Double, isRail: Bool, wide: Double, thick: Double) {
        let l = line.length
        // The usual viaduct of stone: 20 m from pier to pier; one that is short is a single arch, and a wide road's have more room.
        let span = isRail ? 20.0 : wide > 9 && most > 20 && l > 90 ? 42 : min(24, max(10, 8 + most * 0.6)), n = l < 34 ? 1 : max(2, Int((l / span).rounded())), one = l / Double(n), post = n == 1 ? 0.6 : max(1.2, one * 0.14)
        for i in 0..<n {
            let from = Double(i) * one, to = from + one, a = from + post / 2, b = to - post / 2
            let crown = 0.7 + one * 0.012, tall = min((b - a) / 2, max(1, most * 0.9))
            // Along the opening: up at one post, round and down at the other.
            var s: [Double] = [a], up: [Double] = [-.infinity]
            for k in 0...round { let t = Double(k) / Double(round) * .pi; s.append((a + b) / 2 - (b - a) / 2 * cos(t)); up.append(sin(t)) }
            s.append(b)
            up.append(-.infinity)
            var ring: [(left: SIMD3<Double>, right: SIMD3<Double>, top: Double, floor: Double, d: SIMD2<Double>)] = []
            for k in s.indices {
                let at = line.at(s[k]), side = SIMD2(at.d.y, -at.d.x), q = SIMD2(at.p.x, at.p.y), floor = ground(q) ?? at.p.z - 3, top = at.p.z - thick
                let z = up[k] == -.infinity ? floor - 2.5 : max(floor - 2.5, top - crown - tall * (1 - up[k])), l = q - side * (at.sides.x - 0.3), r = q + side * (at.sides.y - 0.3)
                ring.append((SIMD3(l.x, l.y, z), SIMD3(r.x, r.y, z), top + 0.2, floor, at.d))
            }
            // The two walls above the opening.
            for isRight in [false, true] {
                let first = corners.count
                for r in ring {
                    let p = isRight ? r.right : r.left, out = SIMD3(r.d.y, -r.d.x, 0) * (isRight ? 1 : -1)
                    corners.append((SIMD3(p.x, p.y, r.top), out, Self.body, 0, 0, r.top - r.floor))
                    corners.append((p, out, Self.body, 0, 0, p.z - r.floor))
                }
                for k in 1..<ring.count - 2 { quad(first + k * 2, first + k * 2 + 1, first + k * 2 + 2, first + k * 2 + 3) }
                // and of the posts, half of one at each end
                for (x, y) in [(from, a), (b, to)] {
                    let k = corners.count
                    for v in [x, y] {
                        let at = line.at(v), side = SIMD2(at.d.y, -at.d.x), q = SIMD2(at.p.x, at.p.y), floor = ground(q) ?? at.p.z - 3, top = at.p.z - thick + 0.2
                        let p = isRight ? q + side * (at.sides.y - 0.3) : q - side * (at.sides.x - 0.3), out = SIMD3(side.x, side.y, 0) * (isRight ? 1 : -1)
                        corners.append((SIMD3(p.x, p.y, top), out, Self.body, 0, 0, top - floor))
                        corners.append((SIMD3(p.x, p.y, floor - 2.5), out, Self.body, 0, 0, -2.5))
                    }
                    quad(k, k + 1, k + 2, k + 3)
                }
            }
            // The opening's own inside, round for the light.
            let first = corners.count
            for k in ring.indices {
                let r = ring[k], a = ring[max(0, k - 1)], b = ring[min(ring.count - 1, k + 1)], along = simd_distance(SIMD2(a.left.x, a.left.y), SIMD2(b.left.x, b.left.y)), rise = b.left.z - a.left.z
                let n = k < 2 ? SIMD3(r.d.x, r.d.y, 0) : k > ring.count - 3 ? SIMD3(-r.d.x, -r.d.y, 0) : simd_normalize(SIMD3(r.d.x * rise, r.d.y * rise, -max(0.01, along)))
                corners.append((r.left, n, Self.body, 0, 0, r.left.z - r.floor))
                corners.append((r.right, n, Self.body, 0, 0, r.left.z - r.floor))
            }
            for k in 0..<ring.count - 1 { quad(first + k * 2, first + k * 2 + 1, first + k * 2 + 2, first + k * 2 + 3) }
        }
    }

    // MARK: For the graphics chip

    private mutating func pack() {
        guard !indices.isEmpty else { return }
        for c in corners { low = simd_min(low, c.p); high = simd_max(high, c.p) }
        base = ((low.z + high.z) / 2).rounded()
        let far = max(simd_reduce_max(simd_max(simd_abs(SIMD2(low.x, low.y)), simd_abs(SIMD2(high.x, high.y)))), (high.z - low.z) / 2 + 1)
        step = max(0.02, far / 32_000)
        func small(_ v: Double, _ by: Double) -> Int16 { Int16(max(-32_767, min(32_767, (v / by).rounded()))) }
        vertices = corners.map { c in
            Vertex(x: small(c.p.x, step), y: small(c.p.y, step), z: small(c.p.z - base, step), beside: small(c.beside, 0.01), nx: Int8(c.n.x * 127), ny: Int8(c.n.y * 127), nz: Int8(c.n.z * 127),
                   tone: c.tone, edge: UInt16(min(65_535, c.edge * 100)), high: small(c.high, 0.1))
        }
        corners = []
    }
}

/// The land under a square's bridges: the tiles that are there, the finest first.
nonisolated struct BridgeLand: Sendable {
    private var tiles: [TileKey: LandSheet] = [:], first = 0, last = 0
    init(_ sheets: [LandSheet]) {
        for s in sheets { tiles[s.key] = s }
        (first, last) = (sheets.map { Int($0.key.level) }.min() ?? 0, sheets.map { Int($0.key.level) }.max() ?? -1)
    }
    var isEmpty: Bool { tiles.isEmpty }
    /// Metres above the sea, and how far off that may be.
    func spot(_ p: CLLocationCoordinate2D) -> (sea: Double, off: Double)? {
        guard last >= first else { return nil }
        var k = LandGrid.key(last, p)
        while k.level >= first {
            if let s = tiles[k] { return s.spot(mercator: LocalFrame.x(p.longitude), LocalFrame.y(p.latitude)).map { (Double($0.height), LandGrid.nominal(Int(k.level)) * LandTree.share) } }
            k = LandGrid.parent(k)
        }
        return nil
    }
    /// Metres above the sea, at a place of Mercator's square.
    func height(_ x: Double, _ y: Double) -> Double? {
        guard last >= first else { return nil }
        var k = LandGrid.key(last, CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi, longitude: x * 360 - 180))
        while k.level >= first {
            if let s = tiles[k] { return s.spot(mercator: x, y).map { Double($0.height) } }
            k = LandGrid.parent(k)
        }
        return nil
    }
}
