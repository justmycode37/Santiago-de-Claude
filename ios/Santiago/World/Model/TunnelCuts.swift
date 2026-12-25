import CoreLocation
import Foundation
import simd

/// A hole of a tunnel's front as it is built: for what is drawn of it and for the land round it, which have to agree to the centimetre. Metres round the front's middle, and above its floor.
nonisolated struct TunnelMouth: Sendable {
    let front: TunnelFile.Front, hole: TunnelFile.Hole
    /// The middle of its floor, from the front inwards.
    let line: [SIMD3<Double>]
    /// Where it goes in, and to the right of that.
    let way: SIMD2<Double>, right: SIMD2<Double>
    /// How much of a metre along the front is one across the way in, and how far the front leans: metres further in for each metre to the right.
    let share: Double, lean: Double
    /// Its middle on the front, metres to the right of the front's, and half of what it takes up there.
    let middle: Double, half: Double

    /// Metres from the front to the back of its wall.
    static let wall = 0.65
    /// Metres behind the front the land's step stands, inside of the wall; more where the tube stands free before the slope.
    let step: Double
    var isFree: Bool { step > 1 }
    /// Metres one looks in; behind that nothing is built but the outside of a tube that stands free for longer.
    static let inside = 36.0

    init?(_ file: TunnelFile, _ f: TunnelFile.Front, _ h: TunnelFile.Hole) {
        (front, hole, line) = (f, h, Array(file.points[h.line]))
        guard line.count > 1 else { return nil }
        way = simd_normalize(SIMD2(line[1].x - line[0].x, line[1].y - line[0].y))
        right = SIMD2(way.y, -way.x)
        // (the file has none that lies flatter against its front than some 60°)
        guard way.x.isFinite, case let c = simd_dot(f.right, right), c > 0.4 else { return nil }
        (share, lean) = (c, simd_dot(f.right, way) / c)
        middle = simd_dot(SIMD2(line[0].x, line[0].y), f.right)
        half = h.wide / 2 / c
        step = h.deep > 1.05 ? h.deep : 0.35
    }

    /// Metres its floor rises for each metre inwards.
    var rise: Double { (line[1].z - line[0].z) / max(0.1, simd_distance(SIMD2(line[0].x, line[0].y), SIMD2(line[1].x, line[1].y))) }
    /// Metres above its floor up to which something is built before the land that is left out: the front's wall, or the tube's outside with the slope round it.
    var crown: Double { isFree ? hole.high + 0.4 : front.top - 0.15 - line[0].z }
    /// How much wider than the way in the land is left out where a free tube goes into the slope.
    static let collar = 1.3
    /// A place so far along the way in from the front and so far to the right, both along the front's own lie.
    func place(_ inside: Double, _ right: Double) -> SIMD2<Double> { SIMD2(line[0].x, line[0].y) + way * (inside / share) + front.right * right }
}

