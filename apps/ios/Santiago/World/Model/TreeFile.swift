import CoreLocation
import Foundation
import simd

/// Where swisstopo's tiles of trees lie: 1,024 by 1,024 over a box round Switzerland, some 340 by 220 m each, rows counted from the south.
nonisolated enum TreeGrid {
    static let level = 10, side = 1024
    /// Radians.
    private static let west = 0.10395173048091878, south = 0.799669540091651, east = 0.18307746929678748,
                       north = 0.83441919811829

    static func key(_ p: CLLocationCoordinate2D) -> TileKey {
        TileKey(
            level,
            Int(((p.longitude * .pi / 180 - west) / (east - west) * Double(side)).rounded(.down)),
            Int(((p.latitude * .pi / 180 - south) / (north - south) * Double(side)).rounded(.down))
        )
    }
    static func exists(_ k: TileKey) -> Bool {
        k.x >= 0 && k.y >= 0 && k.x < side && k.y < side
    }
    static func rect(_ k: TileKey) -> MercatorRect {
        func lon(_ x: Int32) -> Double {
            (west + (east - west) * Double(x) / Double(side)) * 180 / .pi
        }
        func lat(_ y: Int32) -> Double {
            (south + (north - south) * Double(y) / Double(side)) * 180 / .pi
        }
        return MercatorRect(
            west: LocalFrame.x(lon(k.x)),
            north: LocalFrame.y(lat(k.y + 1)),
            east: LocalFrame.x(lon(k.x + 1)),
            south: LocalFrame.y(lat(k.y))
        )
    }
}

