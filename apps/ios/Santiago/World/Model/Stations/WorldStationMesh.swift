import Foundation
import simd

/// What a face of a station is made of: a tone of the drawn map, light and dark (`StationShader`'s table has the same order).
nonisolated enum StationTone: UInt8, Sendable, CaseIterable {
    case platform, side, bed, bridge, rail, post, roof, wall, step, well, sign, ink, face, machine, wood, glass, wire,
         belt
    /// Drawn by the shader along a ribbon: the track's bed with sleepers and rails, and the safety line.
    case track, kerb, street
    /// A roof without walls, or of glass: a sheet one sees through a little.
    case pane
}

/// A corner as the graphics chip gets it: 16 bytes.
nonisolated struct StationVertex: BitwiseCopyable, Equatable, Sendable {
    /// Steps of `WorldStationMesh.step`, round the station's middle and over its level.
    var x: Int16, y: Int16, z: Int16
    var tone: UInt8
    /// 255: open to the sky, less: shade that is always there.
    var shade: UInt8
    /// Where the face looks, 127 = 1.
    var nx: Int8, ny: Int8, nz: Int8
    /// 127: all there, less: thinner, at the ends of tracks.
    var share: Int8
    /// Ribbons: 1/32 m along, 1/512 of half the gauge across. Solids: `v` is the height over the ground, 1/32 m. Text: the place in the letters' picture. Wells: `u` is which well.
    var u: Int16, v: Int16
}

/// Through which one looks into a flight under the ground.
nonisolated struct StationMouth: BitwiseCopyable, Equatable, Sendable {
    /// Metres round the station's middle; `height` is of the ground round it.
    var middle: SIMD2<Float>, along: SIMD2<Float>, half: SIMD2<Float>, height: Float, pad: Float = 0
}

nonisolated enum StationLevel: Int, CaseIterable, Sendable { case near, middle, far }

/// A letter in the picture of all letters, for the signs: where, and how far the next one is, in parts of its height.
nonisolated struct StationLetter: Sendable { var u0: Float, v0: Float, u1: Float, v1: Float, advance: Float }

/// One station, ready to be drawn: made from its plan in one go, off the main thread.
nonisolated struct WorldStationMesh: Sendable {
    /// A piece of some 100 m of a station and where its triangles are at each level.
    struct Piece: Sendable {
        var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
        var spans = [Range<Int>](repeating: 0 ..< 0, count: 3)
        /// Not 0: only this surveyed building, which a landmark may stand for, or the rails on a landmark's bridge.
        var key: UInt64 = 0
    }
    /// A landmark's bridge that has its rails itself: by which key it is known, its middle in the station's metres, and how far they go from there.
    struct Carrier: Sendable { var key: UInt64, middle: SIMD2<Float>, reach: Float }

    var step: Float
    var vertices: [StationVertex] = [], indices: [UInt32] = [], pieces: [Piece] = [], mouths: [StationMouth] = []
    /// Only near by: the insides of wells, the ends of tracks, letters, glass, wires (corners of `vertices`, three a triangle; wires are in fours of two ends).
    var wells = 0 ..< 0, tails = 0 ..< 0, letters = 0 ..< 0, glass = 0 ..< 0, wires = 0 ..< 0
    /// Roofs that are sheets, from anywhere.
    var panes = 0 ..< 0
    /// Where those roofs, the wells, the letters and the glass are. They may lie beside all pieces: Bern's Baldachin and the stairs under it, on the square.
    var aside = Piece()
    var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)

    var bytes: Int {
        vertices.count * MemoryLayout<StationVertex>.stride + indices.count * 4 + mouths
            .count * MemoryLayout<StationMouth>.stride
    }
    func triangles(_ l: StationLevel) -> Int {
        pieces.reduce(0) { $0 + $1.spans[l.rawValue].count / 3 }
    }

    static let piece: Float = 110

    init(
        _ plan: WorldStationPlan,
        reach: Float,
        letters: [Character: StationLetter] = [:],
        apart: Set<UInt64> = [],
        carriers: [Carrier] = [],
        clock: (hour: Int, minute: Int) = (10, 8),
        isFilm: Bool = false
    ) {
        step = max(isFilm ? 0.005 : 0.02, reach / 32_000)
        var b = Builder(step: step, letters: letters)
        (b.apart, b.carriers, b.clock, b.isFilm) = (apart, carriers, clock, isFilm)
        b.build(plan)
        // The solid triangles, piece by piece and level by level, so that neighbours at the same level are one draw.
        let cells = b.cells()
        for l in StationLevel.allCases {
            for (i, c) in cells.enumerated() {
                let start = indices.count
                for t in c
                    where b.solid[Int(t)]
                    .levels & (1 << UInt8(l.rawValue)) !=
                    0 { let s = b.solid[Int(t)]; indices.append(s.a); indices.append(s.b); indices.append(s.c) }
                if pieces
                    .count <=
                    i { pieces.append(Piece(key: b.keyed.first { $0.solids.contains(Int(c.first ?? -1)) }?.key ?? 0)) }
                pieces[i].spans[l.rawValue] = start ..< indices.count
                if l == .near || l == .far {
                    for k in start ..< indices.count { let v = b.vertices[Int(indices[k])], p = SIMD3(
                        Float(v.x),
                        Float(v.y),
                        Float(v.z)
                    ) * step; pieces[i].low = simd_min(pieces[i].low, p); pieces[i].high = simd_max(pieces[i].high, p) }
                }
            }
        }
        func put(_ list: [UInt32]) -> Range<Int> {
            let s = indices.count; indices += list; return s ..< indices.count
        }
        (wells, tails, self.letters, glass, wires, panes) = (
            put(b.wells),
            put(b.tails),
            put(b.text),
            put(b.glass),
            put(b.wires),
            put(b.panes)
        )
        (vertices, mouths) = (b.vertices, b.mouths)
        for r in [wells, self.letters, glass, panes] { for i in indices[r] { let v = vertices[Int(i)], p = SIMD3(
            Float(v.x),
            Float(v.y),
            Float(v.z)
        ) * step; aside.low = simd_min(aside.low, p); aside.high = simd_max(aside.high, p) } }
        for v in vertices {
            let p = SIMD3(Float(v.x), Float(v.y), Float(v.z)) * step; low = simd_min(low, p); high = simd_max(
                high,
                p
            )
        }
    }

    /// A film's track without corners: a curve through all its points, with one every five metres or so (a corner is only kept to a centimetre or two, with more of them it would tremble).
    static func rounded(_ given: [SIMD3<Float>]) -> [SIMD3<Float>] {
        guard given.count > 2 else { return given }
        let p = evened(given), long = zip(p.dropFirst(), p).map { simd_distance($0, $1) },
            u = zip(p.dropFirst(), p).map { simd_normalize($0 - $1) }
        // (which way it goes at a corner: as a circle through it and the two beside it does, however far off those are)
        var way = p.indices
            .map { i in i == 0 || i == p.count - 1 ? .zero : simd_normalize(u[i - 1] * long[i] + u[i] * long[i - 1]) }
        way[0] = simd_normalize(2 * u[0] * simd_dot(u[0], way[1]) - way[1])
        way[p.count - 1] =
            simd_normalize(2 * u[u.count - 1] * simd_dot(u[u.count - 1], way[p.count - 2]) - way[p.count - 2])
        var out = [p[0]]
        for i in 0 ..< p.count - 1 {
            let a = p[i], b = p[i + 1], l = long[i]
            // (a real corner stays one)
            let x = l * (simd_dot(way[i], u[i]) > 0.97 ? way[i] : u[i]),
                y = l * (simd_dot(way[i + 1], u[i]) > 0.97 ? way[i + 1] : u[i])
            // (a quarter of a degree from piece to piece is no longer seen, even from a few metres away)
            let bend = simd_distance(x, y) / l, n = max(1, min(60, Int((max(l / 5, bend / 0.0044)).rounded())))
            for k in 1 ... n {
                let t = Float(k) / Float(n), u = t * t, v = u * t
                out
                    .append(k == n ? b : a * (2 * v - 3 * u + 1) + x * (v - 2 * u + t) + b * (3 * u - 2 * v) + y *
                        (v - u))
            }
        }
        return out
    }

    /// The same corners a few centimetres beside where they were measured, each on the curve that those within 20 m of it lie on; the ends stay, and so does what is no curve.
    static func evened(_ p: [SIMD3<Float>]) -> [SIMD3<Float>] {
        var at: [Float] = [0]
        for i in 1 ..< p.count { at.append(at[i - 1] + max(0.01, simd_distance(p[i], p[i - 1]))) }
        return p.indices.map { i in
            guard i > 0, i < p.count - 1 else { return p[i] }
            // a + b s + c s², with the least squares
            var m = simd_double3x3(), r = simd_double3x3(), all = 0
            for k in p.indices where abs(at[k] - at[i]) < 20 {
                let s = Double(at[k] - at[i]) / 20, near = 1 - abs(s * s * s),
                    w = near * near * near * (k == 0 || k == p.count - 1 ? 30 : 1), q = SIMD3<Double>(p[k] - p[i]),
                    v = SIMD3(
                        1,
                        s,
                        s * s
                    )
                for c in 0 ..< 3 { m[c] += v * (v[c] * w); r[c] += v * (q[c] * w) }
                all += 1
            }
            guard all > 3, abs(m.determinant) > 1e-9 else { return p[i] }
            let back = m.inverse, off = SIMD3<Float>(
                Float((back * r[0]).x),
                Float((back * r[1]).x),
                Float((back * r[2]).x)
            )
            return simd_length(off) < 0.12 ? p[i] + off : p[i]
        }
    }
}

