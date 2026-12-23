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
    /// Precomputed conservative height bounds for each of the four quarters (including `±nominal(level)` for missing children).
    let qLow: SIMD4<Float>, qHigh: SIMD4<Float>
    /// Which of the store's places it is in.
    var place: Int
    /// When it begins to show, seconds.
    var born: Double

    init(_ sheet: LandSheet, steps: LandSheet.Steps, place: Int, born: Double) {
        (self.sheet, self.steps, self.place, self.born) = (sheet, steps, place, born)
        let k = sheet.key, n = Double(1 << Int(k.level)), r = sheet.rect
        waist = (LocalFrame.y((Double(k.y) + 0.5) / n * 180 - 90) - r.north) / r.height
        let edge = Float(waist) * LandMesh.full, more = Float(LandGrid.nominal(Int(k.level)))
        var ql = SIMD4<Float>(repeating: .infinity), qh = SIMD4<Float>(repeating: -.infinity)
        for q in 0..<4 {
            let x = q & 1, y = q >> 1
            var lo = Float.infinity, hi = -Float.infinity
            for i in 0..<16 {
                let part = sheet.parts[i]
                if part.count > 0 && (x == 0 ? part.west < LandMesh.full / 2 : part.east > LandMesh.full / 2) && (y == 0 ? part.north < edge : part.south > edge) {
                    lo = min(lo, part.low); hi = max(hi, part.high)
                }
            }
            if lo > hi { (lo, hi) = (sheet.low, sheet.low + sheet.range) }
            ql[q] = lo - more; qh[q] = hi + more
        }
        (qLow, qHigh) = (ql, qh)
    }
}

/// What the shader has to know of a tile, or of a quarter of it: `LandShader` has the same.
nonisolated struct LandPlace: BitwiseCopyable, Sendable {
    /// Metres round the eye, east and north, of the north-west corner; metres to the east and to the south.
    var place = SIMD4<Float>.zero
    /// Its lowest height above the eye, how much there is above that, how much of all heights is seen (they grow as the map tilts), how deep the skirt hangs.
    var heights = SIMD4<Float>.zero
    /// Metres from the eye where the coarser level begins to take over, 1 / how long that takes, how much of the tile has come in; how much there is of the fine strokes on rock.
    var morph = SIMD4<Float>.zero
    /// Which part of the tile is drawn: x and y are above zero in it, (point − xy) · zw.
    var cut = SIMD4<Float>.zero
}

