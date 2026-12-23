import Foundation
import simd

/// What a face of a station is made of: a tone of the drawn map, light and dark (`StationShader`'s table has the same order).
nonisolated enum StationTone: UInt8, Sendable, CaseIterable {
    case platform, side, bed, bridge, rail, post, roof, wall, step, well, sign, ink, face, machine, wood, glass, wire, belt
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
        var spans = [Range<Int>](repeating: 0..<0, count: 3)
        /// Not 0: only this surveyed building, which a landmark may stand for.
        var key: UInt64 = 0
    }

    var step: Float
    var vertices: [StationVertex] = [], indices: [UInt32] = [], pieces: [Piece] = [], mouths: [StationMouth] = []
    /// Only near by: the insides of wells, the ends of tracks, letters, glass, wires (corners of `vertices`, three a triangle; wires are in fours of two ends).
    var wells = 0..<0, tails = 0..<0, letters = 0..<0, glass = 0..<0, wires = 0..<0
    /// Roofs that are sheets, from anywhere.
    var panes = 0..<0
    var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)

    var bytes: Int { vertices.count * MemoryLayout<StationVertex>.stride + indices.count * 4 + mouths.count * MemoryLayout<StationMouth>.stride }
    func triangles(_ l: StationLevel) -> Int { pieces.reduce(0) { $0 + $1.spans[l.rawValue].count / 3 } }

    static let piece: Float = 110

    init(_ plan: WorldStationPlan, reach: Float, letters: [Character: StationLetter] = [:], apart: Set<UInt64> = []) {
        step = max(0.02, reach / 32_000)
        var b = Builder(step: step, letters: letters)
        b.apart = apart
        b.build(plan)

        let (cells, cellKeys) = b.cells()
        let nCells = cells.count
        pieces = (0..<nCells).map { Piece(key: cellKeys[$0]) }
        indices.reserveCapacity(b.solid.count * 6 + b.wells.count + b.tails.count + b.text.count + b.glass.count + b.wires.count + b.panes.count)

        b.vertices.withUnsafeBufferPointer { vP in
            b.solid.withUnsafeBufferPointer { sP in
                for l in 0..<3 {
                    let mask: UInt8 = 1 << UInt8(l)
                    let trackBounds = (l == 0 || l == 2)
                    for i in 0..<nCells {
                        let start = indices.count
                        let c = cells[i]
                        var pLow = pieces[i].low, pHigh = pieces[i].high
                        for t in c {
                            let s = sP[Int(t)]
                            if s.levels & mask != 0 {
                                indices.append(s.a); indices.append(s.b); indices.append(s.c)
                                if trackBounds {
                                    let va = vP[Int(s.a)], vb = vP[Int(s.b)], vc = vP[Int(s.c)]
                                    let pa = SIMD3(Float(va.x), Float(va.y), Float(va.z)) * step
                                    let pb = SIMD3(Float(vb.x), Float(vb.y), Float(vb.z)) * step
                                    let pc = SIMD3(Float(vc.x), Float(vc.y), Float(vc.z)) * step
                                    pLow = simd_min(pLow, simd_min(pa, simd_min(pb, pc)))
                                    pHigh = simd_max(pHigh, simd_max(pa, simd_max(pb, pc)))
                                }
                            }
                        }
                        pieces[i].spans[l] = start..<indices.count
                        if trackBounds { pieces[i].low = pLow; pieces[i].high = pHigh }
                    }
                }
            }
        }
        func put(_ list: [UInt32]) -> Range<Int> { let s = indices.count; indices.append(contentsOf: list); return s..<indices.count }
        (wells, tails, self.letters, glass, wires, panes) = (put(b.wells), put(b.tails), put(b.text), put(b.glass), put(b.wires), put(b.panes))
        (vertices, mouths) = (b.vertices, b.mouths)
        var mLow = SIMD3<Float>(repeating: .infinity), mHigh = -mLow
        vertices.withUnsafeBufferPointer { vP in
            for i in 0..<vP.count {
                let v = vP[i]
                let p = SIMD3(Float(v.x), Float(v.y), Float(v.z)) * step
                mLow = simd_min(mLow, p); mHigh = simd_max(mHigh, p)
            }
        }
        (low, high) = (mLow, mHigh)
    }
}

