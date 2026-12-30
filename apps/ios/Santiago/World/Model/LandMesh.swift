import CoreLocation
import Foundation
import simd

/// One tile of the land as the app keeps it: swisstopo's irregular mesh, its points on Mercator's map, its triangles sorted into 4 × 4 parts so that
/// what is out of sight need not be drawn, and a skirt round its edge that hides the step to a neighbour of another level.
///
/// The mesh is kept as it comes: an even grid of as many triangles is up to ten times further off at a cliff (Lauterbrunnen, level 13: 91 m
/// instead of 9 m at the worst percent).
nonisolated struct LandMesh: Sendable {
    /// 8 bytes. x and y are 0…32767 from the north-west; the highest bit of x says "skirt". h: 0…65535 of `range`.
    struct Point: BitwiseCopyable, Sendable {
        var x: UInt16, y: UInt16, h: UInt16
        /// How far the way up leans to the east and to the north, −127…127. The lowest bit of the two says how much of a wall the point is a part of (`wall`), so a new lean is always made with `lean(_:wall:)`.
        var lean: SIMD2<Int8>

        /// How much of a wall the point is a part of, in thirds: 0…3.
        var wall: Int { Int(lean.x & 1) << 1 | Int(lean.y & 1) }

        /// The nearest numbers that say that much of a wall, at most 1/127 off. (Beside its triangles a tile's lean goes on beyond all measure, where they do not cover it.)
        @inline(__always) static func lean(_ way: SIMD2<Float>, wall: Int = 0) -> SIMD2<Int8> {
            func near(_ v: Float, _ odd: Float) -> Int8 {
                let x = ((v * 127 - odd) / 2).rounded() * 2 + odd, most = 126 + odd
                return x > -most ? x < most ? Int8(x) : Int8(most) : x.isNaN ? Int8(odd) : Int8(-most)
            }
            return SIMD2(near(way.x, Float(wall >> 1 & 1)), near(way.y, Float(wall & 1)))
        }
    }

    /// A sixteenth of the tile: its triangles, and the box round them (as in `Point`, heights in metres).
    struct Part: BitwiseCopyable, Sendable {
        var first: UInt32 = 0, count: UInt32 = 0
        var west: Float = 0, north: Float = 0, east: Float = 0, south: Float = 0
        var low: Float = 0, high: Float = 0
    }

    static let version = 9
    static let side = 4, full: Float = 32767, hang: UInt16 = 0x8000

    var low: Float, range: Float
    var points: [Point]
    var triangles: [UInt32]
    /// Row by row from the north-west, and after them the skirt. (Between the two, in no part, what of the surface is not drawn: `LandCut.mouth`. And behind the skirt, in no part either, `lids`.)
    var parts: [Part]
    /// Indices of the surface that are drawn.
    var drawn: Int { Int(parts[15].first + parts[15].count) }
    /// Those of the land as it was where a cut has taken some away that is not to be missed yet (`LandCut.hasLid`): it lies over what is there now, and is no part of the surface whose height one asks for.
    var lids: Range<Int> { Int(parts[16].first + parts[16].count) ..< triangles.count }
    /// The points that are a quay's (`LandCut`), by their numbers, in order: those of its face, and the level land and water beside that. A tile without a quay has none, and nothing of them on the disk.
    var quays: [UInt32] = []

    /// Decode, project, classify the relief, group by visible part and build the skirt in one pass through Rust.
    init(_ data: Data, _ key: TileKey) throws {
        var batch = SceneBatch(17)
        batch.add(UInt32(0))
        batch.add(key.level)
        batch.add(key.x)
        batch.add(key.y)
        batch.append(data)
        try self.init(&batch)
    }

    init(_ mesh: QuantizedMesh, _ key: TileKey) throws {
        try self.init(mesh.source, key)
    }

    private init(_ batch: inout SceneBatch) throws {
        guard batch.prepare() else { throw QuantizedMesh.Failure.damaged }
        low = batch.read()
        range = batch.read()
        let n = Int(batch.read() as UInt32)
        let count = Int(batch.read() as UInt32)
        let shores = Int(batch.read() as UInt32)
        parts = batch.array(17)
        points = batch.array(n)
        triangles = batch.array(count)
        quays = batch.array(shores)
    }

    private static func surface(
        _ mode: UInt32, _ low: Float, _ range: Float, _ points: [Point], _ corners: [UInt32]
    ) -> SceneBatch {
        var batch = SceneBatch(17)
        batch.add(mode)
        batch.add(low)
        batch.add(range)
        batch.add(UInt32(points.count))
        batch.append(points)
        batch.add(UInt32(corners.count))
        batch.append(corners)
        return batch
    }

    init(low: Float, range: Float, _ points: [Point], _ corners: [UInt32]) throws {
        var batch = Self.surface(1, low, range, points, corners)
        try self.init(&batch)
    }

    /// A cut surface has its own draw order, tunnel ceilings, hidden lids and quays.
    init(
        low: Float,
        range: Float,
        _ surface: [Point],
        _ sorted: [UInt32],
        parts own: [Part],
        tubes: [LandTube] = [],
        lid: (points: [Point], triangles: [UInt32]) = ([], []),
        quays some: [UInt32] = []
    ) throws {
        var batch = Self.surface(2, low, range, surface, sorted)
        batch.append(Array(own.prefix(16)))
        batch.add(UInt32(some.count))
        batch.append(some)
        batch.add(UInt32(tubes.count))
        for tube in tubes {
            batch.add(tube.top)
            batch.add(tube.from)
            batch.add(tube.slope)
            batch.add(UInt32(tube.ring.count))
            batch.append(tube.ring)
        }
        batch.add(UInt32(lid.points.count))
        batch.append(lid.points)
        batch.add(UInt32(lid.triangles.count))
        batch.append(lid.triangles)
        try self.init(&batch)
    }

    static func calm(_ points: inout [Point], _ triangles: [UInt32], range: Float, wide: Double, tall: Double) {
        var batch = surface(3, 0, range, points, triangles)
        batch.add(wide)
        batch.add(tall)
        if batch.prepare() { points = batch.array(points.count) }
    }

    nonisolated enum Walls {
        static func even(_ line: [(at: Float, way: SIMD2<Float>)], _ long: Float) -> [SIMD2<Float>] {
            var batch = SceneBatch(17)
            batch.add(UInt32(4))
            batch.add(long)
            for p in line {
                batch.add(p.at)
                batch.add(p.way)
            }
            return batch.prepare() ? batch.array(line.count) : []
        }
    }

    // MARK: On the disk

    /// Points at most for indices of 2 bytes: the last number there is means "begin anew" to the graphics chip.
    static let narrow = 65535

    init?(_ blob: TileBlob) {
        let head = blob.array(0, as: Float.self)
        parts = blob.array(1, as: Part.self)
        guard head.count == 4, parts.count == 17, head.allSatisfy(\.isFinite), (0 ... 1e7).contains(head[2]),
              (0 ... 1e8).contains(head[3]) else { return nil }
        (low, range, points, quays) = (head[0], head[1], blob.array(2, as: Point.self), blob.array(4, as: UInt32.self))
        let n = points.count, count = Int(head[3])
        // Whole triangles, the parts one after the other from the first corner on, and behind what is not drawn the skirt. (`LandCut` goes by that, and by none of the surface's points being beside the tile or one of the skirt's. It reads the points a triangle names without asking again: whoever loosens a check here lets it read beside them.)
        var at = 0
        for p in parts[..<16] {
            guard Int(p.first) == at, p.count % 3 == 0,
                  [p.west, p.north, p.east, p.south].allSatisfy({ (0 ... Self.full).contains($0) }) else { return nil }
            at += Int(p.count)
        }
        let first = Int(parts[16].first), short = n <= Self.narrow
        guard n == Int(head[2]), blob.size(3) == count * (short ? 2 : 4), at <= first, first % 3 == 0,
              case let end = first + Int(parts[16].count), end <= count, (count - end) % 3 == 0 else { return nil }
        // (no more than that is asked of each number, all of it in one go: thousands of tiles are read)
        func corners<T: FixedWidthInteger & UnsignedInteger & BitwiseCopyable>(_ type: T
            .Type) -> (all: [UInt32], surface: UInt32, skirt: UInt32)
        {
            blob.read(3, as: type) { t in
                var all = [UInt32](repeating: 0, count: count), surface: UInt32 = 0, skirt: UInt32 = 0
                for i in 0 ..< first { let c = UInt32(truncatingIfNeeded: t[i]); all[i] = c; surface = max(surface, c) }
                for i in first ..< count { let c = UInt32(truncatingIfNeeded: t[i]); all[i] = c; skirt = max(skirt, c) }
                return (all, surface, skirt)
            }
        }
        let c = short ? corners(UInt16.self) : corners(UInt32.self), own = points,
            surface = points.firstIndex { $0.x >= Self.hang } ?? n
        // (nothing of a lid hangs)
        guard c.surface < surface, c.skirt < n, points[..<surface].allSatisfy({ $0.y <= 32767 }),
              c.all[end...].allSatisfy({ own[Int($0)].x < Self.hang }) else { return nil }
        triangles = c.all
    }

    func blob() throws -> TileBlob {
        var w = TileBlob.Writer()
        w.add([low, range, Float(points.count), Float(triangles.count)])
        w.add(parts)
        w.add(points)
        if points.count <= Self.narrow { w.add(triangles.map { UInt16(truncatingIfNeeded: $0) }) }
        else { w.add(triangles) }
        if !quays.isEmpty { w.add(quays) }
        return try w.blob()
    }
}

