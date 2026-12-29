// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The quays (`shores.bin`): the file read, found by where they are, and the land put right along them.
@MainActor struct ShoreTests {
    // MARK: The file

    /// A place: longitude and latitude in halves of a millionth of a degree, level and height in 5 cm, land and water in halves of a metre.
    typealias Row = [Int]
    /// As `shore_file.pack` writes it.
    private nonisolated static func file(_ walls: [(isClosed: Bool, rows: [Row])], version: UInt32 = 1) throws -> Data {
        func four(_ v: Int) -> Data {
            withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) }
        }
        func numbers(_ v: [Int]) -> Data {
            var d = Data()
            for v in v { var v = v; repeat { d.append(UInt8(v & 127 | (v > 127 ? 128 : 0))); v >>= 7 } while v > 0 }
            return four(d.count) + d
        }
        let all = walls.flatMap(\.rows)
        var raw = four(walls.count) + four(all.count) +
            numbers(walls.map { $0.rows.count << 1 | ($0.isClosed ? 1 : 0) })
        for k in 0 ..<
            6
        { var last = 0; raw += numbers(all.map { r in
            defer { last = r[k] }; let d = r[k] - last; return d >= 0 ? d * 2 : -d * 2 - 1
        }) }
        return Data("SNSH".utf8) + four(Int(version)) + four(raw.count) +
            (try (raw as NSData).compressed(using: .zlib) as Data)
    }
    private static let some: [(isClosed: Bool, rows: [Row])] = [
        (
            false,
            [
                [17_080_000, 94_740_000, 8120, 40, 6, 4],
                [17_080_200, 94_740_050, 8121, 42, 5, 6],
                [17_080_450, 94_740_025, 8122, 44, 4, 8]
            ]
        ),
        (
            true,
            [
                [17_085_000, 94_745_000, 8120, 20, 2, 2],
                [17_085_200, 94_745_000, 8120, 20, 2, 2],
                [17_085_200, 94_745_150, 8120, 20, 2, 2],
                [17_085_000, 94_745_000, 8120, 20, 2, 2]
            ]
        )
    ]

    @Test func theFileIsRead() throws {
        let f = try #require(ShoreFile(Self.file(Self.some)))
        #expect(f.walls.count == 2 && f.points.count == 7 && f.walls.map(\.points) == [0 ..< 3, 3 ..< 7] && f.walls
            .map(\.isClosed) == [
                false,
                true
            ])
        let p = f.points[1]
        #expect(p.at == SIMD2(17_080_200, 94_740_050) && abs(p.level - 406.05) < 1e-3 && abs(p.high - 2.1) < 1e-4 && p
            .land == 2.5 && p.water == 3)
        let other = try #require(ShoreFile(Self.file([Self.some[0]])))
        #expect(other.fingerprint != f.fingerprint)
    }

    @Test func damagedFilesAreRefused() throws {
        let good = try Self.file(Self.some), later = try Self.file(Self.some, version: 2), empty = try Self.file([])
        for d in [Data(), good.prefix(11), good.dropLast(4), good.dropFirst(), later, empty] {
            #expect(ShoreFile(Data(d)) == nil)
        }
        #expect(ShoreFile(good) != nil)
        // What no quay can have: at the second of its three points, longitude, latitude, level, height, land, water.
        for (k, v) in [(0, 1), (1, 1), (2, 100), (3, 0), (3, 700), (4, 0), (4, 40), (5, 0), (5, 20)] {
            var w = Self.some[0]
            w.rows[1][k] = v
            let d = try Self.file([w])
            #expect(ShoreFile(d) == nil, "\(k): \(v)")
        }
        // (nor two points at one place, or a single one)
        var twice = Self.some[0], single = Self.some[0]
        twice.rows[1][0] = twice.rows[0][0]; twice.rows[1][1] = twice.rows[0][1]
        single.rows.removeLast(2)
        for w in [twice, single] { let d = try Self.file([w]); #expect(ShoreFile(d) == nil) }
        // (whatever a broken byte makes of it: no crash)
        for i in 0 ..< good
            .count
        {
            for bit in [0, 3, 7] { var d = good; d[i] ^= 1 << UInt8(bit); if let f = ShoreFile(d) { _ = ShoreIndex(f) }
            }
        }
    }

    // MARK: Tiles

    /// A tile of some 104 × 153 m in Zürich, its middle, and metres round that, to the east and the north.
    private static let key = LandGrid.key(17, CLLocationCoordinate2D(latitude: 47.3664, longitude: 8.5413))
    private static let frame: LocalFrame = {
        let r = LandGrid.rect(key); return LocalFrame(LocalFrame(CLLocationCoordinate2D(
            latitude: 0,
            longitude: 0
        )).place(SIMD2((r.west + r.east) / 2 - 0.5, 0.5 - (r.north + r.south) / 2) * LocalFrame.equatorM))
    }()
    private static func square(_ m: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2(
            frame.x + m.x * frame.metre,
            frame.y - m.y * frame.metre
        )
    }
    /// The land's file of a tile, so many squares wide.
    private static func tile(_ k: TileKey, _ n: Int, _ land: (SIMD2<Double>) -> Double) throws -> TileBlob {
        let r = LandGrid.rect(k)
        return try LandMesh(QuantizedMesh(LandTests.tile(n, low: 380, high: 440, normals: true) { x, y in
            land(SIMD2(r.west + x * r.width - frame.x, frame.y - (r.south - y * r.height)) / frame.metre)
        }), k).blob()
    }
    private static func line(
        _ p: [SIMD2<Double>],
        level: Double = 406,
        high: Double = 2,
        land: Double = 4,
        water: Double = 5,
        begins: Bool = false,
        ends: Bool = false,
        isDry: Bool = false
    ) -> ShoreLine {
        ShoreLine(
            points: p.map { .init(at: square($0), level: level, high: high, land: land, water: water) },
            begins: begins,
            ends: ends,
            isDry: isDry
        )
    }
    /// The way swisstopo's mesh has a quay: the step is some metres wide and goes to and fro. The water is to the south of the line.
    private static func rough(_ m: SIMD2<Double>) -> Double {
        406 + 2 * max(
            0,
            min(1, (m.y + 2 * sin(m.x * 1.3)) / 3 + 0.5)
        )
    }
    /// How far a place is from a line, to its right.
    private static func away(_ q: SIMD2<Double>, _ p: [SIMD2<Double>]) -> Double {
        var best = Double.infinity, sign = 1.0
        for i in 1 ..< p.count {
            let d = p[i] - p[i - 1], e = q - p[i - 1], t = max(0, min(1, simd_dot(e, d) / simd_length_squared(d))),
                l = simd_length(e - d * t)
            if l < best - 1e-9 { (best, sign) = (l, d.x * e.y - d.y * e.x < 0 ? 1 : -1) }
        }
        return best * sign
    }
    private static func height(_ s: LandSheet, _ m: SIMD2<Double>) -> Double? {
        let p = square(m); return s.spot(
            mercator: p.x,
            p.y
        ).map { Double($0.height) }
    }

    /// Each edge between two triangles belongs to both, by where it is (a wall has points of its own), points at one place are as high, and together they cover the tile once.
    private static func isWhole(_ m: LandMesh) -> Bool {
        var edges: [SIMD4<UInt16>: Int] = [:], heights: [SIMD2<UInt16>: UInt16] = [:], area = 0.0
        for t in stride(from: 0, to: m.drawn, by: 3) {
            let c = (0 ..< 3).map { m.points[Int(m.triangles[t + $0])] }
            // (two of its points are one in the file's 3 mm: it has no room of its own, and its two neighbours meet)
            if (0 ..< 3).contains(where: { c[$0].x == c[($0 + 1) % 3].x && c[$0].y == c[($0 + 1) % 3].y }) { continue }
            for k in 0 ..< 3 {
                let a = c[k], b = c[(k + 1) % 3]
                edges[(a.x, a.y) < (b.x, b.y) ? SIMD4(a.x, a.y, b.x, b.y) : SIMD4(b.x, b.y, a.x, a.y), default: 0] += 1
                if let h = heights[SIMD2(a.x, a.y)], h != a.h { return false }
                heights[SIMD2(a.x, a.y)] = a.h
            }
            let p = c.map { SIMD2(Double($0.x), Double($0.y)) }
            area += simd_cross(p[1] - p[0], p[2] - p[0]).z / 2
        }
        return abs(abs(area) / (32767 * 32767) - 1) < 1e-6 && edges
            .allSatisfy { e, n in
                n == 2 || e.x == e.z && (e.x == 0 || e.x == 32767) || e.y == e.w && (e.y == 0 || e.y == 32767)
            }
    }

    /// From the east to the west, with two corners: the land, to the north, is on the right.
    private static let way = [
        SIMD2(80.0, 3),
        SIMD2(12, 1),
        SIMD2(9, -14),
        SIMD2(-21.3, -12),
        SIMD2(-24, 2.4),
        SIMD2(-80, 0)
    ]
    private static func byTheWay(_ m: SIMD2<Double>) -> Double {
        let d = away(m, way); return 406 + 2 * max(
            0,
            min(1, (d + 1.6 * sin(m.x * 1.3 + m.y)) / 3 + 0.5)
        )
    }

    @Test func aRowOfTeethIsAWall() throws {
        let blob = try Self.tile(Self.key, 40, Self.byTheWay), line = Self.line(Self.way), new = LandCut.apply(
            [],
            shores: [line],
            to: blob,
            Self.key
        )
        let mesh = try #require(LandMesh(new)), before = try #require(LandSheet(Self.key, blob)),
            after = try #require(LandSheet(
                Self.key,
                new
            ))
        #expect(Self.isWhole(mesh))
        var wrong = (0, 0), n = 0
        for i in -100 ... 100 { for j in -80 ... 80 {
            let m = SIMD2(Double(i) * 0.5 + 0.13, Double(j) * 0.25 + 0.07), d = Self.away(m, Self.way)
            guard let a = Self.height(before, m), let b = Self.height(after, m), abs(d) < 3 else { continue }
            n += 1
            // (what is between two points of the mesh far out may still be on its way: near the wall nothing is)
            let want = d < -0.05 ? 406.0 : d > 0.36 ? 408 : nil
            guard let want else { continue }
            if abs(a - want) > 0.05 { wrong.0 += 1 }
            if abs(b - want) > 0.05 { wrong.1 += 1 }
        } }
        #expect(n > 1000 && wrong.0 > 300 && wrong.1 == 0, "\(n) places, wrong before \(wrong.0), after \(wrong.1)")
    }

    @Test func onlyTheFaceIsAWall() throws {
        let mesh = try #require(LandMesh(LandCut.apply(
            [],
            shores: [Self.line(Self.way)],
            to: try Self.tile(Self.key, 40, Self.byTheWay),
            Self.key
        ))), r = LandGrid.rect(Self.key)
        var walls = 0
        for t in stride(from: 0, to: mesh.drawn, by: 3) {
            let c = (0 ..< 3).map { mesh.points[Int(mesh.triangles[t + $0])] }, m = c.map { p in SIMD2(
                r.west + Double(p.x) / 32767 * r.width - Self.frame.x,
                Self.frame.y - r.north - Double(p.y) / 32767 * r.height
            ) / Self.frame.metre }
            let h = c.map { Double(mesh.low) + Double($0.h) / 65535 * Double(mesh.range) },
                middle = (m[0] + m[1] + m[2]) / 3, away = Self.away(
                    middle,
                    Self.way
                )
            let p = m[1] - m[0], q = m[2] - m[0], up = (h[1] - h[0]) * q - (h[2] - h[0]) * p,
                flat = abs(p.x * q.y - p.y * q.x)
            // (2 m up over a quarter of a metre; pieces of a centimetre or two say little)
            guard flat > 0.002 else { continue }
            let steep = simd_length(up) > 4 * flat && away > -0.02 && away < 0.4
            guard c.allSatisfy({ $0.wall == 2 })
            else { if steep { Issue.record("a piece of the face is no wall at \(middle)") }; continue }
            walls += 1
            #expect(steep, "\(middle) \(away) \(h)")
            // (it looks to the water, and one triangle of it all but the same way)
            let lean = c.map { SIMD2(Double($0.lean.x), Double($0.lean.y)) / 127 }, ahead = middle + lean[0] * 0.5
            #expect(lean.allSatisfy { simd_length($0) > 0.9 })
            // (right in a corner the other wall is ahead)
            if Self.way.allSatisfy({ simd_distance($0, middle) > 0.8 }) { #expect(
                Self.away(ahead, Self.way) < -0.1,
                "\(middle) \(lean)"
            ) }
        }
        #expect(walls > 60)
        // (nor do the points of the street above it, or of the water, lean like one)
        for p in mesh.points where p.wall < 2 && p.x & 0x8000 == 0 {
            let m = SIMD2(
                r.west + Double(p.x) / 32767 * r.width - Self.frame.x,
                Self.frame.y - r.north - Double(p.y) / 32767 * r.height
            ) / Self.frame.metre, d = Self.away(m, Self.way)
            if d > -3, d < 3 { #expect(abs(Int(p.lean.x)) < 3 && abs(Int(p.lean.y)) < 3) }
        }
    }

    /// At its own ends a wall rises out of the land that is there, and nothing beyond changes.
    @Test func anEndGoesBackIntoTheLand() throws {
        let p = [SIMD2(20.0, 0), SIMD2(-20, 0)], blob = try Self.tile(Self.key, 40, Self.rough), new = LandCut.apply(
            [],
            shores: [Self.line(p, begins: true, ends: true)],
            to: blob,
            Self.key
        )
        let before = try #require(LandSheet(Self.key, blob)), after = try #require(LandSheet(Self.key, new))
        let mesh = try #require(LandMesh(new))
        #expect(Self.isWhole(mesh))
        var last: Double?, moved = 0
        for i in -300 ... 300 { for y in [-1.0, 0.5] {
            let m = SIMD2(Double(i) * 0.1, y)
            guard let a = Self.height(before, m), let b = Self.height(after, m) else { continue }
            if abs(m.x) <
                18 { #expect(abs(b - (y < 0 ? 406 : 408)) < 0.02, "\(m)"); if abs(a - b) > 0.1 { moved += 1 } }
            // (a triangle of the tile that goes over the end is moved as far as it goes: 2.6 m)
            if abs(m.x) > 20 + 2.7 { #expect(abs(a - b) < 0.01, "\(m)") }
        } }
        #expect(moved > 100)
        // Along the edge itself: no step, neither at its ends nor before them.
        for i in -250 ...
            250
        { let h = try #require(Self.height(after, SIMD2(Double(i) * 0.1, 0.3))); if let l = last { #expect(
            abs(h - l) < 0.25,
            "\(i): \(l) \(h)"
        ) }; last = h }
    }

    /// A retaining wall is all there sooner than a quay: beyond its end the torn step mostly goes on as high.
    @Test(arguments: [(true, 0.75), (false, 1.5)]) func aWallComesOutOfTheLand(isDry: Bool, over: Double) throws {
        let blob = try Self.tile(Self.key, 40) { _ in 406 }, line = Self.line(
            [SIMD2(20, 0), SIMD2(-20, 0)],
            begins: true,
            ends: true,
            isDry: isDry
        )
        let after = try #require(LandSheet(Self.key, LandCut.apply([], shores: [line], to: blob, Self.key)))
        for i in 2 ... 60 { for side in [-1.0, 1] {
            let d = Double(i) * 0.1, h = try #require(Self.height(after, SIMD2(side * (20 - d), 0.35)))
            #expect(abs(h - 406 - 2 * min(1, d / over)) < 0.2, "\(d) m from its end: \(h)")
        } }
    }

    /// Two tiles beside each other, and one of the next level over them, find the same.
    @Test func tilesAgree() throws {
        let k = Self.key, tiles = try [
            k,
            TileKey(17, Int(k.x) + 1, Int(k.y)),
            TileKey(17, Int(k.x), Int(k.y) + 1),
            TileKey(17, Int(k.x) + 1, Int(k.y) + 1)
        ].map { k in (k, try Self.tile(k, 40, Self.byTheWay)) }
        let r = LandGrid.rect(k), wide = r.width / Self.frame.metre, tall = r.height / Self.frame.metre
        // (one that goes over all four, through their corner nearly)
        let p = [
            SIMD2(wide * 1.4, tall * 0.46),
            SIMD2(wide * 0.52, tall * 0.52),
            SIMD2(wide * 0.47, tall * 0.44),
            SIMD2(-wide * 0.2, tall * 0.62),
            SIMD2(-wide * 0.6, tall * 0.4)
        ]
        let sheets = try tiles.map { k, b in try #require(LandSheet(
            k,
            LandCut.apply([], shores: [Self.line(p)], to: b, k)
        )) }
        var n = 0
        for i in 1 ..< 2000 {
            let t = Double(i) / 2000
            for (a, b, isUp) in [(0, 1, true), (2, 3, true), (0, 2, false), (1, 3, false)] {
                let one = sheets[a].spot(isUp ? 1 : t, isUp ? t : 0), other = sheets[b].spot(isUp ? 0 : t, isUp ? t : 1)
                let (h, g) = (try #require(one).height, try #require(other).height)
                #expect(abs(h - g) < 0.02, "\(a) \(b) \(t): \(h) \(g)")
                if h > 406.5 { n += 1 }
            }
        }
        #expect(n > 500)
        // The level below: the same wall.
        let child = LandGrid.child(k, 1), fine = try #require(LandSheet(
            child,
            LandCut.apply([], shores: [Self.line(Self.way)], to: try Self.tile(child, 60, Self.byTheWay), child)
        ))
        let coarse = try #require(LandSheet(
            k,
            LandCut.apply([], shores: [Self.line(Self.way)], to: try Self.tile(k, 40, Self.byTheWay), k)
        ))
        var seen = 0
        for i in 0 ... 500 { for d in [-1.0, -0.2, 0.1, 0.2, 0.4, 1.0] {
            let x = Double(i) * 0.1, at = SIMD2(x, 1 + (x - 12) * 2 / 68 + d)
            guard x > 13, let a = Self.height(fine, at), let b = Self.height(coarse, at) else { continue }
            seen += 1
            // (on the face two centimetres to the side are 16 up)
            #expect(abs(a - b) < (d > 0 && d < 0.3 ? 0.2 : 0.02), "\(at): \(a) \(b)")
        } }
        #expect(seen > 1000)
    }

    /// On the way to the coarser level, whose line has fewer corners and lies up to a hand beside this one, the face stays a face and the land behind its edge stays flat.
    @Test func theBlendHasNoSpots() throws {
        let child = LandGrid.child(Self.key, 1)
        var fine: [SIMD2<Double>] = [], coarse: [SIMD2<Double>] = []
        for i in 0 ...
            50
        {
            let x = 80 - Double(i) * 3.2; fine
                .append(SIMD2(x, 12 + 0.14 * sin(Double(i) * 1.9))); if i % 10 == 0
            { coarse.append(SIMD2(
                x,
                12
            )) }
        }
        func land(_ m: SIMD2<Double>) -> Double {
            Self.rough(m - SIMD2(0, 12))
        }
        let new = LandCut.apply([], shores: [Self.line(fine)], to: try Self.tile(child, 40, land), child),
            mesh = try #require(LandMesh(new)), sheet = try #require(LandSheet(
                child,
                new
            ))
        let above = try #require(LandSheet(
            Self.key,
            LandCut.apply([], shores: [Self.line(coarse)], to: try Self.tile(Self.key, 40, land), Self.key)
        ))
        let out = UnsafeMutablePointer<LandVertex>.allocate(capacity: sheet.points)
        defer { out.deallocate() }
        _ = sheet.write(to: out, above: above)
        func steep(_ v: SIMD2<Int8>) -> Double {
            simd_length(SIMD2(Double(v.x), Double(v.y))) / 127
        }
        // (only what is drawn, near the wall: a point the face has one of its own for is there still)
        let r = LandGrid.rect(child)
        var faces = 0, flat = 0, pale: [Int] = [], dark: [Int] = []
        for i in Set(mesh.triangles[0 ..< mesh.drawn]).map({ Int($0) }) {
            guard mesh.points[i].x > 0, mesh.points[i].x < 32767,
                  abs((Self.frame.y - r.north - Double(mesh.points[i].y) / 32767 * r.height) / Self.frame.metre - 12) <
                  3 else { continue }
            let own = steep(mesh.points[i].lean), to = steep(out[i].leanAbove)
            if mesh.points[i].wall == 2 { faces += 1; if to < 0.6 { pale.append(i) } }
            else if own < 0.1 { flat += 1; if to > 0.6 { dark.append(i) } }
        }
        #expect(faces > 50 && flat > 50)
        #expect(pale.isEmpty)
        #expect(dark.isEmpty)
    }

    /// A step of 12 m that is no quay, 12 m to the north of the middle.
    private static func cliff(_ m: SIMD2<Double>) -> Double {
        406 + 12 * max(
            0,
            min(1, (m.y - 12 + 1.2 * sin(m.x * 0.9)) / 1.5 + 0.5)
        )
    }

    /// Any other step has the coarser tile's light on the way to that, or it would jump when that takes over: here a cliff, and the level land beside it. So a tile without a quay is written as if there were none, and one with a quay is, too, but at that.
    @Test func aCliffTakesTheCoarserLight() throws {
        let child = LandGrid.child(Self.key, 1), r = LandGrid.rect(child), up = LandGrid.rect(Self.key)
        for lines in [[], [Self.line([SIMD2(80, 45), SIMD2(-80, 45)], level: 416)]] {
            func made(_ k: TileKey) throws -> TileBlob {
                LandCut.apply(
                    [],
                    shores: lines,
                    to: try Self.tile(k, 40, Self.cliff),
                    k
                )
            }
            let new = try made(child), mesh = try #require(LandMesh(new)), sheet = try #require(LandSheet(child, new)),
                above = try #require(LandSheet(
                    Self.key,
                    made(Self.key)
                ))
            #expect(mesh.quays.isEmpty == lines.isEmpty && new.count == (lines.isEmpty ? 4 : 5))
            let out = UnsafeMutablePointer<LandVertex>.allocate(capacity: sheet.points)
            defer { out.deallocate() }
            _ = sheet.write(to: out, above: above)
            var beside = 0, steps = 0, wrong: [Int] = []
            for (i, q) in mesh.points.enumerated() {
                let x = Double(q.x & 0x7fff) / 32767, y = Double(q.y) / 32767
                if !lines.isEmpty, abs((Self.frame.y - r.north - y * r.height) / Self.frame.metre - 45) < 7 { continue }
                let u = (r.west + x * r.width - up.west) / up.width,
                    w = (r.north + y * r.height - up.north) / up.height,
                    s = try #require(above.spot(
                        u,
                        w
                    ))
                // (at a step it is asked some centimetres up or down the slope, too)
                var there = [s]
                for d in [SIMD2(Double(q.lean.x), Double(q.lean.y)), SIMD2(Double(s.lean.x), Double(s.lean.y))]
                    where simd_length(d) > 1e-3
                {
                    let d = simd_normalize(d) * 8 / 32767
                    for d in [d, -d] { if let t = above.spot(u + d.x, w - d.y) { there.append(t) } }
                }
                let to = out[i].leanAbove, isThere = there.contains { t in
                    let l = LandMesh.Point.lean(t.lean, wall: Int(max(0, min(3, t.wall)).rounded()))
                    return abs(Int(l.x) - Int(to.x)) < 3 && abs(Int(l.y) - Int(to.y)) < 3
                }
                if !isThere { wrong.append(i) }
                if q.wall == 0, s.wall > 1.1,
                   simd_length(s.lean) > 0.55 { beside += 1 } else if q.wall == 2 { steps += 1 }
            }
            #expect(beside > 10 && steps > 0, "\(beside) \(steps)")
            #expect(wrong.isEmpty, "\(wrong.count) of \(mesh.points.count)")
        }
    }

    /// A quay is masonry: its face is marked, so that no strokes of rock are drawn on it. Nothing else is: not a cliff in the same tile, nor the water before the face and the street behind it.
    @Test(arguments: [false, true]) func onlyAQuaysFaceIsMasonry(hasCoarser: Bool) throws {
        let child = LandGrid.child(Self.key, 1), r = LandGrid.rect(child)
        for lines in [[], [Self.line([SIMD2(80, 45), SIMD2(-80, 45)], level: 416)]] {
            func made(_ k: TileKey) throws -> TileBlob {
                LandCut.apply(
                    [],
                    shores: lines,
                    to: try Self.tile(k, 40, Self.cliff),
                    k
                )
            }
            let new = try made(child), mesh = try #require(LandMesh(new)), sheet = try #require(LandSheet(child, new)),
                above = try #require(LandSheet(
                    Self.key,
                    made(Self.key)
                ))
            let out = UnsafeMutablePointer<LandVertex>.allocate(capacity: sheet.points)
            defer { out.deallocate() }
            _ = sheet.write(to: out, above: hasCoarser ? above : nil)
            func isMarked(_ i: Int) -> Bool {
                out[i].y & LandVertex.masonry != 0
            }
            var faces = 0, cliffs = 0, wrong: [Int] = [], moved: [Int] = []
            for (i, q) in mesh.points.enumerated() {
                let north = (Self.frame.y - r.north - Double(q.y) / 32767 * r.height) / Self.frame.metre,
                    isFace = !lines.isEmpty && q.wall == 2 && abs(north - 45) < 0.5
                if isFace { faces += 1 } else if q.wall > 0 { cliffs += 1 }
                if isMarked(i) != isFace { wrong.append(i) }
                if out[i].x != q.x || out[i].y & 0x7fff != q.y || out[i].h != q.h { moved.append(i) }
            }
            #expect(faces > 50 || lines.isEmpty, "\(faces)")
            #expect(cliffs > 50, "\(cliffs)")
            #expect(wrong.isEmpty && moved.isEmpty, "\(wrong.count) and \(moved.count) of \(mesh.points.count)")
            // (a triangle asks only one of its points)
            let mixed = stride(from: 0, to: mesh.drawn, by: 3)
                .filter { t in Set((0 ..< 3).map { isMarked(Int(mesh.triangles[t + $0])) }).count > 1 }
            #expect(mixed.isEmpty, "\(mixed.count)")
        }
    }

    /// The file a tile is kept in as the graphics chip has it knows the quay's points, too, although the grids stand there where a tile that was just cut has them: such a tile goes over into the coarser one with the same light, whichever of the two was read back, and its quay is masonry still.
    @Test func aKeptTileKnowsItsQuays() throws {
        let child = LandGrid.child(Self.key, 1)
        var fine: [SIMD2<Double>] = [], coarse: [SIMD2<Double>] = []
        for i in 0 ...
            50
        {
            let x = 80 - Double(i) * 3.2; fine
                .append(SIMD2(x, 12 + 0.14 * sin(Double(i) * 1.9))); if i % 10 == 0
            { coarse.append(SIMD2(
                x,
                12
            )) }
        }
        func land(_ m: SIMD2<Double>) -> Double {
            Self.rough(m - SIMD2(0, 12))
        }
        func made(_ k: TileKey, _ lines: [ShoreLine]) throws -> LandSheet {
            let new = LandCut.apply([], shores: lines, to: try Self.tile(k, 40, land), k)
            return try #require(LandSheet(k, new))
        }
        func written(_ s: LandSheet, _ above: LandSheet?) -> (all: [LandVertex], steps: LandSheet.Steps) {
            var all = [LandVertex](
                repeating: LandVertex(x: 0, y: 0, h: 0, lean: .zero, step: 0, leanAbove: .zero),
                count: s.points
            )
            let steps = all.withUnsafeMutableBufferPointer { s.write(to: $0.baseAddress!, above: above) }
            return (all, steps)
        }
        func kept(_ s: LandSheet, _ above: LandSheet?) throws -> LandSheet {
            let w = written(s, above), blob = try w.all.withUnsafeBufferPointer { try LandStore.bake(
                s,
                $0.baseAddress!,
                w.steps,
                aboveLevel: Int(s.key.level) - 1
            ) }
            return try #require(LandStore.unbake(s.key, blob))
        }
        let own = try made(child, [Self.line(fine)]), above = try made(Self.key, [Self.line(coarse)]),
            ownKept = try kept(
                own,
                above
            ), aboveKept = try kept(above, nil)
        #expect(ownKept.isBaked && own.quays.count > 50 && ownKept.quays == own.quays && aboveKept.quays == above.quays)
        let first = written(own, above).all, marked = first.filter { $0.y & LandVertex.masonry != 0 }.count,
            there = ownKept.blob.array(
                2,
                as: LandVertex.self
            )
        #expect(marked > 50 && zip(first, there).allSatisfy { $0.y == $1.y }, "\(marked) points of its face")
        for (s, t) in [(own, aboveKept), (ownKept, above), (ownKept, aboveKept)] {
            let wrong = zip(first, written(s, t).all)
                .filter {
                    ($0.x, $0.y, $0.h) != ($1.x, $1.y, $1.h) || $0.leanAbove != $1
                        .leanAbove || abs(Float($0.step) - Float($1.step)) > 0.01
                }.count
            #expect(wrong == 0, "\(wrong) of \(first.count), kept: \(s.isBaked), \(t.isBaked)")
        }
        // The mark is no part of the place: the land is where it was, and as high, and what hangs from a line across the face or along it is the same strip.
        for y in stride(from: 0.0, through: 1, by: 0.02) { for x in stride(from: 0.0, through: 1, by: 0.02) {
            let (a, b) = (try #require(own.spot(x, y)), try #require(ownKept.spot(x, y)))
            if abs(a.height - b.height) > 0.001 || abs(a.wall - b.wall) > 0.001 { Issue.record("\(x) \(y): \(a) \(b)") }
        } }
        let (a, b) = (try #require(own.heights(0.1, 0.1, 0.9, 0.9)), try #require(ownKept.heights(0.1, 0.1, 0.9, 0.9)))
        #expect(abs(a.low - b.low) < 0.001 && abs(a.high - b.high) < 0.001, "\(a) \(b)")
        let r = LandGrid.rect(child),
            face = UInt16(((Self.frame.y - r.north - 12.1 * Self.frame.metre) / r.height * 32767).rounded()),
            plain = first.map { v in var v = v; v.y = v.south; return v }
        for (isVertical, cut) in [(true, UInt16(16000)), (false, face)] {
            func strip(_ all: [LandVertex]) -> [LandVertex] {
                all.withUnsafeBufferPointer { v in
                    own.blob.read(3, as: UInt8.self) { LandMesh.innerSkirt(
                        vertices: v,
                        indices: UnsafeRawBufferPointer($0),
                        short: own.short,
                        indexCount: own.corners,
                        parts: own.parts,
                        isVertical: isVertical,
                        cut: cut,
                        span0: 0,
                        span1: 32767
                    ) }
                }
            }
            let (with, without) = (strip(first), strip(plain))
            #expect(
                with.count > 30 && with.count == without.count && zip(with, without).allSatisfy { (
                    $0.x,
                    $0.south,
                    $0.h
                ) == ($1.x, $1.south, $1.h) },
                "\(isVertical): \(with.count) \(without.count)"
            )
        }
        // One without a quay has none when it is kept, nor does its grid pass for some. A mark on it is damage.
        let bare = try made(child, []), bareKept = try kept(bare, above)
        #expect(!bare.hasQuays && !bareKept.hasQuays && bareKept.quays.isEmpty)
        var w = TileBlob.Writer(), points = bareKept.blob.array(2, as: LandVertex.self)
        points[Int(bareKept.blob.array(3, as: UInt16.self)[0])].y |= LandVertex.masonry
        for i in 0 ..< 2 { w.add(bareKept.blob.array(i, as: UInt8.self)) }
        w.add(points)
        for i in 3 ..< 8 { w.add(bareKept.blob.array(i, as: UInt8.self)) }
        let damaged = try w.blob()
        #expect(bareKept.short && LandStore.unbake(child, damaged) == nil)
    }

    /// A retaining wall beside a track: before it lies the bed, which climbs along it, and behind it a bank that goes on up. The wall is put right, and what is behind it stays a bank: a quay's land is level.
    @Test func aBankBehindARetainingWallStays() throws {
        func bed(_ m: SIMD2<Double>) -> Double {
            406 - 0.03 * m.x
        }
        func bank(_ m: SIMD2<Double>) -> Double {
            bed(m) + 3 + 0.4 * max(0, min(50, m.y) - 0.25)
        }
        // (the step is a metre and a half wide, and goes to and fro)
        func land(_ m: SIMD2<Double>) -> Double {
            let t = max(
                0,
                min(1, (m.y + 1.2 * sin(m.x * 1.3)) / 1.5 + 0.5)
            ); return bed(m) + (bank(SIMD2(m.x, max(m.y, 0.25))) - bed(m)) * t
        }
        let ends = [80.0, 40, 0, -40, -80].map { SIMD2($0, 0) }, blob = try Self.tile(Self.key, 60, land),
            before = try #require(LandSheet(
                Self.key,
                blob
            ))
        func made(_ isDry: Bool) throws -> LandSheet {
            let line = ShoreLine(
                points: ends.map { .init(at: Self.square($0), level: bed($0), high: 3, land: 4, water: 3) },
                begins: false,
                ends: false,
                isDry: isDry
            )
            return try #require(LandSheet(Self.key, LandCut.apply([], shores: [line], to: blob, Self.key)))
        }
        let wall = try made(true), quay = try made(false)
        var (low, high, torn, level, far) = (0.0, 0.0, 0.0, 0.0, 0.0)
        for i in -90 ... 90 { for j in -30 ... 30 {
            let m = SIMD2(Double(i) * 0.5 + 0.13, Double(j) * 0.1 + 0.03)
            guard let h = Self.height(wall, m), let old = Self.height(before, m),
                  let q = Self.height(quay, m) else { continue }
            if m.y < -0.05 { low = max(low, abs(h - bed(m))); torn = max(torn, old - bed(m)) }
            if m.y > 0.3 { high = max(high, max(bed(m) + 3 - h, h - bank(m))) }
            if m.y > 1.4, m.y < 1.7 { level = max(level, bank(m) - q); far = max(far, bank(m) - h) }
        } }
        #expect(low < 0.05 && high < 0.1 && torn > 1.5, "before it \(low) (was \(torn)), behind it \(high)")
        #expect(far < 0.3 && level > 0.25, "the bank is lower by \(far), as a quay's land by \(level)")
        // Its face is masonry as a quay's, and looks to the track; the bed is as light as the slope it has.
        let mesh = try #require(LandMesh(LandCut.apply(
            [],
            shores: [ShoreLine(
                points: ends.map { .init(at: Self.square($0), level: bed($0), high: 3, land: 4, water: 3) },
                begins: false,
                ends: false,
                isDry: true
            )],
            to: blob,
            Self.key
        ))), r = LandGrid.rect(Self.key)
        #expect(Self.isWhole(mesh))
        let face = mesh.quays.map { mesh.points[Int($0)] }.filter { $0.wall == 2 }
        #expect(face.count > 20 && face.allSatisfy { $0.lean.y < -100 })
        var banks = 0
        for p in mesh.points where p.wall < 2 && p.x & 0x8000 == 0 {
            let y = (Self.frame.y - r.north - Double(p.y) / 32767 * r.height) / Self.frame.metre
            if y > -2.5, y < 0.1 { #expect(abs(Int(p.lean.x) - 4) < 4 && abs(Int(p.lean.y)) < 4, "\(y) \(p.lean)") }
            // (the bank's own, not the torn edge's that was there; on the tile's own edge half of the land round a point is not known)
            if y > 0.6, y < 3, p.x > 0, p.x < 32767 { banks += 1; #expect(
                abs(Int(p.lean.x) - 4) < 12 && abs(Int(p.lean.y) + 47) < 20,
                "\(y) \(p.lean)"
            ) }
        }
        #expect(banks > 20)
    }

    /// The light beside a retaining wall is that of the land some metres round, and how much of it a place has follows from how far it is from the wall: beyond that, beyond the wall's own end and beside a quay all is as it was.
    @Test func theLightBesideARetainingWallIsCalm() throws {
        // (restless land with a step in it that goes to and fro)
        func land(_ m: SIMD2<Double>) -> Double {
            Self.rough(m) + 0.12 * sin(m.x * 2.1) * cos(m.y * 1.7) + (m.y > -20 ? 2 : 0)
        }
        let blob = try Self.tile(Self.key, 90, land), r = LandGrid.rect(Self.key)
        func points(_ lines: [ShoreLine]) throws -> [(at: SIMD2<Double>, id: SIMD2<UInt16>, p: LandMesh.Point)] {
            try #require(LandMesh(LandCut.apply([], shores: lines, to: blob, Self.key))).points
                .filter { $0.x & 0x8000 == 0 && $0.wall < 2 && $0.x > 0 && $0.x < 32767 }.map { p in
                    (SIMD2(
                        r.west + Double(p.x) / 32767 * r.width - Self.frame.x,
                        Self.frame.y - r.north - Double(p.y) / 32767 * r.height
                    ) / Self.frame.metre, SIMD2(p.x, p.y), p)
                }
        }
        func known(_ all: [(at: SIMD2<Double>, id: SIMD2<UInt16>, p: LandMesh.Point)])
            -> [SIMD2<UInt16>: SIMD2<Int8>]
        {
            Dictionary(all.map { ($0.id, $0.p.lean) }, uniquingKeysWith: { a, _ in a })
        }
        let wall = Self.line([SIMD2(80, 0), SIMD2(-20, 0)], level: 408, ends: true, isDry: true)
        let quay = Self.line([SIMD2(80, -20), SIMD2(-80, -20)])
        let old = known(try points([])), new = try points([wall]), most = 5 + LandCut.quayLight
        var (near, far, beyond) = (0, 0, 0)
        for (at, id, p) in new {
            if at.x > -10, at.y > 0.5, at.y < 3.5 {
                near += 1
                #expect(simd_length(SIMD2(Double(p.lean.x), Double(p.lean.y))) < 12, "\(at) \(p.lean)")
            }
            guard let was = old[id] else { continue }
            if abs(at.y) > most + 0.1 { far += 1; #expect(p.lean == was, "\(at)") }
            if at.x < -23 { beyond += 1; #expect(p.lean == was, "\(at)") }
        }
        #expect(near > 100 && far > 1000 && beyond > 500, "\(near) \(far) \(beyond)")
        // The water and the land beside a quay have its light, with a retaining wall near by or without.
        let alone = known(try points([quay]))
        var beside = 0
        for (at, id, p) in try points([wall, quay]) where at.y < -10.5 {
            if let was = alone[id] { beside += 1; #expect(p.lean == was, "\(at)") }
        }
        #expect(beside > 500, "\(beside)")
    }

    /// The app asks for its retaining walls, too, where it makes a tile's land.
    @Test func aTileAtBernHasARetainingWall() {
        let place = CLLocationCoordinate2D(latitude: 46.94877, longitude: 7.43472)
        for level in 15 ... 18 {
            #expect(LandStore.shores(near: LandGrid.key(level, place)).contains { $0.isDry }, "\(level)")
        }
        #expect(LandStore.shores(near: LandGrid.key(14, place)).isEmpty)
        // (and its quays: the Limmat in Zürich)
        let quay = LandStore.shores(near: LandGrid.key(
            15,
            CLLocationCoordinate2D(latitude: 47.3712, longitude: 8.5428)
        ))
        #expect(quay.contains { !$0.isDry })
    }

    /// What is cut for a landmark or a tunnel is cut out of the quay, not the other way round; and a tile no wall comes near to stays as it is.
    @Test func cutsComeAfterQuays() throws {
        let blob = try Self.tile(Self.key, 40, Self.rough), line = Self.line([SIMD2(80, 0), SIMD2(-80, 0)])
        let cut = try #require(LandCut(
            most: 406.5,
            least: nil,
            Self.frame,
            [SIMD2(-5, -5), SIMD2(5, -5), SIMD2(5, 9), SIMD2(-5, 9)]
        )), new = LandCut.apply([cut], shores: [line], to: blob, Self.key), sheet = try #require(LandSheet(
            Self.key,
            new
        ))
        let mesh = try #require(LandMesh(new))
        #expect(Self.isWhole(mesh))
        let inside = try #require(Self.height(sheet, SIMD2(0, 1))), beside = try #require(Self.height(
            sheet,
            SIMD2(8, 1)
        ))
        #expect(abs(inside - 406.5) < 0.02 && abs(beside - 408) < 0.02)
        #expect(LandCut.apply([], shores: [Self.line([SIMD2(80, 200), SIMD2(-80, 200)])], to: blob, Self.key)
            .data == blob.data && LandCut.apply(
                [],
                shores: [],
                to: blob,
                Self.key
            ).data == blob.data)
        // (one beside it that comes near and moves nothing: it is not even written anew)
        let south = -LandGrid.rect(Self.key).height / Self.frame.metre / 2 - 4.5
        func place(_ b: TileBlob) -> UnsafeRawPointer? {
            b.data.withUnsafeBytes { $0.baseAddress }
        }
        #expect(place(LandCut.apply(
            [],
            shores: [Self.line([SIMD2(80, south), SIMD2(-80, south)])],
            to: blob,
            Self.key
        )) == place(blob))
        // (nor is one that says nothing a wall)
        #expect(LandCut.apply([], shores: [Self.line([SIMD2(3, 0), SIMD2(3, 0.001)])], to: blob, Self.key).data == blob
            .data)
    }

    // MARK: Found

    private static func rows(_ p: [SIMD2<Double>]) -> [Row] {
        p.map { let c = frame.place($0); return [
            Int((c.longitude * ShoreFile.unit).rounded()),
            Int((c.latitude * ShoreFile.unit).rounded()),
            8120,
            40,
            8,
            10
        ] }
    }

    @Test func aTileFindsItsQuays() throws {
        // A long one with many points, an island in the tile, and one far away.
        var long: [SIMD2<Double>] = [], ring: [SIMD2<Double>] = []
        for i in 0 ... 200 { let s = Double(i); long.append(SIMD2(300 - s * 3, 20 + 4 * sin(s / 9))) }
        for i in 0 ... 40 { let a: Double = -Double(i % 40) / 20 * .pi; ring.append(SIMD2(
            cos(a) * 14 - 20,
            sin(a) * 14 - 30
        )) }
        let far = [SIMD2(900.0, 0), SIMD2(950.0, 0)], data = try Self.file([
            (false, Self.rows(long)),
            (true, Self.rows(ring)),
            (false, Self.rows(far))
        ])
        let index = ShoreIndex(try #require(ShoreFile(data)))
        let r = LandGrid.rect(Self.key), lines = index.lines(in: r, level: 17)
        #expect(lines.count == 2 && lines.allSatisfy { !$0.begins && !$0.ends })
        // (only as much of the long one as is near; all of the island, and it closes)
        #expect(lines[0].points.count < 120 && lines[1].points.count == 41 && lines[1].points[0].at == lines[1]
            .points[40].at)
        #expect(index.lines(in: r, level: ShoreIndex.from - 1).isEmpty)
        // Its end is one only where it is.
        let end = LandGrid.rect(LandGrid.key(17, Self.frame.place(SIMD2(-298, 20))))
        let last = index.lines(in: end, level: 17)
        #expect(last.count == 1 && last[0].ends && !last[0].begins)
        // The land inside the island is on the right of it: there it is high, and all round it is water.
        func island(_ m: SIMD2<Double>) -> Double {
            let d = 14 - simd_distance(m, SIMD2(-20, -30)); return 406 + 2 *
                max(
                    0,
                    min(1, (d + sin(m.x * 2) + 1.5) / 3)
                )
        }
        let new = LandCut.apply([], shores: [lines[1]], to: try Self.tile(Self.key, 40, island), Self.key),
            sheet = try #require(LandSheet(
                Self.key,
                new
            ))
        let mesh = try #require(LandMesh(new))
        #expect(Self.isWhole(mesh))
        for i in 0 ..< 360 {
            let a = Double(i) * .pi / 180, out = SIMD2(cos(a), sin(a)), middle = SIMD2(-20.0, -30)
            let land = try #require(Self.height(sheet, middle + out * 13.3)), water = try #require(Self.height(
                sheet,
                middle + out * 14.2
            ))
            #expect(abs(land - 408) < 0.05 && abs(water - 406) < 0.05, "\(i)°: \(land) \(water)")
        }
        // Seen from the tile beside it, the island's line may begin in the middle: the two parts of it are one again.
        for k in [TileKey(17, Int(Self.key.x) - 1, Int(Self.key.y)), TileKey(
            17,
            Int(Self.key.x),
            Int(Self.key.y) - 1
        )] {
            #expect(index.lines(
                in: LandGrid.rect(k),
                level: 17
            ).allSatisfy { !$0.begins && !$0.ends })
        }
    }

    /// The app's own: every wall is in Switzerland and stands beside its water, and each is found where it is.
    @Test func theAppsQuays() throws {
        let index = try #require(ShoreIndex.app), file = index.file
        #expect(file.walls.count > 1000 && file.fingerprint == ShoreFile.appFingerprint)
        for w in file.walls.enumerated().filter({ $0.offset % 97 == 0 }).map(\.element) {
            let p = file.points[w.points.lowerBound], c = CLLocationCoordinate2D(
                latitude: Double(p.at.y) / ShoreFile.unit,
                longitude: Double(p.at.x) / ShoreFile.unit
            ), at = SIMD2(LocalFrame.x(c.longitude), LocalFrame.y(c.latitude))
            #expect(index.lines(in: LandGrid.rect(LandGrid.key(17, c)), level: 17)
                .contains { $0.points.contains { simd_distance(
                    $0.at,
                    at
                ) < 1e-12 } })
        }
    }

    /// The app's retaining walls: found where they are, as such, none so close to a quay that it is that one, and few enough bytes.
    @Test func theAppsRetainingWalls() throws {
        let index = try #require(ShoreIndex.walls), quays = try #require(ShoreIndex.app), file = index.file
        #expect(file.walls.count > 100 && index.isDry && !quays.isDry && file.fingerprint == ShoreFile.wallsFingerprint)
        for w in file.walls {
            let p = w.points.map { i in SIMD2(
                LocalFrame.x(Double(file.points[i].at.x) / ShoreFile.unit),
                LocalFrame.y(Double(file.points[i].at.y) / ShoreFile.unit)
            ) }, first = file.points[w.points.lowerBound]
            let c = CLLocationCoordinate2D(
                latitude: Double(first.at.y) / ShoreFile.unit,
                longitude: Double(first.at.x) / ShoreFile.unit
            ), rect = LandGrid.rect(LandGrid.key(17, c)), metre = LocalFrame(c).metre
            let line = try #require(index.lines(in: rect, level: 17).first { $0.points.contains { simd_distance(
                $0.at,
                p[0]
            ) < 1e-12 } })
            #expect(line.isDry && line.begins && !w.isClosed)
            let high = w.points.map { file.points[$0].high }.max() ?? 0
            var long = 0.0
            for i in 1 ..< p.count { long += simd_distance(p[i - 1], p[i]) / metre }
            #expect(high > 1 && long > 20, "\(high) \(long)")
            let near = quays.lines(in: rect, level: 17).flatMap(\.points)
                .filter { simd_distance($0.at, p[0]) / metre < 2 }
            #expect(near.isEmpty, "\(c)")
        }
    }

    /// Another file of the quays, or of the retaining walls: the tiles kept on the disk are made again.
    @Test func keptTilesKnowTheirQuays() {
        func version(_ shores: UInt64, _ walls: UInt64) -> Int {
            LandStore.cacheVersion(
                day: 1,
                version: "v",
                meshVersion: 1,
                build: "1",
                cuts: [],
                tunnels: 5,
                shores: shores,
                walls: walls
            )
        }
        #expect(version(1, 1) != version(2, 1) && version(1, 1) != version(1, 2) && version(1, 2) != version(2, 1) &&
            version(
                1,
                1
            ) == version(1, 1))
    }
}
