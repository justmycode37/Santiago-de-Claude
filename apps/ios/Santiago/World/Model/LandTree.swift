import CoreLocation
import Foundation
import simd

/// A tile of the land that is on the graphics chip, as the choice of what is drawn sees it.
nonisolated struct LandSlot: Sendable {
    let key: TileKey
    let rect: MercatorRect
    let low: Float, range: Float
    let parts: [LandMesh.Part]
    /// How many corners its triangles have in all: behind those of the skirt are the lids' (`LandMesh.lids`).
    let corners: Int
    /// The decoded mesh for height queries; populated immediately from zero-copy `land-gpu` on warm starts.
    var sheet: LandSheet?
    /// How far down its height the line between its northern and its southern children lies: not quite the middle on Mercator's map.
    let waist: Double
    /// How far it is from the tile above it.
    let steps: LandSheet.Steps
    /// Level of the ancestor this tile's morph deltas (`step`/`leanAbove`) were baked against (may skip intermediate levels).
    let aboveLevel: Int
    /// Which of the store's places it is in.
    var place: Int
    /// When it begins to show, seconds.
    var born: Double
    /// When it was baked anew onto the tile above it, which came after it, seconds: from then on it goes over to that by distance, little by little.
    var joined = -Double.infinity
    /// Monotonic identity assigned by `LandStore` so reused places and retained overview slots distinguish stale background work.
    let serial: UInt64

    init(
        _ sheet: LandSheet,
        steps: LandSheet.Steps,
        place: Int,
        born: Double,
        serial: UInt64 = 0,
        aboveLevel: Int? = nil
    ) {
        self.key = sheet.key
        self.rect = sheet.rect
        self.low = sheet.low
        self.range = sheet.range
        self.parts = sheet.parts
        self.corners = sheet.corners
        self.sheet = sheet
        self.aboveLevel = aboveLevel ?? (Int(sheet.key.level) - 1)
        (self.steps, self.place, self.born, self.serial) = (steps, place, born, serial)
        let k = sheet.key, n = Double(1 << Int(k.level)), r = sheet.rect
        waist = (LocalFrame.y((Double(k.y) + 0.5) / n * 180 - 90) - r.north) / r.height
    }

    /// Fast initializer from pre-baked GPU-layout disk cache; `sheet` may be attached immediately or suspended by test hooks.
    init(
        key: TileKey,
        low: Float,
        range: Float,
        parts: [LandMesh.Part],
        corners: Int? = nil,
        steps: LandSheet.Steps,
        place: Int,
        born: Double,
        serial: UInt64 = 0,
        aboveLevel: Int? = nil
    ) {
        let r = LandGrid.rect(key)
        self.key = key
        self.rect = r
        self.low = low
        self.range = range
        self.parts = parts
        self.corners = corners ?? Int(parts[16].first + parts[16].count)
        self.sheet = nil
        self.aboveLevel = aboveLevel ?? (Int(key.level) - 1)
        (self.steps, self.place, self.born, self.serial) = (steps, place, born, serial)
        let n = Double(1 << Int(key.level))
        waist = (LocalFrame.y((Double(key.y) + 0.5) / n * 180 - 90) - r.north) / r.height
    }
}

/// What the shader has to know of a tile, or of a clipped sub-rectangle of it: `LandShader` has the same.
nonisolated struct LandPlace: BitwiseCopyable, Sendable {
    /// Metres round the eye, east and north, of the north-west corner; metres to the east and to the south.
    var place = SIMD4<Float>.zero
    /// Its lowest height above the eye, how much there is above that, how much of all heights is seen (they grow as the map tilts), how deep the skirt hangs.
    var heights = SIMD4<Float>.zero
    /// Metres from the eye where the coarser level begins to take over, 1 / how long that takes, how much of the tile has come in; how much there is of the fine strokes on rock.
    var morph = SIMD4<Float>.zero
    /// Which sub-rectangle `[u0, v0, u1, v1]` of the tile is drawn (`x < -1.5` draws the whole tile; outer edges use `-0.5` / `1.5` so skirts stay unclipped).
    var cut = SIMD4<Float>.zero
}

/// A run of triangles of one tile.
nonisolated struct LandRun: Sendable {
    var place: Int, uniform: Int, first: Int, count: Int
}

/// One clipped interior edge of a partially drawn tile that hangs a skirt down to seal against a finer neighbour.
nonisolated struct LandInnerCut: Sendable {
    var key: TileKey, place: Int, uniform: Int, serial: UInt64
    /// `true` for a vertical line (`x == cut`, spanning `y in span0...span1`); `false` for horizontal (`y == cut`, spanning `x in span0...span1`).
    var isVertical: Bool
    var cut: UInt16, span0: UInt16, span1: UInt16
    /// What lies in the tile's openings is drawn, too (`LandTree.choose`, `isOpen`).
    var isClosed = false
}