nonisolated extension TunnelIndex {
    /// Coarser tiles keep the galleries' roofs as land, and are closed over underpasses.
    static let fineFrom = 15

    /// The land has a gallery's roof as its own: that goes, down to the way in it. On the open side the step's foot is up to a metre and a half outside of the edge.
    private func below(_ r: TunnelFile.Roof, _ rough: Double, _ out: inout [LandCut]) {
        let some = Array(file.corners[r.corners]), frame = LocalFrame(r.place), beyond = 1.5 + min(4, rough)
        for (i, (a, b)) in zip(some, some.dropFirst()).enumerated() {
            let long = simd_distance(a.middle, b.middle), d = (b.middle - a.middle) / long, e = simd_normalize(a.right - a.left), g = simd_normalize(b.right - b.left)
            // (pieces lie over each other a little; before a tunnel there is a wall at once)
            func lap(_ end: TunnelFile.Roof.End) -> Double { end == .open ? beyond : end == .tunnel ? 0 : 0.4 }
            let p = d * (i == 0 ? -lap(r.first) : -0.4), q = d * (i == some.count - 2 ? lap(r.last) : 0.4), left = r.isOpenLeft ? beyond : 0, right = r.isOpenRight ? beyond : 0
            if let c = LandCut(most: r.sea + a.floor, least: nil, frame, [a.left - e * left + p, a.right + e * right + p, b.right + g * right + q, b.left - g * left + q], from: a.middle, slope: d * ((b.floor - a.floor) / long)) { out.append(c) }
        }
    }

    /// Metres the land beside a hole goes with it.
    static let room = 0.3
    /// Metres from a front's middle beyond which it changes nothing of the land.
    static let reach = 75.0

    /// What the fronts in and round a tile change of its land: first all it is raised to behind them, then what lies in the way in, which has to be free whatever stands beside it.
    /// The coarser the tile the wider the step at a front is in it: so far before and behind that it is set right.
    func cuts(in r: MercatorRect, level: Int) -> [LandCut] {
        let rough = LandGrid.nominal(level)
        var over: [LandCut] = [], under: [LandCut] = []
        if level >= Self.fineFrom { for i in roofs(in: r, room: Self.reach + 40) { below(file.roofs[i], rough, &under) } }
        for i in fronts(in: r, room: Self.reach) {
            let f = file.fronts[i], mouths = file.holes[f.holes].compactMap { TunnelMouth(file, f, $0) }, frame = LocalFrame(f.place)
            guard !mouths.isEmpty, level >= Self.fineFrom || !mouths.allSatisfy(\.hole.isUnderpass) else { continue }
            for m in mouths { under += Self.ways(m, frame, least: 1 + 1.5 * rough) }
            // (a tube that stands free has the slope as it is)
            guard !mouths.contains(where: \.isFree) else { continue }
            let a = max(-f.left, mouths.map { $0.middle - $0.half }.min()! - 0.9), b = min(f.rightEnd, mouths.map { $0.middle + $0.half }.max()! + 0.9), step = mouths.map(\.step).max()!
            // Behind the wall there is earth up to its top, but for the edge.
            let from = step + LandCut.ramp, to = max(from + 2 + rough, f.fill + 0.5)
            func corner(_ v: Double, _ w: Double) -> SIMD2<Double> { f.right * v + f.inward * w }
            let (left, right) = (a + LandCut.ramp, b - LandCut.ramp), back = [corner(left, from), corner(right, from), corner(right, to), corner(left, to)]
            if let c = LandCut(most: nil, least: f.sea + f.top - 0.35, frame, back) { over.append(c) }
        }
        return over + under
    }

    /// The way in, no higher than its floor.
    private static func ways(_ m: TunnelMouth, _ frame: LocalFrame, least: Double) -> [LandCut] {
        let half = m.half + room, start = SIMD2(m.line[0].x, m.line[0].y), told = SIMD2(m.hole.before.x, m.hole.before.y), long = simd_distance(told, start), sea = m.front.sea
        let before = long >= least ? told : start - (long > 1 ? (start - told) / long : m.way) * least
        // (a road may well be steep, but not on the last step before the front)
        let slope = long > 3 ? (start - told) / long * max(-0.25, min(0.25, (m.line[0].z - m.hole.before.z) / long)) : m.way * m.rise
        let near = min(m.step, 0.35)
        /// Where the land's step is left out: between its foot and its head, a little wider than the way in.
        func mouth(_ at: Double) -> [SIMD2<Double>] { [m.place(at - 0.02, -half - 0.6), m.place(at - 0.02, half + 0.6), m.place(at + LandCut.ramp + 0.05, half + 0.6), m.place(at + LandCut.ramp + 0.05, -half - 0.6)] }
        var out: [LandCut?] = []
        out.append(LandCut(most: sea + m.line[0].z, least: nil, frame, [before - m.front.right * half, before + m.front.right * half, m.place(near, half), m.place(near, -half)], from: start, slope: slope, mouth: m.isFree ? [] : mouth(near), crown: sea + m.line[0].z + m.crown))
        guard m.isFree else { return out.compactMap(\.self) }
        // The tube stands before the slope: no land in it, as far as one looks in, piece by piece along its line.
        let end = min(m.step, TunnelMouth.inside + 1)
        var along = 0.0
        for (a, b) in zip(m.line, m.line.dropFirst()) where along < end {
            let p = SIMD2(a.x, a.y), d = SIMD2(b.x - a.x, b.y - a.y), piece = simd_length(d), way = d / piece, side = SIMD2(way.y, -way.x) * (m.hole.wide / 2 + room), stop = min(piece, end - along), isLast = along + piece >= end
            // (they lie over each other a little, so that nothing is left between two; the first begins as askew as the front)
            let from = [p - way * 0.4 - (along == 0 ? m.front.right * half : side), p - way * 0.4 + (along == 0 ? m.front.right * half : side)], q = p + way * (stop + (isLast ? 0 : 0.6))
            let hidden = isLast && m.step <= TunnelMouth.inside ? [q - way * 0.02 - side * TunnelMouth.collar, q - way * 0.02 + side * TunnelMouth.collar, q + way * (LandCut.ramp + 0.05) + side * TunnelMouth.collar, q + way * (LandCut.ramp + 0.05) - side * TunnelMouth.collar] : []
            out.append(LandCut(most: sea + a.z, least: nil, frame, [from[0], from[1], q + side, q - side], from: p, slope: way * max(-0.15, min(0.15, (b.z - a.z) / piece)), mouth: hidden, crown: sea + a.z + (b.z - a.z) * stop / piece + m.crown))
            along += piece
        }
        return out.compactMap(\.self)
    }
}