/// The trees of one tile: each a place, the height of the ground there and how tall it is. From Cesium's "i3dm" files, one or several in a "cmpt".
nonisolated struct TreeFile: Sendable {
    enum Failure: Error { case damaged }

    /// 8 bytes; `TreeShader` has the same.
    struct Tree: BitwiseCopyable, Sendable {
        /// 0…65535 from the west and from the north of the tile, and of `range` above `low`.
        var x: UInt16, y: UInt16, ground: UInt16
        /// Quarters of a metre.
        var tall: UInt8
        /// By chance: which shape and shade, and from how near it is seen.
        var seed: UInt8
    }

    var low: Float = 0, range: Float = 0.01
    var trees: [Tree] = []

    init(_ data: Data, _ key: TileKey) throws {
        var found: [(x: Double, y: Double, ground: Double, tall: Double)] = []
        let rect = TreeGrid.rect(key)
        try Self.parts(data[...], depth: 0) { p in
            func word(_ i: Int) throws -> Int {
                try Self.word(p, i * 4)
            }
            let ftJSON = try word(3), ftBin = try word(4), btJSON = try word(5), body = 32 + ftJSON
            guard ftJSON > 0, body + ftBin + btJSON <= p.count,
                  let table = try JSONSerialization.jsonObject(with: p.sub(
                      32,
                      ftJSON
                  )) as? [String: Any],
                  let n = (table["INSTANCES_LENGTH"] as? NSNumber)?.intValue, n >= 0,
                  n < 200_000 else { throw Failure.damaged }
            func offset(_ k: String) -> Int? {
                ((table[k] as? [String: Any])?["byteOffset"] as? NSNumber)?.intValue
            }
            guard n > 0 else { return }
            guard let position = offset("POSITION"), position >= 0,
                  position <= ftBin - n * 12 else { throw Failure.damaged }
            let scale = offset("SCALE")
            if let scale, scale < 0 || scale > ftBin - n * 4 { throw Failure.damaged }
            let middle = (table["RTC_CENTER"] as? [NSNumber])?.map(\.doubleValue) ?? [0, 0, 0]
            guard middle.count == 3 else { throw Failure.damaged }
            let names = btJSON > 0 ? try JSONSerialization.jsonObject(with: p.sub(
                body + ftBin,
                btJSON
            )) as? [String: Any] : nil
            let heights = (names?["Height"] as? [NSNumber])?.map(\.doubleValue)
            func float(_ at: Int) throws -> Double {
                Double(Float(bitPattern: UInt32(truncatingIfNeeded: try Self.word(
                    p,
                    body + at
                ))))
            }
            for i in 0 ..< n {
                let e = SIMD3(
                    try float(position + i * 12) + middle[0],
                    try float(position + i * 12 + 4) + middle[1],
                    try float(position + i * 12 + 8) + middle[2]
                )
                let g = Self.place(e), tall = try scale.map { try float($0 + i * 4) } ?? 12
                // (above the sea; the file's own measure is above the ellipsoid, some 50 m more here)
                let ground = heights.flatMap { i < $0.count ? $0[i] : nil } ?? g.height - 50
                guard g.height.isFinite, tall.isFinite, tall > 1, ground > 100, ground < 4800 else { continue }
                let x = (LocalFrame.x(g.longitude) - rect.west) / rect.width,
                    y = (LocalFrame.y(g.latitude) - rect.north) / rect.height
                guard x > -0.2, x < 1.2, y > -0.2, y < 1.2 else { continue }
                found.append((min(1, max(0, x)), min(1, max(0, y)), ground, min(60, tall)))
            }
        }
        guard let least = found.map(\.ground).min(), let most = found.map(\.ground).max() else { return }
        (low, range) = (Float(least), Float(max(0.01, most - least)))
        var chance: UInt32 = 2_166_136_261 ^
            UInt32(truncatingIfNeeded: Int(key.x) &* 73_856_093 ^ Int(key.y) &* 19_349_663)
        trees = found.map { t in
            chance = chance &* 1_664_525 &+ 1_013_904_223
            return Tree(
                x: UInt16(t.x * 65535),
                y: UInt16(t.y * 65535),
                ground: UInt16((t.ground - least) / Double(range) * 65535 > 65535 ? 65535 : (t.ground - least) /
                    Double(range) * 65535),
                tall: UInt8(min(255, t.tall * 4)),
                seed: UInt8(chance >> 24)
            )
        }
        // (those seen from furthest away first: then from afar only a part of them is drawn at all)
        trees.sort { $0.seed > $1.seed }
    }

    private static func word(_ p: Data.SubSequence, _ at: Int) throws -> Int {
        guard at >= 0, at + 4 <= p.count else { throw Failure.damaged }
        return p.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self))) }
    }

    /// Each "i3dm" in a file.
    private static func parts(_ p: Data.SubSequence, depth: Int, _ body: (Data.SubSequence) throws -> Void) throws {
        let kind = p.prefix(4)
        if kind == Data("i3dm".utf8) { return try body(p) }
        guard kind == Data("cmpt".utf8), depth < 3 else { throw Failure.damaged }
        var at = 16
        for _ in 0 ..< min(1000, try word(p, 12)) {
            let n = try word(p, at + 8)
            guard n >= 16, at + n <= p.count else { throw Failure.damaged }
            try parts(p.sub(at, n), depth: depth + 1, body)
            at += n
        }
    }

    /// From the earth's own axes to a place (Bowring's way, exact to millimetres here).
    static func place(_ e: SIMD3<Double>) -> (latitude: Double, longitude: Double, height: Double) {
        let a = 6_378_137.0, f = 1 / 298.257223563, b = a * (1 - f), e2 = f * (2 - f), d2 = (a * a - b * b) / (b * b)
        let p = (e.x * e.x + e.y * e.y).squareRoot(), t = atan2(e.z * a, p * b)
        let lat = atan2(e.z + d2 * b * pow(sin(t), 3), p - e2 * a * pow(cos(t), 3)),
            n = a / (1 - e2 * sin(lat) * sin(lat)).squareRoot()
        return (lat * 180 / .pi, atan2(e.y, e.x) * 180 / .pi, p / cos(lat) - n)
    }

    /// nil: no tree in it.
    func blob() throws -> TileBlob? {
        guard !trees.isEmpty else { return nil }
        var w = TileBlob.Writer()
        w.add([low, range, trees.reduce(Float(0)) { max($0, Float($1.tall) / 4) }, Float(trees.count)])
        w.add(trees)
        return try w.blob()
    }
}

private nonisolated extension Data {
    /// A part of it, counted from its own start.
    func sub(_ at: Int,
             _ n: Int) -> Data
    {
        self[index(startIndex, offsetBy: at) ..< index(startIndex, offsetBy: at + n)]
    }
}