/// Makes the triangles.
private nonisolated struct Builder {
    typealias P = SIMD3<Float>
    struct Solid { var a: UInt32, b: UInt32, c: UInt32, levels: UInt8 }
    static let near: UInt8 = 1, middle: UInt8 = 2, far: UInt8 = 4, all: UInt8 = 7

    let step: Float, invStep: Float, letters: [Character: StationLetter]
    var vertices: [StationVertex] = [], solid: [Solid] = [], mouths: [StationMouth] = []
    var wells: [UInt32] = [], tails: [UInt32] = [], text: [UInt32] = [], glass: [UInt32] = [], wires: [UInt32] = [], panes: [UInt32] = []
    /// The buildings a landmark may stand for: pieces of their own.
    /// Stops of trams and buses, which have no tracks of their own.
    var inStreet = false
    var apart: Set<UInt64> = [], keyed: [(key: UInt64, solids: Range<Int>)] = []
    /// Where new faces go, and for which levels.
    enum Goal { case solid, well, tail, text, glass, wire, pane }
    var goal = Goal.solid, levels = Builder.all
    /// What new corners get.
    var tone = StationTone.wall, shade: Float = 1, foot: Float?, share: Float = 1

    /// Precomputed unit circles for posts (4, 6, 10 sides).
    private static let post4: [P] = (0..<4).map { let a = Float($0) / 4 * (2 * .pi); return P(cos(a), sin(a), 0) }
    private static let post6: [P] = (0..<6).map { let a = Float($0) / 6 * (2 * .pi); return P(cos(a), sin(a), 0) }
    private static let post10: [P] = (0..<10).map { let a = Float($0) / 10 * (2 * .pi); return P(cos(a), sin(a), 0) }

    init(step: Float, letters: [Character: StationLetter]) {
        (self.step, self.invStep, self.letters) = (step, 1.0 / step, letters)
    }

    // MARK: Faces

    @inline(__always) static func small(_ v: Float) -> Int16 { Int16(max(-32_767.0, min(32_767.0, v.rounded()))) }
    @inline(__always) static func byte(_ x: Float) -> Int8 { Int8(max(-127.0, min(127.0, (x * 127).rounded()))) }

    @inline(__always) mutating func corner(_ p: P, _ n: P, _ u: Float = 0, _ v: Float? = nil) -> UInt32 {
        let idx = UInt32(vertices.count)
        let vv = v ?? (p.z - (foot ?? p.z - 100)) * 32
        vertices.append(StationVertex(
            x: Self.small(p.x * invStep), y: Self.small(p.y * invStep), z: Self.small(p.z * invStep),
            tone: tone.rawValue, shade: UInt8(max(0.0, min(255.0, shade * 255))),
            nx: Self.byte(n.x), ny: Self.byte(n.y), nz: Self.byte(n.z),
            share: Self.byte(share), u: Self.small(u), v: Self.small(vv)
        ))
        return idx
    }

    @inline(__always) mutating func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
        switch goal {
        case .solid: solid.append(Solid(a: a, b: b, c: c, levels: levels))
        case .well: wells.append(a); wells.append(b); wells.append(c)
        case .tail: tails.append(a); tails.append(b); tails.append(c)
        case .text: text.append(a); text.append(b); text.append(c)
        case .glass: glass.append(a); glass.append(b); glass.append(c)
        case .wire: wires.append(a); wires.append(b); wires.append(c)
        case .pane: panes.append(a); panes.append(b); panes.append(c)
        }
    }

    @inline(__always) mutating func quad(_ a: P, _ b: P, _ c: P, _ d: P, u: Float = 0) {
        let m = simd_cross(c - a, d - b), l2 = simd_length_squared(m)
        guard l2 > 1e-10 else { return }
        let n = m / l2.squareRoot(), i = corner(a, n, u), j = corner(b, n, u), k = corner(c, n, u), m2 = corner(d, n, u)
        triangle(i, j, k); triangle(i, k, m2)
    }

    /// The same with where the face looks at each of its corners: round.
    @inline(__always) mutating func quad(_ a: P, _ b: P, _ c: P, _ d: P, _ na: P, _ nb: P, _ nc: P, _ nd: P) {
        let i = corner(a, na), j = corner(b, nb), k = corner(c, nc), l = corner(d, nd)
        triangle(i, j, k); triangle(i, k, l)
    }

    /// A box round `at` (the middle of its foot): `x` along `turn`, `y` across. Zero array allocations.
    mutating func box(_ at: P, _ size: P, turn: Float = 0, top: Bool = true, bottom: Bool = false) {
        let ct = cos(turn), st = sin(turn)
        let u = P(ct, st, 0) * (size.x * 0.5), w = P(-st, ct, 0) * (size.y * 0.5), h = P(0, 0, size.z)
        let c0 = at - u - w, c1 = at + u - w, c2 = at + u + w, c3 = at - u + w
        quad(c0, c1, c1 + h, c0 + h)
        quad(c1, c2, c2 + h, c1 + h)
        quad(c2, c3, c3 + h, c2 + h)
        quad(c3, c0, c0 + h, c3 + h)
        if top { quad(c0 + h, c1 + h, c2 + h, c3 + h) }
        if bottom { quad(c3, c2, c1, c0) }
    }

    /// A round post, its shade round. Zero array allocations.
    mutating func post(_ at: P, _ height: Float, radius: Float, sides: Int = 6) {
        let h = P(0, 0, height)
        let first = UInt32(vertices.count)
        if sides == 6 || sides == 10 || sides == 4 {
            let tbl = sides == 6 ? Self.post6 : (sides == 10 ? Self.post10 : Self.post4)
            for i in 0..<sides {
                let n = tbl[i], p = at + n * radius
                _ = corner(p, n); _ = corner(p + h, n)
            }
        } else {
            let stepA = (2 * Float.pi) / Float(sides)
            for i in 0..<sides {
                let a = Float(i) * stepA, n = P(cos(a), sin(a), 0), p = at + n * radius
                _ = corner(p, n); _ = corner(p + h, n)
            }
        }
        for i in 0..<sides {
            let a0 = first &+ UInt32(i &* 2), a1 = a0 &+ 1
            let j = i + 1 < sides ? i + 1 : 0
            let b0 = first &+ UInt32(j &* 2), b1 = b0 &+ 1
            triangle(a0, b0, b1); triangle(a0, b1, a1)
        }
    }

    /// A bar from one point to another. Zero array allocations.
    mutating func bar(_ a: P, _ b: P, _ thick: Float) {
        let d = simd_normalize(b - a)
        let side = abs(d.z) > 0.95 ? P(1, 0, 0) : simd_normalize(simd_cross(d, P(0, 0, 1)))
        let up = simd_cross(side, d), h = thick * 0.5
        let sh = side * h, uh = up * h
        let c0 = -sh - uh, c1 = sh - uh, c2 = sh + uh, c3 = -sh + uh
        quad(a + c0, b + c0, b + c1, a + c1)
        quad(a + c1, b + c1, b + c2, a + c2)
        quad(a + c2, b + c2, b + c3, a + c3)
        quad(a + c3, b + c3, b + c0, a + c0)
    }

    // MARK: A station

    mutating func build(_ s: WorldStationPlan) {
        inStreet = s.tracks.isEmpty
        let estVerts = s.tracks.reduce(0) { $0 + $1.line.count * 24 }
            + s.platforms.reduce(0) { $0 + $1.corners.count * 2 }
            + s.bodies.reduce(0) { $0 + $1.corners.count + $1.columns.count * 32 }
            + s.masts.count * 80 + s.things.count * 64 + 256
        vertices.reserveCapacity(estVerts)
        solid.reserveCapacity(estVerts)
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
        let n = line.count
        return [P](unsafeUninitializedCapacity: n) { dst, used in
            line.withUnsafeBufferPointer { lp in
                @inline(__always) func side(_ a: Int, _ b: Int) -> SIMD2<Float> {
                    let dx = lp[b].x - lp[a].x, dy = lp[b].y - lp[a].y
                    let l2 = dx * dx + dy * dy
                    return l2 > 1e-8 ? SIMD2(-dy, dx) / l2.squareRoot() : .zero
                }
                for i in 0..<n {
                    let a = i > 0 ? side(i - 1, i) : side(i, i + 1)
                    let b = i + 1 < n ? side(i, i + 1) : a
                    let m = a + b, l = simd_length(m)
                    if l > 0.3 {
                        let nn = m / l
                        dst[i] = P(nn / max(0.5, simd_dot(nn, b)), 0)
                    } else {
                        dst[i] = P(a, 0)
                    }
                }
            }
            used = n
        }
    }

    static func lengths(_ line: [P]) -> [Float] {
        let n = line.count
        guard n > 0 else { return [] }
        return [Float](unsafeUninitializedCapacity: n) { dst, used in
            line.withUnsafeBufferPointer { lp in
                dst[0] = 0
                var acc: Float = 0
                for i in 1..<n {
                    acc += simd_distance(lp[i], lp[i - 1])
                    dst[i] = acc
                }
            }
            used = n
        }
    }

    /// The bed as a ribbon with sleepers and rails painted on; near by, real rails lie on it.
    mutating func track(_ t: WorldStationPlan.Track) {
        guard t.line.count > 1 else { return }
        let fade: Float = 48, d = Self.lengths(t.line), all = d[d.count - 1]
        func cut(_ at: Float) -> P {
            var i = 0
            while i < d.count && d[i] < at { i += 1 }
            guard i < d.count && i > 0 else { return t.line[0] }
            let frac = (at - d[i - 1]) / max(1e-4, d[i] - d[i - 1])
            return simd_mix(t.line[i - 1], t.line[i], P(repeating: frac))
        }
        let from = t.fades.0 ? min(fade, all * 0.5) : 0, to = t.fades.1 ? max(all - fade, all * 0.5) : all
        func part(_ a: Float, _ b: Float) -> [P] {
            var res: [P] = []
            res.reserveCapacity(t.line.count)
            res.append(cut(a))
            for idx in 0..<t.line.count {
                let di = d[idx]
                if di > a + 0.05 && di < b - 0.05 { res.append(t.line[idx]) }
            }
            res.append(b >= all ? t.line[t.line.count - 1] : cut(b))
            return res
        }
        if from > 0 { goal = .tail; ribbon(part(0, from), t, start: 0) { $0 / from }; goal = .solid }
        if to < all { goal = .tail; ribbon(part(to, all), t, start: to) { 1 - $0 / (all - to) }; goal = .solid }
        let line = part(from, to)
        guard line.count > 1, to - from > 0.5 else { return }
        levels = Self.all
        ribbon(line, t, start: from) { _ in 1 }
        // rails
        levels = Self.near; tone = .rail; shade = 1; foot = nil
        let w = Self.across(line), half = t.gauge * 0.5 + 0.036
        let up = P(0, 0, 0.01), h = P(0, 0, 0.15)
        for s: Float in [-1, 1] {
            let hs = half * s
            for i in 1..<line.count {
                let a = line[i - 1] + w[i - 1] * hs + up, b = line[i] + w[i] * hs + up
                let x = w[i - 1] * 0.036, y = w[i] * 0.036
                quad(a - x, b - y, b + y, a + x)
                if !t.inStreet {
                    quad(a - x - h, b - y - h, b - y, a - x)
                    quad(a + x, b + y, b + y - h, a + x - h)
                }
            }
        }
        if t.rack {
            let upR = P(0, 0, 0.03), hR = P(0, 0, 0.16)
            for i in 1..<line.count {
                let a = line[i - 1] + upR, b = line[i] + upR, x = w[i - 1] * 0.05, y = w[i] * 0.05
                quad(a - x, b - y, b + y, a + x)
                quad(a - x - hR, b - y - hR, b - y, a - x)
                quad(a + x, b + y, b + y - hR, a + x - hR)
            }
        }
        for r in t.wires {
            let a = max(from, r.lowerBound), b = min(to, r.upperBound)
            if b - a > 5 { let l = part(a, b); wire(l) }
        }
        levels = Self.all
    }

    mutating func ribbon(_ line: [P], _ t: WorldStationPlan.Track, start: Float, _ share: (Float) -> Float) {
        let w = Self.across(line), d = Self.lengths(line)
        let half = t.gauge * 0.5 + 0.036, top = t.gauge * 0.5 + (t.gauge > 1.2 ? 1.02 : 0.75)
        let out = top + (t.onBridge ? 0.05 : 0.7), up = P(0, 0, 1)
        let bedDrop = P(0, 0, t.inStreet ? 0.015 : 0.16)
        let low = P(0, 0, t.inStreet ? 0.3 : t.onBridge ? 0.75 : 0.4)
        let mainTone: StationTone = t.inStreet ? .street : .track
        let vAcross = top / half * 512
        shade = 1; foot = nil

        // Stream previous row tuple directly — ZERO nested [[UInt32]] array allocations!
        var prev: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0, 0)
        for i in 0..<line.count {
            let bed = line[i] - bedDrop
            let u = (start + d[i]).truncatingRemainder(dividingBy: 960) * 32
            let wi = w[i], wt = wi * top, wo = wi * out
            self.share = share(d[i])
            tone = mainTone
            let r0 = corner(bed - wt, up, u, -vAcross)
            let r1 = corner(bed + wt, up, u, vAcross)
            tone = .bed
            let n = simd_normalize(wi)
            let nL = simd_normalize(up - n * 0.7), nR = simd_normalize(up + n * 0.7)
            let r2 = corner(bed - wt, nL)
            let r3 = corner(bed - wo - low, nL)
            let r4 = corner(bed + wt, nR)
            let r5 = corner(bed + wo - low, nR)
            if i > 0 {
                triangle(prev.1, r1, r0); triangle(prev.1, r0, prev.0)
                triangle(prev.3, r3, r2); triangle(prev.3, r2, prev.2)
                triangle(prev.4, r4, r5); triangle(prev.4, r5, prev.5)
            }
            prev = (r0, r1, r2, r3, r4, r5)
        }
        self.share = 1
        if t.onBridge {
            tone = .bridge
            let drop = P(0, 0, 0.35), h = P(0, 0, 0.9), h35 = h * 0.35
            for i in 1..<line.count {
                let a = line[i - 1] - drop, b = line[i] - drop, x = w[i - 1] * out, y = w[i] * out
                quad(a - x - h, b - y - h, b - y + h35, a - x + h35)
                quad(a + x + h35, b + y + h35, b + y - h, a + x - h)
                quad(a + x - h, b + y - h, b - y - h, a - x - h)
            }
        }
    }

    /// Ballast from track to track.
    mutating func bed(_ b: WorldStationPlan.Bed) {
        (tone, shade, foot, levels) = (.bed, 1, nil, Self.all)
        let base = UInt32(vertices.count), up = P(0, 0, 1)
        for p in b.points { _ = corner(p, up) }
        var t = 0
        while t + 2 < b.corners.count {
            triangle(base &+ UInt32(b.corners[t]), base &+ UInt32(b.corners[t + 1]), base &+ UInt32(b.corners[t + 2]))
            t += 3
        }
    }

    /// Contact wire and its carrier, drawn at least a hair wide.
    mutating func wire(_ line: [P]) {
        goal = .wire; tone = .wire
        defer { goal = .solid }
        for h: Float in [5.5, 6.8] {
            let hz = P(0, 0, h)
            for i in 1..<line.count {
                let a = line[i - 1] + hz, b = line[i] + hz, d = simd_normalize(b - a)
                let c0 = corner(a, d, 0, -1), c1 = corner(b, d, 0, -1), c2 = corner(b, d, 0, 1), c3 = corner(a, d, 0, 1)
                triangle(c0, c1, c2); triangle(c0, c2, c3)
            }
        }
    }

    mutating func platform(_ p: WorldStationPlan.Platform) {
        let deep = p.over + 0.9, up = P(0, 0, 1)
        (tone, shade, foot, levels) = (.platform, 1, nil, Self.all)
        let base = UInt32(vertices.count)
        for ring in p.rings { for q in ring { _ = corner(q, up) } }
        var t = 0
        while t + 2 < p.corners.count {
            triangle(base &+ UInt32(p.corners[t]), base &+ UInt32(p.corners[t + 1]), base &+ UInt32(p.corners[t + 2]))
            t += 3
        }
        let ringSign: Float = p.rings.first.map(inside) ?? 1
        let lip = P(0, 0, 0.16)
        var at = 0
        var outBuf: [P] = []
        for (r, ring) in p.rings.enumerated() {
            let n = ring.count
            guard n > 0 else { continue }
            let turn = inside(ring) * (r == 0 ? 1 : -1)
            outBuf.removeAll(keepingCapacity: true); outBuf.reserveCapacity(n)
            for i in 0..<n {
                let d = ring[i + 1 < n ? i + 1 : 0] - ring[i]
                let w = P(d.y, -d.x, 0)
                outBuf.append(w * (turn / max(1e-4, simd_length(w))))
            }
            @inline(__always) func round(_ i: Int, _ other: Int) -> P {
                let oi = outBuf[i], oo = outBuf[other]
                return simd_dot(oi, oo) > 0.7 ? simd_normalize(oi + oo) : oi
            }
            for i in 0..<n {
                let nextI = i + 1 < n ? i + 1 : 0
                let prevI = i > 0 ? i - 1 : n - 1
                let a = ring[i], b = ring[nextI]
                let beside = at + i < p.kerbs.count && p.kerbs[at + i]
                let h = P(0, 0, beside ? min(deep, p.deep) : p.deep)
                let x = round(i, prevI), y = round(i, nextI)
                (tone, foot, shade) = (.side, nil, 1)
                let c0 = a + x * 0.04, d0 = b + y * 0.04, c = c0 - up * 0.04, d = d0 - up * 0.04
                levels = Self.near
                quad(c, d, b, a, x, y, up, up)
                if beside {
                    let e = a - x * 0.12, f = b - y * 0.12
                    quad(c0 - lip, d0 - lip, d, c, x, y, y, x)
                    shade = 0.75
                    quad(e - lip, f - lip, d0 - lip, c0 - lip)
                    quad(e - h, f - h, f - lip, e - lip, x, y, y, x)
                    shade = 1
                } else {
                    quad(c0 - h, d0 - h, d, c, x, y, y, x)
                }
                levels = Self.middle | Self.far
                quad(a - h, b - h, b, a, x, y, y, x)
            }
            at += n
        }
        line(p, turn: ringSign)
        levels = Self.all
    }

    private func inside(_ ring: [P]) -> Float {
        var sum: Float = 0
        let n = ring.count
        for i in 0..<n {
            let a = ring[i], b = ring[i + 1 < n ? i + 1 : 0]
            sum += a.x * b.y - b.x * a.y
        }
        return sum >= 0 ? 1 : -1
    }

    /// The safety line: a ribbon along the edges with a track, the line painted on it. It bends with them.
    private mutating func line(_ p: WorldStationPlan.Platform, turn: Float) {
        guard let ring = p.rings.first, ring.count > 2 else { return }
        let n = ring.count, wide: Float = 1.15, broad = inStreet ? 0.55 : wide, up = P(0, 0, 1), lift = P(0, 0, 0.012), vWide = wide * 512
        @inline(__always) func inward(_ i: Int) -> P {
            let a = ring[i], b = ring[i + 1 < n ? i + 1 : 0]
            let dx = b.x - a.x, dy = b.y - a.y, l = max(1e-4, (dx * dx + dy * dy).squareRoot())
            return P(-dy / l, dx / l, 0) * turn
        }
        (tone, levels, shade, foot) = (.kerb, Self.near, 1, nil)
        for i in 0..<n where p.kerbs[i] {
            let here = inward(i), j = i + 1 < n ? i + 1 : 0
            @inline(__always) func joint(_ other: Int) -> P {
                guard p.kerbs[other] else { return here }
                let m = here + inward(other), l = simd_length(m)
                return l < 0.5 ? here : m / l / max(0.6, simd_dot(m / l, here))
            }
            let a = ring[i] + lift, b = ring[j] + lift
            let x = joint(i > 0 ? i - 1 : n - 1) * broad, y = joint(j) * broad
            let c0 = corner(a, up, 0, 0), c1 = corner(b, up, 0, 0), c2 = corner(b + y, up, 0, vWide), c3 = corner(a + x, up, 0, vWide)
            triangle(c0, c1, c2); triangle(c0, c2, c3)
        }
    }

    mutating func body(_ b: WorldStationPlan.Body) {
        let first = solid.count
        defer { if apart.contains(b.key) { keyed.append((b.key, first..<solid.count)) } }
        let house = b.kind == .house
        var ground = Float.infinity
        for p in b.points { if p.z < ground { ground = p.z } }
        let isSheet = b.kind == .glass || b.kind == .roof || b.kind == .skylight
        let shades = b.kind == .glass || b.kind == .roof
        if house {
            foot = ground
        } else if isSheet {
            foot = b.columns.isEmpty ? ground : b.columns.map(\.z).sorted()[b.columns.count / 2]
        } else {
            foot = nil
        }
        shade = 1
        if isSheet && !apart.contains(b.key) { goal = .pane }
        let vOverride: Float? = isSheet && !shades ? 0 : nil
        let roundNormals = Self.round(b)
        var i = 0
        while i + 2 < b.corners.count {
            let t0 = b.points[Int(b.corners[i])], t1 = b.points[Int(b.corners[i + 1])], t2 = b.points[Int(b.corners[i + 2])]
            let m = simd_cross(t1 - t0, t2 - t0), l2 = simd_length_squared(m)
            if l2 > 1e-10 {
                let l = l2.squareRoot(), n = m / l
                tone = isSheet ? .pane : abs(n.z) > 0.3 ? .roof : (b.kind == .hall && max(t0.z, max(t1.z, t2.z)) - min(t0.z, min(t1.z, t2.z)) < 2.5 ? .bridge : .wall)
                levels = l < 0.5 ? Self.near : (l < 5 ? Self.near | Self.middle : Self.all)
                triangle(corner(t0, roundNormals[i], 0, vOverride), corner(t1, roundNormals[i + 1], 0, vOverride), corner(t2, roundNormals[i + 2], 0, vOverride))
            }
            i += 3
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
        let cCount = b.corners.count, fCount = cCount / 3, pCount = b.points.count
        guard cCount > 0, pCount > 0 else { return [] }
        var faces = [P](repeating: .zero, count: fCount)
        var faceLens = [Float](repeating: 0, count: fCount)
        var from = [Int32](repeating: 0, count: pCount + 1)
        b.points.withUnsafeBufferPointer { ptsP in
            b.corners.withUnsafeBufferPointer { corP in
                faces.withUnsafeMutableBufferPointer { fP in
                    faceLens.withUnsafeMutableBufferPointer { flP in
                        from.withUnsafeMutableBufferPointer { frP in
                            for fi in 0..<fCount {
                                let base = fi &* 3
                                let c0 = Int(corP[base]), c1 = Int(corP[base + 1]), c2 = Int(corP[base + 2])
                                frP[c0 + 1] &+= 1; frP[c1 + 1] &+= 1; frP[c2 + 1] &+= 1
                                let o = ptsP[c0], n = simd_cross(ptsP[c1] - o, ptsP[c2] - o)
                                fP[fi] = n
                                flP[fi] = simd_length(n)
                            }
                            for i in 0..<pCount { frP[i + 1] &+= frP[i] }
                        }
                    }
                }
            }
        }
        var next = from
        var at = [Int32](repeating: 0, count: cCount)
        b.corners.withUnsafeBufferPointer { corP in
            next.withUnsafeMutableBufferPointer { nxP in
                at.withUnsafeMutableBufferPointer { atP in
                    for fi in 0..<fCount {
                        let base = fi &* 3, fi32 = Int32(fi)
                        let c0 = Int(corP[base]); atP[Int(nxP[c0])] = fi32; nxP[c0] &+= 1
                        let c1 = Int(corP[base + 1]); atP[Int(nxP[c1])] = fi32; nxP[c1] &+= 1
                        let c2 = Int(corP[base + 2]); atP[Int(nxP[c2])] = fi32; nxP[c2] &+= 1
                    }
                }
            }
        }
        return [P](unsafeUninitializedCapacity: cCount) { dst, used in
            let dP = dst.baseAddress!
            b.corners.withUnsafeBufferPointer { corP in
                faces.withUnsafeBufferPointer { fP in
                    faceLens.withUnsafeBufferPointer { flP in
                        from.withUnsafeBufferPointer { frP in
                            at.withUnsafeBufferPointer { atP in
                                for fi in 0..<fCount {
                                    let own = fP[fi], l = flP[fi]
                                    let base = fi &* 3
                                    if l <= 1e-5 {
                                        dP[base] = P(0, 0, 1); dP[base + 1] = P(0, 0, 1); dP[base + 2] = P(0, 0, 1)
                                        continue
                                    }
                                    let thresh = 0.92 * l
                                    for k in 0..<3 {
                                        let ci = Int(corP[base + k])
                                        let s = Int(frP[ci]), e = Int(frP[ci + 1])
                                        var sum = P()
                                        var j = s
                                        while j < e {
                                            let adj = Int(atP[j])
                                            let f = fP[adj]
                                            if simd_dot(f, own) > thresh * flP[adj] { sum += f }
                                            j += 1
                                        }
                                        dP[base + k] = simd_normalize(sum)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            used = cCount
        }
    }

    mutating func flight(_ f: WorldStationPlan.Flight) {
        guard f.line.count > 1, let top = f.line.first, let low = f.line.last else { return }
        if f.isWell { well(f, top, low); return }
        let w = Self.across(f.line), d = Self.lengths(f.line), dLast = max(d[d.count - 1], 0.1)
        (tone, shade, foot) = (.step, 1, nil)
        let h = P(0, 0, 0.45), halfW = f.width * 0.5
        for i in 1..<f.line.count {
            let a = f.line[i - 1], b = f.line[i], x = w[i - 1] * halfW, y = w[i] * halfW
            levels = f.kind == .ramp ? Self.all : Self.middle | Self.far
            quad(a - x, b - y, b + y, a + x)
            levels = Self.all; tone = .side
            quad(a - x - h, b - y - h, b - y, a - x)
            quad(a + x, b + y, b + y - h, a + x - h)
            quad(a + x - h, b + y - h, b - y - h, a - x - h)
            tone = .step
            if f.kind != .ramp {
                levels = Self.near
                let n = max(1, Int((Float(f.steps) * (d[i] - d[i - 1]) / dLast).rounded()))
                steps(a, b, x, y, min(n, 120))
            }
            levels = Self.near | Self.middle
            rails(a, b, x, y)
        }
        levels = Self.all
    }

    /// Treads and risers from `a` down to `b`.
    private mutating func steps(_ a: P, _ b: P, _ x: P, _ y: P, _ n: Int, well: Float = 0) {
        let invN = 1.0 / Float(n)
        for k in 0..<n {
            let s = Float(k) * invN, e = Float(k + 1) * invN
            let p = simd_mix(a, b, P(repeating: s)), q = simd_mix(a, b, P(repeating: e))
            let m = simd_mix(x, y, P(repeating: s)), o = simd_mix(x, y, P(repeating: e))
            let flat = P(q.x, q.y, p.z)
            quad(p - m, flat - o, flat + o, p + m, u: well)
            quad(flat - o, q - o, q + o, flat + o, u: well)
        }
    }

    /// Handrails on posts on both sides.
    private mutating func rails(_ a: P, _ b: P, _ x: P, _ y: P) {
        let old = (tone, levels); tone = .post
        let up = P(0, 0, 1), n = max(1, Int(simd_distance(a, b) / 2.4)), invN = 1.0 / Float(n)
        for s: Float in [-1, 1] {
            let ax = a + x * s, by = b + y * s
            bar(ax + up, by + up, 0.05)
            levels = Self.near
            for k in 0...n {
                let p = simd_mix(ax, by, P(repeating: Float(k) * invN))
                bar(p, p + up, 0.04)
            }
            levels = old.1
        }
        (tone, levels) = old
    }

    /// A flight under the ground: steps between walls in a shaft, a parapet round its mouth.
    private mutating func well(_ f: WorldStationPlan.Flight, _ top: P, _ low: P) {
        let id = Float(mouths.count), along = SIMD2(low.x - top.x, low.y - top.y), run = simd_length(along)
        guard run > 1.5, mouths.count < 4000 else { return }
        let next = f.line.count > 2 ? f.line[1] : low, first = SIMD2(next.x - top.x, next.y - top.y)
        let straight = f.line.count == 2 || simd_dot(simd_normalize(first), along / run) > 0.985
        let end = straight ? low : next, d2 = SIMD2(end.x - top.x, end.y - top.y), l = simd_length(d2)
        guard l > 1.2 else { return }
        let u = d2 / l, w = P(-u.y, u.x, 0) * (f.width * 0.5), d = P(u, 0), fall = top.z - end.z
        let open = min(l, max(l * 0.62, l * min(1, 3.0 / max(fall, 0.5)))), mid = SIMD2(top.x, top.y) + u * (open * 0.5)
        mouths.append(StationMouth(middle: mid, along: u, half: SIMD2(open * 0.5, f.width * 0.5), height: top.z))
        (goal, shade, foot) = (.well, 1, nil)
        let bottom = P(end.x, end.y, end.z), floor = bottom + d * 3
        tone = .step
        if f.kind == .ramp { quad(top - w, bottom - w, bottom + w, top + w, u: id) }
        else { steps(top, bottom, w, w, min(60, max(2, Int(Float(f.steps) * l / run))), well: id) }
        tone = .platform; shade = 0.6
        quad(bottom - w, floor - w, floor + w, bottom + w, u: id)
        tone = .well; shade = 0.85
        let edge = top + d * open, h = P(0, 0, 1)
        for s: Float in [-1, 1] {
            let a = top + w * s, foot0 = bottom + w * s, back = P(floor.x, floor.y, end.z) + w * s, over = P(floor.x, floor.y, top.z - 0.4) + w * s
            quad(a - h * 0.02, foot0, P(foot0.x, foot0.y, top.z), a, u: id)
            quad(foot0, back, over, P(foot0.x, foot0.y, top.z), u: id)
        }
        let lip = P(edge.x, edge.y, top.z)
        quad(lip - w - h * 0.5, lip + w - h * 0.5, lip + w, lip - w, u: id)
        shade = 0.35
        quad(floor - w, floor + w, P(floor.x, floor.y, top.z) + w, P(floor.x, floor.y, top.z) - w, u: id)
        (goal, tone, shade, levels) = (.solid, .side, 1, Self.near | Self.middle)
        let a = top - w, b = top + w, c = lip + w, e = lip - w, angle = atan2(u.y, u.x), tall: Float = 1.05, thick: Float = 0.14
        let out = w / max(0.1, simd_length(w)) * (thick * 0.5)
        box((a + e) * 0.5 - out, P(open, thick, tall), turn: angle)
        box((b + c) * 0.5 + out, P(open, thick, tall), turn: angle)
        box((c + e) * 0.5 + d * (thick * 0.5), P(thick, f.width + thick * 2, tall), turn: angle)
        levels = Self.all
    }

    mutating func lift(_ l: WorldStationPlan.Lift) {
        let high = l.up > 0 ? l.up + 2.7 : 2.9, w: Float = 2.0, u = P(cos(l.turn), sin(l.turn), 0), v = P(-u.y, u.x, 0)
        (tone, shade, foot, levels) = (.post, 1, nil, Self.near | Self.middle)
        let hw = w * 0.5
        box(l.at - u * hw - v * hw, P(0.12, 0.12, high), turn: l.turn)
        box(l.at - u * hw + v * hw, P(0.12, 0.12, high), turn: l.turn)
        box(l.at + u * hw - v * hw, P(0.12, 0.12, high), turn: l.turn)
        box(l.at + u * hw + v * hw, P(0.12, 0.12, high), turn: l.turn)
        levels = Self.all; tone = .roof
        box(l.at + P(0, 0, high), P(w + 0.3, w + 0.3, 0.18), turn: l.turn, bottom: true)
        levels = Self.near | Self.middle; tone = .machine
        box(l.at, P(w - 0.3, w - 0.3, 0.12), turn: l.turn)
        (goal, tone) = (.glass, .glass)
        box(l.at + P(0, 0, 0.05), P(w, w, high - 0.05), turn: l.turn, top: false)
        goal = .solid; levels = Self.all
    }

    mutating func deck(_ d: WorldStationPlan.Deck) {
        guard d.line.count > 1 else { return }
        let w = Self.across(d.line), h = P(0, 0, 0.5), halfW = d.width * 0.5
        (shade, foot) = (1, nil)
        for i in 1..<d.line.count {
            let a = d.line[i - 1], b = d.line[i], x = w[i - 1] * halfW, y = w[i] * halfW
            (tone, levels) = (.platform, Self.all)
            quad(a - x, b - y, b + y, a + x)
            tone = .bridge
            quad(a - x - h, b - y - h, b - y, a - x)
            quad(a + x, b + y, b + y - h, a + x - h)
            quad(a + x - h, b + y - h, b - y - h, a - x - h)
            levels = Self.near | Self.middle
            rails(a, b, x, y)
        }
        levels = Self.all
    }

    mutating func mast(_ m: WorldStationPlan.Mast) {
        (tone, shade, foot, levels) = (.post, 1, nil, Self.near)
        let u = P(cos(m.turn), sin(m.turn), 0)
        box(m.at, P(0.2, 0.2, m.height + 0.5), turn: m.turn)
        if m.reach > 5 {
            let ur = u * m.reach, low = m.height - 0.1, high = m.height + 0.45
            bar(m.at + P(0, 0, low), m.at + ur + P(0, 0, low), 0.1)
            bar(m.at + P(0, 0, high), m.at + ur + P(0, 0, high), 0.1)
            let n = max(2, Int(m.reach / 1.6)), invN = 1.0 / Float(n)
            for i in 0..<n {
                let a = Float(i) * invN, b = Float(i + 1) * invN
                let zA = (i & 1) == 0 ? low : high, zB = (i & 1) == 0 ? high : low
                bar(m.at + ur * a + P(0, 0, zA), m.at + ur * b + P(0, 0, zB), 0.05)
            }
        } else if m.reach > 0 {
            let ur = u * m.reach
            bar(m.at + P(0, 0, 7.0), m.at + ur + P(0, 0, 6.8), 0.06)
            bar(m.at + P(0, 0, 5.6), m.at + ur + P(0, 0, 6.8), 0.06)
            bar(m.at + P(0, 0, 5.75), m.at + ur + P(0, 0, 5.55), 0.04)
        }
        levels = Self.all
    }

    mutating func thing(_ t: WorldStationPlan.Thing) {
        let u = P(cos(t.turn), sin(t.turn), 0), v = P(-u.y, u.x, 0), up = P(0, 0, 1)
        (shade, foot, levels, tone) = (1, nil, Self.near, .post)
        defer { levels = Self.all }
        func plate(_ at: P, _ wide: Float, _ tall: Float, _ words: String, letters h: Float) {
            tone = .sign
            box(at, P(0.1, wide, tall), turn: t.turn, bottom: true)
            let mid = at + up * (tall * 0.5), off = u * 0.056
            write(words, mid - off, -v, h)
            write(words, mid + off, v, h)
        }
        switch t.kind {
        case .number:
            post(t.at, 3.1, radius: 0.045); plate(t.at + up * 2.5, 0.75, 0.75, t.text, letters: t.text.count > 2 ? 0.3 : 0.46)
        case .stop:
            // The post of a bus or tram stop: a small sign at its top, along the street.
            post(t.at, 2.75, radius: 0.035); tone = .sign; box(t.at + up * 2.2, P(0.5, 0.05, 0.5), turn: t.turn, bottom: true)
            if !t.text.isEmpty {
                let lh: Float = t.text.count > 1 ? 0.22 : 0.32
                write(t.text, t.at - v * 0.03 + up * 2.45, u, lh)
                write(t.text, t.at + v * 0.03 + up * 2.45, -u, lh)
            }
        case .sector:
            post(t.at, 3.0, radius: 0.04); plate(t.at + up * 2.55, t.text.count > 1 ? 0.8 : 0.5, 0.5, t.text.replacingOccurrences(of: "|", with: " "), letters: 0.32)
        case .name:
            let wide = max(2.0, width(t.text, 0.3) + 0.5)
            let off = v * (wide * 0.5 - 0.15)
            post(t.at - off, 2.95, radius: 0.045); tone = .post
            post(t.at + off, 2.95, radius: 0.045); tone = .post
            plate(t.at + up * 2.35, wide, 0.6, t.text, letters: 0.3)
        case .clock:
            post(t.at, 3.0, radius: 0.045); tone = .face
            disc(t.at + up * 3.35, u, 0.36)
        case .machine: tone = .machine; box(t.at, P(0.55, 0.9, 1.95), turn: t.turn)
        case .bench:
            tone = .wood
            box(t.at + up * 0.42, P(0.42, 1.9, 0.06), turn: t.turn, bottom: true)
            box(t.at - u * 0.2 + up * 0.55, P(0.05, 1.9, 0.35), turn: t.turn, bottom: true)
            tone = .post
            box(t.at - v * 0.7, P(0.36, 0.06, 0.42), turn: t.turn)
            box(t.at + v * 0.7, P(0.36, 0.06, 0.42), turn: t.turn)
        case .shelter:
            let l = max(2, t.size), d: Float = 1.6
            let vl = v * (l * 0.5 - 0.05), ud = u * (d * 0.5 - 0.05)
            box(t.at - vl - ud, P(0.08, 0.08, 2.35), turn: t.turn)
            box(t.at - vl + ud, P(0.08, 0.08, 2.35), turn: t.turn)
            box(t.at + vl - ud, P(0.08, 0.08, 2.35), turn: t.turn)
            box(t.at + vl + ud, P(0.08, 0.08, 2.35), turn: t.turn)
            tone = .roof; levels = Self.near | Self.middle; box(t.at + up * 2.35, P(d + 0.4, l + 0.3, 0.12), turn: t.turn, bottom: true)
            (goal, tone) = (.glass, .glass)
            let uh = u * (d * 0.5), vh = v * (l * 0.5), up23 = up * 2.3
            quad(t.at - uh - vh, t.at - uh + vh, t.at - uh + vh + up23, t.at - uh - vh + up23)
            quad(t.at - uh - vh, t.at + uh - vh, t.at + uh - vh + up23, t.at - uh - vh + up23)
            quad(t.at - uh + vh, t.at + uh + vh, t.at + uh + vh + up23, t.at - uh + vh + up23)
            goal = .solid
        case .buffer:
            tone = .side; box(t.at - up * 0.1, P(0.9, 0.5, 0.75), turn: t.turn)
            tone = .machine; box(t.at + up * 0.65, P(0.25, 2.4, 0.35), turn: t.turn, bottom: true)
        }
    }

    private static let disc20: [(Float, Float)] = (0..<20).map { let a = Float($0) / 20 * (2 * .pi); return (cos(a), sin(a)) }

    /// The clock: a white face to both sides, its marks and hands at eight past ten.
    private mutating func disc(_ at: P, _ n: P, _ r: Float) {
        let side = simd_cross(P(0, 0, 1), n), k = 20
        for s: Float in [-1, 1] {
            tone = .face
            let ns = n * s, m = at + ns * 0.07, c = corner(m, ns)
            let first = UInt32(vertices.count)
            for i in 0..<k {
                let (ca, sa) = Self.disc20[i]
                _ = corner(m + (side * ca + P(0, 0, sa)) * r, ns)
            }
            for i in 0..<k { triangle(c, first &+ UInt32(i), first &+ UInt32(i + 1 < k ? i + 1 : 0)) }
            tone = .ink
            let o = at + ns * 0.078
            @inline(__always) func hand(_ degrees: Float, _ from: Float, _ to: Float, _ w: Float) {
                let a = degrees * (.pi / 180), d = side * (-s * sin(a)) + P(0, 0, cos(a)), e = simd_cross(d, n) * (w * 0.5)
                quad(o + d * from - e, o + d * to - e, o + d * to + e, o + d * from + e)
            }
            for i in 0..<12 { hand(Float(i) * 30, r * 0.8, r * 0.95, 0.035) }
            hand(304, -0.05, r * 0.6, 0.05); hand(48, -0.05, r * 0.88, 0.04)
        }
        tone = .post
        let n07 = n * 0.07
        for i in 0..<k {
            let (ca, sa) = Self.disc20[i], (cb, sb) = Self.disc20[i + 1 < k ? i + 1 : 0]
            let p = (side * ca + P(0, 0, sa)) * r, q = (side * cb + P(0, 0, sb)) * r
            quad(at + p - n07, at + q - n07, at + q + n07, at + p + n07)
        }
    }

    // MARK: Letters

    private func width(_ s: String, _ h: Float) -> Float {
        var sum: Float = 0
        for c in s { sum += letters[c]?.advance ?? 0.3 }
        return sum * h
    }

    /// Words round `at`, along `right`, `h` metres high.
    private mutating func write(_ s: String, _ at: P, _ right: P, _ h: Float) {
        let old = (goal, tone); (goal, tone) = (.text, .face)
        defer { (goal, tone) = old }
        var x = -width(s, h) * 0.5
        let n = simd_cross(right, P(0, 0, 1)), t = P(0, 0, h * 1.5), drop = P(0, 0, h * 0.62)
        for c in s {
            guard let l = letters[c] else { x += 0.3 * h; continue }
            let a = at + right * (x - 0.25 * h) - drop
            let w = right * ((l.u1 - l.u0) / max(1e-6, l.v1 - l.v0) * h * 1.5)
            let u0 = l.u0 * 32_000, u1 = l.u1 * 32_000, v0 = l.v0 * 32_000, v1 = l.v1 * 32_000
            let k0 = corner(a, n, u0, v1), k1 = corner(a + w, n, u1, v1), k2 = corner(a + w + t, n, u1, v0), k3 = corner(a + t, n, u0, v0)
            triangle(k0, k1, k2); triangle(k0, k2, k3)
            x += l.advance * h
        }
    }

    // MARK: Pieces

    /// The solid triangles of each piece, plus each piece's landmark key (0 for spatial buckets).
    func cells() -> ([[Int32]], [UInt64]) {
        guard !solid.isEmpty else { return ([], []) }
        let size = WorldStationMesh.piece * invStep
        let nSolid = solid.count
        var lowX = Float.infinity, lowY = Float.infinity, highX = -Float.infinity, highY = -Float.infinity
        vertices.withUnsafeBufferPointer { vP in
            solid.withUnsafeBufferPointer { sP in
                for i in 0..<nSolid {
                    let s = sP[i]
                    let a = vP[Int(s.a)], b = vP[Int(s.b)], c = vP[Int(s.c)]
                    let mx = Float(Int32(a.x) &+ Int32(b.x) &+ Int32(c.x)) * (1.0 / 3.0)
                    let my = Float(Int32(a.y) &+ Int32(b.y) &+ Int32(c.y)) * (1.0 / 3.0)
                    if mx < lowX { lowX = mx }; if mx > highX { highX = mx }
                    if my < lowY { lowY = my }; if my > highY { highY = my }
                }
            }
        }
        let isWide = (highX - lowX) >= (highY - lowY)
        let from = isWide ? lowX : lowY
        let all = max(1, isWide ? (highX - lowX) : (highY - lowY))
        let n = max(1, min(10, Int((all / size).rounded())))
        let scale = Float(n) / all
        var out = [[Int32]](repeating: [], count: n + keyed.count)
        var keys = [UInt64](repeating: 0, count: n + keyed.count)
        var next = 0
        vertices.withUnsafeBufferPointer { vP in
            solid.withUnsafeBufferPointer { sP in
                for i in 0..<nSolid {
                    while next < keyed.count && keyed[next].solids.upperBound <= i { next += 1 }
                    if next < keyed.count && keyed[next].solids.contains(i) { continue }
                    let s = sP[i]
                    let a = vP[Int(s.a)], b = vP[Int(s.b)], c = vP[Int(s.c)]
                    let m = isWide
                        ? Float(Int32(a.x) &+ Int32(b.x) &+ Int32(c.x)) * (1.0 / 3.0)
                        : Float(Int32(a.y) &+ Int32(b.y) &+ Int32(c.y)) * (1.0 / 3.0)
                    let bucket = min(n - 1, max(0, Int((m - from) * scale)))
                    out[bucket].append(Int32(i))
                }
            }
        }
        for (ki, k) in keyed.enumerated() {
            let slot = n + ki
            keys[slot] = k.key
            var list: [Int32] = []
            list.reserveCapacity(k.solids.count)
            for idx in k.solids { list.append(Int32(idx)) }
            out[slot] = list
        }
        return (out, keys)
    }
}
