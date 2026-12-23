import CoreLocation
import Foundation
import simd

/// Where swisstopo's tiles of trees lie: 1,024 by 1,024 over a box round Switzerland, some 340 by 220 m each, rows counted from the south.
nonisolated enum TreeGrid {
    static let level = 10, side = 1024
    /// Radians.
    private static let west = 0.10395173048091878, south = 0.799669540091651, east = 0.18307746929678748, north = 0.83441919811829

    static func key(_ p: CLLocationCoordinate2D) -> TileKey {
        TileKey(level, Int(((p.longitude * .pi / 180 - west) / (east - west) * Double(side)).rounded(.down)), Int(((p.latitude * .pi / 180 - south) / (north - south) * Double(side)).rounded(.down)))
    }
    static func exists(_ k: TileKey) -> Bool { k.x >= 0 && k.y >= 0 && k.x < side && k.y < side }
    static func rect(_ k: TileKey) -> MercatorRect {
        func lon(_ x: Int32) -> Double { (west + (east - west) * Double(x) / Double(side)) * 180 / .pi }
        func lat(_ y: Int32) -> Double { (south + (north - south) * Double(y) / Double(side)) * 180 / .pi }
        return MercatorRect(west: LocalFrame.x(lon(k.x)), north: LocalFrame.y(lat(k.y + 1)), east: LocalFrame.x(lon(k.x + 1)), south: LocalFrame.y(lat(k.y)))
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
        var foundX: [Double] = [], foundY: [Double] = [], foundG: [Double] = [], foundT: [Double] = []
        var least = Double.infinity, most = -Double.infinity
        let rect = TreeGrid.rect(key)
        let invW = 1.0 / rect.width, invH = 1.0 / rect.height

        try data.withUnsafeBytes { all in
            guard let base = all.baseAddress else { throw Failure.damaged }
            try Self.parts(base, count: all.count, depth: 0) { p, count in
                guard count >= 32 else { throw Failure.damaged }
                @inline(__always) func word(_ i: Int) -> Int {
                    Int(UInt32(littleEndian: p.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)))
                }
                let ftJSON = word(3), ftBin = word(4), btJSON = word(5), body = 32 + ftJSON
                guard ftJSON > 0, ftBin >= 0, btJSON >= 0, body <= count, ftBin <= count - body, btJSON <= count - body - ftBin else {
                    throw Failure.damaged
                }
                let ft = try Self.parseFeatureTable(p.assumingMemoryBound(to: UInt8.self) + 32, count: ftJSON)
                let n = ft.count
                guard n >= 0, n < 200_000 else { throw Failure.damaged }
                guard n > 0 else { return }
                guard let position = ft.position, position >= 0, position <= ftBin - n * 12 else { throw Failure.damaged }
                if let scale = ft.scale, scale < 0 || scale > ftBin - n * 4 { throw Failure.damaged }
                let heights: [Double]?
                if btJSON > 0 {
                    heights = try Self.parseHeights(p.assumingMemoryBound(to: UInt8.self) + body + ftBin, count: btJSON)
                } else {
                    heights = nil
                }

                let posBase = p + body + position
                let scaleBase = ft.scale.map { p + body + $0 }
                let m0 = ft.middle.x, m1 = ft.middle.y, m2 = ft.middle.z
                foundX.reserveCapacity(foundX.count + n)
                foundY.reserveCapacity(foundY.count + n)
                foundG.reserveCapacity(foundG.count + n)
                foundT.reserveCapacity(foundT.count + n)

                // Exact 2nd-order local ENU -> Mercator projection around RTC_CENTER (error < 0.0001 m over 2 km, zero trig per tree!)
                let useFastLocal = (m0 * m0 + m1 * m1 + m2 * m2) > 3.6e13
                var east = SIMD3<Double>.zero, north = SIMD3<Double>.zero, up = SIMD3<Double>.zero
                var p0Cyl = 1.0, sl = 0.0, cl = 1.0, tanL = 0.0
                let inv2Pi = 0.5 / .pi
                var invN = 0.0, invM = 0.0, mPlusH = 1.0, halfSlInvP0 = 0.0, inv2PiCl = 0.0
                var mx0 = 0.0, my0 = 0.0, h0 = 0.0
                if useFastLocal {
                    let g0 = Self.place(ft.middle)
                    let lat0 = g0.latitude * (.pi / 180), lon0 = g0.longitude * (.pi / 180)
                    sl = sin(lat0); cl = cos(lat0); tanL = sl / cl
                    let so = sin(lon0), co = cos(lon0)
                    let a = 6_378_137.0, f = 1 / 298.257223563, e2 = f * (2 - f)
                    let w2 = 1 - e2 * sl * sl, w = w2.squareRoot()
                    let N = a / w, M = a * (1 - e2) / (w2 * w)
                    h0 = g0.height
                    p0Cyl = (N + h0) * cl
                    mPlusH = M + h0
                    invN = 1.0 / (N + h0)
                    invM = 1.0 / mPlusH
                    halfSlInvP0 = 0.5 * sl / p0Cyl
                    inv2PiCl = inv2Pi / cl
                    east = SIMD3(-so, co, 0)
                    north = SIMD3(-sl * co, -sl * so, cl)
                    up = SIMD3(cl * co, cl * so, sl)
                    mx0 = LocalFrame.x(g0.longitude)
                    my0 = LocalFrame.y(g0.latitude)
                }

                for i in 0..<n {
                    let o = i &* 12
                    let lx = Double(Float(bitPattern: UInt32(littleEndian: posBase.loadUnaligned(fromByteOffset: o, as: UInt32.self))))
                    let ly = Double(Float(bitPattern: UInt32(littleEndian: posBase.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self))))
                    let lz = Double(Float(bitPattern: UInt32(littleEndian: posBase.loadUnaligned(fromByteOffset: o + 8, as: UInt32.self))))
                    let mx: Double, my: Double, gHeight: Double
                    if useFastLocal && abs(lx) < 2000 && abs(ly) < 2000 && abs(lz) < 2000 {
                        let d = SIMD3(lx, ly, lz)
                        let de = simd_dot(east, d), dn = simd_dot(north, d), du = simd_dot(up, d)
                        let dlon = de / (p0Cyl + du * cl - dn * sl)
                        let dlat = (dn - de * de * halfSlInvP0) / (mPlusH + du)
                        mx = mx0 + dlon * inv2Pi
                        my = my0 - dlat * inv2PiCl * (1.0 + 0.5 * dlat * tanL)
                        gHeight = h0 + du + 0.5 * (de * de * invN + dn * dn * invM)
                    } else {
                        let g = Self.place(SIMD3(lx + m0, ly + m1, lz + m2))
                        mx = LocalFrame.x(g.longitude)
                        my = LocalFrame.y(g.latitude)
                        gHeight = g.height
                    }
                    let tall: Double
                    if let sb = scaleBase {
                        tall = Double(Float(bitPattern: UInt32(littleEndian: sb.loadUnaligned(fromByteOffset: i &* 4, as: UInt32.self))))
                    } else {
                        tall = 12
                    }
                    let ground: Double
                    if let h = heights, i < h.count { ground = h[i] } else { ground = gHeight - 50 }
                    guard gHeight.isFinite, tall.isFinite, tall > 1, ground > 100, ground < 4800 else { continue }
                    let x = (mx - rect.west) * invW
                    let y = (my - rect.north) * invH
                    guard x > -0.2 && x < 1.2 && y > -0.2 && y < 1.2 else { continue }
                    foundX.append(x < 0 ? 0 : (x > 1 ? 1 : x))
                    foundY.append(y < 0 ? 0 : (y > 1 ? 1 : y))
                    foundG.append(ground)
                    foundT.append(tall < 60 ? tall : 60)
                    if ground < least { least = ground }
                    if ground > most { most = ground }
                }
            }
        }

        let nFound = foundG.count
        guard nFound > 0 else { return }
        (low, range) = (Float(least), Float(max(0.01, most - least)))
        let invRange = 65535.0 / Double(range)
        var chance: UInt32 = 2_166_136_261 ^ UInt32(truncatingIfNeeded: Int(key.x) &* 73_856_093 ^ Int(key.y) &* 19_349_663)

        // Build unsorted trees and count seed histogram in one pass for O(N) stable descending counting sort!
        var counts = [Int](repeating: 0, count: 256)
        let unsorted = [Tree](unsafeUninitializedCapacity: nFound) { dst, used in
            let dP = dst.baseAddress!
            for i in 0..<nFound {
                chance = chance &* 1_664_525 &+ 1_013_904_223
                let seed = UInt8(chance >> 24)
                counts[Int(seed)] &+= 1
                let gScaled = (foundG[i] - least) * invRange
                let gVal = UInt16(gScaled > 65535 ? 65535 : (gScaled < 0 ? 0 : gScaled))
                let tVal = UInt8(min(255.0, foundT[i] * 4))
                dP[i] = Tree(x: UInt16(foundX[i] * 65535), y: UInt16(foundY[i] * 65535), ground: gVal, tall: tVal, seed: seed)
            }
            used = nFound
        }
        // Prefix sum from seed 255 down to 0 so higher seeds come first, preserving relative order (stable!)
        var offsets = [Int](repeating: 0, count: 256)
        var running = 0
        for s in stride(from: 255, through: 0, by: -1) {
            offsets[s] = running
            running += counts[s]
        }
        trees = [Tree](unsafeUninitializedCapacity: nFound) { dst, used in
            let dP = dst.baseAddress!
            unsorted.withUnsafeBufferPointer { src in
                let sP = src.baseAddress!
                for i in 0..<nFound {
                    let tr = sP[i]
                    let bucket = Int(tr.seed)
                    let pos = offsets[bucket]
                    offsets[bucket] = pos &+ 1
                    dP[pos] = tr
                }
            }
            used = nFound
        }
    }

    private static func parts(_ p: UnsafeRawPointer, count: Int, depth: Int, _ body: (UnsafeRawPointer, Int) throws -> Void) throws {
        guard count >= 16 else { throw Failure.damaged }
        let magic = UInt32(littleEndian: p.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
        if magic == 0x6d64_3369 { return try body(p, count) } // "i3dm"
        guard magic == 0x7470_6d63, depth < 3 else { throw Failure.damaged } // "cmpt"
        let tileCount = min(1000, Int(UInt32(littleEndian: p.loadUnaligned(fromByteOffset: 12, as: UInt32.self))))
        var at = 16
        for _ in 0..<tileCount {
            guard at + 12 <= count else { throw Failure.damaged }
            let n = Int(UInt32(littleEndian: p.loadUnaligned(fromByteOffset: at + 8, as: UInt32.self)))
            guard n >= 16, n <= count - at else { throw Failure.damaged }
            try parts(p + at, count: n, depth: depth + 1, body)
            at += n
        }
    }

    /// From the earth's own axes to a place (Bowring's way, exact to millimetres here).
    @inline(__always) static func place(_ e: SIMD3<Double>) -> (latitude: Double, longitude: Double, height: Double) {
        let a = 6_378_137.0, f = 1 / 298.257223563, b = a * (1 - f), e2 = f * (2 - f), d2 = (a * a - b * b) / (b * b)
        let p = (e.x * e.x + e.y * e.y).squareRoot(), t = atan2(e.z * a, p * b)
        let st = sin(t), ct = cos(t)
        let lat = atan2(e.z + d2 * b * (st * st * st), p - e2 * a * (ct * ct * ct))
        let slat = sin(lat), n = a / (1 - e2 * slat * slat).squareRoot()
        return (lat * (180 / .pi), atan2(e.y, e.x) * (180 / .pi), p / cos(lat) - n)
    }

    /// nil: no tree in it.
    func blob() throws -> TileBlob? {
        guard !trees.isEmpty else { return nil }
        var maxTall: UInt8 = 0
        trees.withUnsafeBufferPointer { tp in
            for i in 0..<tp.count { if tp[i].tall > maxTall { maxTall = tp[i].tall } }
        }
        var w = TileBlob.Writer()
        w.add([low, range, Float(maxTall) * 0.25, Float(trees.count)])
        w.add(trees)
        return try w.blob()
    }

    // MARK: Fast UTF-8 JSON parsers for i3dm feature & batch tables (zero NSNumber/NSArray boxing)

    private struct FeatureTable {
        var count = -1
        var position: Int?
        var scale: Int?
        var middle = SIMD3<Double>.zero
    }

    private struct Scanner {
        let p: UnsafePointer<UInt8>
        let end: Int
        var at: Int = 0

        @inline(__always) mutating func skipWS() {
            while at < end {
                let c = p[at]
                if c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d || c == 0 { at += 1 } else { break }
            }
        }
        @inline(__always) mutating func expect(_ b: UInt8) throws {
            skipWS(); guard at < end, p[at] == b else { throw Failure.damaged }; at += 1
        }
        @inline(__always) mutating func scanString() throws -> (Int, Int) {
            skipWS(); guard at < end, p[at] == 0x22 else { throw Failure.damaged }; at += 1
            let start = at
            while at < end {
                let c = p[at]
                if c == 0x22 { let len = at - start; at += 1; return (start, len) }
                if c == 0x5c { at += 2; guard at <= end else { throw Failure.damaged }; continue }
                at += 1
            }
            throw Failure.damaged
        }
        @inline(__always) func eq(_ tok: (Int, Int), _ s: StaticString) -> Bool {
            guard tok.1 == s.utf8CodeUnitCount else { return false }
            let t = s.utf8Start, src = p + tok.0
            for i in 0..<tok.1 where src[i] != t[i] { return false }
            return true
        }
        @inline(__always) mutating func readDouble() throws -> Double {
            skipWS()
            let start = at
            guard at < end else { throw Failure.damaged }
            var neg = false
            if p[at] == 0x2d { neg = true; at += 1 }
            guard at < end, p[at] >= 0x30 && p[at] <= 0x39 else { throw Failure.damaged }
            var intP: UInt64 = 0, digs = 0, fracP: UInt64 = 0, fracS: Double = 1, fracD = 0, simple = true
            while at < end && p[at] >= 0x30 && p[at] <= 0x39 {
                if digs < 18 { intP = intP &* 10 &+ UInt64(p[at] - 0x30); digs += 1 } else { simple = false }
                at += 1
            }
            if at < end && p[at] == 0x2e {
                at += 1
                guard at < end, p[at] >= 0x30 && p[at] <= 0x39 else { throw Failure.damaged }
                while at < end && p[at] >= 0x30 && p[at] <= 0x39 {
                    if fracD < 9 { fracP = fracP &* 10 &+ UInt64(p[at] - 0x30); fracS *= 10; fracD += 1 } else { simple = false }
                    at += 1
                }
            }
            if at < end && (p[at] == 0x65 || p[at] == 0x45) {
                simple = false
                at += 1
                if at < end && (p[at] == 0x2b || p[at] == 0x2d) { at += 1 }
                guard at < end, p[at] >= 0x30 && p[at] <= 0x39 else { throw Failure.damaged }
                while at < end && p[at] >= 0x30 && p[at] <= 0x39 { at += 1 }
            }
            if simple {
                let v = Double(intP) + (fracD > 0 ? Double(fracP) / fracS : 0)
                return neg ? -v : v
            }
            guard let v = Double(String(decoding: UnsafeBufferPointer(start: p + start, count: at - start), as: UTF8.self)) else { throw Failure.damaged }
            return v
        }
        @inline(__always) mutating func readInt() throws -> Int {
            let d = try readDouble()
            guard d.isFinite, let v = Int(exactly: d.rounded(.towardZero)) else { throw Failure.damaged }
            return v
        }
        mutating func skipValue(depth: Int = 0) throws {
            guard depth < 32 else { throw Failure.damaged }
            skipWS(); guard at < end else { throw Failure.damaged }
            switch p[at] {
            case 0x22: _ = try scanString()
            case 0x7b:
                at += 1; skipWS()
                if at < end && p[at] == 0x7d { at += 1; return }
                while true {
                    _ = try scanString(); try expect(0x3a); try skipValue(depth: depth + 1); skipWS()
                    guard at < end else { throw Failure.damaged }
                    if p[at] == 0x2c { at += 1 } else if p[at] == 0x7d { at += 1; return } else { throw Failure.damaged }
                }
            case 0x5b:
                at += 1; skipWS()
                if at < end && p[at] == 0x5d { at += 1; return }
                while true {
                    try skipValue(depth: depth + 1); skipWS()
                    guard at < end else { throw Failure.damaged }
                    if p[at] == 0x2c { at += 1 } else if p[at] == 0x5d { at += 1; return } else { throw Failure.damaged }
                }
            case 0x74, 0x6e: guard at + 4 <= end else { throw Failure.damaged }; at += 4
            case 0x66: guard at + 5 <= end else { throw Failure.damaged }; at += 5
            case 0x2d, 0x30...0x39: _ = try readDouble()
            default: throw Failure.damaged
            }
        }
        mutating func readByteOffset() throws -> Int? {
            skipWS()
            guard at < end, p[at] == 0x7b else { try skipValue(); return nil }
            at += 1; skipWS()
            var offset: Int?
            if at < end && p[at] == 0x7d { at += 1; return nil }
            while true {
                let k = try scanString(); try expect(0x3a)
                if eq(k, "byteOffset") { offset = try readInt() } else { try skipValue() }
                skipWS(); guard at < end else { throw Failure.damaged }
                if p[at] == 0x2c { at += 1 } else if p[at] == 0x7d { at += 1; break } else { throw Failure.damaged }
            }
            return offset
        }
    }

    private static func parseFeatureTable(_ p: UnsafePointer<UInt8>, count: Int) throws -> FeatureTable {
        var s = Scanner(p: p, end: count)
        var ft = FeatureTable()
        try s.expect(0x7b)
        s.skipWS()
        if s.at < s.end && s.p[s.at] == 0x7d { return ft }
        while true {
            let k = try s.scanString(); try s.expect(0x3a)
            if s.eq(k, "INSTANCES_LENGTH") {
                ft.count = try s.readInt()
            } else if s.eq(k, "POSITION") {
                ft.position = try s.readByteOffset()
            } else if s.eq(k, "SCALE") {
                ft.scale = try s.readByteOffset()
            } else if s.eq(k, "RTC_CENTER") {
                try s.expect(0x5b)
                let x = try s.readDouble(); try s.expect(0x2c)
                let y = try s.readDouble(); try s.expect(0x2c)
                let z = try s.readDouble(); try s.expect(0x5d)
                ft.middle = SIMD3(x, y, z)
            } else {
                try s.skipValue()
            }
            s.skipWS(); guard s.at < s.end else { throw Failure.damaged }
            if s.p[s.at] == 0x2c { s.at += 1 } else if s.p[s.at] == 0x7d { break } else { throw Failure.damaged }
        }
        return ft
    }

    private static func parseHeights(_ p: UnsafePointer<UInt8>, count: Int) throws -> [Double]? {
        var s = Scanner(p: p, end: count)
        s.skipWS()
        guard s.at < s.end, s.p[s.at] == 0x7b else { return nil }
        s.at += 1; s.skipWS()
        if s.at < s.end && s.p[s.at] == 0x7d { return nil }
        while true {
            let k = try s.scanString(); try s.expect(0x3a)
            if s.eq(k, "Height") {
                s.skipWS()
                guard s.at < s.end, s.p[s.at] == 0x5b else { try s.skipValue(); return nil }
                s.at += 1; s.skipWS()
                var out: [Double] = []
                out.reserveCapacity(count / 8)
                if s.at < s.end && s.p[s.at] == 0x5d { return out }
                while true {
                    out.append(try s.readDouble())
                    s.skipWS(); guard s.at < s.end else { throw Failure.damaged }
                    if s.p[s.at] == 0x2c { s.at += 1 } else if s.p[s.at] == 0x5d { return out } else { throw Failure.damaged }
                }
            } else {
                try s.skipValue()
            }
            s.skipWS(); guard s.at < s.end else { throw Failure.damaged }
            if s.p[s.at] == 0x2c { s.at += 1 } else if s.p[s.at] == 0x7d { return nil } else { throw Failure.damaged }
        }
    }
}