/// Makes the triangles.
private nonisolated struct Builder {
    typealias P = SIMD3<Float>
    struct Solid { var a: UInt32, b: UInt32, c: UInt32, levels: UInt8 }
    static let near: UInt8 = 1, middle: UInt8 = 2, far: UInt8 = 4, all: UInt8 = 7

    let step: Float, letters: [Character: StationLetter]
    var vertices: [StationVertex] = [], solid: [Solid] = [], mouths: [StationMouth] = []
    var wells: [UInt32] = [], tails: [UInt32] = [], text: [UInt32] = [], glass: [UInt32] = [], wires: [UInt32] = [],
        panes: [UInt32] = []
    /// The buildings a landmark may stand for: pieces of their own.
    /// Stops of trams and buses, which have no tracks of their own.
    var inStreet = false
    var apart: Set<UInt64> = [], carriers: [WorldStationMesh.Carrier] = [],
        keyed: [(key: UInt64, solids: Range<Int>)] = []
    /// Where new faces go, and for which levels.
    enum Goal { case solid, well, tail, text, glass, wire, pane }
    var goal = Goal.solid, levels = Builder.all
    /// What new corners get.
    var tone = StationTone.wall, shade: Float = 1, foot: Float?, share: Float = 1

    init(step: Float, letters: [Character: StationLetter]) {
        (self.step, self.letters) = (step, letters)
    }

    // MARK: Faces

    static func small(_ v: Float) -> Int16 {
        Int16(max(-32_767, min(32_767, v.rounded())))
    }

    mutating func corner(_ p: P, _ n: P, _ u: Float = 0, _ v: Float? = nil) -> UInt32 {
        func byte(_ x: Float) -> Int8 {
            Int8(max(-127, min(127, (x * 127).rounded())))
        }
        vertices.append(StationVertex(
            x: Self.small(p.x / step),
            y: Self.small(p.y / step),
            z: Self.small(p.z / step),
            tone: tone.rawValue,
            shade: UInt8(max(0, min(255, shade * 255))),
            nx: byte(n.x),
            ny: byte(n.y),
            nz: byte(n.z),
            share: byte(share),
            u: Self.small(u),
            v: Self.small(v ?? (p.z - (foot ?? p.z - 100)) * 32)
        ))
        return UInt32(vertices.count - 1)
    }

    mutating func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
        switch goal {
        case .solid: solid.append(Solid(a: a, b: b, c: c, levels: levels))
        case .well: wells += [a, b, c]
        case .tail: tails += [a, b, c]
        case .text: text += [a, b, c]
        case .glass: glass += [a, b, c]
        case .wire: wires += [a, b, c]
        case .pane: panes += [a, b, c]
        }
    }

    mutating func quad(_ a: P, _ b: P, _ c: P, _ d: P, u: Float = 0) {
        let m = simd_cross(c - a, d - b), l = simd_length(m)
        guard l > 1e-5 else { return }
        let n = m / l, i = corner(a, n, u), j = corner(b, n, u), k = corner(c, n, u), m2 = corner(d, n, u)
        triangle(i, j, k); triangle(i, k, m2)
    }

    /// The same with where the face looks at each of its corners: round.
    mutating func quad(_ a: P, _ b: P, _ c: P, _ d: P, _ na: P, _ nb: P, _ nc: P, _ nd: P) {
        let i = corner(a, na), j = corner(b, nb), k = corner(c, nc), l = corner(d, nd)
        triangle(i, j, k); triangle(i, k, l)
    }

    /// A box round `at` (the middle of its foot): `x` along `turn`, `y` across.
    mutating func box(_ at: P, _ size: P, turn: Float = 0, top: Bool = true, bottom: Bool = false) {
        let u = P(cos(turn), sin(turn), 0) * size.x / 2, w = P(-sin(turn), cos(turn), 0) * size.y / 2, h = P(
            0,
            0,
            size.z
        )
        let c = [at - u - w, at + u - w, at + u + w, at - u + w]
        for i in 0 ..< 4 { let j = (i + 1) % 4; quad(c[i], c[j], c[j] + h, c[i] + h) }
        if top { quad(c[0] + h, c[1] + h, c[2] + h, c[3] + h) }
        if bottom { quad(c[3], c[2], c[1], c[0]) }
    }

    /// A round post, its shade round.
    mutating func post(_ at: P, _ height: Float, radius: Float, sides: Int = 6) {
        var ring: [(UInt32, UInt32)] = []
        for i in 0 ..<
            sides
        { let a = Float(i) / Float(sides) * 2 * .pi, n = P(cos(a), sin(a), 0),
              p = at + n * radius; ring.append((
                  corner(p, n),
                  corner(p + P(0, 0, height), n)
              ))
        }
        for i in 0 ..< sides { let a = ring[i], b = ring[(i + 1) % sides]; triangle(a.0, b.0, b.1); triangle(
            a.0,
            b.1,
            a.1
        ) }
    }

    /// A bar from one point to another.
    mutating func bar(_ a: P, _ b: P, _ thick: Float) {
        let d = simd_normalize(b - a), side = abs(d.z) > 0.95 ? P(1, 0, 0) : simd_normalize(simd_cross(d, P(0, 0, 1))),
            up = simd_cross(
                side,
                d
            ), h = thick / 2
        let c = [side * -h - up * h, side * h - up * h, side * h + up * h, side * -h + up * h]
        for i in 0 ..< 4 { let j = (i + 1) % 4; quad(a + c[i], b + c[i], b + c[j], a + c[j]) }
    }

    // MARK: A station

    mutating func build(_ s: WorldStationPlan) {
        inStreet = s.tracks.isEmpty
        for t in s.tracks { track(t) }
        for b in s.beds { bed(b) }
        (tone, shade, levels) = (.bridge, 1, Self.all)
        for p in s.piers { foot = p.at.z; box(p.at, P(0.9, p.wide, p.height), turn: p.turn, top: false) }
        foot = nil
        for p in s.platforms { platform(p) }
        for b in s.bodies { body(b) }
        for f in s.flights { flight(f) }
        for l in s.lifts { lift(l) }
        for d in s.decks { deck(d) }
        for m in s.masts { mast(m) }
        for t in s.things { thing(t) }
    }

    /// Directions across a line at its corners, long enough for ribbons to keep their width in bends.
    static func across(_ line: [P]) -> [P] {
        line.indices.map { i in
            func side(_ a: Int, _ b: Int) -> SIMD2<Float> {
                let d = SIMD2(line[b].x - line[a].x, line[b].y - line[a].y),
                    l = simd_length(d); return l > 1e-4 ? SIMD2(
                        -d.y,
                        d.x
                    ) / l : .zero
            }
            let a = i > 0 ? side(i - 1, i) : side(i, i + 1), b = i + 1 < line.count ? side(i, i + 1) : a, m = a + b,
                l = simd_length(m)
            guard l > 0.3 else { return P(a, 0) }
            let n = m / l
            return P(n / max(0.5, simd_dot(n, b)), 0)
        }
    }

    static func lengths(_ line: [P]) -> [Float] {
        line.indices.dropFirst()
            .reduce(into: [Float(0)]) { $0.append($0.last! + simd_distance(
                line[$1],
                line[$1 - 1]
            )) }
    }

    /// The bed as a ribbon with sleepers and rails painted on; near by, real rails lie on it.
    mutating func track(_ t: WorldStationPlan.Track) {
        guard t.line.count > 1 else { return }
        var t = t
        if isFilm { t.line = WorldStationMesh.rounded(t.line) }
        let fade: Float = 48, d = Self.lengths(t.line), all = d.last!
        // The pieces that fade out are cut off where they begin to.
        var line = t.line
        func cut(_ at: Float) -> P {
            guard let i = d.firstIndex(where: { $0 >= at }),
                  i > 0 else { return t.line[0] }; return simd_mix(
                t.line[i - 1],
                t.line[i],
                P(repeating: (at - d[i - 1]) / max(1e-4, d[i] - d[i - 1]))
            )
        }
        let from = t.fades.0 ? min(fade, all / 2) : 0, to = t.fades.1 ? max(all - fade, all / 2) : all
        func part(_ a: Float,
                  _ b: Float) -> [P]
        {
            [cut(a)] + zip(t.line, d).filter { $0.1 > a + 0.05 && $0.1 < b - 0.05 }
                .map(\.0) + [b >= all ? t.line.last! : cut(b)]
        }
        if from > 0 { goal = .tail; ribbon(part(0, from), t, start: 0) { $0 / from }; goal = .solid }
        if to < all { goal = .tail; ribbon(part(to, all), t, start: to) { 1 - $0 / (all - to) }; goal = .solid }
        guard to - from > 0.5 else { return }
        for p in carried(t, d, from ... to) {
            let first = solid.count
            line = part(p.from, p.to)
            lay(line, t, start: p.from)
            // (it goes when the landmark comes, which has rails of its own)
            if p.key != 0 { keyed.append((p.key, first ..< solid.count)) }
        }
        for r in t.wires {
            let a = max(from, r.lowerBound), b = min(to, r.upperBound)
            if b - a > 5 { let l = part(a, b); wire(l, Self.across(l)) }
        }
        levels = Self.all
    }

    /// The bed, and near by the rails on it.
    mutating func lay(_ line: [P], _ t: WorldStationPlan.Track, start: Float) {
        guard line.count > 1 else { return }
        levels = Self.all
        ribbon(line, t, start: start) { _ in 1 }
        // rails
        levels = Self.near; tone = .rail; shade = 1; foot = nil
        let w = Self.across(line), half = t.gauge / 2 + 0.036
        for s: Float in [-1, 1] {
            for i in 1 ..< line.count {
                if isFilm { steel(line[i - 1], line[i], w[i - 1], w[i], half * s); continue }
                let up = P(0, 0, 0.01), a = line[i - 1] + w[i - 1] * half * s + up, b = line[i] + w[i] * half * s + up,
                    x = w[i - 1] * 0.036, y = w[i] * 0.036, h = P(
                        0,
                        0,
                        0.15
                    )
                quad(a - x, b - y, b + y, a + x)
                if !t.inStreet { quad(a - x - h, b - y - h, b - y, a - x); quad(a + x, b + y, b + y - h, a + x - h) }
            }
        }
        if t.rack {
            for i in 1 ..< line
                .count
            { let up = P(0, 0, 0.03), a = line[i - 1] + up, b = line[i] + up, x = w[i - 1] * 0.05,
                  y = w[i] * 0.05, h = P(
                      0,
                      0,
                      0.16
                  ); quad(a - x, b - y, b + y, a + x); quad(a - x - h, b - y - h, b - y, a - x); quad(
                      a + x,
                      b + y,
                      b + y - h,
                      a + x - h
                  )
            }
        }
        levels = Self.all
    }

    /// One rail as the film has it: how far across it a corner is goes with it in `u`, 100…200 over its head and 300…400 down its sides, and the shader paints head, web and foot there.
    private mutating func steel(_ from: P, _ to: P, _ x: P, _ y: P, _ aside: Float) {
        let up = P(0, 0, 0.01), a = from + x * aside + up, b = to + y * aside + up, h = P(0, 0, 0.15), top = P(0, 0, 1)
        // (a corner's place is in whole steps, 1 cm in a large station, and a rail with a corner every metre would tremble: what is missing to the true place goes along in `v` and `share`)
        func fine(_ p: P, _ n: P, _ u: Float) -> UInt32 {
            let c = corner(p, n, u), i = vertices.count - 1, d: P = p / step,
                rest: P = d - d.rounded(.toNearestOrAwayFromZero),
                by: P = (rest * Float(254)).rounded(.toNearestOrAwayFromZero)
            guard max(abs(d.x), abs(d.y), abs(d.z)) < 32_767 else { return c }
            vertices[i].v = Int16(by.x) * 256 + Int16(by.y); vertices[i].share = Int8(by.z)
            return c
        }
        func face(_ p: [P], _ n: P, _ u: [Float]) {
            let c = zip(p, u).map { fine($0, n, $1) }; triangle(
                c[0],
                c[1],
                c[2]
            ); triangle(c[0], c[2], c[3])
        }
        face([a - x * 0.036, b - y * 0.036, b + y * 0.036, a + x * 0.036], top, [100, 100, 200, 200])
        face(
            [a - x * 0.036 - h, b - y * 0.036 - h, b - y * 0.036, a - x * 0.036],
            -simd_normalize(x),
            [400, 400, 300, 300]
        )
        face(
            [a + x * 0.036, b + y * 0.036, b + y * 0.036 - h, a + x * 0.036 - h],
            simd_normalize(x),
            [300, 300, 400, 400]
        )
    }

    /// A track cut where it comes onto a landmark's bridge and leaves it: metres along it, and that one's key, 0 for the rest. `d`: how far along its corners are.
    func carried(_ t: WorldStationPlan.Track, _ d: [Float], _ all: ClosedRange<Float>) -> [(
        from: Float,
        to: Float,
        key: UInt64
    )] {
        var on: [(from: Float, to: Float, key: UInt64)] = []
        if t.onBridge { for c in carriers {
            var span: (Float, Float)?
            for i in t.line.indices.dropFirst() {
                let a = SIMD2(t.line[i - 1].x, t.line[i - 1].y) - c.middle,
                    u = SIMD2(t.line[i].x, t.line[i].y) - c.middle - a, l = simd_length_squared(u)
                guard l > 1e-6 else { continue }
                let m = -simd_dot(a, u) / l, h = (c.reach * c.reach - simd_length_squared(a + u * m)) / l
                guard h > 0 else { continue }
                let from = max(0, m - h.squareRoot()), to = min(1, m + h.squareRoot())
                guard from < to else { continue }
                let long = d[i] - d[i - 1]
                span = (span?.0 ?? d[i - 1] + long * from, d[i - 1] + long * to)
            }
            if let s = span, min(s.1, all.upperBound) - max(s.0, all.lowerBound) > 0.5 { on.append((
                max(s.0, all.lowerBound),
                min(s.1, all.upperBound),
                c.key
            )) }
        } }
        var out: [(from: Float, to: Float, key: UInt64)] = [], at = all.lowerBound
        for p in on.sorted(by: { $0.from < $1.from }) where p.to > at {
            if p.from - at > 0.05 { out.append((at, p.from, 0)) }
            out.append((max(at, p.from), p.to, p.key)); at = p.to
        }
        if all.upperBound - at > 0.05 || out.isEmpty { out.append((at, all.upperBound, 0)) }
        return out
    }

    mutating func ribbon(_ line: [P], _ t: WorldStationPlan.Track, start: Float, _ share: (Float) -> Float) {
        let w = Self.across(line), d = Self.lengths(line), half = t.gauge / 2 + 0.036,
            top = t.gauge / 2 + (t.gauge > 1.2 ? 1.02 : 0.75), out = top + (t.onBridge ? 0.05 : 0.7), up = P(
                0,
                0,
                1
            )
        shade = 1; foot = nil
        var rows: [[UInt32]] = []
        for i in line.indices {
            let bed = line[i] - P(0, 0, t.inStreet ? 0.015 : 0.16),
                u = (start + d[i]).truncatingRemainder(dividingBy: 960) * 32, low = P(
                    0,
                    0,
                    t.inStreet ? 0.3 : t.onBridge ? 0.75 : 0.4
                )
            self.share = share(d[i])
            tone = t.inStreet ? .street : .track
            let m = [
                corner(bed - w[i] * top, up, u, -top / half * 512),
                corner(bed + w[i] * top, up, u, top / half * 512)
            ]
            tone = .bed
            let n = simd_normalize(w[i]), k = [
                corner(bed - w[i] * top, simd_normalize(up - n * 0.7)),
                corner(bed - w[i] * out - low, simd_normalize(up - n * 0.7)),
                corner(bed + w[i] * top, simd_normalize(up + n * 0.7)),
                corner(bed + w[i] * out - low, simd_normalize(up + n * 0.7))
            ]
            rows.append(m + k)
        }
        for i in 1 ..< rows.count {
            // (where the count along the track begins anew the pattern would run backwards: 960 m, longer than any station's piece)
            let a = rows[i - 1], b = rows[i]
            func strip(_ x: Int, _ y: Int) {
                triangle(a[x], b[x], b[y]); triangle(a[x], b[y], a[y])
            }
            strip(1, 0); strip(3, 2); strip(4, 5)
        }
        self.share = 1
        if t.onBridge { // the bridge's own body
            tone = .bridge
            for i in 1 ..< line.count {
                let a = line[i - 1] - P(0, 0, 0.35), b = line[i] - P(0, 0, 0.35), x = w[i - 1] * out, y = w[i] * out,
                    h = P(
                        0,
                        0,
                        0.9
                    )
                quad(a - x - h, b - y - h, b - y + h * 0.35, a - x + h * 0.35); quad(
                    a + x + h * 0.35,
                    b + y + h * 0.35,
                    b + y - h,
                    a + x - h
                ); quad(a + x - h, b + y - h, b - y - h, a - x - h)
            }
        }
    }

    /// Ballast from track to track.
    mutating func bed(_ b: WorldStationPlan.Bed) {
        (tone, shade, foot, levels) = (.bed, 1, nil, Self.all)
        let base = UInt32(vertices.count)
        for p in b.points { _ = corner(p, P(0, 0, 1)) }
        for t in stride(from: 0, to: b.corners.count, by: 3) { triangle(
            base + UInt32(b.corners[t]),
            base + UInt32(b.corners[t + 1]),
            base + UInt32(b.corners[t + 2])
        ) }
    }

    /// Contact wire and its carrier, drawn at least a hair wide.
    mutating func wire(_ line: [P], _ w: [P]) {
        goal = .wire; tone = .wire
        defer { goal = .solid }
        for h: Float in [5.5, 6.8] {
            for i in 1 ..< line.count {
                let a = line[i - 1] + P(0, 0, h), b = line[i] + P(0, 0, h), d = simd_normalize(b - a)
                // (the normal is the wire's direction, `v` its side: the shader makes it as wide as it must be)
                let c = [corner(a, d, 0, -1), corner(b, d, 0, -1), corner(b, d, 0, 1), corner(a, d, 0, 1)]
                triangle(c[0], c[1], c[2]); triangle(c[0], c[2], c[3])
            }
        }
    }

    mutating func platform(_ p: WorldStationPlan.Platform) {
        let points = p.rings.flatMap(\.self), deep = p.over + 0.9
        (tone, shade, foot, levels) = (.platform, 1, nil, Self.all)
        let base = UInt32(vertices.count)
        for q in points { _ = corner(q, P(0, 0, 1)) }
        for t in stride(from: 0, to: p.corners.count, by: 3) { triangle(
            base + UInt32(p.corners[t]),
            base + UInt32(p.corners[t + 1]),
            base + UInt32(p.corners[t + 2])
        ) }
        var at = 0
        for (r, ring) in p.rings.enumerated() {
            let n = ring.count, turn = inside(ring) * (r == 0 ? 1 : -1)
            // Where each wall looks, and each corner: round where the outline is, not where it is a real corner.
            let out: [P] = (0 ..< n).map { (i: Int) -> P in
                let d = ring[(i + 1) % n] - ring[i], w = P(d.y, -d.x, 0)
                return w * (turn / max(1e-4, simd_length(w)))
            }
            func round(_ i: Int,
                       _ other: Int) -> P
            {
                simd_dot(out[i], out[other]) > 0.7 ? simd_normalize(out[i] + out[other]) : out[
                    i
                ]
            }
            for i in 0 ..< n {
                let a = ring[i], b = ring[(i + 1) % n], beside = p.kerbs.indices.contains(at + i) && p.kerbs[at + i],
                    h = P(
                        0,
                        0,
                        beside ? min(deep, p.deep) : p.deep
                    ), x = round(i, (i + n - 1) % n), y = round(i, (i + 1) % n), up = P(0, 0, 1)
                (tone, foot, shade) = (.side, nil, 1)
                // Near by the edge is round, 4 cm of it.
                let c0 = a + x * 0.04, d0 = b + y * 0.04, c = c0 - up * 0.04, d = d0 - up * 0.04
                levels = Self.near
                quad(c, d, b, a, x, y, up, up)
                if beside {
                    // The kerb's stone reaches out a little over the wall below it.
                    let lip = P(0, 0, 0.16), e = a - x * 0.12, f = b - y * 0.12
                    quad(c0 - lip, d0 - lip, d, c, x, y, y, x)
                    shade = 0.75
                    quad(e - lip, f - lip, d0 - lip, c0 - lip); quad(e - h, f - h, f - lip, e - lip, x, y, y, x)
                    shade = 1
                } else { quad(c0 - h, d0 - h, d, c, x, y, y, x) }
                levels = Self.middle | Self.far
                quad(a - h, b - h, b, a, x, y, y, x)
            }
            at += n
        }
        line(p)
        levels = Self.all
    }

    private func inside(_ ring: [P]) -> Float {
        var sum: Float = 0
        for i in ring.indices { let a = ring[i], b = ring[(i + 1) % ring.count]; sum += a.x * b.y - b.x * a.y }
        return sum >= 0 ? 1 : -1
    }

    /// The safety line: a ribbon along the edges with a track, the line painted on it. It bends with them. At stops in streets it is nearer to the edge.
    private mutating func line(_ p: WorldStationPlan.Platform) {
        guard let ring = p.rings.first, ring.count > 2 else { return }
        let n = ring.count, turn = inside(ring), wide: Float = 1.15, broad = inStreet ? 0.55 : wide
        if isFilm { softLine(p, ring, turn, broad, wide); return }
        func inward(_ i: Int) -> P {
            let a = ring[i], b = ring[(i + 1) % n], d = SIMD2(b.x - a.x, b.y - a.y), l = max(
                1e-4,
                simd_length(d)
            ); return P(-d.y / l, d.x / l, 0) * turn
        }
        (tone, levels, shade, foot) = (.kerb, Self.near, 1, nil)
        for i in 0 ..< n where p.kerbs[i] {
            let here = inward(i), j = (i + 1) % n
            func joint(_ k: Int, _ other: Int) -> P {
                guard p.kerbs[other] else { return here }
                let m = here + inward(other), l = simd_length(m)
                return l < 0.5 ? here : m / l / max(0.6, simd_dot(m / l, here))
            }
            let a = ring[i] + P(0, 0, 0.012), b = ring[j] + P(0, 0, 0.012), x = joint(i, (i + n - 1) % n) * broad,
                y = joint(
                    j,
                    j
                ) * broad, up = P(0, 0, 1)
            let c = [
                corner(a, up, 0, 0),
                corner(b, up, 0, 0),
                corner(b + y, up, 0, wide * 512),
                corner(a + x, up, 0, wide * 512)
            ]
            triangle(c[0], c[1], c[2]); triangle(c[0], c[2], c[3])
        }
    }

    /// The same for a film that stands on the platform. Its edge has a small corner every ten metres; the line goes along it softly, at most 30 cm off, and the plain part of the ribbon takes that up: it still ends where the platform does.
    private mutating func softLine(
        _ p: WorldStationPlan.Platform,
        _ ring: [P],
        _ turn: Float,
        _ broad: Float,
        _ wide: Float
    ) {
        // (some centimetres over the platform: that is not quite flat, and would come through)
        let n = ring.count, up = P(0, 0, 1), over: Float = 0.04, plain: Float = 0.52
        (tone, levels, shade, foot) = (.kerb, Self.near, 1, nil)
        for first in 0 ..< n
            where p
            .kerbs[first] && (!p.kerbs[(first + n - 1) % n] || first == 0 && p.kerbs.prefix(n).allSatisfy { $0 })
        {
            var way = [ring[first]], i = first
            repeat { i = (i + 1) % n; if simd_distance(ring[i], way[way.count - 1]) > 0.02 { way.append(ring[i]) }
            } while p.kerbs[i] && i != first
            // From one real corner to the next.
            var from = 0
            for k in 1 ..< max(1, way.count) {
                let isEnd = k == way.count - 1, isCorner = !isEnd && simd_dot(
                    simd_normalize(way[k] - way[k - 1]),
                    simd_normalize(way[k + 1] - way[k])
                ) < 0.94
                guard isEnd || isCorner else { continue }
                let (edge, line) = Self.soft(Array(way[from ... k]))
                from = k
                let sides: [P] = line.indices.map { j in
                    let d = line[min(j + 1, line.count - 1)] - line[max(j - 1, 0)], l = max(
                        1e-4,
                        simd_length(SIMD2(d.x, d.y))
                    )
                    return P(-d.y / l, d.x / l, 0) * turn
                }
                for j in 0 ..< line.count - 1 {
                    func row(_ j: Int) -> (UInt32, UInt32, UInt32) {
                        (
                            corner(edge[j] + up * over, up, 0, 0),
                            corner(line[j] + sides[j] * broad * plain + up * over, up, 0, wide * plain * 512),
                            corner(line[j] + sides[j] * broad + up * over, up, 0, wide * 512)
                        )
                    }
                    // (plain up to 0.6 m, then the line)
                    let a = row(j), b = row(j + 1)
                    triangle(a.0, b.0, b.1); triangle(a.0, b.1, a.1); triangle(a.1, b.1, b.2); triangle(a.1, b.2, a.2)
                }
            }
        }
    }

    /// An edge at its corners and every five metres (a corner is only kept to a centimetre or two, `step`: with one each metre the line would tremble), and beside each of these places where a soft line along it is.
    private static func soft(_ way: [P]) -> (edge: [P], line: [P]) {
        // Each half metre of it.
        var even: [P] = [], at: [Int] = []
        for (a, b) in zip(way, way.dropFirst()) {
            let m = max(1, Int((simd_distance(a, b) * 2).rounded())), parts = max(
                1,
                Int((simd_distance(a, b) / 5).rounded())
            )
            at += (0 ..< parts).map { even.count + $0 * m / parts }
            even += (0 ..< m).map { a + (b - a) * Float($0) / Float(m) }
        }
        at.append(even.count)
        even.append(way[way.count - 1])
        let last = even.count - 1
        // (beyond its ends it goes on as it came)
        func there(_ i: Int) -> P {
            i < 0 ? even[0] * 2 - even[min(last, -i)] : i > last ? even[last] * 2 - even[max(
                0,
                2 * last - i
            )] : even[i]
        }
        var broad: Float = 8
        while true {
            let reach = Int(broad * 5), shares = (-reach ... reach).map { exp(-pow(Float($0) / 2 / broad, 2) / 2) },
                sum = shares.reduce(
                    0,
                    +
                )
            let line = at
                .map { i in zip(-reach ... reach, shares).reduce(P.zero) { $0 + there(i + $1.0) * $1.1 } / sum }
            if broad < 0.5 || zip(at, line).allSatisfy({ simd_distance(even[$0], $1) < 0.3 }) { return (
                at.map { even[$0] },
                line
            ) }
            broad /= 2
        }
    }

    mutating func body(_ b: WorldStationPlan.Body) {
        let first = solid.count
        defer { if apart.contains(b.key) { keyed.append((b.key, first ..< solid.count)) } }
        let house = b.kind == .house, ground = b.points.reduce(Float.infinity) { min($0, $1.z) }
        let isSheet = b.kind == .glass || b.kind == .roof || b.kind == .skylight,
            shades = b.kind == .glass || b.kind == .roof
        // (of a sheet: the platform its shadow falls on)
        foot = house ? ground : isSheet ?
            (b.columns.isEmpty ? ground : b.columns.map(\.z).sorted()[b.columns.count / 2]) : nil
        shade = 1
        // (a landmark may stand for it: then it is a piece that goes)
        if isSheet, !apart.contains(b.key) { goal = .pane }
        let round = Self.round(b)
        for i in stride(from: 0, to: b.corners.count, by: 3) {
            let t = (b.points[Int(b.corners[i])], b.points[Int(b.corners[i + 1])], b.points[Int(b.corners[i + 2])]),
                m = simd_cross(
                    t.1 - t.0,
                    t.2 - t.0
                ), l = simd_length(m)
            guard l > 1e-5 else { continue }
            let n = m / l
            // (the edge of a roof is no wall)
            tone = isSheet ? .pane : abs(n.z) > 0.3 ? .roof : b.kind == .hall && max(t.0.z, t.1.z, t.2.z) - min(
                t.0.z,
                t.1.z,
                t.2.z
            ) < 2.5 ? .bridge : .wall
            // (what is smaller than a pixel from afar is left out there)
            levels = l < 0.5 ? Self.near : l < 5 ? Self.near | Self.middle : Self.all
            // (0 metres over the platform: it throws no shadow)
            let v: Float? = isSheet && !shades ? 0 : nil
            triangle(corner(t.0, round[i], 0, v), corner(t.1, round[i + 1], 0, v), corner(t.2, round[i + 2], 0, v))
        }
        goal = .solid
        tone = .post; foot = nil
        for c in b.columns {
            let at = P(c.x, c.y, c.z)
            levels = Self.near; post(at, c.w, radius: 0.14, sides: 10)
            levels = Self.middle; post(at, c.w, radius: 0.15, sides: 4)
        }
        levels = Self.all
    }

    /// Where a body's surface looks at each corner of its triangles: a vault, of faces that bend by less than 23° from one to the next, is smooth; a fold stays one.
    static func round(_ b: WorldStationPlan.Body) -> [P] {
        let faces: [P] = stride(from: 0, to: b.corners.count, by: 3).map { (i: Int) -> P in
            let o = b.points[Int(b.corners[i])], x = b.points[Int(b.corners[i + 1])],
                y = b.points[Int(b.corners[i + 2])]
            return simd_cross(x - o, y - o)
        }
        var from = [Int32](repeating: 0, count: b.points.count + 1), at = [Int32](repeating: 0, count: b.corners.count)
        for c in b.corners { from[Int(c) + 1] += 1 }
        for i in b.points.indices { from[i + 1] += from[i] }
        var next = from
        for (i, c) in b.corners.enumerated() { at[Int(next[Int(c)])] = Int32(i / 3); next[Int(c)] += 1 }
        return b.corners.enumerated().map { (i: Int, c: Int32) -> P in
            let own = faces[i / 3], l = simd_length(own)
            guard l > 1e-5 else { return P(0, 0, 1) }
            var sum = P()
            for k in from[Int(c)] ..<
                from[Int(c) + 1]
            {
                let f = faces[Int(at[Int(k)])]; if simd_dot(f, own) > 0.92 * l * simd_length(f) { sum += f }
            }
            return simd_normalize(sum)
        }
    }

    mutating func flight(_ f: WorldStationPlan.Flight) {
        guard f.line.count > 1, let top = f.line.first, let low = f.line.last else { return }
        if f.isWell { well(f, top, low); return }
        // In the open: a solid flight on its strings.
        let w = Self.across(f.line), d = Self.lengths(f.line)
        (tone, shade, foot) = (.step, 1, nil)
        for i in 1 ..< f.line.count {
            let a = f.line[i - 1], b = f.line[i], x = w[i - 1] * f.width / 2, y = w[i] * f.width / 2, h = P(0, 0, 0.45)
            levels = f.kind == .ramp ? Self.all : Self.middle | Self.far
            quad(a - x, b - y, b + y, a + x)
            levels = Self.all; tone = .side
            quad(a - x - h, b - y - h, b - y, a - x); quad(a + x, b + y, b + y - h, a + x - h); quad(
                a + x - h,
                b + y - h,
                b - y - h,
                a - x - h
            )
            tone = .step
            if f.kind != .ramp {
                levels = Self.near
                let n = max(1, Int((Float(f.steps) * (d[i] - d[i - 1]) / max(d.last!, 0.1)).rounded()))
                steps(a, b, x, y, min(n, 120))
            }
            levels = Self.near | Self.middle
            rails(a, b, x, y)
        }
        levels = Self.all
    }

    /// Treads and risers from `a` down to `b`.
    private mutating func steps(_ a: P, _ b: P, _ x: P, _ y: P, _ n: Int, well: Float = 0) {
        for k in 0 ..< n {
            let s = Float(k) / Float(n), e = Float(k + 1) / Float(n), p = simd_mix(a, b, P(repeating: s)), q = simd_mix(
                a,
                b,
                P(repeating: e)
            ), m = simd_mix(x, y, P(repeating: s)), o = simd_mix(x, y, P(repeating: e)), flat = P(q.x, q.y, p.z)
            quad(p - m, flat - o, flat + o, p + m, u: well); quad(flat - o, q - o, q + o, flat + o, u: well)
        }
    }

    /// Handrails on posts on both sides.
    private mutating func rails(_ a: P, _ b: P, _ x: P, _ y: P) {
        let old = (tone, levels); tone = .post
        let up = P(0, 0, 1), n = max(1, Int(simd_distance(a, b) / 2.4))
        for s: Float in [-1, 1] {
            bar(a + x * s + up, b + y * s + up, 0.05)
            levels = Self.near
            for k in 0 ... n { let t = Float(k) / Float(n), p = simd_mix(a + x * s, b + y * s, P(repeating: t)); bar(
                p,
                p + up,
                0.04
            ) }
            levels = old.1
        }
        (tone, levels) = old
    }

    /// A flight under the ground: steps between walls in a shaft, a parapet round its mouth.
    private mutating func well(_ f: WorldStationPlan.Flight, _ top: P, _ low: P) {
        let id = Float(mouths.count), along = SIMD2(low.x - top.x, low.y - top.y), run = simd_length(along)
        guard run > 1.5, mouths.count < 4000 else { return }
        // (one with a turn is looked into along its first piece)
        let next = f.line.count > 2 ? f.line[1] : low, first = SIMD2(next.x - top.x, next.y - top.y),
            straight = f.line.count == 2 || simd_dot(
                simd_normalize(first),
                along / run
            ) > 0.985
        let end = straight ? low : next, d2 = SIMD2(end.x - top.x, end.y - top.y), l = simd_length(d2)
        guard l > 1.2 else { return }
        let u = d2 / l, w = P(-u.y, u.x, 0) * f.width / 2, d = P(u, 0), fall = top.z - end.z
        // As far as one's head fits under the edge at its end: 2.6 m below the ground.
        let open = min(l, max(l * 0.62, l * min(1, 3.0 / max(fall, 0.5)))), mid = SIMD2(top.x, top.y) + u * open / 2
        mouths.append(StationMouth(middle: mid, along: u, half: SIMD2(open / 2, f.width / 2), height: top.z))
        (goal, shade, foot) = (.well, 1, nil)
        let bottom = P(end.x, end.y, end.z), floor = bottom + d * 3
        tone = .step
        if f.kind == .ramp { quad(top - w, bottom - w, bottom + w, top + w, u: id) } else { steps(
            top,
            bottom,
            w,
            w,
            min(60, max(2, Int(Float(f.steps) * l / run))),
            well: id
        ) }
        tone = .platform; shade = 0.6
        quad(bottom - w, floor - w, floor + w, bottom + w, u: id)
        tone = .well; shade = 0.85
        let edge = top + d * open, h = P(0, 0, 1)
        for s: Float in [-1, 1] {
            let a = top + w * s, foot0 = bottom + w * s, back = P(floor.x, floor.y, end.z) + w * s, over = P(
                floor.x,
                floor.y,
                top.z - 0.4
            ) + w * s
            quad(a - h * 0.02, foot0, P(foot0.x, foot0.y, top.z), a, u: id); quad(
                foot0,
                back,
                over,
                P(foot0.x, foot0.y, top.z),
                u: id
            )
        }
        // the far wall over the passage, and the dark of the passage below it
        let lip = P(edge.x, edge.y, top.z)
        quad(lip - w - h * 0.5, lip + w - h * 0.5, lip + w, lip - w, u: id)
        shade = 0.35
        quad(floor - w, floor + w, P(floor.x, floor.y, top.z) + w, P(floor.x, floor.y, top.z) - w, u: id)
        // the parapet, on three sides
        (goal, tone, shade, levels) = (.solid, .side, 1, Self.near | Self.middle)
        let a = top - w, b = top + w, c = lip + w, e = lip - w, angle = atan2(u.y, u.x), tall: Float = 1.05,
            thick: Float = 0.14, out = w / max(
                0.1,
                simd_length(w)
            ) * thick / 2
        box((a + e) / 2 - out, P(open, thick, tall), turn: angle); box(
            (b + c) / 2 + out,
            P(open, thick, tall),
            turn: angle
        ); box((c + e) / 2 + d * thick / 2, P(thick, f.width + thick * 2, tall), turn: angle)
        levels = Self.all
    }

    mutating func lift(_ l: WorldStationPlan.Lift) {
        let high = l.up > 0 ? l.up + 2.7 : 2.9, w: Float = 2.0, u = P(cos(l.turn), sin(l.turn), 0), v = P(-u.y, u.x, 0)
        (tone, shade, foot, levels) = (.post, 1, nil, Self.near | Self.middle)
        for s: Float in [-1, 1] { for t: Float in [-1, 1] { box(
            l.at + u * s * w / 2 + v * t * w / 2,
            P(0.12, 0.12, high),
            turn: l.turn
        ) } }
        levels = Self.all; tone = .roof
        box(l.at + P(0, 0, high), P(w + 0.3, w + 0.3, 0.18), turn: l.turn, bottom: true)
        levels = Self.near | Self.middle; tone = .machine
        box(l.at + P(0, 0, 0), P(w - 0.3, w - 0.3, 0.12), turn: l.turn)
        (goal, tone) = (.glass, .glass)
        box(l.at + P(0, 0, 0.05), P(w, w, high - 0.05), turn: l.turn, top: false)
        goal = .solid; levels = Self.all
    }

    mutating func deck(_ d: WorldStationPlan.Deck) {
        guard d.line.count > 1 else { return }
        let w = Self.across(d.line), h = P(0, 0, 0.5)
        (shade, foot) = (1, nil)
        for i in 1 ..< d.line.count {
            let a = d.line[i - 1], b = d.line[i], x = w[i - 1] * d.width / 2, y = w[i] * d.width / 2
            (tone, levels) = (.platform, Self.all)
            quad(a - x, b - y, b + y, a + x)
            tone = .bridge
            quad(a - x - h, b - y - h, b - y, a - x); quad(a + x, b + y, b + y - h, a + x - h); quad(
                a + x - h,
                b + y - h,
                b - y - h,
                a - x - h
            )
            levels = Self.near | Self.middle
            rails(a, b, x, y)
        }
        levels = Self.all
    }

    mutating func mast(_ m: WorldStationPlan.Mast) {
        (tone, shade, foot, levels) = (.post, 1, nil, Self.near)
        let u = P(cos(m.turn), sin(m.turn), 0)
        box(m.at, P(0.2, 0.2, m.height + 0.5), turn: m.turn)
        if m.reach > 5 { // a portal: a flat beam to its other foot
            for z in [m.height - 0.1, m.height + 0.45] { bar(m.at + P(0, 0, z), m.at + u * m.reach + P(0, 0, z), 0.1) }
            let n = max(2, Int(m.reach / 1.6))
            for i in 0 ..<
                n
            { let a = Float(i) / Float(n), b = Float(i + 1) / Float(n), low = m.height - 0.1,
                  high = m.height + 0.45; bar(
                      m.at + u * m.reach * a + P(0, 0, i % 2 == 0 ? low : high),
                      m.at + u * m.reach * b + P(0, 0, i % 2 == 0 ? high : low),
                      0.05
                  )
            }
        } else if m.reach > 0 {
            bar(m.at + P(0, 0, 7.0), m.at + u * m.reach + P(0, 0, 6.8), 0.06); bar(
                m.at + P(0, 0, 5.6),
                m.at + u * m.reach + P(0, 0, 6.8),
                0.06
            ); bar(m.at + P(0, 0, 5.75), m.at + u * m.reach + P(0, 0, 5.55), 0.04)
        }
        levels = Self.all
    }

    mutating func thing(_ t: WorldStationPlan.Thing) {
        let u = P(cos(t.turn), sin(t.turn), 0), v = P(-u.y, u.x, 0), up = P(0, 0, 1)
        (shade, foot, levels, tone) = (1, nil, Self.near, .post)
        defer { levels = Self.all }
        /// A plate standing across `u`, words on both sides.
        func plate(_ at: P, _ wide: Float, _ tall: Float, _ words: String, letters h: Float) {
            tone = .sign
            box(at, P(0.1, wide, tall), turn: t.turn, bottom: true)
            for s: Float in [-1, 1] { write(words, at + u * s * 0.056 + up * (tall / 2), v * s, h) }
        }
        switch t.kind {
        case .number:
            post(t.at, 3.1, radius: 0.045); plate(
                t.at + up * 2.5,
                0.75,
                0.75,
                t.text,
                letters: t.text.count > 2 ? 0.3 : 0.46
            )
        case .stop:
            // The post of a bus or tram stop: a small sign at its top, along the street.
            post(t.at, 2.75, radius: 0.035); tone = .sign; box(
                t.at + up * 2.2,
                P(0.5, 0.05, 0.5),
                turn: t.turn,
                bottom: true
            )
            for s: Float in [-1, 1] where !t.text.isEmpty { write(
                t.text,
                t.at + v * s * 0.03 + up * 2.45,
                u * -s,
                t.text.count > 1 ? 0.22 : 0.32
            ) }
        case .sector:
            post(t.at, 3.0, radius: 0.04); plate(
                t.at + up * 2.55,
                t.text.count > 1 ? 0.8 : 0.5,
                0.5,
                t.text.replacingOccurrences(of: "|", with: " "),
                letters: 0.32
            )
        case .name:
            let wide = max(2.0, width(t.text, 0.3) + 0.5)
            for s: Float in [-1, 1] { post(t.at + v * s * (wide / 2 - 0.15), 2.95, radius: 0.045); tone = .post }
            plate(t.at + up * 2.35, wide, 0.6, t.text, letters: 0.3)
        case .clock:
            post(t.at, 3.0, radius: 0.045); tone = .face
            disc(t.at + up * 3.35, u, 0.36)
        case .machine: tone = .machine; box(t.at, P(0.55, 0.9, 1.95), turn: t.turn)
        case .bench:
            tone = .wood; box(t.at + up * 0.42, P(0.42, 1.9, 0.06), turn: t.turn, bottom: true); box(
                t.at - u * 0.2 + up * 0.55,
                P(0.05, 1.9, 0.35),
                turn: t.turn,
                bottom: true
            )
            tone = .post; for s: Float in [-1, 1] { box(t.at + v * s * 0.7, P(0.36, 0.06, 0.42), turn: t.turn) }
        case .shelter:
            let l = max(2, t.size), d: Float = 1.6
            for a: Float in [-1, 1] { for b: Float in [-1, 1] { box(
                t.at + v * a * (l / 2 - 0.05) + u * b * (d / 2 - 0.05),
                P(0.08, 0.08, 2.35),
                turn: t.turn
            ) } }
            tone = .roof; levels = Self.near | Self.middle; box(
                t.at + up * 2.35,
                P(d + 0.4, l + 0.3, 0.12),
                turn: t.turn,
                bottom: true
            )
            (goal, tone) = (.glass, .glass)
            quad(
                t.at - u * d / 2 - v * l / 2,
                t.at - u * d / 2 + v * l / 2,
                t.at - u * d / 2 + v * l / 2 + up * 2.3,
                t.at - u * d / 2 - v * l / 2 + up * 2.3
            )
            for s: Float in [-1, 1] { quad(
                t.at - u * d / 2 + v * s * l / 2,
                t.at + u * d / 2 + v * s * l / 2,
                t.at + u * d / 2 + v * s * l / 2 + up * 2.3,
                t.at - u * d / 2 + v * s * l / 2 + up * 2.3
            ) }
            goal = .solid
        case .buffer:
            tone = .side; box(t.at - up * 0.1, P(0.9, 0.5, 0.75), turn: t.turn); tone = .machine; box(
                t.at + up * 0.65,
                P(0.25, 2.4, 0.35),
                turn: t.turn,
                bottom: true
            )
        }
    }

    /// What its clocks show.
    var clock = (hour: 10, minute: 8)
    var isFilm = false
    /// A clock: a white face to both sides, its marks and hands.
    private mutating func disc(_ at: P, _ n: P, _ r: Float) {
        let side = simd_cross(P(0, 0, 1), n), k = 20
        for s: Float in [-1, 1] {
            tone = .face
            let m = at + n * s * 0.07, c = corner(m, n * s),
                ring = (0 ..< k).map { i -> UInt32 in let a = Float(i) / Float(k) * 2 * .pi; return corner(
                    m + (side * cos(a) + P(0, 0, sin(a))) * r,
                    n * s
                ) }
            for i in 0 ..< k { triangle(c, ring[i], ring[(i + 1) % k]) }
            tone = .ink
            func hand(_ degrees: Float, _ from: Float, _ to: Float, _ w: Float) {
                let a = degrees * .pi / 180, d = side * s * sin(a) + P(0, 0, cos(a)), e = simd_cross(d, n) * w / 2,
                    o = at + n * s * 0.078
                quad(o + d * from - e, o + d * to - e, o + d * to + e, o + d * from + e)
            }
            for i in 0 ..< 12 { hand(Float(i) * 30, r * 0.8, r * 0.95, 0.035) }
            hand((Float(clock.hour) + Float(clock.minute) / 60) * 30, -0.05, r * 0.6, 0.05); hand(
                Float(clock.minute) * 6,
                -0.05,
                r * 0.88,
                0.04
            )
        }
        tone = .post
        for i in 0 ..<
            k
        { let a = Float(i) / Float(k) * 2 * .pi, b = Float(i + 1) / Float(k) * 2 * .pi, p = (side * cos(a) + P(
            0,
            0,
            sin(a)
        )) * r, q = (side * cos(b) + P(0, 0, sin(b))) * r; quad(
            at + p - n * 0.07,
            at + q - n * 0.07,
            at + q + n * 0.07,
            at + p + n * 0.07
        ) }
    }

    // MARK: Letters

    private func width(_ s: String, _ h: Float) -> Float {
        s.reduce(0) { $0 + (letters[$1]?.advance ?? 0.3) } * h
    }

    /// Words round `at`, along `right`, `h` metres high.
    private mutating func write(_ s: String, _ at: P, _ right: P, _ h: Float) {
        let old = (goal, tone); (goal, tone) = (.text, .face)
        defer { (goal, tone) = old }
        var x = -width(s, h) / 2
        let n = simd_cross(right, P(0, 0, 1))
        for c in s {
            guard let l = letters[c] else { x += 0.3 * h; continue }
            // (the letter's cell is 1.5 of its height each way, its foot at a quarter)
            let a = at + right * (x - 0.25 * h) - P(0, 0, h * 0.62),
                w = right * (l.u1 - l.u0) / max(1e-6, l.v1 - l.v0) * h * 1.5, t = P(
                    0,
                    0,
                    h * 1.5
                )
            let k = [
                corner(a, n, l.u0 * 32_000, l.v1 * 32_000),
                corner(a + w, n, l.u1 * 32_000, l.v1 * 32_000),
                corner(a + w + t, n, l.u1 * 32_000, l.v0 * 32_000),
                corner(a + t, n, l.u0 * 32_000, l.v0 * 32_000)
            ]
            triangle(k[0], k[1], k[2]); triangle(k[0], k[2], k[3])
            x += l.advance * h
        }
    }

    // MARK: Pieces

    /// The solid triangles of each piece.
    func cells() -> [[Int32]] {
        guard !solid.isEmpty else { return [] }
        let size = WorldStationMesh.piece / step
        var low = SIMD2<Float>(repeating: .infinity), high = -low
        func middle(_ s: Solid) -> SIMD2<Float> {
            let a = vertices[Int(s.a)], b = vertices[Int(s.b)],
                c = vertices[Int(s.c)]; return SIMD2(
                    Float(a.x) + Float(b.x) + Float(c.x),
                    Float(a.y) + Float(b.y) + Float(c.y)
                ) / 3
        }
        for s in solid { let m = middle(s); low = simd_min(low, m); high = simd_max(high, m) }
        // Along the longer side only: a station is long, not deep.
        let isWide = high.x - low.x >= high.y - low.y, from = isWide ? low.x : low.y, all = max(
            1,
            (isWide ? high.x - low.x : high.y - low.y)
        ), n = max(1, min(10, Int((all / size).rounded())))
        var out = [[Int32]](repeating: [], count: n)
        var next = 0
        for (i, s) in solid.enumerated() {
            while next < keyed.count, keyed[next].solids.upperBound <= i { next += 1 }
            if next < keyed.count, keyed[next].solids.contains(i) { continue }
            let m = middle(s)
            out[min(n - 1, Int(((isWide ? m.x : m.y) - from) / all * Float(n)))].append(Int32(i))
        }
        return out + keyed.map { $0.solids.map(Int32.init) }
    }
}
