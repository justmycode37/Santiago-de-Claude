import CoreLocation
import Foundation
import simd

/// A tile of the land that is on the graphics chip, as the choice of what is drawn sees it.
nonisolated struct LandSlot: Sendable {
    let sheet: LandSheet
    /// How far down its height the line between its northern and its southern children lies: not quite the middle on Mercator's map.
    let waist: Double
    /// How far it is from the tile above it.
    let steps: LandSheet.Steps
    /// Which of the store's places it is in.
    var place: Int
    /// When it begins to show, seconds, and the frame it was last of use.
    var born: Double, used = 0

    init(_ sheet: LandSheet, steps: LandSheet.Steps, place: Int, born: Double) {
        (self.sheet, self.steps, self.place, self.born) = (sheet, steps, place, born)
        let k = sheet.key, n = Double(1 << Int(k.level)), r = sheet.rect
        waist = (LocalFrame.y((Double(k.y) + 0.5) / n * 180 - 90) - r.north) / r.height
    }
}

/// What the shader has to know of a tile, or of a quarter of it: `LandShader` has the same.
nonisolated struct LandPlace: BitwiseCopyable, Sendable {
    /// Metres round the eye, east and north, of the north-west corner; metres to the east and to the south.
    var place = SIMD4<Float>.zero
    /// Its lowest height above the eye, how much there is above that, how much of all heights is seen (they grow as the map tilts), how deep the skirt hangs.
    var heights = SIMD4<Float>.zero
    /// Metres from the eye where the coarser level begins to take over, 1 / how long that takes, how much of the tile has come in.
    var morph = SIMD4<Float>.zero
    /// Which part of the tile is drawn: x and y are above zero in it, (point − xy) · zw.
    var cut = SIMD4<Float>.zero
}

/// A run of triangles of one tile.
nonisolated struct LandRun: Sendable {
    var place: Int, uniform: Int, first: Int, count: Int
}

