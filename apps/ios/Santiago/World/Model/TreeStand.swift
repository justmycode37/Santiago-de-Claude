import CoreLocation
import Foundation
import simd

/// The outlines of houses and the middles of roads and tracks in one of swisstopo's map tiles: no crown grows into a house or over the middle of a road.
nonisolated struct TreeHouses: Sendable {
    private struct House: Sendable { var low: SIMD2<Double>, high: SIMD2<Double>, rings: [Range<Int>] }
    /// On Mercator's square.
    private var points: [SIMD2<Double>] = [], houses: [House] = [], roads: [House] = []
    /// Ways in woods and what hangs in the air or runs on water: trees may stand over these.
    private static let free: Set<String> = [
        "path",
        "footway",
        "trail",
        "track",
        "via_ferrata",
        "ferry",
        "car_ferry",
        "cable_car",
        "chair_lift",
        "gondola",
        "drag_lift",
        "aerialway_transportation",
        "aerialway_closed",
        "aerialway_goods",
        "goods_conveyor",
        "mask_terrain"
    ]

    init() {}
    init(_ tile: VectorTile, _ key: TileKey) {
        let n = Double(1 << Int(key.level)), at = SIMD2(Double(key.x), Double(key.y)) / n
        func take(_ l: VectorTile.Layer, _ f: VectorTile.Feature) -> House {
            let unit = 1 / (n * Double(l.extent))
            func place(_ p: SIMD2<Int32>) -> SIMD2<Double> {
                at + SIMD2<Double>(Double(p.x), Double(p.y)) * unit
            }
            var rings: [Range<Int>] = []
            for r in l
                .lines[f.lines]
            {
                let from = points.count; points += l.points[r].map(place); rings.append(from ..< points.count)
            }
            return House(low: place(f.low), high: place(f.high), rings: rings)
        }
        if let l = tile.layers["building"] { for f in l.features where f.kind == .area { houses.append(take(l, f)) } }
        if let l = tile.layers["transportation"] {
            let kind = l.keys["class"], over = l.keys["brunnel"]
            for f in l.features where f.kind == .line {
                if case let .text(k) = l.value(f, kind), !Self.free.contains(k),
                   l.value(f, over) != .text("tunnel")
                { roads.append(take(
                    l,
                    f
                )) }
            }
        }
    }

    /// Those near a tile of trees, round its north-west corner in metres to the east and to the south.
    struct Near: Sendable {
        fileprivate var roads: [(a: SIMD2<Double>, b: SIMD2<Double>)] = [], edges: [(
            a: SIMD2<Double>,
            b: SIMD2<Double>
        )] = [], houses: [(low: SIMD2<Double>, high: SIMD2<Double>, edges: Range<Int>)] = []

        /// The nearest middle of a road or track, and how far it is.
        func road(_ p: SIMD2<Double>, within reach: Double) -> (at: SIMD2<Double>, away: Double)? {
            var best: (at: SIMD2<Double>, away: Double)?, reach = reach
            for (a, b) in roads
                where p.x > min(a.x, b.x) - reach && p.x < max(a.x, b.x) + reach && p.y > min(a.y, b.y) - reach && p
                .y < max(
                    a.y,
                    b.y
                ) + reach
            {
                let d = b - a, q = a + d * min(1, max(0, simd_dot(p - a, d) / max(1e-9, simd_length_squared(d)))),
                    away = simd_length(p - q)
                if away < reach { best = (q, away); reach = away }
            }
            return best
        }

        /// The nearest wall: where, how far, and whether the point is inside that house.
        func wall(_ p: SIMD2<Double>, within reach: Double) -> (at: SIMD2<Double>, away: Double, isInside: Bool)? {
            var best: (at: SIMD2<Double>, away: Double, isInside: Bool)?
            for h in houses
                where p.x > h.low.x - reach && p.x < h.high.x + reach && p.y > h.low.y - reach && p.y < h.high
                .y + reach
            {
                var inside = false, near = (at: SIMD2<Double>.zero, away: Double.infinity)
                for i in h.edges {
                    let (a, b) = edges[i], d = b - a, q = a + d * min(
                        1,
                        max(0, simd_dot(p - a, d) / max(1e-9, simd_length_squared(d)))
                    ), away = simd_length(p - q)
                    if away < near.away { near = (q, away) }
                    if (a.y > p.y) != (b.y > p.y), p.x < a.x + d.x * (p.y - a.y) / d.y { inside.toggle() }
                }
                // (inside one of them counts before all others)
                if inside || near.away < reach,
                   best
                       .map({ inside && !$0.isInside || inside == $0.isInside && near.away < $0.away }) ?? true
                { best = (
                    near.at,
                    near.away,
                    inside
                ) }
            }
            return best
        }
    }

    static func near(_ all: [TreeHouses], _ rect: MercatorRect, _ metre: Double, margin: Double = 20) -> Near {
        var out = Near()
        let corner = SIMD2(rect.west, rect.north), m = margin * metre
        for t in all {
            for h in t.houses
                where h.low.x < rect.east + m && h.high.x > rect.west - m && h.low.y < rect.south + m && h.high.y > rect
                .north - m
            {
                let from = out.edges.count
                for r in h.rings { for i in r { out.edges.append((
                    (t.points[i] - corner) / metre,
                    (t.points[i + 1 < r.upperBound ? i + 1 : r.lowerBound] - corner) / metre
                )) } }
                out.houses.append(((h.low - corner) / metre, (h.high - corner) / metre, from ..< out.edges.count))
            }
        }
        // (only the pieces of a road that come near: it may go through the whole tile)
        let low = SIMD2(-margin, -margin), high = SIMD2(rect.width, rect.height) / metre + margin
        for t in all {
            for h in t.roads
                where h.low.x < rect.east + m && h.high.x > rect.west - m && h.low.y < rect.south + m && h.high.y > rect
                .north - m
            {
                for r in h.rings { for i in r.dropLast() {
                    let a = (t.points[i] - corner) / metre, b = (t.points[i + 1] - corner) / metre
                    if max(a.x, b.x) > low.x, min(a.x, b.x) < high.x, max(a.y, b.y) > low.y,
                       min(a.y, b.y) < high.y
                    { out.roads.append((
                        a,
                        b
                    )) }
                } }
            }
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

    /// - Parameters:
    ///   - sheets: the land that is there, the finest first
    ///   - before: the same trees as they stood
    ///   - ropes: the cableways: under a cabin's way none is higher than leaves it free
    /// - Returns: in the order of `trees`; those that stand in a house or in a wall of rock are left out
    static func place(
        _ trees: [TreeFile.Tree],
        low: Float,
        range: Float,
        rect: MercatorRect,
        span: (low: Double, high: Double),
        sheets: [LandSheet],
        houses: [TreeHouses],
        ropes: CablewayIndex? = nil
    ) -> [TreeStand] {
        let middle = CLLocationCoordinate2D(
            latitude: atan(sinh(.pi * (1 - (rect.north + rect.south)))) * 180 / .pi,
            longitude: (rect.west + rect.east) * 180 - 180
        )
        let metre = LocalFrame(middle).metre, size = SIMD2(rect.width, rect.height) / metre, near = TreeHouses.near(
            houses,
            rect,
            metre
        ), lanes = CablewayLanes(ropes, rect, metre)
        var out: [TreeStand] = []
        out.reserveCapacity(trees.count)
        for (i, t) in trees.enumerated() {
            // (by chance, the same each time)
            var h = UInt32(truncatingIfNeeded: i) &* 2_654_435_761 ^ UInt32(t.x) &* 40_503 ^ UInt32(t.y) &* 30_011
            h = (h ^ h >> 15) &* 2_246_822_519
            h ^= h >> 13
            func chance(_ k: UInt32) -> Double {
                Double(h >> (k * 8) & 0xff) / 255
            }
            var p = SIMD2(Double(t.x), Double(t.y)) / 65535 * size, tall = Double(t.tall) / 4
            let sea = Double(low) + Double(t.ground) / 65535 * Double(range), high = min(1, max(0, (sea - 600) / 900))
            let isBush = tall < 3,
                isFir = !isBush && (chance(0) < 0.12 + 0.78 * high * high * (3 - 2 * high) || tall > 32)
            let forms = isBush ? TreeShape.bushes : isFir ? TreeShape.firs : TreeShape.leafy
            // (the scan does not say how wide a crown is; swisstopo's own model of a tree is 0.4 times as wide as it is high)
            var broad = (isBush ? min(2.2, tall * 0.75) : isFir ? min(4.4, 0.2 + tall * 0.165) : min(
                6,
                0.4 + tall * 0.215
            )) * (0.86 + 0.28 * chance(1))
            // Off the middle of a road.
            if let r = near
                .road(p, within: 2.5) { p += (r.away < 0.01 ? SIMD2(1, 0) : (p - r.at) / r.away) * (2.5 - r.away) }
            // Out of the houses: a step away from the wall, and what is still too wide becomes smaller.
            var isGone = false
            for _ in 0 ..< 3 {
                guard let w = near.wall(p, within: broad) else { break }
                if w.isInside, w.away > 4 { isGone = true; break }
                let out = w.away < 0.01 ? SIMD2(1, 0) : (w.isInside ? w.at - p : p - w.at) / w.away
                p += out * (w.isInside ? w.away + 0.8 : min(1, broad - w.away + 0.05))
            }
            if let w = near.wall(p, within: broad), w.isInside { isGone = true }
            var hemmed: UInt8 = 0
            let room = min(near.road(p, within: 12)?.away ?? .infinity, near.wall(p, within: 12)?.away ?? .infinity)
            if room < broad * 1.5 * TreeShape.bulge { hemmed = 1; broad = min(broad, room / TreeShape.bulge) }
            guard !isGone, broad > 0.45 else { continue }
            tall = min(tall, broad * (isBush ? 1.5 : 5.5))
            p = simd_clamp(p, .zero, size)

            let x = rect.west + p.x * metre, y = rect.north + p.y * metre
            var ground = sea, lean = SIMD2<Double>.zero
            if let s = sheets
                .first(where: { x >= $0.rect.west && x <= $0.rect.east && y >= $0.rect.north && y <= $0.rect.south })?
                .spot(
                    mercator: x,
                    y
                )
            {
                (ground, lean) = (Double(s.height), SIMD2(Double(s.lean.x), Double(s.lean.y)))
            }
            // Under a cabin.
            if let most = lanes.highest(p, broad: broad), most - ground < tall {
                guard most - ground > 1.5 else { continue }
                tall = most - ground
                broad = min(broad, tall * 0.6)
            }
            // In a wall of rock (from 60 degrees) none stands, it would hang before it, and on the way there they are smaller.
            let l = simd_length(lean)
            guard l < 0.87 else { continue }
            let small = 1 - 0.45 * max(0, l - 0.7) / 0.17
            (tall, broad) = (tall * small, broad * small)
            // On a slope the lower side counts, so that nothing hovers.
            let slope = simd_length(lean) / (1 - simd_length_squared(lean)).squareRoot()
            ground -= slope * broad * (forms == TreeShape.leafy ? side.trunk : side.cone)
            let foot = UInt16(max(0, min(65535, ((ground - span.low) / (span.high - span.low) * 65535).rounded())))
            out.append(TreeStand(
                x: UInt16(p.x / size.x * 65535),
                y: UInt16(p.y / size.y * 65535),
                foot: foot,
                before: foot,
                tall: UInt8(min(255, tall * 4)),
                broad: UInt8(min(255, broad * 16)),
                form: UInt8(forms.lowerBound + min(forms.count - 1, Int(chance(2) * Double(forms.count)))),
                turn: UInt8(h >> 24),
                seed: t.seed,
                hemmed: hemmed,
                lean: SIMD2(Int8(lean.x * 127), Int8(lean.y * 127))
            ))
        }
        return out
    }
}
