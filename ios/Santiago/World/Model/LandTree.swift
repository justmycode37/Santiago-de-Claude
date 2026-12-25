import CoreLocation
import Foundation
import simd

/// A tile of the land that is on the graphics chip, as the choice of what is drawn sees it.
nonisolated struct LandSlot: Sendable {
    let key: TileKey
    let rect: MercatorRect
    let low: Float, range: Float
    let parts: [LandMesh.Part]
    /// The decoded mesh for height queries; populated asynchronously off the main thread on warm GPU-cache starts.
    var sheet: LandSheet?
    /// How far down its height the line between its northern and its southern children lies: not quite the middle on Mercator's map.
    let waist: Double
    /// How far it is from the tile above it.
    let steps: LandSheet.Steps
    /// Which of the store's places it is in.
    var place: Int
    /// When it begins to show, seconds.
    var born: Double
    /// Monotonic identity assigned by `LandStore` so reused places and retained overview slots distinguish stale background work.
    let serial: UInt64
    /// Precomputed `(low, high)` height bounds for the four child quarters (q0..q3) to avoid scanning all 16 sub-parts every frame.
    let quarterBounds: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)

    init(_ sheet: LandSheet, steps: LandSheet.Steps, place: Int, born: Double, serial: UInt64 = 0) {
        self.key = sheet.key
        self.rect = sheet.rect
        self.low = sheet.low
        self.range = sheet.range
        self.parts = sheet.parts
        self.sheet = sheet
        (self.steps, self.place, self.born, self.serial) = (steps, place, born, serial)
        let k = sheet.key, n = Double(1 << Int(k.level)), r = sheet.rect
        waist = (LocalFrame.y((Double(k.y) + 0.5) / n * 180 - 90) - r.north) / r.height
        quarterBounds = Self.computeQuarterBounds(sheet.parts, waist: waist, low: sheet.low, range: sheet.range)
    }

    /// Fast initializer from pre-baked GPU-layout disk cache; `sheet` is attached off the main thread right after upload.
    init(key: TileKey, low: Float, range: Float, parts: [LandMesh.Part], steps: LandSheet.Steps, place: Int, born: Double, serial: UInt64 = 0) {
        let r = LandGrid.rect(key)
        self.key = key
        self.rect = r
        self.low = low
        self.range = range
        self.parts = parts
        self.sheet = nil
        (self.steps, self.place, self.born, self.serial) = (steps, place, born, serial)
        let n = Double(1 << Int(key.level))
        waist = (LocalFrame.y((Double(key.y) + 0.5) / n * 180 - 90) - r.north) / r.height
        quarterBounds = Self.computeQuarterBounds(parts, waist: waist, low: low, range: range)
    }

    @inline(__always) func quarterBound(_ q: Int) -> SIMD2<Float> {
        switch q { case 0: quarterBounds.0; case 1: quarterBounds.1; case 2: quarterBounds.2; default: quarterBounds.3 }
    }

    private static func computeQuarterBounds(_ parts: [LandMesh.Part], waist: Double, low slotLow: Float, range: Float) -> (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>) {
        let edge = Float(waist) * LandMesh.full, half = LandMesh.full / 2
        var q0 = SIMD2<Float>(.infinity, -.infinity), q1 = q0, q2 = q0, q3 = q0
        for i in 0..<min(16, parts.count) {
            let part = parts[i]
            guard part.count > 0 else { continue }
            let w = part.west < half, e = part.east > half, n = part.north < edge, s = part.south > edge
            if w && n { q0 = SIMD2(min(q0.x, part.low), max(q0.y, part.high)) }
            if e && n { q1 = SIMD2(min(q1.x, part.low), max(q1.y, part.high)) }
            if w && s { q2 = SIMD2(min(q2.x, part.low), max(q2.y, part.high)) }
            if e && s { q3 = SIMD2(min(q3.x, part.low), max(q3.y, part.high)) }
        }
        let fallback = SIMD2(slotLow, slotLow + range)
        if q0.x > q0.y { q0 = fallback }
        if q1.x > q1.y { q1 = fallback }
        if q2.x > q2.y { q2 = fallback }
        if q3.x > q3.y { q3 = fallback }
        return (q0, q1, q2, q3)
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
    /// Approximate distance from the eye (metres) for front-to-back ordering, whether clip planes are active, and whether this is a skirt strip.
    var away: Float = 0, isCut: Bool = false, isSkirt: Bool = false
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
    private var panDir = SIMD2<Double>.zero

    private var stack: [TileKey] = []
    /// Reusable stack for virtual multi-level descent so all required terrain levels load in parallel instead of level-by-level.
    private var predictStack: [(key: TileKey, low: Float, high: Float, maxDepth: Int)] = []
    /// Reusable occluder & tile bounding-box scratch buffers for conservative mountain horizon culling (zero per-frame allocations).
    private struct Occluder { var west: Double, north: Double, wide: Double, tall: Double, zLow: Double, minAway: Double, maxAway: Double }
    private struct PlaceBox { var low: SIMD3<Double>, high: SIMD3<Double>, minAway: Double }
    private var occluders: [Occluder] = []
    private var placeBoxes: [PlaceBox] = []

    /// How far from the eye tiles of a level are used, metres.
    /// - Parameter error: points the coarser level may be off
    static func reach(_ level: Int, error: Double, focal: Double) -> Double { LandGrid.nominal(level - 1) * share * focal / error }

    /// How much more the land may be off while the map goes by that fast: nothing up to a slow drag, 1.6 in a flight.
    static func strain(haste: Double) -> Double { let t = min(1, max(0, (haste - 0.25) / 0.75)); return 1 + 0.6 * t * t * (3 - 2 * t) }

    private mutating func measure(_ f: WorldFrame) {
        let x = f.anchor.x + f.eye.x * f.anchor.metre, y = f.anchor.y - f.eye.y * f.anchor.metre, step = f.time - last.time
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

    /// Coarse-first, center-first, pan-ahead priority for a terrain tile.
    /// Speculatively predicted deeper tiles (`isPredicted == true`) rank behind near buildings so terrain prediction never starves first houses.
    @inline(__always) private func landRank(_ level: Int, away d: Double, box: Box, frame: WorldFrame, isPredicted: Bool = false) -> Float {
        if level <= 9 { return Float(level - Self.first) * 4 + Float(min(d, 50_000)) * 0.0001 }
        let mid = (box.low + box.high) * 0.5
        let side: Double
        if let p = frame.point(mid) {
            let nx = abs(Double(p.x) / Double(frame.size.width) * 2 - 1)
            let ny = abs(Double(p.y) / Double(frame.size.height) * 2 - 1)
            side = min(1, max(nx, ny))
        } else { side = 1 }
        var ahead = 0.0
        if simd_length_squared(panDir) > 0.04 {
            let to = SIMD2(mid.x - frame.eye.x, mid.y - frame.eye.y)
            let len = simd_length(to)
            if len > 1 { ahead = simd_dot(to / len, panDir) }
        }
        let r = Double(TileQueue.rank(away: min(d, 8000), side: side, ahead: ahead))
        if isPredicted { return Float(6000 + Double(level - 10) * 300 + r * 0.25) }
        if level <= 14 { return Float(50 + Double(level - 10) * 110 + r * 0.05) }
        return Float(1600 + Double(level - 15) * 400 + r * 0.20)
    }

    /// - Parameters:
    ///   - error: points the land may be off (`Budget.Quality.error`)
    ///   - slots: the tiles that are there
    ///   - empty: tiles that do not exist
    ///   - isLight: fewer triangles, and only the main strokes on rock (`Budget.Quality.isLight`)
    ///   - allowPredict: whether to predict deeper levels whose parents are not yet loaded (false when `LandStore.isEarlyFull`)
    ///   - essential: first-look terrain column under camera middle (`WorldRenderer.isClear`) that keeps direct rank during prediction
    mutating func choose(_ frame: WorldFrame, error: Double, isLight: Bool = false, slots: [TileKey: LandSlot], empty: Set<TileKey>, allowPredict: Bool = true, essential: Set<TileKey> = []) {
        var unused = HorizonCull()
        choose(frame, error: error, isLight: isLight, slots: slots, empty: empty, allowPredict: allowPredict, essential: essential, horizon: &unused)
    }

    mutating func choose(_ frame: WorldFrame, error: Double, isLight: Bool = false, slots: [TileKey: LandSlot], empty: Set<TileKey>, allowPredict: Bool = true, essential: Set<TileKey> = [], horizon: inout HorizonCull) {
        places.removeAll(keepingCapacity: true)
        runs.removeAll(keepingCapacity: true)
        visited.removeAll(keepingCapacity: true)
        wishes.removeAll(keepingCapacity: true)
        stack.removeAll(keepingCapacity: true)
        predictStack.removeAll(keepingCapacity: true)
        occluders.removeAll(keepingCapacity: true)
        placeBoxes.removeAll(keepingCapacity: true)
        (triangles, tiles, moving) = (0, 0, false)
        var hasTallTerrain = false
        measure(frame)
        let fine: Float = isLight ? 0 : 1
        if strokes != fine { strokes += max(-0.04, min(0.04, fine - strokes)); moving = true }
        let off = max(0.25, error * strain), eye = frame.eye, anchor = frame.anchor
        let land = DatedSet.land.now, landTable = WorldIndex.app?.landTable(day: land.day, version: land.version)
        let roots = LandGrid.bounds(Self.first)
        for y in roots.y { for x in roots.x {
            let k = TileKey(Self.first, x, y)
            if slots[k] != nil {
                stack.append(k)
            } else if !empty.contains(k) {
                wishes.append(TileQueue.Wish(key: k, rank: 0))
                predictStack.append((k, 150, 4700, 10))
            }
        } }

        while let key = stack.popLast(), let slot = slots[key] {
            visited.append(slot.place)
            let level = Int(key.level), rect = slot.rect, mine = Self.reach(level, error: off, focal: frame.focal), next = mine / 2
            let west = (rect.west - anchor.x) / anchor.metre, north = (anchor.y - rect.north) / anchor.metre
            let wide = rect.width / anchor.metre, tall = rect.height / anchor.metre
            let square = Square(west: west, north: north, wide: wide, tall: tall)

            // Each quarter is drawn by a child, or by the tile itself.
            var own = 0, minQuarterAway = Double.infinity, allFullySeen = true
            var qAway0 = Double.infinity, qAway1 = Double.infinity, qAway2 = Double.infinity, qAway3 = Double.infinity
            var qFull0 = false, qFull1 = false, qFull2 = false, qFull3 = false
            for q in 0..<4 {
                let (x, y) = (q & 1, q >> 1), child = LandGrid.child(key, q), there = slots[child]
                let low: Float, high: Float
                if let there {
                    (low, high) = (there.low, there.low + there.range)
                } else {
                    let qb = slot.quarterBound(q), more = Float(LandGrid.nominal(level))
                    (low, high) = (qb.x - more, qb.y + more)
                }
                let b = square.box(frame, x == 0 ? 0 : 0.5, y == 0 ? 0 : slot.waist, x == 0 ? 0.5 : 1, y == 0 ? slot.waist : 1, low, high), d = b.away(eye)
                guard b.isSeen(frame, d) else { allFullySeen = false; continue }
                if level < Self.last, d < next, !empty.contains(child), LandGrid.exists(child), (child.level < 10 || landTable?.contains(child) != false) {
                    if there != nil { stack.append(child); continue }
                    wishes.append(TileQueue.Wish(key: child, rank: landRank(level + 1, away: d, box: b, frame: frame)))
                    if level + 1 < Self.last {
                        let limit = level >= 9 ? Self.last : 10
                        predictStack.append((child, max(150, low), min(4700, high), limit))
                    }
                }
                own |= 1 << q
                if d < minQuarterAway { minQuarterAway = d }
                let full = b.isFullySeen(frame, d)
                if !full { allFullySeen = false }
                switch q {
                case 0: qAway0 = d; qFull0 = full
                case 1: qAway1 = d; qFull1 = full
                case 2: qAway2 = d; qFull2 = full
                default: qAway3 = d; qFull3 = full
                }
            }
            guard own != 0 else { continue }

            tiles += 1
            let shown = min(1, max(0, (frame.time - slot.born) / Self.fade))
            if shown < 1 { moving = true }
            var p = LandPlace()
            p.place = SIMD4(Float(west - eye.x), Float(north - eye.y), Float(wide), Float(tall))
            let hang = max(0.5, Double(slot.steps.edge) * 1.5, LandGrid.nominal(level) * 1.5)
            p.heights = SIMD4(Float((Double(slot.low) - frame.shift) * frame.order - eye.z), slot.range * Float(frame.order), Float(frame.order), Float(hang * frame.order))
            p.morph = SIMD4(level == Self.first ? 1e9 : Float(mine * 0.7), Float(1 / (mine * 0.3)), Float(shown * shown * (3 - 2 * shown)), strokes)

            if own == 15 {
                p.cut = SIMD4(-1, -1, 1, 1)
                let tileBox = square.box(frame, 0, 0, 1, 1, slot.low, slot.low + slot.range)
                let minD = tileBox.away(eye)
                add(p, slot, square, frame, nil, away: Float(minD), fullyInside: allFullySeen, tileBox: tileBox, minAway: minD)
                // Record opaque uncut terrain tiles for conservative mountain horizon occlusion: steep tiles split into 4 precomputed
                // quarters so cliff/ridge min-heights stay high; flat lowland tiles stay 1 quad so valley floors connect to screen bottom.
                if shown >= 1.0 && frame.rise >= 0.99 {
                    if slot.range >= 80 || Double(slot.low) > frame.shift + 80 { hasTallTerrain = true }
                    if slot.range >= 60 {
                        let halfW = wide * 0.5, northH = tall * slot.waist, southH = tall - northH
                        for q in 0..<4 {
                            let qx = q & 1 == 0 ? west : west + halfW
                            let qy = q >> 1 == 0 ? north : north - northH
                            let qh = q >> 1 == 0 ? northH : southH
                            let qLow = slot.quarterBound(q).x
                            let qBox = square.box(frame, q & 1 == 0 ? 0 : 0.5, q >> 1 == 0 ? 0 : slot.waist, q & 1 == 0 ? 0.5 : 1, q >> 1 == 0 ? slot.waist : 1, qLow, slot.quarterBound(q).y)
                            let qMin = qBox.away(eye)
                            let qFar = simd_length(simd_max(simd_abs(qBox.low - eye), simd_abs(qBox.high - eye)))
                            let zLow = frame.up(Double(qLow)) - LandCurve.drop(qFar)
                            occluders.append(Occluder(west: qx, north: qy, wide: halfW, tall: qh, zLow: zLow, minAway: qMin, maxAway: qFar))
                        }
                    } else {
                        let farDist = simd_length(simd_max(simd_abs(tileBox.low - eye), simd_abs(tileBox.high - eye)))
                        let zLow = frame.up(Double(slot.low)) - LandCurve.drop(farDist)
                        occluders.append(Occluder(west: west, north: north, wide: wide, tall: tall, zLow: zLow, minAway: minD, maxAway: farDist))
                    }
                }
            } else {
                for q in 0..<4 where own >> q & 1 == 1 {
                    let qa = q == 0 ? qAway0 : q == 1 ? qAway1 : q == 2 ? qAway2 : qAway3
                    let qf = q == 0 ? qFull0 : q == 1 ? qFull1 : q == 2 ? qFull2 : qFull3
                    p.cut = SIMD4(0.5, Float(slot.waist), q & 1 == 0 ? -1 : 1, q >> 1 == 0 ? -1 : 1)
                    let qBox = square.box(frame, q & 1 == 0 ? 0 : 0.5, q >> 1 == 0 ? 0 : slot.waist, q & 1 == 0 ? 0.5 : 1, q >> 1 == 0 ? slot.waist : 1, slot.low, slot.low + slot.range)
                    add(p, slot, square, frame, q, away: Float(qa), fullyInside: qf, tileBox: qBox, minAway: qa)
                }
            }
        }

        // Build conservative front-to-back mountain horizon only when alpine relief is present, skipping flat lowland views.
        if hasTallTerrain && !occluders.isEmpty {
            if occluders.count > 1 { occluders.sort { $0.minAway < $1.minAway } }
            for oc in occluders {
                horizon.insertQuad(frame, west: oc.west, north: oc.north, wide: oc.wide, tall: oc.tall, zLow: oc.zLow, maxAway: oc.maxAway)
            }
            if horizon.isActive && !runs.isEmpty {
                var kept = 0, removedTris = 0
                for i in runs.indices {
                    let r = runs[i], pb = placeBoxes[r.uniform]
                    if horizon.isHidden(frame, low: pb.low, high: pb.high, minAway: pb.minAway) {
                        removedTris += r.count / 3
                    } else {
                        runs[kept] = r
                        kept += 1
                    }
                }
                if kept < runs.count {
                    runs.removeLast(runs.count - kept)
                    triangles = max(0, triangles - removedTris)
                }
            }
        }
        // Sort remaining runs front-to-back for Early-Z / TBDR HSR rejection.
        if runs.count > 1 { runs.sort { $0.away < $1.away } }

        // Breadth-first virtual descent for missing subtrees so coarse z10..z14 levels across the whole view are queued before deep z15..z18 tiles fill `maxWishes`.
        if allowPredict, !predictStack.isEmpty {
            let maxWishes = 192
            var head = 0
            while head < predictStack.count, wishes.count < maxWishes {
                let item = predictStack[head]
                head += 1
                let key = item.key, level = Int(key.level)
                guard level < item.maxDepth else { continue }
                let rect = LandGrid.rect(key), next = Self.reach(level, error: off, focal: frame.focal) / 2
                let n = Double(1 << level)
                let waist = (LocalFrame.y((Double(key.y) + 0.5) / n * 180 - 90) - rect.north) / rect.height
                let square = Square(west: (rect.west - anchor.x) / anchor.metre, north: (anchor.y - rect.north) / anchor.metre, wide: rect.width / anchor.metre, tall: rect.height / anchor.metre)
                for q in 0..<4 {
                    let child = LandGrid.child(key, q)
                    guard slots[child] == nil, !empty.contains(child), LandGrid.exists(child), (child.level < 10 || landTable?.contains(child) != false) else { continue }
                    let (x, y) = (q & 1, q >> 1)
                    let b = square.box(frame, x == 0 ? 0 : 0.5, y == 0 ? 0 : waist, x == 0 ? 0.5 : 1, y == 0 ? waist : 1, item.low, item.high)
                    let d = b.away(eye)
                    guard d < next, b.isSeen(frame, d) else { continue }
                    wishes.append(TileQueue.Wish(key: child, rank: landRank(level + 1, away: d, box: b, frame: frame, isPredicted: !essential.contains(child))))
                    if level + 1 < item.maxDepth, wishes.count < maxWishes {
                        predictStack.append((child, item.low, item.high, item.maxDepth))
                    }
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
    private mutating func add(_ p: LandPlace, _ slot: LandSlot, _ square: Square, _ frame: WorldFrame, _ quarter: Int?, away: Float, fullyInside: Bool, tileBox: Box, minAway: Double) {
        let n = places.count, eye = frame.eye, isCut = quarter != nil
        places.append(p)
        placeBoxes.append(PlaceBox(low: tileBox.low, high: tileBox.high, minAway: minAway))
        // Low-relief tiles (< 80 m range, e.g. cities/valleys) have no back-facing slopes from <= 60° tilt: keep part 16 (skirt) merged with parts 0..<16 to save ~20–25 draws/frame.
        let splitSkirt = slot.range >= 80
        let limit = splitSkirt ? 16 : slot.parts.count
        var first = 0, count = 0
        for i in 0...limit {
            let part = i < limit ? slot.parts[i] : LandMesh.Part()
            if i < limit {
                guard part.count > 0 else { continue }
                if i < 16 {
                    let (x0, y0, x1, y1) = (Double(part.west) / 32767, Double(part.north) / 32767, Double(part.east) / 32767, Double(part.south) / 32767)
                    if let q = quarter { guard q & 1 == 0 ? x0 < 0.5 : x1 > 0.5, q >> 1 == 0 ? y0 < slot.waist : y1 > slot.waist else { continue } }
                    if !fullyInside {
                        let b = square.box(frame, x0, y0, x1, y1, part.low, part.high)
                        guard b.isSeen(frame, b.away(eye)) else { continue }
                    }
                }
                if count > 0, first + count == Int(part.first) { count += Int(part.count); continue }
            }
            if count > 0 {
                runs.append(LandRun(place: slot.place, uniform: n, first: first, count: count, away: away, isCut: isCut, isSkirt: !splitSkirt))
                triangles += count / 3
            }
            (first, count) = (Int(part.first), Int(part.count))
        }
        if splitSkirt, slot.parts.count > 16 {
            let skirt = slot.parts[16]
            if skirt.count > 0 {
                runs.append(LandRun(place: slot.place, uniform: n, first: Int(skirt.first), count: Int(skirt.count), away: away, isCut: isCut, isSkirt: true))
                triangles += Int(skirt.count) / 3
            }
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
        @inline(__always) func isFullySeen(_ f: WorldFrame, _ away: Double) -> Bool {
            f.fullySees(low: away < LandCurve.begin / 2 ? low : low - SIMD3(0, 0, LandCurve.drop(away + simd_length(high - low))), high: high)
        }
    }
}

/// The earth is round: what is far away stands lower. Near the camera, where houses stand, it is flat.
nonisolated enum LandCurve {
    /// Metres from the eye where it begins, and the earth's radius as the bent light sees it.
    static let begin = 12_000.0, radius = 6_371_000 * 1.15
    static func drop(_ away: Double) -> Double { let d = max(0, away - begin); return d * d / (2 * radius) }
}