/// Which tiles of the land are drawn, and which are missing for it.
///
/// A tile gives way to its four children when it would be off by too much on the screen; a child that is not there yet leaves its quarter to its parent, so
/// there is always land. Towards the end of a level's reach its points move onto the next coarser level (by distance), and a tile
/// that arrives starts there as well (by time): there is no edge between two levels and nothing jumps.
nonisolated struct LandTree: Sendable {
    /// Always there, from the overview in the app.
    static let first = 6
    static let last = 18
    /// Seconds a new tile takes to come in.
    static let fade = 0.25
    /// How far a level is off, as a share of its nominal error: 95 of 100 points are nearer (0.5 … 0.9, measured in the Alps and in Bern).
    static let share = 0.7
    /// Triangles of land at most.
    static let most = 600_000

    private(set) var places: [LandPlace] = [], runs: [LandRun] = []
    private(set) var wishes: [TileQueue.Wish] = []
    private(set) var triangles = 0, tiles = 0
    /// Something is still coming in: another frame has to follow.
    private(set) var moving = false
    /// Grows while there are too many triangles: the land may be off by that much more.
    private(set) var strain = 1.0

    private var stack: [TileKey] = []

    /// How far from the eye tiles of a level are used, metres.
    /// - Parameter error: points the coarser level may be off
    static func reach(_ level: Int, error: Double, focal: Double) -> Double { LandGrid.nominal(level - 1) * share * focal / error }

    /// - Parameters:
    ///   - error: points the land may be off (`Budget.Quality.error`)
    ///   - slots: the tiles that are there. What is used of them is marked with `count`
    ///   - empty: tiles that do not exist
    mutating func choose(_ frame: WorldFrame, error: Double, count: Int, slots: inout [TileKey: LandSlot], empty: Set<TileKey>) {
        places.removeAll(keepingCapacity: true)
        runs.removeAll(keepingCapacity: true)
        wishes.removeAll(keepingCapacity: true)
        stack.removeAll(keepingCapacity: true)
        (triangles, tiles, moving) = (0, 0, false)
        let off = max(0.25, error * strain), eye = frame.eye, anchor = frame.anchor, rise = frame.rise
        let roots = LandGrid.bounds(Self.first)
        for y in roots.y { for x in roots.x {
            let k = TileKey(Self.first, x, y)
            if slots[k] != nil { stack.append(k) } else { wishes.append(TileQueue.Wish(key: k, rank: 0)) }
        } }

        while let key = stack.popLast(), let slot = slots[key] {
            slots[key]?.used = count
            let level = Int(key.level), sheet = slot.sheet, rect = sheet.rect, mine = Self.reach(level, error: off, focal: frame.focal), next = mine / 2
            let west = (rect.west - anchor.x) / anchor.metre, north = (anchor.y - rect.north) / anchor.metre
            let wide = rect.width / anchor.metre, tall = rect.height / anchor.metre
            func box(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ low: Float, _ high: Float) -> (SIMD3<Double>, SIMD3<Double>) {
                (SIMD3(west + x0 * wide, north - y1 * tall, frame.up(Double(low))), SIMD3(west + x1 * wide, north - y0 * tall, frame.up(Double(high))))
            }
            func away(_ b: (SIMD3<Double>, SIMD3<Double>)) -> Double { simd_length(simd_max(simd_max(b.0 - eye, eye - b.1), .zero)) }
            func seen(_ b: (SIMD3<Double>, SIMD3<Double>)) -> Bool {
                let d = away(b)
                return frame.sees(low: d < LandCurve.begin / 2 ? b.0 : b.0 - SIMD3(0, 0, LandCurve.drop(d + simd_length(b.1 - b.0))), high: b.1)
            }

            // Each quarter is drawn by a child, or by the tile itself.
            var own = 0
            for q in 0..<4 {
                let (x, y) = (q & 1, q >> 1), child = LandGrid.child(key, q), there = slots[child]
                var low = Float.infinity, high = -Float.infinity
                if let there { (low, high) = (there.sheet.low, there.sheet.low + there.sheet.range) } else {
                    // (by where their triangles reach, not by their number: a lake is two triangles, and two of its quarters have none of their own)
                    let edge = Float(slot.waist) * LandMesh.full
                    for part in sheet.parts.prefix(16) where part.count > 0 && (x == 0 ? part.west < LandMesh.full / 2 : part.east > LandMesh.full / 2) && (y == 0 ? part.north < edge : part.south > edge) {
                        low = min(low, part.low)
                        high = max(high, part.high)
                    }
                    if low > high { (low, high) = (sheet.low, sheet.low + sheet.range) }
                    // (what the finer one will add)
                    let more = Float(LandGrid.nominal(level))
                    (low, high) = (low - more, high + more)
                }
                let b = box(x == 0 ? 0 : 0.5, y == 0 ? 0 : slot.waist, x == 0 ? 0.5 : 1, y == 0 ? slot.waist : 1, low, high)
                guard seen(b) else { continue }
                let d = away(b)
                if level < Self.last, d < next, !empty.contains(child), LandGrid.exists(child) {
                    if there != nil { stack.append(child); continue }
                    wishes.append(TileQueue.Wish(key: child, rank: TileQueue.rank(away: d) * Float(level) / 18))
                }
                own |= 1 << q
            }
            guard own != 0 else { continue }

            tiles += 1
            let shown = min(1, max(0, (frame.time - slot.born) / Self.fade))
            if shown < 1 { moving = true }
            var p = LandPlace()
            p.place = SIMD4(Float(west - eye.x), Float(north - eye.y), Float(wide), Float(tall))
            let hang = max(0.5, Double(slot.steps.edge) * 1.5, LandGrid.nominal(level) * 1.5)
            p.heights = SIMD4(Float(frame.up(Double(sheet.low)) - eye.z), sheet.range * Float(rise), Float(rise), Float(hang * rise))
            p.morph = SIMD4(level == Self.first ? 1e9 : Float(mine * 0.7), Float(1 / (mine * 0.3)), Float(shown * shown * (3 - 2 * shown)), 0)

            func add(_ p: LandPlace, _ quarter: Int?) {
                let n = places.count
                places.append(p)
                var first = 0, count = 0
                func close() { if count > 0 { runs.append(LandRun(place: slot.place, uniform: n, first: first, count: count)); triangles += count / 3 } }
                for i in 0...16 {
                    let part = sheet.parts[i]
                    guard part.count > 0 else { continue }
                    let (x0, y0, x1, y1) = (Double(part.west) / 32767, Double(part.north) / 32767, Double(part.east) / 32767, Double(part.south) / 32767)
                    if let q = quarter, i < 16 {
                        guard q & 1 == 0 ? x0 < 0.5 : x1 > 0.5, q >> 1 == 0 ? y0 < slot.waist : y1 > slot.waist else { continue }
                    }
                    guard i == 16 || seen(box(x0, y0, x1, y1, part.low, part.high)) else { continue }
                    if first + count == Int(part.first), count > 0 { count += Int(part.count) } else { close(); (first, count) = (Int(part.first), Int(part.count)) }
                }
                close()
            }
            if own == 15 { p.cut = SIMD4(-1, -1, 1, 1); add(p, nil) } else {
                for q in 0..<4 where own >> q & 1 == 1 {
                    p.cut = SIMD4(0.5, Float(slot.waist), q & 1 == 0 ? -1 : 1, q >> 1 == 0 ? -1 : 1)
                    add(p, q)
                }
            }
        }
        // (slowly up, more slowly down: it must not swing)
        let load = Double(triangles) / Double(Self.most)
        if load > 1 { strain = min(4, strain * 1.04) } else if load < 0.8, strain > 1 { strain = max(1, strain * 0.99) }
        if load > 1 && strain < 4 { moving = true }
    }
}

/// The earth is round: what is far away stands lower. Near the camera, where houses stand, it is flat.
nonisolated enum LandCurve {
    /// Metres from the eye where it begins, and the earth's radius as the bent light sees it.
    static let begin = 12_000.0, radius = 6_371_000 * 1.15
    static func drop(_ away: Double) -> Double { let d = max(0, away - begin); return d * d / (2 * radius) }
}