/// A run of triangles of one tile.
nonisolated struct LandRun: Sendable {
    var place: Int, uniform: Int, first: Int, count: Int
    var isCut: Bool = false, isSkirt: Bool = false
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
    static let most = Budget.triangles.land

    private(set) var places: [LandPlace] = [], runs: [LandRun] = []
    private(set) var wishes: [TileQueue.Wish] = []
    /// The places of the tiles that were of use, drawn or not.
    private(set) var visited: [Int] = []
    private(set) var triangles = 0, tiles = 0
    /// Something is still coming in: another frame has to follow.
    private(set) var moving = false
    /// The land may be off by that much more: grows while there are too many triangles, and with `haste`.
    private(set) var strain = 1.0
    /// How fast the picture goes by: how many times its height above the map the eye moves in a second. Nobody sees the finest land then, and it would come too late.
    private(set) var haste = 0.0
    /// How much there is of the fine strokes on rock: they go and come within half a second.
    private(set) var strokes: Float = 1
    private var last = (x: 0.0, y: 0.0, time: -1.0)

    private var stack: [TileKey] = []

    /// How far from the eye tiles of a level are used, metres.
    /// - Parameter error: points the coarser level may be off
    static func reach(_ level: Int, error: Double, focal: Double) -> Double { LandGrid.nominal(level - 1) * share * focal / error }

    /// How much more the land may be off while the map goes by that fast: nothing up to a slow drag, 1.6 in a flight.
    static func strain(haste: Double) -> Double { let t = min(1, max(0, (haste - 0.25) / 0.75)); return 1 + 0.6 * t * t * (3 - 2 * t) }

    private mutating func measure(_ f: WorldFrame) {
        let x = f.anchor.x + f.eye.x * f.anchor.metre, y = f.anchor.y - f.eye.y * f.anchor.metre, step = f.time - last.time
        // (after a rest nothing is known yet; twice in one moment says nothing)
        if step > 0.25 || last.time < 0 { haste = 0 } else if step > 0.001 {
            let (dx, dy) = (x - last.x, y - last.y), now = (dx * dx + dy * dy).squareRoot() / f.anchor.metre / step / max(50, f.eye.z)
            haste += (now - haste) * min(1, step * 12)
        } else { return }
        last = (x, y, f.time)
    }

    /// - Parameters:
    ///   - error: points the land may be off (`Budget.Quality.error`)
    ///   - slots: the tiles that are there
    ///   - empty: tiles that do not exist
    ///   - isLight: fewer triangles, and only the main strokes on rock (`Budget.Quality.isLight`)
    mutating func choose(_ frame: WorldFrame, error: Double, isLight: Bool = false, slots: [TileKey: LandSlot], empty: Set<TileKey>) {
        places.removeAll(keepingCapacity: true)
        runs.removeAll(keepingCapacity: true)
        visited.removeAll(keepingCapacity: true)
        wishes.removeAll(keepingCapacity: true)
        stack.removeAll(keepingCapacity: true)
        (triangles, tiles, moving) = (0, 0, false)
        measure(frame)
        let fine: Float = isLight ? 0 : 1
        if strokes != fine { strokes += max(-0.04, min(0.04, fine - strokes)); moving = true }
        let off = max(0.25, error * strain), eye = frame.eye, anchor = frame.anchor, rise = frame.rise
        let roots = LandGrid.bounds(Self.first)
        for y in roots.y { for x in roots.x {
            let k = TileKey(Self.first, x, y)
            if slots[k] != nil { stack.append(k) } else if !empty.contains(k) { wishes.append(TileQueue.Wish(key: k, rank: 0)) }
        } }

        while let key = stack.popLast(), let slot = slots[key] {
            visited.append(slot.place)
            let level = Int(key.level), sheet = slot.sheet, rect = sheet.rect, mine = Self.reach(level, error: off, focal: frame.focal), next = mine / 2
            let west = (rect.west - anchor.x) / anchor.metre, north = (anchor.y - rect.north) / anchor.metre
            let wide = rect.width / anchor.metre, tall = rect.height / anchor.metre
            let square = Square(west: west, north: north, wide: wide, tall: tall)

            let wholeBox = square.box(frame, 0, 0, 1, 1, sheet.low, sheet.low + sheet.range)
            let wholeAway = wholeBox.away(eye)
            let tileFull = wholeAway < LandCurve.begin / 2 && frame.fullySees(low: wholeBox.low, high: wholeBox.high)

            // Each quarter is drawn by a child, or by the tile itself.
            var own = 0
            for q in 0..<4 {
                let (x, y) = (q & 1, q >> 1), child = LandGrid.child(key, q), there = slots[child]
                let low: Float, high: Float
                if let there { (low, high) = (there.sheet.low, there.sheet.low + there.sheet.range) } else { (low, high) = (slot.qLow[q], slot.qHigh[q]) }
                let b = square.box(frame, x == 0 ? 0 : 0.5, y == 0 ? 0 : slot.waist, x == 0 ? 0.5 : 1, y == 0 ? slot.waist : 1, low, high), d = b.away(eye)
                if !tileFull { guard b.isSeen(frame, d) else { continue } }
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
            p.morph = SIMD4(level == Self.first ? 1e9 : Float(mine * 0.7), Float(1 / (mine * 0.3)), Float(shown * shown * (3 - 2 * shown)), strokes)

            if own == 15 { p.cut = SIMD4(-1, -1, 1, 1); add(p, slot, square, frame, nil, fullyInside: tileFull) } else {
                for q in 0..<4 where own >> q & 1 == 1 {
                    p.cut = SIMD4(0.5, Float(slot.waist), q & 1 == 0 ? -1 : 1, q >> 1 == 0 ? -1 : 1)
                    add(p, slot, square, frame, q, fullyInside: tileFull)
                }
            }
        }
        // Slowly up, before there are too many, and more slowly down: it must not swing, and as the levels blend by distance nothing jumps.
        let before = strain, load = Double(triangles) / Double(isLight ? Budget.light.land : Self.most), least = Self.strain(haste: haste)
        if load > 0.86 { strain = min(4, strain * (load > 0.95 ? 1.06 : 1.03)) } else if strain < least { strain = min(least, strain * 1.03) } else if load < 0.72, strain > least { strain = max(least, strain * 0.99) }
        // (it goes on when the map has stopped: at rest there is nothing left to change)
        if strain != before { moving = true }
    }

    /// The triangles of a tile, or of a quarter of it, that may be on the screen.
    private mutating func add(_ p: LandPlace, _ slot: LandSlot, _ square: Square, _ frame: WorldFrame, _ quarter: Int?, fullyInside: Bool) {
        let n = places.count, eye = frame.eye, isCut = quarter != nil
        places.append(p)
        let skirt = slot.sheet.parts[16]
        if fullyInside, !isCut {
            let surfaceCount = Int(skirt.first), skirtCount = Int(skirt.count)
            if surfaceCount > 0 {
                runs.append(LandRun(place: slot.place, uniform: n, first: 0, count: surfaceCount, isCut: false, isSkirt: false))
                triangles += surfaceCount / 3
            }
            if skirtCount > 0 {
                runs.append(LandRun(place: slot.place, uniform: n, first: surfaceCount, count: skirtCount, isCut: false, isSkirt: true))
                triangles += skirtCount / 3
            }
            return
        }
        let invFull = 1.0 / 32767.0
        var first = 0, count = 0
        for i in 0..<16 {
            let part = slot.sheet.parts[i]
            guard part.count > 0 else { continue }
            let x0 = Double(part.west) * invFull, y0 = Double(part.north) * invFull, x1 = Double(part.east) * invFull, y1 = Double(part.south) * invFull
            if let q = quarter { guard q & 1 == 0 ? x0 < 0.5 : x1 > 0.5, q >> 1 == 0 ? y0 < slot.waist : y1 > slot.waist else { continue } }
            if !fullyInside {
                let b = square.box(frame, x0, y0, x1, y1, part.low, part.high)
                guard b.isSeen(frame, b.away(eye)) else { continue }
            }
            if count > 0, first + count == Int(part.first) { count += Int(part.count); continue }
            if count > 0 {
                runs.append(LandRun(place: slot.place, uniform: n, first: first, count: count, isCut: isCut, isSkirt: false))
                triangles += count / 3
            }
            (first, count) = (Int(part.first), Int(part.count))
        }
        if count > 0 {
            runs.append(LandRun(place: slot.place, uniform: n, first: first, count: count, isCut: isCut, isSkirt: false))
            triangles += count / 3
        }
        if skirt.count > 0 {
            runs.append(LandRun(place: slot.place, uniform: n, first: Int(skirt.first), count: Int(skirt.count), isCut: isCut, isSkirt: true))
            triangles += Int(skirt.count) / 3
        }
    }

    /// Where a tile lies, metres; a part of it with its heights is a box. (No closures: they would take memory in every frame.)
    private struct Square {
        var west: Double, north: Double, wide: Double, tall: Double
        @inline(__always) func box(_ f: WorldFrame, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ low: Float, _ high: Float) -> Box {
            Box(low: SIMD3(west + x0 * wide, north - y1 * tall, f.up(Double(low))), high: SIMD3(west + x1 * wide, north - y0 * tall, f.up(Double(high))))
        }
    }
    private struct Box {
        var low: SIMD3<Double>, high: SIMD3<Double>
        @inline(__always) func away(_ eye: SIMD3<Double>) -> Double { simd_length(simd_max(simd_max(low - eye, eye - high), .zero)) }
        @inline(__always) func isSeen(_ f: WorldFrame, _ away: Double) -> Bool {
            f.sees(low: away < LandCurve.begin / 2 ? low : low - SIMD3(0, 0, LandCurve.drop(away + simd_length(high - low))), high: high)
        }
    }
}

/// The earth is round: what is far away stands lower. Near the camera, where houses stand, it is flat.
nonisolated enum LandCurve {
    /// Metres from the eye where it begins, and the earth's radius as the bent light sees it.
    static let begin = 12_000.0, radius = 6_371_000 * 1.15
    static func drop(_ away: Double) -> Double { let d = max(0, away - begin); return d * d / (2 * radius) }
}
