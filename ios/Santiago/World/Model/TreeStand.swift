import CoreLocation
import Foundation
import simd

/// The outlines of houses and the middles of roads and tracks in one of swisstopo's map tiles: no crown grows into a house or over the middle of a road.
nonisolated struct TreeHouses: Sendable {
    private struct House: Sendable { var low: SIMD2<Double>, high: SIMD2<Double>, rings: Range<Int> }
    /// On Mercator's square.
    private var points: [SIMD2<Double>] = [], rings: [Range<Int>] = [], houses: [House] = [], roads: [House] = []
    /// Ways in woods and what hangs in the air or runs on water: trees may stand over these.
    private static let free: Set<String> = ["path", "footway", "trail", "track", "via_ferrata", "ferry", "car_ferry", "cable_car", "chair_lift", "gondola", "drag_lift", "aerialway_transportation", "aerialway_closed", "aerialway_goods", "goods_conveyor", "mask_terrain"]

    init() {}
    init(_ tile: VectorTile, _ key: TileKey) {
        let n = Double(1 << Int(key.level)), at = SIMD2(Double(key.x), Double(key.y)) / n
        @inline(__always) func take(_ l: VectorTile.Layer, _ f: VectorTile.Feature, _ unit: Double) -> House {
            let rStart = rings.count
            l.points.withUnsafeBufferPointer { ptsP in
                for rIdx in f.lines {
                    let r = l.lines[rIdx]
                    let from = points.count
                    points.reserveCapacity(from + r.count)
                    for i in r {
                        let p = ptsP[i]
                        points.append(SIMD2(at.x + Double(p.x) * unit, at.y + Double(p.y) * unit))
                    }
                    rings.append(from..<points.count)
                }
            }
            return House(
                low: SIMD2(at.x + Double(f.low.x) * unit, at.y + Double(f.low.y) * unit),
                high: SIMD2(at.x + Double(f.high.x) * unit, at.y + Double(f.high.y) * unit),
                rings: rStart..<rings.count
            )
        }
        if let l = tile.layers["building"] {
            let unit = 1 / (n * Double(l.extent))
            houses.reserveCapacity(l.features.count)
            for f in l.features where f.kind == .area { houses.append(take(l, f, unit)) }
        }
        if let l = tile.layers["transportation"] {
            let unit = 1 / (n * Double(l.extent))
            let kind = l.keys["class"], over = l.keys["brunnel"]
            for f in l.features where f.kind == .line {
                if case let .text(k) = l.value(f, kind), !Self.free.contains(k), l.value(f, over) != .text("tunnel") {
                    roads.append(take(l, f, unit))
                }
            }
        }
    }

    /// Those near a tile of trees, round its north-west corner in metres to the east and to the south, indexed on a uniform 2D grid.
    struct Near: Sendable {
        fileprivate struct Segment: Sendable {
            var ax: Double, ay: Double, dx: Double, dy: Double, invLenSq: Double
            var minX: Double, maxX: Double, minY: Double, maxY: Double
        }
        fileprivate struct HouseBox: Sendable {
            var lowX: Double, lowY: Double, highX: Double, highY: Double
            var edgeStart: Int, edgeEnd: Int
        }

        fileprivate var roads: [Segment] = []
        fileprivate var edges: [Segment] = []
        fileprivate var houses: [HouseBox] = []

        // Uniform 16m × 16m grid over [-margin, size + margin]
        fileprivate let originX: Double, originY: Double, invCell: Double
        fileprivate let cols: Int, rows: Int
        fileprivate var roadStarts: [Int] = [], roadGrid: [Int32] = []
        fileprivate var houseStarts: [Int] = [], houseGrid: [Int32] = []

        fileprivate init(originX: Double, originY: Double, invCell: Double, cols: Int, rows: Int) {
            (self.originX, self.originY, self.invCell, self.cols, self.rows) = (originX, originY, invCell, cols, rows)
        }

        /// The nearest middle of a road or track, and how far it is.
        @inline(__always)
        func road(_ p: SIMD2<Double>, within reach: Double) -> (at: SIMD2<Double>, away: Double)? {
            guard !roads.isEmpty else { return nil }
            let px = p.x, py = p.y
            let c0 = max(0, min(cols - 1, Int(((px - reach - originX) * invCell).rounded(.down))))
            let c1 = max(0, min(cols - 1, Int(((px + reach - originX) * invCell).rounded(.down))))
            let r0 = max(0, min(rows - 1, Int(((py - reach - originY) * invCell).rounded(.down))))
            let r1 = max(0, min(rows - 1, Int(((py + reach - originY) * invCell).rounded(.down))))
            var bestSq = reach * reach
            var bestX = 0.0, bestY = 0.0, found = false
            var curReach = reach
            roads.withUnsafeBufferPointer { segP in
                roadStarts.withUnsafeBufferPointer { stP in
                    roadGrid.withUnsafeBufferPointer { grP in
                        for gy in r0...r1 {
                            let rowOff = gy &* cols
                            for gx in c0...c1 {
                                let cell = rowOff &+ gx
                                var idx = stP[cell], end = stP[cell + 1]
                                while idx < end {
                                    let s = segP[Int(grP[idx])]
                                    idx += 1
                                    if px <= s.minX - curReach || px >= s.maxX + curReach || py <= s.minY - curReach || py >= s.maxY + curReach { continue }
                                    let rawT = ((px - s.ax) * s.dx + (py - s.ay) * s.dy) * s.invLenSq
                                    let t = rawT < 0 ? 0.0 : (rawT > 1 ? 1.0 : rawT)
                                    let qx = s.ax + s.dx * t, qy = s.ay + s.dy * t
                                    let ex = px - qx, ey = py - qy
                                    let d2 = ex * ex + ey * ey
                                    if d2 < bestSq {
                                        bestSq = d2
                                        curReach = d2.squareRoot()
                                        bestX = qx; bestY = qy; found = true
                                    }
                                }
                            }
                        }
                    }
                }
            }
            return found ? (SIMD2(bestX, bestY), curReach) : nil
        }

        /// The nearest wall: where, how far, and whether the point is inside that house.
        @inline(__always)
        func wall(_ p: SIMD2<Double>, within reach: Double) -> (at: SIMD2<Double>, away: Double, isInside: Bool)? {
            guard !houses.isEmpty else { return nil }
            let px = p.x, py = p.y
            let c0 = max(0, min(cols - 1, Int(((px - reach - originX) * invCell).rounded(.down))))
            let c1 = max(0, min(cols - 1, Int(((px + reach - originX) * invCell).rounded(.down))))
            let r0 = max(0, min(rows - 1, Int(((py - reach - originY) * invCell).rounded(.down))))
            let r1 = max(0, min(rows - 1, Int(((py + reach - originY) * invCell).rounded(.down))))
            let reachSq = reach * reach
            var found = false, bestInside = false, bestSq = Double.infinity, bestX = 0.0, bestY = 0.0
            houses.withUnsafeBufferPointer { hP in
                edges.withUnsafeBufferPointer { eP in
                    houseStarts.withUnsafeBufferPointer { stP in
                        houseGrid.withUnsafeBufferPointer { grP in
                            for gy in r0...r1 {
                                let rowOff = gy &* cols
                                for gx in c0...c1 {
                                    let cell = rowOff &+ gx
                                    var idx = stP[cell], end = stP[cell + 1]
                                    while idx < end {
                                        let h = hP[Int(grP[idx])]
                                        idx += 1
                                        if px <= h.lowX - reach || px >= h.highX + reach || py <= h.lowY - reach || py >= h.highY + reach { continue }
                                        var inside = false
                                        var nearSq = Double.infinity, nearX = 0.0, nearY = 0.0
                                        var ei = h.edgeStart
                                        while ei < h.edgeEnd {
                                            let s = eP[ei]
                                            ei += 1
                                            let rawT = ((px - s.ax) * s.dx + (py - s.ay) * s.dy) * s.invLenSq
                                            let t = rawT < 0 ? 0.0 : (rawT > 1 ? 1.0 : rawT)
                                            let qx = s.ax + s.dx * t, qy = s.ay + s.dy * t
                                            let ex = px - qx, ey = py - qy
                                            let d2 = ex * ex + ey * ey
                                            if d2 < nearSq { nearSq = d2; nearX = qx; nearY = qy }
                                            let by = s.ay + s.dy
                                            if (s.ay > py) != (by > py), px < s.ax + s.dx * (py - s.ay) / s.dy { inside.toggle() }
                                        }
                                        if inside || nearSq < reachSq {
                                            if !found || (inside && !bestInside) || (inside == bestInside && nearSq < bestSq) {
                                                found = true; bestInside = inside; bestSq = nearSq; bestX = nearX; bestY = nearY
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            return found ? (SIMD2(bestX, bestY), bestSq.squareRoot(), bestInside) : nil
        }
    }

    static func near(_ all: [TreeHouses], _ rect: MercatorRect, _ metre: Double, margin: Double = 20) -> Near {
        let invMetre = 1.0 / metre
        let sizeX = rect.width * invMetre, sizeY = rect.height * invMetre
        let cellSize = 16.0, invCell = 1.0 / cellSize
        let originX = -margin, originY = -margin
        let cols = max(1, Int(((sizeX + margin * 2) * invCell).rounded(.up)))
        let rows = max(1, Int(((sizeY + margin * 2) * invCell).rounded(.up)))
        var out = Near(originX: originX, originY: originY, invCell: invCell, cols: cols, rows: rows)

        let corner = SIMD2(rect.west, rect.north), m = margin * metre
        @inline(__always) func makeSeg(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Near.Segment {
            let dx = b.x - a.x, dy = b.y - a.y
            let l2 = dx * dx + dy * dy
            return Near.Segment(
                ax: a.x, ay: a.y, dx: dx, dy: dy, invLenSq: 1.0 / max(1e-9, l2),
                minX: a.x < b.x ? a.x : b.x, maxX: a.x > b.x ? a.x : b.x,
                minY: a.y < b.y ? a.y : b.y, maxY: a.y > b.y ? a.y : b.y
            )
        }

        for t in all {
            for h in t.houses where h.low.x < rect.east + m && h.high.x > rect.west - m && h.low.y < rect.south + m && h.high.y > rect.north - m {
                let from = out.edges.count
                for rIdx in h.rings {
                    let r = t.rings[rIdx]
                    let lo = r.lowerBound, hi = r.upperBound
                    for i in lo..<hi {
                        let a = (t.points[i] - corner) * invMetre
                        let b = (t.points[i + 1 < hi ? i + 1 : lo] - corner) * invMetre
                        out.edges.append(makeSeg(a, b))
                    }
                }
                let loM = (h.low - corner) * invMetre, hiM = (h.high - corner) * invMetre
                out.houses.append(Near.HouseBox(lowX: loM.x, lowY: loM.y, highX: hiM.x, highY: hiM.y, edgeStart: from, edgeEnd: out.edges.count))
            }
        }

        let lowX = -margin, lowY = -margin, highX = sizeX + margin, highY = sizeY + margin
        for t in all {
            for h in t.roads where h.low.x < rect.east + m && h.high.x > rect.west - m && h.low.y < rect.south + m && h.high.y > rect.north - m {
                for rIdx in h.rings {
                    let r = t.rings[rIdx]
                    guard r.count >= 2 else { continue }
                    for i in r.lowerBound..<(r.upperBound - 1) {
                        let a = (t.points[i] - corner) * invMetre, b = (t.points[i + 1] - corner) * invMetre
                        if max(a.x, b.x) > lowX && min(a.x, b.x) < highX && max(a.y, b.y) > lowY && min(a.y, b.y) < highY {
                            out.roads.append(makeSeg(a, b))
                        }
                    }
                }
            }
        }

        // Build uniform CSR grids for O(1) house & road queries
        let cellCount = cols * rows
        if !out.houses.isEmpty {
            var starts = [Int](repeating: 0, count: cellCount + 1)
            for h in out.houses {
                let c0 = max(0, min(cols - 1, Int(((h.lowX - originX) * invCell).rounded(.down))))
                let c1 = max(0, min(cols - 1, Int(((h.highX - originX) * invCell).rounded(.down))))
                let r0 = max(0, min(rows - 1, Int(((h.lowY - originY) * invCell).rounded(.down))))
                let r1 = max(0, min(rows - 1, Int(((h.highY - originY) * invCell).rounded(.down))))
                for gy in r0...r1 { for gx in c0...c1 { starts[gy * cols + gx + 1] += 1 } }
            }
            for i in 0..<cellCount { starts[i + 1] += starts[i] }
            var fill = starts
            var grid = [Int32](repeating: 0, count: starts[cellCount])
            for (hi, h) in out.houses.enumerated() {
                let c0 = max(0, min(cols - 1, Int(((h.lowX - originX) * invCell).rounded(.down))))
                let c1 = max(0, min(cols - 1, Int(((h.highX - originX) * invCell).rounded(.down))))
                let r0 = max(0, min(rows - 1, Int(((h.lowY - originY) * invCell).rounded(.down))))
                let r1 = max(0, min(rows - 1, Int(((h.highY - originY) * invCell).rounded(.down))))
                let idx = Int32(hi)
                for gy in r0...r1 { for gx in c0...c1 { let cell = gy * cols + gx; grid[fill[cell]] = idx; fill[cell] += 1 } }
            }
            out.houseStarts = starts; out.houseGrid = grid
        }
        if !out.roads.isEmpty {
            var starts = [Int](repeating: 0, count: cellCount + 1)
            for s in out.roads {
                let c0 = max(0, min(cols - 1, Int(((s.minX - originX) * invCell).rounded(.down))))
                let c1 = max(0, min(cols - 1, Int(((s.maxX - originX) * invCell).rounded(.down))))
                let r0 = max(0, min(rows - 1, Int(((s.minY - originY) * invCell).rounded(.down))))
                let r1 = max(0, min(rows - 1, Int(((s.maxY - originY) * invCell).rounded(.down))))
                for gy in r0...r1 { for gx in c0...c1 { starts[gy * cols + gx + 1] += 1 } }
            }
            for i in 0..<cellCount { starts[i + 1] += starts[i] }
            var fill = starts
            var grid = [Int32](repeating: 0, count: starts[cellCount])
            for (si, s) in out.roads.enumerated() {
                let c0 = max(0, min(cols - 1, Int(((s.minX - originX) * invCell).rounded(.down))))
                let c1 = max(0, min(cols - 1, Int(((s.maxX - originX) * invCell).rounded(.down))))
                let r0 = max(0, min(rows - 1, Int(((s.minY - originY) * invCell).rounded(.down))))
                let r1 = max(0, min(rows - 1, Int(((s.maxY - originY) * invCell).rounded(.down))))
                let idx = Int32(si)
                for gy in r0...r1 { for gx in c0...c1 { let cell = gy * cols + gx; grid[fill[cell]] = idx; fill[cell] += 1 } }
            }
            out.roadStarts = starts; out.roadGrid = grid
        }
        return out
    }
}

/// A tree as it is drawn: where it stands on the land that is drawn there, how wide it is, which form it has. 16 bytes; `TreeShader` has the same.
nonisolated struct TreeStand: BitwiseCopyable, Sendable {
    /// 0…65535 from the west and from the north of the tile.
    var x: UInt16, y: UInt16
    /// Its foot now and before the land there became finer, 0…65535 of the tile's `span` above its `low`.
    var foot: UInt16, before: UInt16
    /// Quarters of a metre, and sixteenths of one for half the crown.
    var tall: UInt8, broad: UInt8
    /// `TreeShape`'s, and how it is turned.
    var form: UInt8, turn: UInt8
    /// From how near it is seen.
    var seed: UInt8
    /// 1: a house or a road is so near that the crown may not be drawn any wider.
    var hemmed: UInt8 = 0
    /// The way up of the land under it, to the east and to the north, −127…127.
    var lean: SIMD2<Int8>

    /// Of the half crown: how far down a slope the foot is taken from. A cone reaches the ground on its lower side too.
    static let side = (trunk: 0.15, cone: 0.55)

    /// Recursively binds up to 4 overlapping `LandSheet` samplers on the stack once across all trees of the tile.
    private static func withSamplers(_ sheets: [LandSheet], _ idx: Int, _ bound: inout [LandSheet.Sampler], _ body: (inout [LandSheet.Sampler]) -> [TreeStand]) -> [TreeStand] {
        if idx >= sheets.count || idx >= 6 { return body(&bound) }
        return sheets[idx].withSampler { s in
            bound.append(s)
            return withSamplers(sheets, idx + 1, &bound, body)
        } ?? withSamplers(sheets, idx + 1, &bound, body)
    }

    /// - Parameters:
    ///   - sheets: the land that is there, the finest first
    ///   - before: the same trees as they stood
    /// - Returns: in the order of `trees`; those that stand in a house or in a wall of rock are left out
    static func place(_ trees: [TreeFile.Tree], low: Float, range: Float, rect: MercatorRect, span: (low: Double, high: Double), sheets: [LandSheet], houses: [TreeHouses]) -> [TreeStand] {
        guard !trees.isEmpty else { return [] }
        let middle = CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - (rect.north + rect.south)))) * 180 / .pi, longitude: (rect.west + rect.east) * 180 - 180)
        let metre = LocalFrame(middle).metre, size = SIMD2(rect.width, rect.height) / metre
        let near = TreeHouses.near(houses, rect, metre)
        let invSpan = 65535.0 / (span.high - span.low)
        let invSizeX = 65535.0 / size.x, invSizeY = 65535.0 / size.y
        let inv65535 = 1.0 / 65535.0
        let dRange = Double(range) * inv65535, dLow = Double(low)
        let extraSheets = sheets.count > 6 ? Array(sheets[6...]) : []

        var bound: [LandSheet.Sampler] = []
        bound.reserveCapacity(min(sheets.count, 6))
        return withSamplers(sheets, 0, &bound) { samplers in
            var out: [TreeStand] = []
            out.reserveCapacity(trees.count)
            let sCount = samplers.count
            trees.withUnsafeBufferPointer { tP in
                for i in 0..<tP.count {
                    let t = tP[i]
                    var h = UInt32(truncatingIfNeeded: i) &* 2_654_435_761 ^ UInt32(t.x) &* 40_503 ^ UInt32(t.y) &* 30_011
                    h = (h ^ h >> 15) &* 2_246_822_519
                    h ^= h >> 13
                    let c0 = Double(h & 0xff) * (1.0 / 255.0)
                    let c1 = Double((h >> 8) & 0xff) * (1.0 / 255.0)
                    let c2 = Double((h >> 16) & 0xff) * (1.0 / 255.0)

                    var p = SIMD2(Double(t.x) * inv65535 * size.x, Double(t.y) * inv65535 * size.y)
                    var tall = Double(t.tall) * 0.25
                    let sea = dLow + Double(t.ground) * dRange
                    let high = min(1.0, max(0.0, (sea - 600) * (1.0 / 900.0)))
                    let isBush = tall < 3
                    let isFir = !isBush && (c0 < 0.12 + 0.78 * high * high * (3 - 2 * high) || tall > 32)
                    let forms = isBush ? TreeShape.bushes : isFir ? TreeShape.firs : TreeShape.leafy
                    var broad = (isBush ? min(2.2, tall * 0.75) : isFir ? min(4.4, 0.2 + tall * 0.165) : min(6, 0.4 + tall * 0.215)) * (0.86 + 0.28 * c1)

                    if let r = near.road(p, within: 2.5) {
                        p += (r.away < 0.01 ? SIMD2(1, 0) : (p - r.at) / r.away) * (2.5 - r.away)
                    }
                    var isGone = false
                    for _ in 0..<3 {
                        guard let w = near.wall(p, within: broad) else { break }
                        if w.isInside && w.away > 4 { isGone = true; break }
                        let outDir = w.away < 0.01 ? SIMD2(1, 0) : (w.isInside ? w.at - p : p - w.at) / w.away
                        p += outDir * (w.isInside ? w.away + 0.8 : min(1, broad - w.away + 0.05))
                    }
                    if !isGone, let w = near.wall(p, within: broad), w.isInside { isGone = true }
                    guard !isGone else { continue }
                    var hemmed: UInt8 = 0
                    let rAway = near.road(p, within: 12)?.away ?? .infinity
                    let wAway = near.wall(p, within: min(12, rAway))?.away ?? .infinity
                    let room = min(rAway, wAway)
                    if room < broad * 1.5 * TreeShape.bulge {
                        hemmed = 1
                        broad = min(broad, room / TreeShape.bulge)
                    }
                    guard broad > 0.45 else { continue }
                    tall = min(tall, broad * (isBush ? 1.5 : 5.5))
                    p = simd_clamp(p, .zero, size)

                    let x = rect.west + p.x * metre, y = rect.north + p.y * metre
                    var ground = sea, leanX = 0.0, leanY = 0.0
                    var sampled = false
                    for si in 0..<sCount {
                        let sr = samplers[si].rect
                        if x >= sr.west && x <= sr.east && y >= sr.north && y <= sr.south {
                            if let s = samplers[si].spot(mercator: x, y) {
                                ground = Double(s.height); leanX = Double(s.lean.x); leanY = Double(s.lean.y)
                            }
                            sampled = true
                            break
                        }
                    }
                    if !sampled && !extraSheets.isEmpty {
                        if let s = extraSheets.first(where: { x >= $0.rect.west && x <= $0.rect.east && y >= $0.rect.north && y <= $0.rect.south })?.spot(mercator: x, y) {
                            ground = Double(s.height); leanX = Double(s.lean.x); leanY = Double(s.lean.y)
                        }
                    }

                    let l2 = leanX * leanX + leanY * leanY
                    guard l2 < 0.87 * 0.87 else { continue }
                    let l = l2.squareRoot()
                    if l > 0.7 {
                        let small = 1 - 0.45 * (l - 0.7) / 0.17
                        tall *= small; broad *= small
                    }
                    if l > 0 {
                        let slope = l / (1 - l2).squareRoot()
                        ground -= slope * broad * (isBush || isFir ? side.cone : side.trunk)
                    }
                    let footF = ((ground - span.low) * invSpan).rounded()
                    let foot = UInt16(footF < 0 ? 0 : (footF > 65535 ? 65535 : footF))
                    out.append(TreeStand(
                        x: UInt16(p.x * invSizeX), y: UInt16(p.y * invSizeY), foot: foot, before: foot,
                        tall: UInt8(min(255.0, tall * 4)), broad: UInt8(min(255.0, broad * 16)),
                        form: UInt8(forms.lowerBound + min(forms.count - 1, Int(c2 * Double(forms.count)))),
                        turn: UInt8(h >> 24), seed: t.seed, hemmed: hemmed,
                        lean: SIMD2(Int8(leanX * 127), Int8(leanY * 127))
                    ))
                }
            }
            return out
        }
    }
}
