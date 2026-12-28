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

    init(_ sheet: LandSheet, steps: LandSheet.Steps, place: Int, born: Double, serial: UInt64 = 0) {
        self.key = sheet.key
        self.rect = sheet.rect
        self.low = sheet.low
        self.range = sheet.range
        self.parts = sheet.parts
        self.corners = sheet.corners
        self.sheet = sheet
        (self.steps, self.place, self.born, self.serial) = (steps, place, born, serial)
        let k = sheet.key, n = Double(1 << Int(k.level)), r = sheet.rect
        waist = (LocalFrame.y((Double(k.y) + 0.5) / n * 180 - 90) - r.north) / r.height
    }

    /// Fast initializer from pre-baked GPU-layout disk cache; `sheet` is attached off the main thread right after upload.
    init(
        key: TileKey,
        low: Float,
        range: Float,
        parts: [LandMesh.Part],
        corners: Int? = nil,
        steps: LandSheet.Steps,
        place: Int,
        born: Double,
        serial: UInt64 = 0
    ) {
        let r = LandGrid.rect(key)
        self.key = key
        self.rect = r
        self.low = low
        self.range = range
        self.parts = parts
        self.corners = corners ?? Int(parts[16].first + parts[16].count)
        self.sheet = nil
        (self.steps, self.place, self.born, self.serial) = (steps, place, born, serial)
        let n = Double(1 << Int(key.level))
        waist = (LocalFrame.y((Double(key.y) + 0.5) / n * 180 - 90) - r.north) / r.height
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
    /// For films made frame by frame: where the eye comes past in the whole shot, on Mercator's map and metres above the sea. The land is then as fine from the first
    /// frame to the last as the nearest of these places asks for, and never changes its shape: a level that gives way to the next shows on a cliff.
    var path: [(x: Double, y: Double, sea: Double)] = []
    private var last = (x: 0.0, y: 0.0, time: -1.0)
    private var panDir = SIMD2<Double>.zero

    private var stack: [TileKey] = []
    /// Reusable stack for virtual multi-level descent so all required terrain levels load in parallel instead of level-by-level.
    private var predictStack: [(key: TileKey, low: Float, high: Float, maxDepth: Int)] = []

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

    /// Coarse-first, center-first, pan-ahead priority for a terrain tile.
    /// Speculatively predicted deeper tiles (`isPredicted == true`) rank behind near buildings so terrain prediction never starves first houses.
    @inline(__always) private func landRank(
        _ level: Int,
        away d: Double,
        box: Box,
        frame: WorldFrame,
        isPredicted: Bool = false
    ) -> Float {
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
    ///   - isOpen: whether what a tile leaves out for tunnels and galleries (`LandCut.mouth`, `LandCut.hasLid`) is left out: only once those are drawn. Until then it is land like the rest. (Asked for tiles with an opening only.)
    mutating func choose(
        _ frame: WorldFrame,
        error: Double,
        isLight: Bool = false,
        slots: [TileKey: LandSlot],
        empty: Set<TileKey>,
        allowPredict: Bool = true,
        essential: Set<TileKey> = [],
        isOpen: (TileKey) -> Bool = { _ in true }
    ) {
        places.removeAll(keepingCapacity: true)
        runs.removeAll(keepingCapacity: true)
        visited.removeAll(keepingCapacity: true)
        wishes.removeAll(keepingCapacity: true)
        stack.removeAll(keepingCapacity: true)
        predictStack.removeAll(keepingCapacity: true)
        (triangles, tiles, moving) = (0, 0, false)
        measure(frame)
        let fine: Float = isLight ? 0 : 1
        if strokes != fine { strokes += max(-0.04, min(0.04, fine - strokes)); moving = true }
        let off = max(0.25, error * strain), eye = frame.eye, anchor = frame.anchor
        let land = DatedSet.land.now, landTable = WorldIndex.app?.landTable(day: land.day, version: land.version)
        let stands = path.map { SIMD3(
            ($0.x - anchor.x) / anchor.metre,
            (anchor.y - $0.y) / anchor.metre,
            frame.up($0.sea)
        ) }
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
            let level = Int(key.level), rect = slot.rect, mine = Self.reach(level, error: off, focal: frame.focal),
                next = mine / 2
            let west = (rect.west - anchor.x) / anchor.metre, north = (anchor.y - rect.north) / anchor.metre
            let wide = rect.width / anchor.metre, tall = rect.height / anchor.metre
            let square = Square(west: west, north: north, wide: wide, tall: tall)

            // Each quarter is drawn by a child, or by the tile itself.
            var own = 0
            for q in 0 ..< 4 {
                let (x, y) = (q & 1, q >> 1), child = LandGrid.child(key, q), there = slots[child]
                var low = Float.infinity, high = -Float.infinity
                if let there { (low, high) = (there.low, there.low + there.range) } else {
                    // (by where their triangles reach, not by their number: a lake is two triangles, and two of its quarters have none of their own)
                    let edge = Float(slot.waist) * LandMesh.full
                    for i in 0 ..<
                        16
                    {
                        let part = slot.parts[i]; if part
                            .count > 0 && (x == 0 ? part.west < LandMesh.full / 2 : part.east > LandMesh.full / 2) &&
                            (y == 0 ? part.north < edge : part.south > edge)
                        {
                            low = min(low, part.low)
                            high = max(high, part.high)
                        }
                    }
                    if low > high { (low, high) = (slot.low, slot.low + slot.range) }
                    // (what the finer one will add)
                    let more = Float(LandGrid.nominal(level))
                    (low, high) = (low - more, high + more)
                }
                let b = square.box(
                    frame,
                    x == 0 ? 0 : 0.5,
                    y == 0 ? 0 : slot.waist,
                    x == 0 ? 0.5 : 1,
                    y == 0 ? slot.waist : 1,
                    low,
                    high
                ), d = b.away(eye)
                guard b.isSeen(frame, d) else { continue }
                if level < Self.last, stands.isEmpty ? d < next : stands.contains(where: { b.away($0) < next }),
                   !empty.contains(child), LandGrid.exists(child),
                   (child.level < 10 || landTable?.contains(child) != false)
                {
                    if there != nil { stack.append(child); continue }
                    wishes.append(TileQueue.Wish(key: child, rank: landRank(level + 1, away: d, box: b, frame: frame)))
                    if level + 1 < Self.last {
                        let limit = level >= 9 ? Self.last : 10
                        predictStack.append((child, max(150, low), min(4700, high), limit))
                    }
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
            p.heights = SIMD4(
                Float((Double(slot.low) - frame.shift) * frame.order - eye.z),
                slot.range * Float(frame.order),
                Float(frame.order),
                Float(hang * frame.order)
            )
            p.morph = SIMD4(
                level == Self.first || !path.isEmpty ? 1e9 : Float(mine * 0.7),
                Float(1 / (mine * 0.3)),
                Float(shown * shown * (3 - 2 * shown)),
                strokes
            )

            // (what is closed lies before the skirt and behind it: with that it is one run)
            let drawn = Int(slot.parts[15].first + slot.parts[15].count),
                hasOpening = drawn < Int(slot.parts[16].first) || Int(slot.parts[16].first + slot.parts[16].count) <
                slot.corners
            let closed = hasOpening && !isOpen(key) ? drawn ..< slot.corners : nil
            if own == 15 { p.cut = SIMD4(-1, -1, 1, 1); add(p, slot, square, frame, nil, closed) } else {
                for q in 0 ..< 4 where own >> q & 1 == 1 {
                    p.cut = SIMD4(0.5, Float(slot.waist), q & 1 == 0 ? -1 : 1, q >> 1 == 0 ? -1 : 1)
                    add(p, slot, square, frame, q, closed)
                }
            }
        }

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
                let square = Square(
                    west: (rect.west - anchor.x) / anchor.metre,
                    north: (anchor.y - rect.north) / anchor.metre,
                    wide: rect.width / anchor.metre,
                    tall: rect.height / anchor.metre
                )
                for q in 0 ..< 4 {
                    let child = LandGrid.child(key, q)
                    guard slots[child] == nil, !empty.contains(child), LandGrid.exists(child),
                          (child.level < 10 || landTable?.contains(child) != false) else { continue }
                    let (x, y) = (q & 1, q >> 1)
                    let b = square.box(
                        frame,
                        x == 0 ? 0 : 0.5,
                        y == 0 ? 0 : waist,
                        x == 0 ? 0.5 : 1,
                        y == 0 ? waist : 1,
                        item.low,
                        item.high
                    )
                    let d = b.away(eye)
                    guard d < next, b.isSeen(frame, d) else { continue }
                    wishes.append(TileQueue.Wish(
                        key: child,
                        rank: landRank(
                            level + 1,
                            away: d,
                            box: b,
                            frame: frame,
                            isPredicted: !essential.contains(child)
                        )
                    ))
                    if level + 1 < item.maxDepth, wishes.count < maxWishes {
                        predictStack.append((child, item.low, item.high, item.maxDepth))
                    }
                }
            }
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

    /// The triangles of a tile, or of a quarter of it, that may be on the screen.
    /// - Parameter closed: when what lies in the openings is drawn, too: that, with the skirt
    private mutating func add(
        _ p: LandPlace,
        _ slot: LandSlot,
        _ square: Square,
        _ frame: WorldFrame,
        _ quarter: Int?,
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
                    if let q = quarter { guard q & 1 == 0 ? x0 < 0.5 : x1 > 0.5,
                                               q >> 1 == 0 ? y0 < slot.waist : y1 > slot.waist else { continue }
                    }
                    let b = square.box(frame, x0, y0, x1, y1, part.low, part.high)
                    guard b.isSeen(frame, b.away(eye)) else { continue }
                }
                if count > 0, first + count == Int(part.first) { count += Int(part.count); continue }
            }
            if count > 0 {
                runs.append(LandRun(place: slot.place, uniform: n, first: first, count: count))
                triangles += count / 3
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