/// Which tiles of the land are drawn, and which are missing for it.
///
/// A tile gives way directly to its settled target descendants without downloading covered intermediate ancestors:
/// loaded ancestors are clipped with `clip_distance[4]` to any uncovered visible sub-rectangles while fine tiles arrive in parallel.
/// Any drawn tile reaching into its distance-morph band (`> 0.68 × reach`) loads its direct `level - 1` parent so every settled level border blends seamlessly in height and shading.
nonisolated struct LandTree: Sendable {
    /// Always there, from the overview in the app.
    static let first = 6
    static let last = 18
    /// Seconds a new tile takes to come in.
    static let fade = 0.25
    /// How far a level is off, as a share of its nominal error: 95 of 100 points are nearer (0.5 … 0.9, measured in the Alps and in Bern).
    static let share = 0.7
    /// Distance-morph starts at `0.70 × reach`; load the direct `level - 1` parent whenever a drawn tile's farthest corner exceeds `0.68 × reach`
    /// so every settled level boundary has its direct parent baked and active (while tiles wholly nearer than that still skip covered ancestors).
    private static let morphParentMargin = 0.68
    /// Triangles of land at most.
    static let most = Budget.triangles.land

    private(set) var places: [LandPlace] = [], runs: [LandRun] = [], innerCuts: [LandInnerCut] = []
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
    /// For films made frame by frame: where the eye comes past in the whole shot, on Mercator's map and metres above the sea. The land is then as fine from the first
    /// frame to the last as the nearest of these places asks for, and never changes its shape: a level that gives way to the next shows on a cliff.
    var path: [(x: Double, y: Double, sea: Double)] = []
    private var last = (x: 0.0, y: 0.0, time: -1.0)
    private var panDir = SIMD2<Double>.zero

    private var countedTiles: Set<TileKey> = []
    /// `slotPartBounds` of the tiles that were not there, each with the serial of the tile above it that said so.
    private var partBounds: [TileKey: (serial: UInt64, bounds: PartBounds)] = [:]

    /// How far from the eye tiles of a level are used, metres.
    /// - Parameter error: points the coarser level may be off
    static func reach(_ level: Int, error: Double,
                      focal: Double) -> Double
    {
        LandGrid.nominal(level - 1) * share * focal / error
    }

    /// How much more the land may be off while the map goes by that fast: nothing up to a slow drag, 1.6 in a flight.
    static func strain(haste: Double) -> Double {
        let t = min(1, max(0, (haste - 0.25) / 0.75)); return 1 + 0.6 * t * t *
            (3 - 2 * t)
    }

    private mutating func measure(_ f: WorldFrame) {
        let x = f.anchor.x + f.eye.x * f.anchor.metre, y = f.anchor.y - f.eye.y * f.anchor.metre,
            step = f.time - last.time
        // (after a rest nothing is known yet; twice in one moment says nothing)
        if step > 0.25 || last.time < 0 {
            haste = 0
            panDir = .zero
        } else if step > 0.001 {
            let d = SIMD2((x - last.x) / f.anchor.metre, -(y - last.y) / f.anchor.metre)
            let len = simd_length(d)
            let now = len / step / max(50, f.eye.z)
            haste += (now - haste) * min(1, step * 12)
            if len / step > 15 {
                let dir = d / max(len, 1e-6)
                panDir = simd_length_squared(panDir) < 0.01 ? dir : simd_normalize(panDir * 0.8 + dir * 0.2)
            } else { panDir *= 0.85 }
        } else { return }
        last = (x, y, f.time)
    }

    /// Priority for a terrain tile: bundled overview (`z6..z9`) first, then `essential` (`isClear` column under screen center,
    /// up to `z15`), then coarse-to-medium visible land (`<= z15`) strictly near-before-far (`0.85 × TileQueue.rank`, lower half
    /// of screen ahead of horizon), and fine detail polish (`z16..z18`) behind near houses so 3D buildings appear before fine polish.
    @inline(__always) private func landRank(
        _ level: Int,
        away d: Double,
        box: Box,
        frame: WorldFrame,
        isEssential: Bool = false
    ) -> Float {
        if level <= 9 { return Float(level - Self.first) * 4 + Float(min(d, 50_000)) * 0.0001 }
        let mid = (box.low + box.high) * 0.5
        let side: Double
        if let p = frame.point(mid) {
            let nx = abs(Double(p.x) / Double(frame.size.width) * 2 - 1)
            let py = Double(p.y) / Double(frame.size.height)
            // `y = 0` is the top/horizon and `y = height` is the bottom foreground: keep the lower half strictly ahead of the upper horizon.
            if py >= 0.5 {
                side = min(0.35, nx * 0.35)
            } else {
                let above = max(0, min(1, (0.5 - py) * 2))
                side = min(1, 0.35 + above * 0.65 + nx * 0.2)
            }
        } else { side = 1 }
        var ahead = 0.0
        if simd_length_squared(panDir) > 0.04 {
            let to = SIMD2(mid.x - frame.eye.x, mid.y - frame.eye.y)
            let len = simd_length(to)
            if len > 1 { ahead = simd_dot(to / len, panDir) }
        }
        let r = Double(TileQueue.rank(away: d, side: side, ahead: ahead))
        if isEssential { return Float(20 + Double(level - 10) * 4 + min(r, 50_000) * 0.001) }
        if level >= 16 { return Float(2_200 + Double(level - 16) * 400 + r * 0.35) }
        return max(80, Float(r * 0.85))
    }

    /// Heights above the sea, metres (`slotPartBounds`).
    private struct PartBounds { var visLow: Float, visHigh: Float, distLow: Float, distHigh: Float }
    private enum DrawState { case offscreen, useAncestor, partial, drawn }
    private struct VisitResult { var state: DrawState; var edgeStep: Float = 0; var needsParent = false }

    /// - Parameters:
    ///   - error: points the land may be off (`Budget.Quality.error`)
    ///   - slots: the tiles that are there
    ///   - empty: tiles that do not exist
    ///   - isLight: fewer triangles, and only the main strokes on rock (`Budget.Quality.isLight`)
    ///   - allowPredict: whether to descend unloaded subtrees to emit direct target leaf wishes (false on non-`due` frames or when `LandStore.isEarlyFull`)
    ///   - essential: first-look terrain column under camera middle (`WorldRenderer.isClear`) that keeps top priority
    ///   - under: how many of `slots` lie under a tile (`LandStore.under`); counted here where it is not given. (No closure: one written after the call is `isOpen`, whatever comes to these.)
    ///   - isOpen: whether what a tile leaves out for tunnels and galleries (`LandCut.mouth`, `LandCut.hasLid`) is left out: only once those are drawn. Until then it is land like the rest. (Asked for tiles with an opening only.)
    mutating func choose(
        _ frame: WorldFrame, error: Double, isLight: Bool = false,
        slots: [TileKey: LandSlot], empty: Set<TileKey>,
        allowPredict: Bool = true, essential: Set<TileKey> = [],
        under: [TileKey: Int]? = nil,
        isOpen: (TileKey) -> Bool = { _ in true }
    ) {
        places.removeAll(keepingCapacity: true)
        runs.removeAll(keepingCapacity: true)
        innerCuts.removeAll(keepingCapacity: true)
        visited.removeAll(keepingCapacity: true)
        wishes.removeAll(keepingCapacity: true)
        countedTiles.removeAll(keepingCapacity: true)
        (triangles, tiles, moving) = (0, 0, false)
        measure(frame)
        let fine: Float = isLight ? 0 : 1
        if strokes != fine { strokes += max(-0.04, min(0.04, fine - strokes)); moving = true }
        let off = max(0.25, error * strain), eye = frame.eye, anchor = frame.anchor
        let land = DatedSet.land.now, landTable = WorldIndex.app?.landTable(day: land.day, version: land.version)
        var morphParentWishes: Set<TileKey> = []
        let stands = path.map { SIMD3(
            ($0.x - anchor.x) / anchor.metre,
            (anchor.y - $0.y) / anchor.metre,
            frame.up($0.sea)
        ) }
        /// (in a film levels do not go over into each other: no parent is needed for that)
        let blends = path.isEmpty
        /// Something of it is nearer than `reach`: to the eye, or in a film to any place the eye comes past.
        @inline(__always) func isWithin(_ reach: Double, _ box: Box,
                                        _ away: Double) -> Bool
        {
            stands.isEmpty ? away < reach : stands.contains { box.away(
                $0
            ) < reach }
        }

        // Fallback ancestor set when callers (unit tests) don't pass `LandStore.under`.
        var fallbackAncestors: Set<TileKey>?
        if under == nil, !slots.isEmpty {
            var set = Set<TileKey>()
            set.reserveCapacity(slots.count * 4)
            for k in slots.keys where k.level > Self.first {
                var p = LandGrid.parent(k)
                while p.level >= Self.first {
                    if !set.insert(p).inserted { break }
                    p = LandGrid.parent(p)
                }
            }
            fallbackAncestors = set
        }
        @inline(__always) func hasDesc(_ k: TileKey) -> Bool {
            if let under { return (under[k] ?? 0) > 0 }
            return fallbackAncestors?.contains(k) ?? false
        }

        /// Between which heights the land of a tile that is not there lies, as far as the tile above it knows: for whether it is seen (`visLow…visHigh`: all of that tile's land there, and as much more as it may be off,
        /// so that no peak is left out at the edge of the screen), and for how far away it is (`distLow…distHigh`: a coarse one says that at single points, or distant hills would seem near).
        /// - Parameters:
        ///   - child: the tile that is not there: it lies in `slot` from `u0`, `v0` to `u1`, `v1`
        ///   - level: of the tile above it
        @inline(__always) func slotPartBounds(
            _ slot: LandSlot,
            _ child: TileKey,
            _ u0: Double,
            _ v0: Double,
            _ u1: Double,
            _ v1: Double,
            atLevel level: Int
        ) -> PartBounds {
            let ancLevel = Int(slot.key.level), ancNom = LandGrid.nominal(ancLevel)
            // (asked for in every frame while the tiles come; what a tile says never changes)
            let isKept = ancLevel <= 11 && slot.serial != 0 && slot.sheet != nil
            if isKept, let kept = partBounds[child], kept.serial == slot.serial { return kept.bounds }
            let x0 = Float(u0) * LandMesh.full, x1 = Float(u1) * LandMesh.full
            let y0 = Float(v0) * LandMesh.full, y1 = Float(v1) * LandMesh.full
            var low = Float.infinity, high = -Float.infinity
            for i in 0 ..< 16 {
                let part = slot.parts[i]
                if part.count > 0 && part.west < x1 && part.east > x0 && part.north < y1 && part.south > y0 {
                    if part.low < low { low = part.low }
                    if part.high > high { high = part.high }
                }
            }
            if low > high { (low, high) = (slot.low, slot.low + slot.range) }
            let span = max(0, Double(high - low)), visMore = Float(ancNom), distMore = Float(min(
                ancNom,
                LandGrid.nominal(level) + span * 0.25
            ))
            var bounds = PartBounds(
                visLow: low - visMore,
                visHigh: high + visMore,
                distLow: low - distMore,
                distHigh: high + distMore
            )
            if ancLevel <= 11, span > 60, let sheet = slot.sheet {
                var sLow = Float.infinity, sHigh = -Float.infinity
                @inline(__always) func sample(_ u: Double, _ v: Double) {
                    if let spot = sheet.spot(u, v) {
                        if spot.height < sLow { sLow = spot.height }
                        if spot.height > sHigh { sHigh = spot.height }
                    }
                }
                sample((u0 + u1) * 0.5, (v0 + v1) * 0.5)
                if level >= ancLevel + 4 {
                    sample(u0, v0); sample(u1, v0); sample(u0, v1); sample(u1, v1)
                    // (its sixteenth is far bigger than the tile then: with the highest of that, all that lies below the screen and beside it would be fetched in the mountains, too)
                    if let all = sheet.heights(u0, v0, u1, v1) { (bounds.visLow, bounds.visHigh) = (
                        all.low - visMore,
                        all.high + visMore
                    ) }
                }
                if sLow <= sHigh {
                    let localErr = Float(min(ancNom, max(LandGrid.nominal(level), ancNom * 0.35)))
                    (bounds.distLow, bounds.distHigh) = (
                        max(bounds.visLow, sLow - localErr),
                        min(bounds.visHigh, sHigh + localErr)
                    )
                }
            }
            if isKept {
                if partBounds.count >= 4096 { partBounds.removeAll(keepingCapacity: true) }
                partBounds[child] = (slot.serial, bounds)
            }
            return bounds
        }

        @inline(__always) func makePlace(_ slot: LandSlot, _ square: Square, _ mine: Double,
                                         childStep: Float) -> (place: LandPlace, hang: Double)
        {
            if countedTiles.insert(slot.key).inserted { tiles += 1 }
            let shown = min(1, max(0, (frame.time - slot.born) / Self.fade))
            if shown < 1 { moving = true }
            let level = Int(slot.key.level)
            var p = LandPlace()
            p.place = SIMD4(
                Float(square.west - eye.x),
                Float(square.north - eye.y),
                Float(square.wide),
                Float(square.tall)
            )
            let hang = max(
                0.5,
                Double(slot.steps.edge) * 1.5,
                (Double(slot.steps.most) + Double(childStep)) * 1.25,
                LandGrid.nominal(level) * 2.5
            )
            p.heights = SIMD4(
                Float((Double(slot.low) - frame.shift) * frame.order - eye.z),
                slot.range * Float(frame.order),
                Float(frame.order),
                Float(hang * frame.order)
            )
            let noDistanceMorph = !blends || level == Self.first || slot
                .aboveLevel != level - 1 || slots[LandGrid.parent(slot.key)] == nil
            // (baked anew while it was seen, the band where it goes over grows inwards from the end of its reach: nothing jumps)
            let joined = min(1, max(0, (frame.time - slot.joined) / Self.fade))
            if joined < 1, !noDistanceMorph { moving = true }
            p.morph = SIMD4(
                noDistanceMorph ? 1e9 : Float(mine * (1 - 0.3 * joined * joined * (3 - 2 * joined))),
                Float(1 / (mine * 0.3)),
                Float(shown * shown * (3 - 2 * shown)),
                strokes
            )
            return (p, hang)
        }

        @inline(__always) func emitSubRect(
            _ slot: LandSlot,
            _ square: Square,
            _ mine: Double,
            _ u0: Double,
            _ v0: Double,
            _ u1: Double,
            _ v1: Double,
            childStep: Float,
            _ closed: Range<Int>?
        ) {
            var (p, hang) = makePlace(slot, square, mine, childStep: childStep)
            let hasWest = u0 > 1e-6, hasNorth = v0 > 1e-6, hasEast = u1 < 1 - 1e-6, hasSouth = v1 < 1 - 1e-6
            let cU0: Float = hasWest ? Float(u0) : -0.5
            let cV0: Float = hasNorth ? Float(v0) : -0.5
            let cU1: Float = hasEast ? Float(u1) : 1.5
            let cV1: Float = hasSouth ? Float(v1) : 1.5
            p.cut = SIMD4(cU0, cV0, cU1, cV1)
            let uniformIndex = places.count
            add(p, slot, square, frame, SIMD4(u0, v0, u1, v1), closed)

            // Emit hanging skirts along every interior cut edge of this sub-rectangle (`cut` strictly inside `[cU0..cU1]`/`[cV0..cV1]`
            // so Metal fast-math never clips it, and `span0...span1` extending slightly past `[cV0..cV1]`/`[cU0..cU1]` so GPU `clip_distance` trims exact corners).
            guard hasWest || hasEast || hasNorth || hasSouth else { return }
            let scale = Double(LandMesh.full)
            let lowH = slot.low - Float(hang), highH = slot.low + slot.range
            var sU0: UInt16 = hasWest ? UInt16(min(32766, max(0, Int(floor(u0 * scale))))) : 0
            if hasWest, sU0 > 0, Float(sU0) / LandMesh.full > cU0 - 1e-6 { sU0 -= 1 }
            var sU1: UInt16 = hasEast ? UInt16(min(32767, max(1, Int(ceil(u1 * scale))))) : 32767
            if hasEast, sU1 < 32767, Float(sU1) / LandMesh.full < cU1 + 1e-6 { sU1 += 1 }
            var sV0: UInt16 = hasNorth ? UInt16(min(32766, max(0, Int(floor(v0 * scale))))) : 0
            if hasNorth, sV0 > 0, Float(sV0) / LandMesh.full > cV0 - 1e-6 { sV0 -= 1 }
            var sV1: UInt16 = hasSouth ? UInt16(min(32767, max(1, Int(ceil(v1 * scale))))) : 32767
            if hasSouth, sV1 < 32767, Float(sV1) / LandMesh.full < cV1 + 1e-6 { sV1 += 1 }

            if hasWest, sV0 < sV1 {
                var q = UInt16(min(32766, max(1, Int(ceil(u0 * scale)))))
                if q < 32766, Float(q) / LandMesh.full < cU0 + 1e-6 { q += 1 }
                if Float(q) / LandMesh.full < cU1 {
                    let b = square.box(frame, u0, v0, u0, v1, lowH, highH)
                    if b.isSeen(frame, b.away(eye)) {
                        innerCuts.append(LandInnerCut(
                            key: slot.key,
                            place: slot.place,
                            uniform: uniformIndex,
                            serial: slot.serial,
                            isVertical: true,
                            cut: q,
                            span0: sV0,
                            span1: sV1,
                            isClosed: closed != nil
                        ))
                    }
                }
            }
            if hasEast, sV0 < sV1 {
                var q = UInt16(min(32766, max(1, Int(floor(u1 * scale)))))
                if q > 1, Float(q) / LandMesh.full > cU1 - 1e-6 { q -= 1 }
                if Float(q) / LandMesh.full > cU0 {
                    let b = square.box(frame, u1, v0, u1, v1, lowH, highH)
                    if b.isSeen(frame, b.away(eye)) {
                        innerCuts.append(LandInnerCut(
                            key: slot.key,
                            place: slot.place,
                            uniform: uniformIndex,
                            serial: slot.serial,
                            isVertical: true,
                            cut: q,
                            span0: sV0,
                            span1: sV1,
                            isClosed: closed != nil
                        ))
                    }
                }
            }
            if hasNorth, sU0 < sU1 {
                var q = UInt16(min(32766, max(1, Int(ceil(v0 * scale)))))
                if q < 32766, Float(q) / LandMesh.full < cV0 + 1e-6 { q += 1 }
                if Float(q) / LandMesh.full < cV1 {
                    let b = square.box(frame, u0, v0, u1, v0, lowH, highH)
                    if b.isSeen(frame, b.away(eye)) {
                        innerCuts.append(LandInnerCut(
                            key: slot.key,
                            place: slot.place,
                            uniform: uniformIndex,
                            serial: slot.serial,
                            isVertical: false,
                            cut: q,
                            span0: sU0,
                            span1: sU1,
                            isClosed: closed != nil
                        ))
                    }
                }
            }
            if hasSouth, sU0 < sU1 {
                var q = UInt16(min(32766, max(1, Int(floor(v1 * scale)))))
                if q > 1, Float(q) / LandMesh.full > cV1 - 1e-6 { q -= 1 }
                if Float(q) / LandMesh.full > cV0 {
                    let b = square.box(frame, u0, v1, u1, v1, lowH, highH)
                    if b.isSeen(frame, b.away(eye)) {
                        innerCuts.append(LandInnerCut(
                            key: slot.key,
                            place: slot.place,
                            uniform: uniformIndex,
                            serial: slot.serial,
                            isVertical: false,
                            cut: q,
                            span0: sU0,
                            span1: sU1,
                            isClosed: closed != nil
                        ))
                    }
                }
            }
        }

        /// What of a tile with an opening is drawn beside its parts while that is closed: it lies before the skirt and behind it, with that it is one run. Nil: it has none, or it is open.
        @inline(__always) func closedPart(_ slot: LandSlot) -> Range<Int>? {
            let drawn = Int(slot.parts[15].first + slot.parts[15].count), skirt = slot.parts[16]
            guard drawn < Int(skirt.first) || Int(skirt.first + skirt.count) < slot.corners else { return nil }
            return isOpen(slot.key) ? nil : drawn ..< slot.corners
        }

        /// Emits uncovered `.useAncestor` quadrants of `[u0..u1] × [v0..v1]`, merging adjacent sibling quadrants into strips to minimize draw calls and overdraw.
        @inline(__always) func emitUncovered(
            _ slot: LandSlot,
            _ square: Square,
            _ mine: Double,
            _ u0: Double,
            _ v0: Double,
            _ midU: Double,
            _ midV: Double,
            _ u1: Double,
            _ v1: Double,
            _ s: (DrawState, DrawState, DrawState, DrawState),
            childStep: Float
        ) {
            let closed = closedPart(slot)
            let a0 = s.0 == .useAncestor, a1 = s.1 == .useAncestor, a2 = s.2 == .useAncestor, a3 = s.3 == .useAncestor
            if a0 && a1 {
                emitSubRect(slot, square, mine, u0, v0, u1, midV, childStep: childStep, closed)
                if a2 { emitSubRect(slot, square, mine, u0, midV, midU, v1, childStep: childStep, closed) }
                if a3 { emitSubRect(slot, square, mine, midU, midV, u1, v1, childStep: childStep, closed) }
            } else if a2 && a3 {
                emitSubRect(slot, square, mine, u0, midV, u1, v1, childStep: childStep, closed)
                if a0 { emitSubRect(slot, square, mine, u0, v0, midU, midV, childStep: childStep, closed) }
                if a1 { emitSubRect(slot, square, mine, midU, v0, u1, midV, childStep: childStep, closed) }
            } else if a0 && a2 {
                emitSubRect(slot, square, mine, u0, v0, midU, v1, childStep: childStep, closed)
                if a1 { emitSubRect(slot, square, mine, midU, v0, u1, midV, childStep: childStep, closed) }
                if a3 { emitSubRect(slot, square, mine, midU, midV, u1, v1, childStep: childStep, closed) }
            } else if a1 && a3 {
                emitSubRect(slot, square, mine, midU, v0, u1, v1, childStep: childStep, closed)
                if a0 { emitSubRect(slot, square, mine, u0, v0, midU, midV, childStep: childStep, closed) }
                if a2 { emitSubRect(slot, square, mine, u0, midV, midU, v1, childStep: childStep, closed) }
            } else {
                if a0 { emitSubRect(slot, square, mine, u0, v0, midU, midV, childStep: childStep, closed) }
                if a1 { emitSubRect(slot, square, mine, midU, v0, u1, midV, childStep: childStep, closed) }
                if a2 { emitSubRect(slot, square, mine, u0, midV, midU, v1, childStep: childStep, closed) }
                if a3 { emitSubRect(slot, square, mine, midU, midV, u1, v1, childStep: childStep, closed) }
            }
        }

        @inline(__always) func tileSquare(_ r: MercatorRect) -> Square {
            Square(
                west: (r.west - anchor.x) / anchor.metre,
                north: (anchor.y - r.north) / anchor.metre,
                wide: r.width / anchor.metre,
                tall: r.height / anchor.metre
            )
        }

        @inline(__always) func childExists(_ c: TileKey) -> Bool {
            !empty.contains(c) && LandGrid.exists(c) && (c.level < 10 || landTable?.contains(c) != false)
        }

        // Virtual descent when even z6 roots are absent on Frame 1: wishes visible bundled z9 overview tiles alongside z6 roots.
        func wishOverviewLeaves(_ key: TileKey) {
            let level = Int(key.level)
            guard level < LandSource.inside else { return }
            let rect = LandGrid.rect(key), next = Self.reach(level, error: off, focal: frame.focal) / 2
            let n = Double(1 << level)
            let waist = (LocalFrame.y((Double(key.y) + 0.5) / n * 180 - 90) - rect.north) / rect.height
            let sq = tileSquare(rect)
            for q in 0 ..< 4 {
                let child = LandGrid.child(key, q)
                guard !empty.contains(child), LandGrid.exists(child) else { continue }
                let (x, y) = (q & 1, q >> 1)
                let b = sq.box(
                    frame,
                    x == 0 ? 0 : 0.5,
                    y == 0 ? 0 : waist,
                    x == 0 ? 0.5 : 1,
                    y == 0 ? waist : 1,
                    150,
                    4700
                )
                let d = b.away(eye)
                guard d < next, b.isSeen(frame, d) else { continue }
                if child.level == LandSource.inside {
                    wishes.append(TileQueue.Wish(
                        key: child,
                        rank: landRank(Int(child.level), away: d, box: b, frame: frame)
                    ))
                } else {
                    wishOverviewLeaves(child)
                }
            }
        }

        func visitVirtual(
            _ key: TileKey,
            ancestor: LandSlot,
            ancSquare: Square,
            ancMine: Double,
            u0: Double,
            v0: Double,
            u1: Double,
            v1: Double,
            box: Box,
            away d: Double,
            far: Double
        ) -> VisitResult {
            let level = Int(key.level), mine = Self.reach(level, error: off, focal: frame.focal), next = mine / 2
            // From a coarse ancestor (< z15), cap virtual descent at z16 so real z15/z16 local heights decide z17/z18
            // without bounding-box overshoot (while still descending to draw already-loaded deeper descendants).
            let ancLevel = Int(ancestor.key.level)
            let maxVirtual = ancLevel < 15 ? 16 : Self.last
            if level >= Self.last {
                if level <= maxVirtual {
                    if allowPredict, blends, level > Self.first, ancLevel != level - 1,
                       far > Self.morphParentMargin * mine
                    {
                        return VisitResult(state: .useAncestor, needsParent: true)
                    }
                    wishes.append(TileQueue.Wish(
                        key: key,
                        rank: landRank(level, away: d, box: box, frame: frame, isEssential: essential.contains(key))
                    ))
                }
                return VisitResult(state: .useAncestor)
            }
            let rect = LandGrid.rect(key), n = Double(1 << level)
            let waist = (LocalFrame.y((Double(key.y) + 0.5) / n * 180 - 90) - rect.north) / rect.height
            let sq = tileSquare(rect)
            let midU = (u0 + u1) * 0.5, midV = v0 + (v1 - v0) * waist
            var states = (DrawState.offscreen, DrawState.offscreen, DrawState.offscreen, DrawState.offscreen)
            var maxChildStep: Float = 0
            var needsSelf = false
            var childNeedsParent = false
            for q in 0 ..< 4 {
                let (x, y) = (q & 1, q >> 1), child = LandGrid.child(key, q)
                let cU0 = x == 0 ? u0 : midU, cU1 = x == 0 ? midU : u1
                let cV0 = y == 0 ? v0 : midV, cV1 = y == 0 ? midV : v1
                let (visLow, visHigh, distLow, distHigh): (Float, Float, Float, Float)
                if let there = slots[child] {
                    (visLow, visHigh, distLow, distHigh) = (
                        there.low,
                        there.low + there.range,
                        there.low,
                        there.low + there.range
                    )
                } else {
                    let b = slotPartBounds(ancestor, child, cU0, cV0, cU1, cV1, atLevel: level)
                    (visLow, visHigh, distLow, distHigh) = (b.visLow, b.visHigh, b.distLow, b.distHigh)
                }
                let qx0 = x == 0 ? 0.0 : 0.5, qx1 = x == 0 ? 0.5 : 1.0, qy0 = y == 0 ? 0.0 : waist,
                    qy1 = y == 0 ? waist : 1.0
                let visBox = sq.box(frame, qx0, qy0, qx1, qy1, visLow, visHigh)
                guard visBox.isSeen(frame, visBox.away(eye)) else { continue }
                let cb = sq.box(frame, qx0, qy0, qx1, qy1, distLow, distHigh)
                let cd = cb.away(eye)
                let cFar = max(visBox.farAway(eye), cb.farAway(eye))
                let st: DrawState
                if isWithin(next, cb, cd), childExists(child) {
                    if let there = slots[child] {
                        let res = visitLoaded(there)
                        st = res.state
                        maxChildStep = max(maxChildStep, res.edgeStep)
                    } else if hasDesc(child) {
                        let res = visitVirtual(
                            child,
                            ancestor: ancestor,
                            ancSquare: ancSquare,
                            ancMine: ancMine,
                            u0: cU0,
                            v0: cV0,
                            u1: cU1,
                            v1: cV1,
                            box: cb,
                            away: cd,
                            far: cFar
                        )
                        st = res.state
                        maxChildStep = max(maxChildStep, res.edgeStep)
                        if res.needsParent { childNeedsParent = true }
                    } else if allowPredict, level < maxVirtual {
                        let res = visitVirtual(
                            child,
                            ancestor: ancestor,
                            ancSquare: ancSquare,
                            ancMine: ancMine,
                            u0: cU0,
                            v0: cV0,
                            u1: cU1,
                            v1: cV1,
                            box: cb,
                            away: cd,
                            far: cFar
                        )
                        st = res.state
                        maxChildStep = max(maxChildStep, res.edgeStep)
                        if res.needsParent { childNeedsParent = true }
                    } else if level >= maxVirtual {
                        if level == maxVirtual { needsSelf = true }
                        st = .useAncestor
                    } else {
                        // Always emit the missing direct child even when `!allowPredict` so `isSettled` stays false and `LandPart.prepare` wakes.
                        wishes.append(TileQueue.Wish(
                            key: child,
                            rank: landRank(
                                level + 1,
                                away: cd,
                                box: cb,
                                frame: frame,
                                isEssential: essential.contains(child)
                            )
                        ))
                        st = .useAncestor
                    }
                } else {
                    if level <= maxVirtual { needsSelf = true }
                    st = .useAncestor
                }
                switch q { case 0: states.0 = st; case 1: states.1 = st; case 2: states.2 = st; default: states.3 = st }
            }
            let anyPartial = states.0 == .partial || states.1 == .partial || states.2 == .partial || states
                .3 == .partial
            let anyDrawn = anyPartial || states.0 == .drawn || states.1 == .drawn || states.2 == .drawn || states
                .3 == .drawn
            let anyAnc = states.0 == .useAncestor || states.1 == .useAncestor || states.2 == .useAncestor || states
                .3 == .useAncestor
            if anyPartial, level == maxVirtual { needsSelf = true }
            if childNeedsParent { needsSelf = true }
            // If this tile itself will be drawn inside its distance-morph band (> 0.68 × mine), load its direct `level - 1` parent first
            // so this tile bakes once with exact morph deltas against `level - 1` (never leaving hard seams along level borders).
            let drawnInMorphBand = blends && needsSelf && !childNeedsParent && level <= maxVirtual && far > Self
                .morphParentMargin * mine
            let deferForParent = allowPredict && drawnInMorphBand && level > Self.first && ancLevel != level - 1
            // Wish this tile if it is needed at rest (`needsSelf`) or it is an uncovered bundled z9 overview tile (0 network bytes),
            // still deferring when this tile itself is drawn in its morph band without its direct `level - 1` parent (e.g. bundled z8 before z9).
            if (needsSelf && level <= maxVirtual && !deferForParent) ||
                (allowPredict && level == LandSource.inside && (anyAnc || anyPartial) && !deferForParent)
            {
                wishes.append(TileQueue.Wish(
                    key: key,
                    rank: landRank(level, away: d, box: box, frame: frame, isEssential: essential.contains(key))
                ))
            }
            if !anyDrawn { return VisitResult(
                state: anyAnc ? .useAncestor : .offscreen,
                edgeStep: maxChildStep,
                needsParent: deferForParent
            ) }
            if anyAnc {
                emitUncovered(ancestor, ancSquare, ancMine, u0, v0, midU, midV, u1, v1, states, childStep: maxChildStep)
            }
            return VisitResult(
                state: level > maxVirtual && (anyAnc || anyPartial) ? .partial : .drawn,
                edgeStep: maxChildStep,
                needsParent: deferForParent
            )
        }

        func visitLoaded(_ slot: LandSlot) -> VisitResult {
            visited.append(slot.place)
            let key = slot.key, level = Int(key.level), mine = Self.reach(level, error: off, focal: frame.focal),
                next = mine / 2
            let maxVirtual = level < 15 ? 16 : Self.last
            let sq = tileSquare(slot.rect)
            var states = (DrawState.offscreen, DrawState.offscreen, DrawState.offscreen, DrawState.offscreen)
            var maxChildStep: Float = 0
            var anyOwnLeaf = false
            for q in 0 ..< 4 {
                let (x, y) = (q & 1, q >> 1), child = LandGrid.child(key, q)
                let qU0 = x == 0 ? 0.0 : 0.5, qU1 = x == 0 ? 0.5 : 1.0
                let qV0 = y == 0 ? 0.0 : slot.waist, qV1 = y == 0 ? slot.waist : 1.0
                let (visLow, visHigh, distLow, distHigh): (Float, Float, Float, Float)
                if let there = slots[child] {
                    (visLow, visHigh, distLow, distHigh) = (
                        there.low,
                        there.low + there.range,
                        there.low,
                        there.low + there.range
                    )
                } else {
                    let b = slotPartBounds(slot, child, qU0, qV0, qU1, qV1, atLevel: level)
                    (visLow, visHigh, distLow, distHigh) = (b.visLow, b.visHigh, b.distLow, b.distHigh)
                }
                let visBox = sq.box(frame, qU0, qV0, qU1, qV1, visLow, visHigh)
                guard visBox.isSeen(frame, visBox.away(eye)) else { continue }
                let b = sq.box(frame, qU0, qV0, qU1, qV1, distLow, distHigh), d = b.away(eye)
                let cFar = max(visBox.farAway(eye), b.farAway(eye))
                let st: DrawState
                if level < Self.last, isWithin(next, b, d), childExists(child) {
                    if let there = slots[child] {
                        let res = visitLoaded(there)
                        st = res.state
                        maxChildStep = max(maxChildStep, res.edgeStep)
                    } else if hasDesc(child) || (allowPredict && level < maxVirtual) {
                        let res = visitVirtual(
                            child,
                            ancestor: slot,
                            ancSquare: sq,
                            ancMine: mine,
                            u0: qU0,
                            v0: qV0,
                            u1: qU1,
                            v1: qV1,
                            box: b,
                            away: d,
                            far: cFar
                        )
                        st = res.state
                        maxChildStep = max(maxChildStep, res.edgeStep)
                    } else {
                        // Always emit the missing direct child even when `!allowPredict` (`!due`, `isFull`, or `isEarlyFull`) so `isSettled` stays false and `LandPart.prepare` wakes.
                        wishes.append(TileQueue.Wish(
                            key: child,
                            rank: landRank(
                                level + 1,
                                away: d,
                                box: b,
                                frame: frame,
                                isEssential: essential.contains(child)
                            )
                        ))
                        st = .useAncestor
                    }
                } else {
                    anyOwnLeaf = true
                    st = .useAncestor
                }
                switch q { case 0: states.0 = st; case 1: states.1 = st; case 2: states.2 = st; default: states.3 = st }
            }
            let ownEdge = min(500, slot.steps.edge + maxChildStep)
            let anyDrawn = states.0 == .drawn || states.1 == .drawn || states.2 == .drawn || states.3 == .drawn
                || states.0 == .partial || states.1 == .partial || states.2 == .partial || states.3 == .partial
            let anyAnc = states.0 == .useAncestor || states.1 == .useAncestor || states.2 == .useAncestor || states
                .3 == .useAncestor
            guard anyAnc else { return VisitResult(state: anyDrawn ? .drawn : .offscreen, edgeStep: ownEdge) }
            // If this tile itself has a settled leaf quadrant reaching into its distance-morph band without its direct `level - 1` parent
            // (e.g. after zooming out or out-of-order arrival), wish the missing parent so `LandStore` re-bakes its morph deltas against it.
            // Temporary ancestors waiting for finer children (`!anyOwnLeaf`) never pull extra coarse parents.
            if anyOwnLeaf, blends, level > Self.first {
                let slotBox = sq.box(frame, 0, 0, 1, 1, slot.low, slot.low + slot.range)
                if slotBox.farAway(eye) > Self.morphParentMargin * mine {
                    let parentKey = LandGrid.parent(key)
                    if slots[parentKey] == nil, childExists(parentKey), morphParentWishes.insert(parentKey).inserted {
                        wishes.append(TileQueue.Wish(
                            key: parentKey,
                            rank: landRank(
                                level - 1,
                                away: slotBox.away(eye),
                                box: slotBox,
                                frame: frame,
                                isEssential: essential.contains(parentKey)
                            )
                        ))
                    }
                }
            }
            if !anyDrawn {
                var (p, _) = makePlace(slot, sq, mine, childStep: 0)
                p.cut = SIMD4(-2, -2, 2, 2)
                add(p, slot, sq, frame, nil, closedPart(slot))
            } else {
                emitUncovered(slot, sq, mine, 0, 0, 0.5, slot.waist, 1, 1, states, childStep: maxChildStep)
            }
            return VisitResult(state: .drawn, edgeStep: ownEdge)
        }

        let roots = LandGrid.bounds(Self.first)
        for y in roots.y { for x in roots.x {
            let k = TileKey(Self.first, x, y)
            if let slot = slots[k] {
                _ = visitLoaded(slot)
            } else if !empty.contains(k) {
                wishes.append(TileQueue.Wish(key: k, rank: 0))
                if allowPredict { wishOverviewLeaves(k) }
            }
        } }

        if wishes.count > 192 {
            wishes.sort { $0.rank < $1.rank }
            wishes.removeLast(wishes.count - 192)
        }

        // Slowly up, before there are too many, and more slowly down: it must not swing, and as the levels blend by distance nothing jumps.
        let before = strain, load = Double(triangles) / Double(isLight ? Budget.light.land : Self.most),
            least = Self.strain(haste: haste)
        if !path.isEmpty { strain = 1 } else if load > 0.86 { strain = min(4, strain * (load > 0.95 ? 1.06 : 1.03)) }
        else if strain < least { strain = min(
            least,
            strain * 1.03
        ) } else if load < 0.72, strain > least { strain = max(least, strain * 0.99) }
        // (it goes on when the map has stopped: at rest there is nothing left to change)
        if strain != before { moving = true }
    }

    /// The triangles of a tile, or of a clipped sub-rectangle `(u0, v0, u1, v1)` of it, that may be on the screen.
    /// - Parameter closed: when what lies in the openings is drawn, too: that, with the skirt
    private mutating func add(
        _ p: LandPlace,
        _ slot: LandSlot,
        _ square: Square,
        _ frame: WorldFrame,
        _ subRect: SIMD4<Double>?,
        _ closed: Range<Int>?
    ) {
        let n = places.count, eye = frame.eye
        places.append(p)
        var first = 0, count = 0
        for i in 0 ... 17 {
            var part = i < 17 ? slot.parts[i] : LandMesh.Part()
            if i == 16, let closed { (part.first, part.count) = (UInt32(closed.lowerBound), UInt32(closed.count)) }
            if i < 17 {
                guard part.count > 0 else { continue }
                if i < 16 {
                    let (x0, y0, x1, y1) = (
                        Double(part.west) / 32767,
                        Double(part.north) / 32767,
                        Double(part.east) / 32767,
                        Double(part.south) / 32767
                    )
                    let share: Double
                    if let sub = subRect {
                        guard x0 < sub.z, x1 > sub.x, y0 < sub.w, y1 > sub.y else { continue }
                        let ox = min(x1, sub.z) - max(x0, sub.x), oy = min(y1, sub.w) - max(y0, sub.y)
                        share = min(1, (ox * oy) / max(1e-9, (x1 - x0) * (y1 - y0)))
                    } else { share = 1 }
                    let b = square.box(frame, x0, y0, x1, y1, part.low, part.high)
                    guard b.isSeen(frame, b.away(eye)) else { continue }
                    triangles += share >= 1 ? Int(part.count) / 3 : max(
                        1,
                        Int((Double(part.count / 3) * share).rounded())
                    )
                } else {
                    // Emit skirts on every uncovered sub-rectangle that touches an outer tile edge (`clip_distance` clips each skirt cleanly to its sub-rect) and count only the unclipped edge share.
                    var edgeShare = 1.0
                    if let sub = subRect {
                        edgeShare = 0
                        if sub.x <= 1e-6 { edgeShare += (sub.w - sub.y) * 0.25 }
                        if sub.z >= 1 - 1e-6 { edgeShare += (sub.w - sub.y) * 0.25 }
                        if sub.y <= 1e-6 { edgeShare += (sub.z - sub.x) * 0.25 }
                        if sub.w >= 1 - 1e-6 { edgeShare += (sub.z - sub.x) * 0.25 }
                        // (what closes an opening may lie anywhere in the tile, not only at its edge)
                        guard edgeShare > 0 || closed != nil else { continue }
                    }
                    let skirt = Int(slot.parts[16].count) / 3,
                        inside = subRect.map { ($0.z - $0.x) * ($0.w - $0.y) } ?? 1
                    triangles += edgeShare >= 1 ? skirt : edgeShare > 0 ? max(
                        1,
                        Int((Double(skirt) * edgeShare).rounded())
                    ) : 0
                    if closed != nil { triangles += Int((Double(Int(part.count) / 3 - skirt) * inside).rounded(.up)) }
                }
                if count > 0, first + count == Int(part.first) { count += Int(part.count); continue }
            }
            if count > 0 {
                runs.append(LandRun(place: slot.place, uniform: n, first: first, count: count))
            }
            (first, count) = (Int(part.first), Int(part.count))
        }
    }

    /// Where a tile lies, metres; a part of it with its heights is a box. (No closures: they would take memory in every frame.)
    private struct Square {
        var west: Double, north: Double, wide: Double, tall: Double
        @inline(__always) func box(
            _ f: WorldFrame,
            _ x0: Double,
            _ y0: Double,
            _ x1: Double,
            _ y1: Double,
            _ low: Float,
            _ high: Float
        ) -> Box {
            Box(
                low: SIMD3(west + x0 * wide, north - y1 * tall, f.up(Double(low))),
                high: SIMD3(west + x1 * wide, north - y0 * tall, f.up(Double(high)))
            )
        }
    }
    private struct Box {
        var low: SIMD3<Double>, high: SIMD3<Double>
        @inline(__always) func away(_ eye: SIMD3<Double>) -> Double {
            simd_length(simd_max(
                simd_max(low - eye, eye - high),
                .zero
            ))
        }
        @inline(__always) func farAway(_ eye: SIMD3<Double>) -> Double {
            simd_length(simd_max(
                simd_abs(low - eye),
                simd_abs(high - eye)
            ))
        }
        @inline(__always) func isSeen(_ f: WorldFrame, _ away: Double) -> Bool {
            f.sees(
                low: away < LandCurve
                    .begin / 2 ? low : low - SIMD3(0, 0, LandCurve.drop(away + simd_length(high - low))),
                high: high
            )
        }
    }
}

/// The earth is round: what is far away stands lower. Near the camera, where houses stand, it is flat.
nonisolated enum LandCurve {
    /// Metres from the eye where it begins, and the earth's radius as the bent light sees it.
    static let begin = 12_000.0, radius = 6_371_000 * 1.15
    static func drop(_ away: Double) -> Double {
        let d = max(0, away - begin); return d * d / (2 * radius)
    }
}

/// What was made for tiles, for as long as those are there: what belongs to one that is there is never made twice.
nonisolated struct KeptWithTiles<Key: Hashable, Value> {
    private var all: [Key: Value] = [:]
    /// How many there may be before they are looked through: twice as many as were left the last time, so that this is not done in each frame.
    private(set) var room = 256
    var count: Int { all.count }

    subscript(key: Key) -> Value? {
        get { all[key] } set { all[key] = newValue }
    }

    /// Lets go of what belongs to tiles that are gone, once there is much of it.
    mutating func tidy(_ serial: (Key) -> UInt64, there: () -> Set<UInt64>) {
        guard all.count > room else { return }
        let there = there()
        all = all.filter { there.contains(serial($0.key)) }
        room = max(256, all.count * 2)
    }
    mutating func removeAll() {
        (all, room) = ([:], 256)
    }
}