/// A tile of the land in memory, mapped from the disk: its heights can be asked for, on the mesh itself.
nonisolated final class LandSheet: Sendable {
    let key: TileKey, blob: TileBlob, rect: MercatorRect
    let low: Float, range: Float, parts: [LandMesh.Part]
    let points: Int, corners: Int
    /// Whether an index is of 2 bytes.
    let short: Bool
    /// Which triangles touch which square of a grid over the tile: for square i those from `starts[i]` to `starts[i + 1]`.
    private struct Net: Sendable { let squares: Int, starts: [UInt32], touching: [UInt32] }
    /// Of the surface; and of what lies over it as it was (`LandMesh.lids`).
    private let net: Net, lids: Net?
    /// The first of the lids' points: they are the last ones.
    private let lidPoint: Int
    /// As many entries as that grid may have, 16 MB. (The app's own tiles have 33,000 at most, for 18,500 triangles; only triangles that lie on each other need this many.)
    static let most = 4_000_000

    init?(_ key: TileKey, _ blob: TileBlob) {
        let head = blob.array(0, as: Float.self), parts = blob.array(1, as: LandMesh.Part.self)
        guard head.count == 4, parts.count == 17, head.allSatisfy(\.isFinite), (0 ... 1e7).contains(head[2]),
              (0 ... 1e8).contains(head[3]) else { return nil }
        let n = Int(head[2]), t = Int(head[3]), short = n <= LandMesh.narrow
        guard n > 2, t >= 3, blob.size(2) == n * MemoryLayout<LandMesh.Point>.stride,
              blob.size(3) == t * (short ? 2 : 4),
              parts.allSatisfy({ Int($0.first) + Int($0.count) <= t }) else { return nil }
        // (a corner that is not there, or one beside the tile, would be read and written outside of what is ours)
        var isWhole = true
        blob.read(2, as: LandMesh.Point.self) { p in
            Self.read(blob, short) { corner in
                for i in 0 ..<
                    t
                {
                    let c = corner(i); if c >= n || i < Int(parts[16].first) &&
                        (p[c].x > 32767 || p[c].y > 32767) { isWhole = false; return }
                }
            }
        }
        guard isWhole else { return nil }
        (self.key, self.blob, rect, low, range, self.parts, points, corners, self.short) = (
            key,
            blob,
            LandGrid.rect(key),
            head[0],
            head[1],
            parts,
            n,
            t,
            short
        )
        let end = Int(parts[16].first) + Int(parts[16].count)
        guard let net = Self.net(blob, short, 0 ..< Int(parts[16].first) / 3) else { return nil }
        self.net = net
        guard end < t else { (lids, lidPoint) = (nil, n); return }
        guard let own = Self.net(blob, short, end / 3 ..< t / 3) else { return nil }
        var least = n
        Self.read(blob, short) { corner in for i in end ..< t { least = min(least, corner(i)) } }
        (lids, lidPoint) = (own, least)
    }

    /// The grid of some of a tile's triangles; nil: it would have too many entries.
    private static func net(_ blob: TileBlob, _ short: Bool, _ some: Range<Int>) -> Net? {
        var batch = SceneBatch(4)
        batch.add(UInt32(blob.size(2) / MemoryLayout<LandMesh.Point>.stride))
        batch.add(UInt32(some.lowerBound))
        batch.add(UInt32(some.count))
        batch.add(UInt32(short ? 1 : 0))
        blob.read(2, as: LandMesh.Point.self) { batch.append($0) }
        let bytes = short ? 6 : 12
        blob.read(3, as: UInt8.self) {
            batch.append(UnsafeBufferPointer(rebasing: $0[(some.lowerBound * bytes) ..< (some.upperBound * bytes)]))
        }
        guard batch.prepare() else { return nil }
        let side = Int(batch.read() as UInt32), count = Int(batch.read() as UInt32)
        return Net(squares: side, starts: batch.array(side * side + 1), touching: batch.array(count))
    }

    /// Bytes of its own, beside the file's: the grids'.
    var bytes: Int { [net, lids].reduce(0) { $0 + ($1.map { ($0.starts.count + $0.touching.count) * 4 } ?? 0) } }

    @inline(__always) private static func read(_ blob: TileBlob, _ short: Bool, _ body: ((Int) -> Int) -> Void) {
        if short { blob.read(3, as: UInt16.self) { t in body { Int(t[$0]) } } }
        else { blob.read(3, as: UInt32.self) { t in body { Int(t[$0]) } } }
    }

    struct Spot {
        var height: Float, lean: SIMD2<Float>
        /// How much of a wall it is a part of, thirds.
        var wall: Float = 0
    }

    /// The land at a point of the tile, 0…1 from the west and from the north (beyond that its nearest edge).
    func spot(_ x: Double, _ y: Double) -> Spot? {
        blob.read(2, as: LandMesh.Point.self) { p in
            guard let points = p.baseAddress else { return nil }
            if short { return blob.read(3, as: UInt16.self) { find(x, y, points, $0.baseAddress, nil) } }
            return blob.read(3, as: UInt32.self) { find(x, y, points, nil, $0.baseAddress) }
        }
    }

    /// (Plain numbers and pointers: it is asked for each point of a tile, and has to be quick in a build that is not optimised too.)
    /// - Parameter isLid: on the land as it was; nil where there is no lid
    fileprivate func find(
        _ x: Double,
        _ y: Double,
        _ p: UnsafePointer<LandMesh.Point>,
        _ small: UnsafePointer<UInt16>?,
        _ big: UnsafePointer<UInt32>?,
        isLid: Bool = false
    ) -> Spot? {
        guard let net = isLid ? lids : net else { return nil }
        let squares = net.squares
        let px = Float(x < 0 ? 0 : x > 1 ? 1 : x) * 32767, py = Float(y < 0 ? 0 : y > 1 ? 1 : y) * 32767
        var column = (Int(px) * squares) >> 15, row = (Int(py) * squares) >> 15
        if column >= squares { column = squares - 1 }
        if row >= squares { row = squares - 1 }
        let s = row * squares + column
        return net.starts.withUnsafeBufferPointer { starts in
            net.touching.withUnsafeBufferPointer { touching in
                var nearest: Float = -1, a = p, b = p, c = p, ku: Float = 0, kv: Float = 0
                var i = Int(starts[s])
                let end = Int(starts[s + 1])
                while i < end {
                    let t = Int(touching[i]) * 3
                    i += 1
                    let a1: UnsafePointer<LandMesh.Point>, b1: UnsafePointer<LandMesh.Point>,
                        c1: UnsafePointer<LandMesh.Point>
                    if let small { a1 = p + Int(small[t]); b1 = p + Int(small[t + 1]); c1 = p + Int(small[t + 2]) }
                    else if let big { a1 = p + Int(big[t]); b1 = p + Int(big[t + 1]); c1 = p + Int(big[t + 2]) }
                    else { return nil }
                    let xc = Float(c1.pointee.x), yc = Float(c1.pointee.y), xa = Float(a1.pointee.x) - xc,
                        ya = Float(a1.pointee.y) - yc, xb = Float(b1.pointee.x) - xc, yb = Float(b1.pointee.y) - yc
                    let area = yb * xa - xb * ya
                    if area == 0 { continue }
                    let dx = px - xc, dy = py - yc, u = (yb * dx - xb * dy) / area, v = (xa * dy - ya * dx) / area,
                        w = 1 - u - v
                    var inside = u
                    if v < inside { inside = v }
                    if w < inside { inside = w }
                    // (between two triangles, where a number was rounded, the one it is nearest to)
                    if inside > nearest {
                        nearest = inside
                        (a, b, c, ku, kv) = (a1, b1, c1, u, v)
                        if inside >= 0 { break }
                    }
                }
                guard nearest > (isLid ? -0.01 : -1) else { return nil }
                let kw = 1 - ku - kv
                let h = ku * Float(a.pointee.h) + kv * Float(b.pointee.h) + kw * Float(c.pointee.h)
                let east = ku * Float(a.pointee.lean.x) + kv * Float(b.pointee.lean.x) + kw * Float(c.pointee.lean.x),
                    up = ku * Float(a.pointee.lean.y) + kv * Float(b.pointee.lean.y) + kw * Float(c.pointee.lean.y)
                return Spot(
                    height: low + h / 65535 * range,
                    lean: SIMD2(east / 127, up / 127),
                    wall: ku * Float(a.pointee.wall) + kv * Float(b.pointee.wall) + kw * Float(c.pointee.wall)
                )
            }
        }
    }

    /// A point of Mercator's square on this tile.
    func spot(mercator x: Double, _ y: Double) -> Spot? {
        spot(
            (x - rect.west) / rect.width,
            (y - rect.north) / rect.height
        )
    }
}

