import CoreLocation
import Foundation
import simd

/// One piece of the land as the graphics chip draws it: 64 × 64 squares over a part of a tile. The shader (`LandShader`) has the same.
nonisolated struct LandPatch: BitwiseCopyable, Sendable {
    /// Metres round the eye, east and north, of its north-west corner; its width and height.
    var place = SIMD4<Float>.zero
    /// Where it lies in its tile and in the coarser one it is mixed with: the corner, and the size (0…1).
    var fine = SIMD4<Float>.zero, coarse = SIMD4<Float>.zero
    /// The lowest height of each tile (above the eye) and how much there is above it.
    var heights = SIMD4<Float>.zero
    /// Where the coarser one begins to take over (metres from the eye) and 1 / how long it takes, how much of its own tile has come in, how deep its skirt hangs.
    var morph = SIMD4<Float>.zero
    /// The slices of the two tiles; which level it is; how many squares are drawn as one.
    var layers = SIMD4<UInt32>.zero
}

/// A tile of the land that is on the graphics chip.
nonisolated struct LandSlot: Sendable {
    var layer: Int
    var low: Float, range: Float
    var quarters: [LandTile.Quarter]
    /// When it begins to show, seconds.
    var born: Double
    /// The frame it was last of use.
    var used = 0
}

/// Which pieces of the land are drawn, and which tiles are missing for it: a tree of squares cut finer the nearer they are.
///
/// Near the end of a level's reach its land turns into that of the next coarser level (`morph`), so there is no edge between
/// the two and nothing jumps when the camera moves. A piece takes its heights from the finest tile there is above it: that is the overview
/// in the app when nothing else came, so there is always land.
nonisolated struct LandTree: Sendable {
    /// Tiles are used from here (always there) …
    static let first = 6
    /// … to here: more than a metre between its points nobody sees.
    static let last = 17
    /// Seconds a new tile takes to come in.
    static let fade = 0.2
    /// Squares of a piece.
    static let cells = LandGrid.cells / 2
    /// Metres from north to south, of a piece of level 0.
    static let span = 20_015_087.0

    private(set) var patches: [LandPatch] = []
    private(set) var wishes: [TileQueue.Wish] = []
    /// How many triangles there are in it.
    private(set) var triangles = 0
    /// Something is still coming in: another frame has to follow.
    private(set) var moving = false

    private var stack: [TileKey] = []
    private var wished: Set<TileKey> = []

    /// How far a piece of a level is used, in its own heights, for a land that may be off by `error` points.
    static func reach(_ error: Double) -> Double { 7 / max(0.5, error) }

    /// - Parameters:
    ///   - error: points the land may be off (`Budget.Quality.error`)
    ///   - slots: the tiles that are there. What is used of them is marked with `count`
    ///   - empty: tiles that do not exist
    mutating func choose(_ frame: WorldFrame, error: Double, count: Int, slots: inout [TileKey: LandSlot], empty: Set<TileKey>) {
        patches.removeAll(keepingCapacity: true)
        wishes.removeAll(keepingCapacity: true)
        wished.removeAll(keepingCapacity: true)
        (triangles, moving) = (0, false)
        let reach = Self.reach(error), eye = frame.eye, anchor = frame.anchor
        let roots = LandGrid.bounds(Self.first + 1)
        stack.removeAll(keepingCapacity: true)
        for y in roots.y { for x in roots.x { stack.append(TileKey(Self.first + 1, x, y)) } }

        while let node = stack.popLast() {
            let level = Int(node.level), rect = LandGrid.rect(node)
            // The finest tile there is for it, and the next one above that.
            let ideal = LandGrid.parent(node)
            var at = ideal, fine: LandSlot?
            while at.level >= Self.first { if let s = slots[at], s.born <= frame.time { fine = s; break }; at = LandGrid.parent(at) }
            guard let fine else { continue }
            let quarter = at == ideal ? (node.y & 1 == 1 ? 0 : 2) + Int(node.x & 1) : nil

            let low: Double, high: Double
            if let quarter { (low, high) = (Double(fine.quarters[quarter].low), Double(fine.quarters[quarter].high)) } else { (low, high) = (Double(fine.low), Double(fine.low + fine.range)) }
            let slack = LandGrid.error(Int(at.level)) * 1.5
            let west = (rect.west - anchor.x) / anchor.metre, east = (rect.east - anchor.x) / anchor.metre
            let north = (anchor.y - rect.north) / anchor.metre, south = (anchor.y - rect.south) / anchor.metre
            let from = SIMD3(west, south, low - slack), to = SIMD3(east, north, high + slack)
            let gap = simd_max(simd_max(from - eye, eye - to), .zero), away = max(1, simd_length(gap))
            let size = north - south
            guard frame.sees(low: from - SIMD3(0, 0, LandCurve.drop(away + size)), high: to) else { continue }

            if level <= Self.last, away < reach * size, !empty.contains(ideal) {
                let (x, y) = (Int(node.x) * 2, Int(node.y) * 2)
                for k in 0..<4 { stack.append(TileKey(level + 1, x + k & 1, y + k >> 1)) }
                // (its own tile would not be drawn, but shows something sooner)
                if at.level + 2 < ideal.level { wish(LandGrid.parent(ideal, up: Int(ideal.level - at.level) / 2), away * 0.25, slots, empty) }
                continue
            }
            if at != ideal { wish(ideal, away, slots, empty) }

            slots[at]?.used = count
            var above = LandGrid.parent(at), coarse: LandSlot?
            while above.level >= Self.first { if let s = slots[above], s.born <= frame.time { coarse = s; break }; above = LandGrid.parent(above) }
            if coarse != nil { slots[above]?.used = count }

            // (the next coarser level takes over where this one ends; a tile from further up already is that)
            let end = 2 * reach * size, begin = end * 0.7
            let shown = coarse == nil ? 1 : min(1, (frame.time - fine.born) / Self.fade)
            if shown < 1 { moving = true }
            let morphs = coarse != nil && at == ideal
            var p = LandPatch()
            p.place = SIMD4(Float(west - eye.x), Float(north - eye.y), Float(east - west), Float(north - south))
            p.fine = Self.part(rect, of: LandGrid.rect(at))
            p.coarse = coarse == nil ? p.fine : Self.part(rect, of: LandGrid.rect(above))
            let c = coarse ?? fine
            p.heights = SIMD4(Float(Double(fine.low) - eye.z), fine.range, Float(Double(c.low) - eye.z), c.range)
            p.morph = SIMD4(morphs ? Float(begin) : 1e9, morphs ? Float(1 / (end - begin)) : 0, Float(shown * shown * (3 - 2 * shown)), Float(LandGrid.error(max(Self.first, level - 2)) * 1.5))
            // Fewer triangles where the land is even.
            var step = 1
            if let quarter {
                let loss = fine.quarters[quarter].loss, most = Float(error * 0.25 * away / frame.focal)
                for k in 0..<4 where loss[k] <= most { step = 2 << k }
            } else {
                step = min(16, 1 << Int(ideal.level - at.level)) // (there is no more in it)
            }
            p.layers = SIMD4(UInt32(fine.layer), UInt32(c.layer), UInt32(level), UInt32(step))
            patches.append(p)
            let n = Self.cells / step
            triangles += n * n * 2 + n * 8
        }
    }

    private mutating func wish(_ k: TileKey, _ away: Double, _ slots: [TileKey: LandSlot], _ empty: Set<TileKey>) {
        guard LandGrid.exists(k), slots[k] == nil, !empty.contains(k), wished.insert(k).inserted else { return }
        wishes.append(TileQueue.Wish(key: k, rank: TileQueue.rank(away: away)))
    }

    /// Where a piece of Mercator's map lies in a tile, each 0…1.
    static func part(_ r: MercatorRect, of t: MercatorRect) -> SIMD4<Float> {
        SIMD4(Float((r.west - t.west) / t.width), Float((r.north - t.north) / t.height), Float(r.width / t.width), Float(r.height / t.height))
    }
}

