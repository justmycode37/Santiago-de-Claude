import CoreLocation
import Foundation
import simd

/// The cableways of a neighbourhood: what they stand on, made of nothing but beams, and their ropes, made of straight pieces. The graphics chip makes the triangles of both (`CablewayShader`).
///
/// Known are each support's place, its kind and the height of the rope over it (`CablewayFile`). How stout a mast of that height is, how a crossarm looks and how far apart the ropes of one direction hang is as usual.
nonisolated struct CablewayMesh: Sendable {
    /// A straight bar from one place to another, thinner towards its end or not. 32 bytes; `CablewayShader` has the same.
    struct Beam: BitwiseCopyable, Sendable {
        /// Metres round `frame`'s middle, and above `base`.
        var ax: Float, ay: Float, az: Float, bx: Float, by: Float, bz: Float
        /// Half of its width and of its thickness, at both ends, in `fine`.
        var wideA: UInt8, thickA: UInt8, wideB: UInt8, thickB: UInt8
        /// Which way it is wide: 256 to half a circle, 0 east, 128 north. (As far as that is across it; the thickness is across both.)
        var turn: UInt8
        /// A `Tone`, and `near`, `tall`.
        var look: UInt8
        /// Metres its mast is seen from (`Mast.reach`): on the way there it fades.
        var reach: UInt16 = 0
        static let fine = 0.02
        /// Seen from near only: it gets thinner until there is nothing left. The same from further away: part of a large one.
        static let near: UInt8 = 128, tall: UInt8 = 64
        /// Of a drag lift or a ropeway for goods: from nearer still.
        static let slim: UInt8 = 32
        /// The corners all of it lies between.
        var box: (low: SIMD3<Float>, high: SIMD3<Float>) {
            let a = SIMD3(ax, ay, az), b = SIMD3(bx, by, bz),
                room = SIMD3<Float>(repeating: Float(Self.fine) * (Float(max(
                    wideA,
                    wideB
                )) + Float(max(thickA, thickB))))
            return (simd_min(a, b) - room, simd_max(a, b) + room)
        }
    }
    enum Tone: UInt8, Sendable { case steel, concrete, dark }

    /// One support, or what stands at an end: which beams it is made of.
    struct Mast: Sendable {
        /// Its middle, its lowest and its highest place as `Beam` has them, and how far any of its bars reaches to the east, west, north or south.
        var x: Float, y: Float, low: Float, high: Float, wide: Float
        /// Metres it is seen from.
        var reach: Float
        /// Seen from near: square ones and round ones; from far: a few square ones.
        var boxes: Range<Int32>, rounds: Range<Int32>, plain: Range<Int32>
        /// How much further than others it is drawn in full from: a lattice tower more, a thin mast less.
        var near: Double
    }

    /// Where a piece of rope begins, and the one before it ends. 16 bytes.
    struct Corner: BitwiseCopyable, Sendable {
        var x: Float, y: Float, z: Float
        /// Tenths of a millimetre from its middle to its edge, and `goesOn`: a piece begins here.
        var look: UInt32
        static let goesOn: UInt32 = 1 << 31
        /// Of a drag lift or a ropeway for goods.
        static let slim: UInt32 = 1 << 30
        /// Not a rope but the line a map has for one: what a cableway is from afar.
        static let mark: UInt32 = 1 << 29
    }
    /// So many pieces, one after the other, are chosen and drawn together.
    static let chunk = 8
    struct Chunk: Sendable { var x: Float, y: Float, z: Float, reach: Float }

    /// One cableway: all of it lies between two corners, and what of the lists is its own.
    struct Line: Sendable {
        var low: SIMD3<Float>, high: SIMD3<Float>
        /// Which one of the index it is.
        var number: Int
        var masts: Range<Int>, ropes: Range<Int>
        /// Chunks of the one line it is from afar, in the middle between its ropes.
        var mark: Range<Int>
        var isSlim: Bool
    }
    /// How far drag lifts and ropeways for goods are seen, as a share of the others: two in three lines are such, and nobody looks for them from afar.
    static let slim = 0.36
    /// In full a lattice tower is seen from so much further than a mast, and a thin mast from so much nearer.
    static let near = (tall: 1.7, slim: 0.5)
    static func isSlim(_ k: CablewayFile.Kind) -> Bool {
        k == .drag || k == .goods
    }

    let frame: LocalFrame
    /// Metres above the sea.
    let base: Double
    private(set) var beams: [Beam] = [], masts: [Mast] = [], corners: [Corner] = [], chunks: [Chunk] = [],
                     lines: [Line] = []

    /// Metres every foot goes into the ground as it was measured: the drawn land is off by less than that wherever one can see it, and on a steep slope the land at a mast's lower side is up to 6 m lower than in its middle.
    static let deep = 8.0
    /// The same of a tower's leg, whose own land is known (`CablewayFeet`).
    static let footing = 4.0

    /// - Parameters:
    ///   - lines: those of the index, by their numbers
    ///   - far: others, of which only the line is needed that they are from afar
    ///   - halls: those of the index that stand here
    init(_ index: CablewayIndex, _ lines: [Int], far: [Int] = [], halls: [CablewayHall] = [], round frame: LocalFrame) {
        self.frame = frame
        base = (lines + far).compactMap { index.ropes[$0]?.spots.first?.ground }.min() ?? 0
        for (n, i) in (lines + far).enumerated() {
            guard let rope = index.ropes[i] else { continue }
            let line = index.file.lines[i], isRound = Self.goesRound(line.kind), isSlim = Self.isSlim(line.kind),
                from = (
                    masts.count,
                    chunks.count
                )
            if n < lines.count {
                for n in rope.spots.indices { stand(rope, n, line, index.feet) }
                for s in Self.strands(line) {
                    for side in rope
                        .half > 0.1 ? [1.0, -1] : [1] { lay(rope, side, s, isRound: isRound, isSlim: isSlim) }
                }
            }
            let mark = chunks.count
            // (no map marks a ropeway for goods, and a drag lift only the ski map)
            if line.kind != .goods { add(
                Self.points(rope, across: 0) { min(8, max(1, Int(($0.sag / 2).squareRoot().rounded(.up)))) },
                rope,
                up: 0,
                Corner.mark | (isSlim ? Corner.slim : 0)
            ) }
            var low = SIMD3<Float>(repeating: .infinity), high = -low
            for s in rope.spots {
                let p = SIMD3<Float>(SIMD3(place(s.p, rope), s.rope - base)),
                    room = SIMD3<Float>(repeating: Float(rope.half + 6))
                (low, high) = (simd_min(low, p - room - SIMD3(0, 0, Float(s.sag))), simd_max(high, p + room))
            }
            for m in masts[from.0...] { (low, high) = (
                simd_min(low, SIMD3(m.x - m.wide, m.y - m.wide, m.low)),
                simd_max(high, SIMD3(m.x + m.wide, m.y + m.wide, m.high))
            ) }
            self.lines.append(Line(
                low: low,
                high: high,
                number: i,
                masts: from.0 ..< masts.count,
                ropes: from.1 ..< mark,
                mark: mark ..< chunks.count,
                isSlim: isSlim
            ))
        }
        for h in halls { build(h) }
        // (a piece looks at the corner after it, also the last one)
        corners.append(Corner(x: 0, y: 0, z: 0, look: 0))
    }

    /// A hall is one support more, on a line without ropes.
    private mutating func build(_ h: CablewayHall) {
        let there = LocalFrame(h.middle), at = SIMD2(there.x - frame.x, frame.y - there.y) / frame.metre,
            k = there.metre / frame.metre, first = Int32(beams.count)
        for b in h.bars {
            let way = b.b.xy - b.a.xy, m = Maker(
                middle: at,
                right: simd_length(way) > 0.01 ? simd_normalize(SIMD2(way.y, -way.x)) : SIMD2(1, 0),
                base: base - h.floor
            )
            // (in the bar's own measure: to the right of its way, and along it)
            func own(_ p: SIMD3<Double>) -> SIMD3<Double> {
                SIMD3(
                    simd_dot(p.xy, m.right) * k,
                    simd_dot(p.xy, SIMD2(-m.right.y, m.right.x)) * k,
                    p.z
                )
            }
            var beam = m.beam(own(b.a), own(b.b), b.half, b.half, .across, b.tone, 0)
            beam.reach = UInt16(CablewayHall.reach)
            beams.append(beam)
        }
        let low = Float(h.floor - base), high = Float(h.floor + h.high + 1 - base), wide = Float(h.wide * k),
            x = Float(at.x), y = Float(at.y), all = first ..< Int32(beams.count)
        masts.append(Mast(
            x: x,
            y: y,
            low: low,
            high: high,
            wide: wide,
            reach: Float(CablewayHall.reach),
            boxes: all,
            rounds: all.upperBound ..< all.upperBound,
            plain: all,
            near: 1
        ))
        lines.append(Line(
            low: SIMD3(x - wide, y - wide, low),
            high: SIMD3(x + wide, y + wide, high),
            number: -1,
            masts: masts.count - 1 ..< masts.count,
            ropes: 0 ..< 0,
            mark: 0 ..< 0,
            isSlim: false
        ))
    }

    /// Whether its rope goes round a wheel at both ends, with all that hangs on it.
    static func goesRound(_ k: CablewayFile
        .Kind) -> Bool
    {
        switch k { case .gondola, .chair, .mixed, .drag: true; case .tram, .funitel, .goods: false }
    }

    /// The ropes of one direction: metres beside its middle and above it, and half of their thickness. (Usual ones: carrying ropes of 45 to 55 mm some decimetres apart, and the thinner one that hauls between and under them.)
    static func strands(_ l: CablewayFile.Line) -> [(across: Double, up: Double, thick: Double)] {
        switch l.kind {
        case .tram: l.ropes > 1 ? [(-0.4, 0, 0.026), (0.4, 0, 0.026), (0, -0.35, 0.015)] : [
                (0, 0, 0.026),
                (0, -0.35, 0.013)
            ]
        case .gondola, .mixed: l.ropes > 1 ? [(-0.4, 0, 0.028), (0.4, 0, 0.028), (0, -0.3, 0.021)] : [(0, 0, 0.026)]
        case .chair: [(0, 0, 0.022)]
        case .funitel: [(-1.6, 0, 0.025), (1.6, 0, 0.025)]
        case .drag: [(0, 0, 0.011)]
        case .goods: [(0, 0, 0.014), (0, -0.25, 0.008)]
        }
    }

    // MARK: The ropes

    private mutating func lay(
        _ r: CablewayRope,
        _ side: Double,
        _ s: (across: Double, up: Double, thick: Double),
        isRound: Bool,
        isSlim: Bool
    ) {
        var points = Self.points(r, across: r.half * side + s.across) { $0.pieces }
        if isRound, r.half > 0.1 {
            // (each direction has the half of the way round the wheel it comes to: up on the right, down on the left)
            func round(_ end: CablewayRope.Spot, _ out: SIMD2<Double>) -> [SIMD3<Double>] {
                (0 ... 6).map { k in
                    let a = Double(k) / 6 * .pi, v = simd_normalize(end.right) * (side * cos(a)) + out * sin(a)
                    return SIMD3(end.p + v * r.half, end.rope)
                }
            }
            points = side > 0 ? points + round(r.spots.last!, r.toward(r.length)).dropFirst() : round(
                r.spots[0],
                -r.toward(0)
            ).reversed().dropLast() + points
        }
        add(points, r, up: s.up, UInt32(s.thick * 10_000) | (isSlim ? Corner.slim : 0))
    }

    /// The corners of a rope, with so many pieces in each span.
    private static func points(_ r: CablewayRope, across: Double,
                               _ pieces: (CablewayRope.Spot) -> Int) -> [SIMD3<Double>]
    {
        var out: [SIMD3<Double>] = []
        for (i, a) in r.spots.enumerated().dropLast() {
            let n = pieces(a)
            for k in 0 ..< n { out.append(r.at(
                a.along + (r.spots[i + 1].along - a.along) * Double(k) / Double(n),
                across: across
            )) }
        }
        return out + [r.at(r.length, across: across)]
    }

    private mutating func add(_ points: [SIMD3<Double>], _ r: CablewayRope, up: Double, _ look: UInt32) {
        let first = corners.count
        for (k, p) in points.enumerated() {
            let q = place(p.xy, r)
            corners.append(Corner(
                x: Float(q.x),
                y: Float(q.y),
                z: Float(p.z + up - base),
                look: k < points.count - 1 ? look | Corner.goesOn : look
            ))
        }
        while corners.count % Self.chunk != 0 { corners.append(corners.last!) }
        // (of 8 pieces the last corner has a chunk to itself. That has no piece, but the last one of the chunk before goes there)
        for c in stride(from: first, to: corners.count, by: Self.chunk) {
            let own = corners[c ... min(c + Self.chunk, corners.count - 1)].map { SIMD3($0.x, $0.y, $0.z) }
            let low = own.reduce(own[0], simd_min), high = own.reduce(own[0], simd_max), m = (low + high) / 2
            chunks.append(Chunk(x: m.x, y: m.y, z: m.z, reach: simd_distance(low, high) / 2))
        }
    }

    /// Metres round this mesh's middle of a place round the rope's.
    private func place(_ p: SIMD2<Double>, _ r: CablewayRope) -> SIMD2<Double> {
        SIMD2(r.frame.x + p.x * r.frame.metre - frame.x, frame.y - r.frame.y + p.y * r.frame.metre) / frame.metre
    }

    // MARK: What they stand on

    /// The beams of one support in its own measure: metres to the right of the line's middle, along the line, and above the sea.
    private struct Maker {
        var middle: SIMD2<Double>, right: SIMD2<Double>, base: Double
        /// Metres towards the upper station for each it goes down from the rope at `head`: all of a mast leans, and its crossbars stay level.
        var tilt = 0.0, head = 0.0, isSlim = false
        var boxes: [Beam] = [], rounds: [Beam] = [], plain: [Beam] = []
        enum Way { case across, along }
        /// `full`: as `near`, but as large as it is all the way, until the one that is `far` takes its place.
        enum Seen { case near, full, always, far }

        func beam(
            _ a: SIMD3<Double>,
            _ b: SIMD3<Double>,
            _ from: SIMD2<Double>,
            _ to: SIMD2<Double>,
            _ way: Way,
            _ tone: Tone,
            _ look: UInt8
        ) -> Beam {
            let a = SIMD3(a.x, a.y + tilt * (head - a.z), a.z), b = SIMD3(b.x, b.y + tilt * (head - b.z), b.z)
            let ahead = SIMD2(-right.y, right.x), p = middle + right * a.x + ahead * a.y,
                q = middle + right * b.x + ahead * b.y, w = way == .across ? right : ahead
            func small(_ m: Double) -> UInt8 {
                UInt8(min(255, max(1, (m / Beam.fine).rounded())))
            }
            let turn = (atan2(w.y, w.x) / .pi * 256).rounded()
            return Beam(
                ax: Float(p.x),
                ay: Float(p.y),
                az: Float(a.z - base),
                bx: Float(q.x),
                by: Float(q.y),
                bz: Float(b.z - base),
                wideA: small(from.x),
                thickA: small(from.y),
                wideB: small(to.x),
                thickB: small(to.y),
                turn: UInt8(truncatingIfNeeded: Int(turn)),
                look: tone.rawValue | look
            )
        }
        /// - Parameters:
        ///   - from: half of its width and thickness where it begins, and `to` where it ends (nil: the same)
        ///   - way: which way it is wide
        mutating func box(
            _ a: SIMD3<Double>,
            _ b: SIMD3<Double>,
            _ from: SIMD2<Double>,
            to: SIMD2<Double>? = nil,
            _ way: Way,
            _ tone: Tone = .steel,
            _ seen: Seen = .near,
            isTall: Bool = false
        ) {
            let new = beam(
                a,
                b,
                from,
                to ?? from,
                way,
                tone,
                (seen == .near ? Beam.near : 0) | (isTall ? Beam.tall : 0)
            )
            if seen != .far { boxes.append(new) }
            if seen == .always || seen == .far { plain.append(new) }
        }
        mutating func tube(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ from: Double, to: Double, _ tone: Tone = .steel) {
            rounds.append(beam(a, b, SIMD2(from, from), SIMD2(to, to), .across, tone, 0))
            plain.append(beam(a, b, SIMD2(from, from) * 0.9, SIMD2(to, to) * 0.9, .across, tone, 0))
        }
    }

    private mutating func stand(_ r: CablewayRope, _ n: Int, _ line: CablewayFile.Line, _ feet: CablewayFeet) {
        let s = r.spots[n], kind = line.kind, steep = r.slopes(at: n), isSlim = Self.isSlim(kind), over = max(
            1,
            s.rope - s.foot
        ), high = hypot(over, s.lean), half = max(r.half, 0.3)
        var m = Maker(
            middle: place(s.p, r),
            right: simd_normalize(s.right),
            base: base,
            tilt: s.lean / over,
            head: s.rope,
            isSlim: isSlim
        )
        // (what carries large cabins on several ropes stands on four legs, never on one)
        let isLarge = s.kind == .lattice || s.kind == .tube && kind == .gondola && line.ropes > 1 && high > 14
        switch isLarge ? .lattice : s.kind {
        case .bend: return
        case .station:
            // Only where the rope is seen to go round: a plain wheel on its column. The rest is the station's house.
            guard Self.goesRound(kind), r.half > 0.1, n == 0 || n == r.spots.count - 1 else { return }
            m.rounds.append(m.beam(
                SIMD3(0, 0, s.rope - 0.16),
                SIMD3(0, 0, s.rope + 0.1),
                SIMD2(half - 0.03, half - 0.03),
                SIMD2(half - 0.03, half - 0.03),
                .across,
                .dark,
                0
            ))
            m.tube(
                SIMD3(0, 0, s.foot - Self.deep),
                SIMD3(0, 0, s.rope + 0.35),
                isSlim ? 0.16 : 0.34,
                to: isSlim ? 0.14 : 0.3
            )
        case .tube: tube(&m, s, high, half, steep, isSlim)
        case .portal:
            let out = half + (isSlim ? 0.9 : 2.1), head = s.rope + (isSlim ? 0.55 : 1.5), thick = min(
                0.6,
                (isSlim ? 0.09 : 0.2) + 0.008 * high
            )
            for side in [-1.0, 1] {
                m.box(
                    SIMD3(out * side, 0, s.foot - Self.deep),
                    SIMD3(out * side, 0, s.foot + 0.35),
                    SIMD2(thick + 0.35, thick + 0.35),
                    .across,
                    .concrete
                )
                m.tube(SIMD3(out * side, 0, s.foot - 0.5), SIMD3(out * side, 0, head), thick, to: thick * 0.75)
                m.box(
                    SIMD3(half * side * 0.86, 0, head),
                    SIMD3(half * side * 0.86, 0, s.rope - 0.3),
                    SIMD2(0.07, 0.09),
                    .across
                )
            }
            m.box(
                SIMD3(-out - 0.3, 0, head),
                SIMD3(out + 0.3, 0, head),
                SIMD2(thick * 0.7, thick * 0.9),
                .along,
                .steel,
                .always
            )
            trains(&m, s, half, steep, isSlim ? 0.7 : 1.5)
        case .lattice: lattice(&m, s, high, half, steep, feet.under(r.frame.place(s.p)) ?? .zero)
        case .rock:
            let body = half + 0.8
            m.box(
                SIMD3(0, 0, s.foot - Self.deep),
                SIMD3(0, 0, max(s.foot + 0.4, s.rope - 0.5)),
                SIMD2(body, 1.1),
                to: SIMD2(body * 0.94, 0.7),
                .across,
                .concrete,
                .always
            )
            saddles(&m, s, half, steep, 1.6)
        }
        let first = Int32(beams.count), boxes = first ..< first + Int32(m.boxes.count),
            rounds = boxes.upperBound ..< boxes.upperBound + Int32(m.rounds.count),
            plain = rounds.upperBound ..< rounds.upperBound + Int32(m.plain.count)
        let reach = Float(isSlim ? min(7000 * Self.slim, 700 + high * 120) : min(
            7000,
            900 + high * (isLarge ? 300 : 180)
        ))
        let x = Float(m.middle.x), y = Float(m.middle.y)
        var low = SIMD3<Float>(x, y, .infinity), top = SIMD3<Float>(x, y, -.infinity)
        for var b in m.boxes + m.rounds + m.plain {
            let box = b.box
            (b.reach, b.look) = (UInt16(reach), b.look | (isSlim ? Beam.slim : 0))
            beams.append(b)
            (low, top) = (simd_min(low, box.low), simd_max(top, box.high))
        }
        masts.append(Mast(
            x: x,
            y: y,
            low: low.z,
            high: top.z,
            wide: max(top.x - x, x - low.x, top.y - y, y - low.y),
            reach: reach,
            boxes: boxes,
            rounds: rounds,
            plain: plain,
            near: isLarge ? Self.near.tall : isSlim ? Self.near.slim : 1
        ))
    }

    /// One round mast, stouter the higher it is, with a crossarm at its head and a train of sheaves under each rope.
    private func tube(
        _ m: inout Maker,
        _ s: CablewayRope.Spot,
        _ high: Double,
        _ half: Double,
        _ steep: (before: Double, after: Double),
        _ isSlim: Bool
    ) {
        let foot = isSlim ? min(0.45, 0.13 + 0.011 * high) : min(1.3, 0.3 + 0.0115 * high), head = foot * 0.62,
            arm = s.rope - 0.46
        m.box(
            SIMD3(0, 0, s.foot - Self.deep),
            SIMD3(0, 0, s.foot + 0.35),
            SIMD2(foot + 0.45, foot + 0.45),
            .across,
            .concrete
        )
        m.tube(SIMD3(0, 0, s.foot - 0.5), SIMD3(0, 0, arm + 0.3), foot, to: head)
        let (tall, thin) = isSlim ? (0.12, 0.07) : (min(0.42, 0.22 + 0.005 * high), 0.15)
        for side in [-1.0, 1] { m.box(
            SIMD3(0, 0, arm),
            SIMD3((half + 0.1) * side, 0, arm + 0.04),
            SIMD2(tall * 0.8, tall),
            to: SIMD2(thin, thin),
            .along,
            .steel,
            .full
        ) }
        m.box(
            SIMD3(-half - 0.1, 0, arm),
            SIMD3(half + 0.1, 0, arm),
            SIMD2((tall * 0.8 + thin) / 2, (tall + thin) / 2),
            .along,
            .steel,
            .far
        )
        trains(&m, s, half, steep, isSlim ? 0.7 : min(2.6, 1.3 + 0.03 * high))
        if !isSlim { frames(&m, s.rope, half, 1.35, arm) }
    }

    /// The frames over each rope that lift it off its sheaves: the horns of every mast.
    private func frames(
        _ m: inout Maker,
        _ rope: Double,
        _ half: Double,
        _ up: Double,
        _ arm: Double,
        isTall: Bool = false
    ) {
        for side in [-1.0, 1] {
            let x = max(0.3, half - 0.6) * side
            m.box(SIMD3(x, 0, arm), SIMD3(x, 0, rope + up), SIMD2(0.07, 0.09), .across, .steel, .near, isTall: isTall)
            m.box(
                SIMD3(x - 0.1 * side, 0, rope + up),
                SIMD3((half + 0.35) * side, 0, rope + up),
                SIMD2(0.08, 0.07),
                .along,
                .steel,
                .near,
                isTall: isTall
            )
        }
    }

    /// Sheaves in a row under a rope that runs, as steep as the rope is over them.
    private func trains(
        _ m: inout Maker,
        _ s: CablewayRope.Spot,
        _ half: Double,
        _ steep: (before: Double, after: Double),
        _ long: Double
    ) {
        // (they lie as the rope does, however the mast leans)
        let tilt = m.tilt
        m.tilt = 0
        defer { m.tilt = tilt }
        for side in [-1.0, 1] {
            let x = half * side, z = s.rope - 0.2
            if m.isSlim { m.box(
                SIMD3(x, -long, z - steep.before * long),
                SIMD3(x, long, z + steep.after * long),
                SIMD2(0.05, 0.12),
                .across,
                .dark
            ); continue }
            m.box(SIMD3(x, 0, z), SIMD3(x, -long, z - steep.before * long), SIMD2(0.06, 0.16), .across, .dark)
            m.box(SIMD3(x, 0, z), SIMD3(x, long, z + steep.after * long), SIMD2(0.06, 0.16), .across, .dark)
        }
    }

    /// The long bent shoes a carrying rope lies in.
    private func saddles(
        _ m: inout Maker,
        _ s: CablewayRope.Spot,
        _ half: Double,
        _ steep: (before: Double, after: Double),
        _ long: Double
    ) {
        let middle = (steep.before + steep.after) / 2, tilt = m.tilt
        m.tilt = 0
        defer { m.tilt = tilt }
        for side in [-1.0, 1] {
            let x = half * side, z = s.rope - 0.3, third = long * 0.4
            m.box(
                SIMD3(x, -third, z - middle * third),
                SIMD3(x, third, z + middle * third),
                SIMD2(0.5, 0.2),
                .across,
                .steel,
                .near,
                isTall: true
            )
            m.box(
                SIMD3(x, -third, z - middle * third),
                SIMD3(x, -long, z - middle * third - steep.before * (long - third)),
                SIMD2(0.5, 0.2),
                to: SIMD2(0.45, 0.1),
                .across,
                .steel,
                .near,
                isTall: true
            )
            m.box(
                SIMD3(x, third, z + middle * third),
                SIMD3(x, long, z + middle * third + steep.after * (long - third)),
                SIMD2(0.5, 0.2),
                to: SIMD2(0.45, 0.1),
                .across,
                .steel,
                .near,
                isTall: true
            )
        }
    }

    /// Four legs that come closer to each other towards the head, each down to its own footing, crossed bars between them, and an arm over both ropes.
    /// - Parameter feet: how high the land is under each leg, metres above that in the middle (`CablewayFeet`)
    private func lattice(
        _ m: inout Maker,
        _ s: CablewayRope.Spot,
        _ high: Double,
        _ half: Double,
        _ steep: (before: Double, after: Double),
        _ feet: SIMD4<Double>
    ) {
        let head = s.rope - 0.6, tall = max(1, head - s.foot), top = min(1.5, 0.8 + 0.008 * high),
            foot = top + 0.062 * tall, leg = min(
                0.32,
                0.1 + 0.0028 * high
            ), bar = leg * 0.5
        func wide(_ z: Double) -> Double {
            foot + (top - foot) * (z - s.foot) / tall
        }
        for (n, (x, y)) in [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].enumerated() {
            let land = min(head - 1, s.foot + feet[n]), under = land - Self.footing, block = land + 0.5,
                stout = leg * (0.75 + 0.25 * (head - land) / tall)
            // (the concrete leans as its leg does: this stays inside)
            m.box(
                SIMD3(x * wide(under), y * wide(under), under),
                SIMD3(x * wide(block), y * wide(block), block),
                SIMD2(leg + 0.5, leg + 0.5),
                .across,
                .concrete,
                .near,
                isTall: true
            )
            m.box(
                SIMD3(x * wide(under), y * wide(under), under),
                SIMD3(x * top, y * top, head),
                SIMD2(stout, stout),
                to: SIMD2(leg * 0.75, leg * 0.75),
                .across,
                .steel,
                .always
            )
        }
        // (the bars begin at the lowest leg; on its other side the land hides them. Each field is as high as it is wide, about: they get lower towards the head)
        let low = min(head - 1, s.foot + feet.min()), broad = wide(low)
        let fields = min(9, max(2, Int((log(broad / top) / log(1.28)).rounded()))), less = pow(
            top / broad,
            1 / Double(fields)
        )
        func field(_ k: Int) -> Double {
            broad - top < 0.05 ? low + (head - low) * Double(k) / Double(fields) : low +
                (head - low) * (broad - broad * pow(
                    less,
                    Double(k)
                )) / (broad - top)
        }
        for k in 0 ..< fields {
            let z = field(k), up = field(k + 1), a = wide(z), b = wide(up)
            for (n, (x, y)) in [((-1.0, 1.0), (-1.0, -1.0)), ((1, 1), (-1, 1)), ((1, -1), (1, 1)), ((-1, -1), (1, -1))]
                .enumerated()
            {
                // (a face of the tower: from one leg to the next)
                let l = SIMD2(x.0, y.0), r = SIMD2(x.1, y.1), way: Maker.Way = n % 2 == 0 ? .along : .across
                m.box(
                    SIMD3(l * a, z),
                    SIMD3(r * b, up),
                    SIMD2(bar, bar),
                    way,
                    .steel,
                    k % 2 == 0 ? .always : .near,
                    isTall: true
                )
                m.box(
                    SIMD3(r * a, z),
                    SIMD3(l * b, up),
                    SIMD2(bar, bar),
                    way,
                    .steel,
                    k % 2 == 1 ? .always : .near,
                    isTall: true
                )
                m.box(SIMD3(l * b, up), SIMD3(r * b, up), SIMD2(bar, bar), way, .steel, .near, isTall: true)
            }
        }
        // The arm: two bars above, two that rise to them from the tower, and struts.
        let reach = half + 0.7, deep = min(2.4, 0.8 + 0.22 * half), side = top * 0.8
        if reach > top + 0.5 {
            for y in [-side, side] {
                m.box(
                    SIMD3(-reach, y, head),
                    SIMD3(reach, y, head),
                    SIMD2(leg * 0.8, leg * 0.8),
                    .along,
                    .steel,
                    .always
                )
                for x in [-1.0, 1] {
                    m.box(
                        SIMD3(x * top, y, head - deep),
                        SIMD3(x * reach, y, head - 0.2),
                        SIMD2(leg * 0.7, leg * 0.7),
                        .along,
                        .steel,
                        .always
                    )
                    let n = max(1, Int(((reach - top) / 1.6).rounded()))
                    for k in 0 ..< n {
                        let t = Double(k) / Double(n), u = (Double(k) + 1) / Double(n)
                        m.box(
                            SIMD3(x * (top + (reach - top) * t), y, head - deep + (deep - 0.2) * t),
                            SIMD3(x * (top + (reach - top) * u), y, head),
                            SIMD2(bar, bar),
                            .along,
                            .steel,
                            .near,
                            isTall: true
                        )
                    }
                }
            }
        } else {
            m.box(SIMD3(-reach, 0, head), SIMD3(reach, 0, head), SIMD2(top, 0.25), .along, .steel, .always)
        }
        saddles(&m, s, half, steep, min(6, 2 + 0.05 * high))
        frames(&m, s.rope, half, 2.2, head, isTall: true)
    }
}