/// A point of the land on the graphics chip, 12 bytes: `LandMesh.Point`, and the same place on the next coarser level. `LandShader` reads it.
nonisolated struct LandVertex: BitwiseCopyable, Sendable {
    /// The highest bit of y says that it is one of a quay's face: that is masonry, and has no strokes of rock.
    var x: UInt16, y: UInt16, h: UInt16
    static let masonry: UInt16 = 0x8000
    /// With `LandMesh.Point.wall` in its lowest bits, as the one below.
    var lean: SIMD2<Int8>
    /// Metres the coarser level is above this one here.
    var step: Float16
    var leanAbove: SIMD2<Int8>
}

nonisolated extension LandSheet {
    /// How far a tile is from the one above it, metres: at the worst twentieth of its points, at most, and at most along its edges.
    struct Steps: Sendable { var usual: Float = 0, most: Float = 0, edge: Float = 0 }

    /// Writes the vertices for the graphics chip and measures.
    func write(to out: UnsafeMutablePointer<LandVertex>, above: LandSheet?) -> Steps {
        guard let above else {
            blob.read(2, as: LandMesh.Point.self) { p in for i in 0 ..< points { let q = p[i]; out[i] = LandVertex(
                x: q.x,
                y: q.y,
                h: q.h,
                lean: q.lean,
                step: 0,
                leanAbove: q.lean
            ) } }
            masonry(out)
            return Steps()
        }
        defer { masonry(out) }
        return above.blob.read(2, as: LandMesh.Point.self) { over in
            if above.short { return above.blob.read(3, as: UInt16.self) { write(
                out,
                above,
                over.baseAddress!,
                $0.baseAddress,
                nil
            ) } }
            return above.blob.read(3, as: UInt32.self) { write(out, above, over.baseAddress!, nil, $0.baseAddress) }
        }
    }

    /// Marks the points of the quays' faces.
    private func masonry(_ out: UnsafeMutablePointer<LandVertex>) {
        guard blob.size(4) > 0 else { return }
        for i in blob.array(4, as: UInt32.self)
            where i < points && out[Int(i)].lean.x & 1 == 1 && out[Int(i)].lean
            .y & 1 == 0 { out[Int(i)].y |= LandVertex.masonry }
    }

    /// The coarser tile's way up at a spot, with how much of a wall it is there.
    @inline(__always) private static func lean(_ s: LandSheet.Spot) -> SIMD2<Int8> {
        LandMesh.Point.lean(
            s.lean,
            wall: s.wall > 0 ? s.wall < 3 ? Int(s.wall + 0.5) : 3 : 0
        )
    }

    private func write(
        _ out: UnsafeMutablePointer<LandVertex>,
        _ above: LandSheet,
        _ over: UnsafePointer<LandMesh.Point>,
        _ small: UnsafePointer<UInt16>?,
        _ big: UnsafePointer<UInt32>?
    ) -> Steps {
        var steps = Steps(), all: [Float] = []
        all.reserveCapacity(points / 4 + 1)
        // (from this tile's numbers to the other's 0…1)
        let ax = rect.width / 32767 / above.rect.width, bx = (rect.west - above.rect.west) / above.rect.width,
            ay = rect.height / 32767 / above.rect.height, by = (rect.north - above.rect.north) / above.rect.height
        let toMetres = range / 65535
        // (only from quay to quay: any other step, a cliff or a gallery's, has the coarser tile's light when that takes over)
        let quays = above.blob.size(4) > 0 ? blob.array(4, as: UInt32.self) : []
        blob.read(2, as: LandMesh.Point.self) { all16 in
            guard let p = all16.baseAddress else { return }
            // The foot of a step (`LandCut`) lies on the line between the flat way and the step, on the coarser tile too, and there it was chance which of the two was found: white teeth stood in the rock behind a gallery. What counts is the step,
            // so it is also asked a little further up the slope, eight of the coarser tile's smallest steps: 10 cm on level 16. And the way before it is no step: where one was found for that, it is asked as far down from it, or a dark seam lay along the foot.
            func sure(_ s: LandSheet.Spot, _ q: LandMesh.Point, _ u: Double, _ w: Double) -> LandSheet.Spot {
                let isStep = q.wall == 2
                guard isStep || q.wall == 0 && s.wall > 1 else { return s }
                let down = isStep ? SIMD2(Double(q.lean.x), Double(q.lean.y)) : SIMD2(
                    Double(s.lean.x),
                    Double(s.lean.y)
                ) * 127, long = (down.x * down.x + down.y * down.y).squareRoot(), far = (isStep ? -8.0 : 8) / 32767
                guard long > 13 else { return s }
                func steep(_ s: LandSheet.Spot) -> Float {
                    s.lean.x * s.lean.x + s.lean.y * s.lean.y
                }
                var best = s
                if let t = above.find(u + down.x / long * far, w - down.y / long * far, over, small, big),
                   (steep(t) > steep(s)) == isStep { best = t }
                // (at the head of a step beside a gallery the step is the other way)
                if isStep, steep(best) < 0.5, let t = above.find(
                    u - down.x / long * far,
                    w + down.y / long * far,
                    over,
                    small,
                    big
                ), steep(t) > steep(best) { best = t }
                return best
            }
            var i = 0, isBehind = false, next = 0
            while i < points {
                let q = p[i], x = q.x & 0x7fff, u = bx + Double(x) * ax, w = by + Double(q.y) * ay
                var v = LandVertex(x: q.x, y: q.y, h: q.h, lean: q.lean, step: 0, leanAbove: q.lean)
                let isQuay = next < quays.count && quays[next] == i
                if isQuay { next += 1 }
                if q.x >= LandMesh.hang { isBehind = true } else if isBehind {
                    // Of the skirt over a tube the lower end, which comes right after the upper one, stays at the tube's ceiling. A lid goes to the lid of the coarser tile, or to its land where that has none. (Neither says how well the two tiles fit.)
                    let isEnd = i < lidPoint && p[i - 1].x == q.x && p[i - 1].y == q.y
                    if !isEnd,
                       let s = (i < lidPoint ? nil : above.find(u, w, over, small, big, isLid: true)) ?? above.find(
                           u,
                           w,
                           over,
                           small,
                           big
                       )
                    {
                        v.step = Float16(s.height - (low + Float(q.h) * toMetres))
                        v.leanAbove = Self.lean(s)
                    }
                    out[i] = v
                    i += 1
                    continue
                }
                if let s = above.find(u, w, over, small, big) {
                    let step = s.height - (low + Float(q.h) * toMetres), away = step < 0 ? -step : step
                    v.step = Float16(step)
                    // (between three points: beside them it goes on without end)
                    let to = sure(s, q, u, w)
                    // (where the coarser tile has the same quay up to a hand beside this one, its face stays as light as it is, and the land at its edge, too: in the blend a quay had pale spots, and dark ones behind them)
                    let isSteep = to.lean.x * to.lean.x + to.lean.y * to.lean.y > 0.25,
                        isSame = isQuay && (q.wall == 2 ? !isSteep && away <= 0.3 : isSteep && to.wall > 1)
                    if !isSame { v.leanAbove = Self.lean(to) }
                    if away > steps.most { steps.most = away }
                    if x == 0 || x == 32767 || q.y == 0 || q.y == 32767, away > steps.edge { steps.edge = away }
                    if i & 3 == 0 { all.append(away) }
                }
                out[i] = v
                i += 1
            }
        }
        all.sort()
        steps.usual = all.isEmpty ? 0 : all[all.count * 19 / 20]
        return steps
    }
}