/// The earth is round: what is far away stands lower. Nothing is drawn so far away but the land, so near the camera, where houses stand, it is flat.
nonisolated enum LandCurve {
    /// Metres from the eye where it begins, and the earth's radius as the bent light sees it.
    static let begin = 12_000.0, radius = 6_371_000 * 1.15
    static func drop(_ away: Double) -> Double { let d = max(0, away - begin); return d * d / (2 * radius) }
}

/// The heights of the land as it is drawn, for everything that stands on it.
nonisolated struct LandHeights: Sendable {
    /// The tiles that are on the graphics chip, their heights in memory (mapped from the disk).
    private var tiles: [TileKey: (blob: TileBlob, low: Float, range: Float, rect: MercatorRect)] = [:]
    /// Grows with every tile that comes or goes, and where the last one was: what stands there looks again.
    private(set) var version = 0
    private(set) var changed: MercatorRect?

    mutating func add(_ k: TileKey, _ blob: TileBlob) {
        let head = blob.array(0, as: Float.self)
        guard head.count == 2 else { return }
        let rect = LandGrid.rect(k)
        tiles[k] = (blob, head[0], head[1], rect)
        (version, changed) = (version + 1, rect)
    }
    mutating func remove(_ k: TileKey) { tiles[k] = nil }

    /// Metres above the sea; nil where there is no land (yet).
    func height(at p: CLLocationCoordinate2D) -> Double? { height(LocalFrame.x(p.longitude), LocalFrame.y(p.latitude), p) }

    private func height(_ x: Double, _ y: Double, _ p: CLLocationCoordinate2D) -> Double? {
        var k = LandGrid.key(LandTree.last, p)
        while k.level >= LandTree.first {
            if let t = tiles[k] {
                return Double(t.blob.read(2, as: UInt16.self) { LandTile.height($0, t.low, t.range, (x - t.rect.west) / t.rect.width, (y - t.rect.north) / t.rect.height) })
            }
            k = LandGrid.parent(k)
        }
        return nil
    }
}
