import Foundation
import simd

/// Which squares of the ground's picture are kept, and where: the logic of the page pool, without pictures.
///
/// A page is a square of Mercator's map, 512 pixels wide. At each place the page of the level the screen needs is wanted, all of them in a fixed number of
/// layers of one texture. `table` says for every page there might be round the camera which layer holds it, or else the nearest one above it that is there:
/// so the shader finds the best picture there is with one look, and what is not loaded yet is seen a little coarser, never empty.
nonisolated struct GroundPages: Sendable {
    /// Pixels of a page, and of the margin round it that belongs to its neighbours.
    static let side = 512, margin = 8
    static let full = side + 2 * margin
    /// The coarsest level, and the finest there are pictures of.
    static let first = 6, last = 19
    /// Pages the table has on each side of the camera's own, at each level.
    static let reach = 16
    static let window = reach * 2
    static let levels = last - first + 1
    /// Seconds a page takes to show.
    static let fade = 0.25

    /// Bytes of a page with its smaller pictures.
    static let bytes = full * full * 4 * 85 / 64

    struct Page: Sendable {
        var key: TileKey
        /// Its picture is there, since when. nil: the layer is only taken.
        var born: Double?
        /// The frame it was last of use.
        var used: Int
    }
    struct Wish: Sendable { var key: TileKey, rank: Float }

    /// By layer.
    private(set) var layers: [Page?]
    private var home: [TileKey: Int] = [:]
    /// Pages to be made, the most urgent first.
    private(set) var wishes: [Wish] = []
    /// Pages the picture is made of.
    private(set) var wanted = 0
    /// Grows while there are more pages wanted than layers: everything a little less sharp, instead of something missing.
    private(set) var strain = 1.0
    /// Metres from the eye within which level 0 would be wanted sharper, in this frame.
    private(set) var near = 0.0
    /// A page is still fading in.
    private(set) var moving = false

    /// For each level the page in the north-west of the table's part, and the table: layer + 1 (8 bits), the level it really is of (8), how much it shows (8).
    private(set) var corners = [SIMD2<Int32>](repeating: .zero, count: levels)
    private(set) var table = [UInt32](repeating: 0, count: levels * window * window)
    private var filled: (corners: [SIMD2<Int32>], version: Int) = (Array(repeating: .zero, count: levels), -1)
    /// The finest level of a page that is there, counted from `first`: the table is filled down to it, and nobody looks further.
    private(set) var finest = 0
    private var version = 0
    private var stack: [TileKey] = []

    init(count: Int) { layers = Array(repeating: nil, count: min(254, count)) }

    static func parent(_ k: TileKey, up: Int = 1) -> TileKey { TileKey(Int(k.level) - up, Int(k.x) >> up, Int(k.y) >> up) }
    static func child(_ k: TileKey, _ q: Int) -> TileKey { TileKey(Int(k.level) + 1, Int(k.x) * 2 + q & 1, Int(k.y) * 2 + q >> 1) }
    static func rect(_ k: TileKey) -> MercatorRect {
        let n = Double(1 << Int(k.level))
        return MercatorRect(west: Double(k.x) / n, north: Double(k.y) / n, east: Double(k.x + 1) / n, south: Double(k.y + 1) / n)
    }
    /// Metres from the eye within which level 0 would be sharp enough: half of it for each level more.
    static func distance(_ frame: WorldFrame, sharp: Double) -> Double { frame.focal * frame.scale / sharp / Double(side) / frame.anchor.metre }

    /// - Parameters:
    ///   - sharp: pixels of the screen a pixel of the ground may cover
    ///   - count: the frame's number
    ///   - bounds: where there are pictures
    ///   - most: the finest level there is
    ///   - nothing: pages there is no picture of
    ///   - heights: the lowest and the highest land in a page, metres above the sea
    mutating func choose(_ frame: WorldFrame, sharp: Double, count: Int, bounds: MercatorRect, most: Int = last, nothing: Set<TileKey> = [], heights: (TileKey) -> (Double, Double)) {
        wishes.removeAll(keepingCapacity: true)
        (wanted, moving) = (0, false)
        near = Self.distance(frame, sharp: sharp * strain)
        let near = near, eye = frame.eye, anchor = frame.anchor
        let n = Double(1 << Self.first)
        for y in Int(bounds.north * n)...Int(bounds.south * n) { for x in Int(bounds.west * n)...Int(bounds.east * n) { stack.append(TileKey(Self.first, x, y)) } }
        while let k = stack.popLast() {
            let r = Self.rect(k)
            guard r.west < bounds.east, r.east > bounds.west, r.north < bounds.south, r.south > bounds.north else { continue }
            let (l, h) = heights(k)
            let low = SIMD3((r.west - anchor.x) / anchor.metre, (anchor.y - r.south) / anchor.metre, frame.up(l)), high = SIMD3((r.east - anchor.x) / anchor.metre, (anchor.y - r.north) / anchor.metre, frame.up(h))
            guard frame.sees(low: low, high: high) else { continue }
            let away = simd_length(simd_max(simd_max(low - eye, eye - high), .zero)), level = Int(k.level)
            // (three levels coarser than what is wanted: those come first and are kept, so that there is something everywhere)
            let isGround = away < near / Double(1 << max(0, level - 3)) * 1.001 && away >= near / Double(1 << max(0, level - 2)) || level == Self.first
            let splits = level < most && away < near / Double(1 << level) && !nothing.contains(k)
            if splits { for q in 0..<4 { stack.append(Self.child(k, q)) } }
            guard isGround || !splits, !nothing.contains(k) else { continue }
            wanted += 1
            if let i = home[k] {
                layers[i]!.used = count
                if let b = layers[i]!.born, frame.time - b < Self.fade { moving = true }
            } else { wishes.append(Wish(key: k, rank: TileQueue.rank(away: away) * (isGround ? 0.05 : 1))) }
        }
        wishes.sort { $0.rank < $1.rank }
        let load = Double(wanted) / Double(layers.count)
        if load > 1 { strain = min(4, strain * 1.03); moving = moving || strain < 4 } else if load < 0.75, strain > 1 { strain = max(1, strain * 0.99) }
        fill(frame)
    }

    /// A layer for a page that is about to be made: a free one, or that of the page that was of no use for longest. nil: all of them are on the screen.
    mutating func take(_ k: TileKey, count: Int) -> Int? {
        guard home[k] == nil else { return nil }
        var best: Int?
        for i in layers.indices {
            guard let p = layers[i] else { best = i; break }
            if p.used < count, p.used < (best.flatMap { layers[$0]?.used } ?? .max) { best = i }
        }
        guard let i = best else { return nil }
        if let old = layers[i] { home[old.key] = nil }
        layers[i] = Page(key: k, born: nil, used: count)
        home[k] = i
        version += 1
        return i
    }

    /// Its picture is in the layer from the frame of this time on.
    mutating func made(_ k: TileKey, at time: Double) {
        guard let i = home[k] else { return }
        layers[i]!.born = time
        version += 1
    }

    /// All pictures are of another kind now (dark, satellite): they are made anew.
    mutating func clear() {
        layers = Array(repeating: nil, count: layers.count)
        home = [:]
        version += 1
    }

    func has(_ k: TileKey) -> Bool { home[k] != nil }

    private mutating func fill(_ frame: WorldFrame) {
        let x = frame.anchor.x + frame.eye.x * frame.anchor.metre, y = frame.anchor.y - frame.eye.y * frame.anchor.metre
        for i in 0..<Self.levels {
            let n = Double(1 << (Self.first + i))
            corners[i] = SIMD2(Int32((x * n).rounded(.down)) - Int32(Self.reach), Int32((y * n).rounded(.down)) - Int32(Self.reach))
        }
        finest = layers.reduce(0) { max($0, $1?.born == nil ? 0 : Int($1!.key.level) - Self.first) }
        let least = layers.reduce(Self.levels - 1) { min($0, $1?.born == nil ? Self.levels - 1 : Int($1!.key.level) - Self.first) }
        guard moving || filled.version != version || filled.corners[0...finest] != corners[0...finest] else { return }
        // (after the last step of a fade once more)
        filled = (corners, moving ? -1 : version)
        let side = Self.window, corners = corners, finest = finest
        table.withUnsafeMutableBufferPointer { t in
            t.baseAddress!.update(repeating: 0, count: (finest + 1) * side * side)
            for i in layers.indices {
                guard let p = layers[i], let born = p.born else { continue }
                let l = Int(p.key.level) - Self.first, c = SIMD2(p.key.x, p.key.y) &- corners[l]
                guard c.x >= 0, c.y >= 0, c.x < side, c.y < side else { continue }
                let f = min(1, max(0, (frame.time - born) / Self.fade)), shown = UInt32(max(1, f * f * (3 - 2 * f) * 255))
                t[(l * side + Int(c.y)) * side + Int(c.x)] = UInt32(i + 1) | UInt32(p.key.level) << 8 | shown << 16
            }
            // What is missing has what is above it.
            for l in min(least, finest)...finest where l > least {
                let c = corners[l], up = corners[l - 1]
                for y in 0..<side {
                    let v = Int((c.y + Int32(y)) >> 1 - up.y)
                    guard v >= 0, v < side else { continue }
                    for x in 0..<side where t[(l * side + y) * side + x] == 0 {
                        let u = Int((c.x + Int32(x)) >> 1 - up.x)
                        if u >= 0, u < side { t[(l * side + y) * side + x] = t[((l - 1) * side + v) * side + u] }
                    }
                }
            }
        }
    }

    /// The same look into the table as the shader's, for tests: the layer that is seen at a place of Mercator's map when `level` is wanted there.
    func look(_ x: Double, _ y: Double, level: Int) -> (layer: Int, key: TileKey, shown: Double)? {
        for l in stride(from: min(level, Self.last), through: Self.first, by: -1) where l - Self.first <= finest {
            let n = Double(1 << l), c = SIMD2(Int32((x * n).rounded(.down)), Int32((y * n).rounded(.down))) &- corners[l - Self.first]
            guard c.x >= 0, c.y >= 0, c.x < Self.window, c.y < Self.window else { continue }
            let e = table[((l - Self.first) * Self.window + Int(c.y)) * Self.window + Int(c.x)]
            guard e != 0 else { return nil }
            let real = Int(e >> 8 & 0xff), m = Double(1 << real)
            return (Int(e & 0xff) - 1, TileKey(real, Int(x * m), Int(y * m)), Double(e >> 16) / 255)
        }
        return nil
    }
}
