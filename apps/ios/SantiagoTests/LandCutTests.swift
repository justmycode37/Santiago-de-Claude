// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The land lowered or raised for a landmark: only inside its polygon, with a sharp edge, and never a hole.
@MainActor struct LandCutTests {
    private nonisolated static let key = LandGrid.key(16, CLLocationCoordinate2D(latitude: 46.5475, longitude: 7.985))
    /// Of a tile: 0…1 from the west and the north, to longitude and latitude.
    private static func place(_ x: Double, _ y: Double, of k: TileKey = key) -> [Double] {
        let r = LandGrid.rect(k), f = LocalFrame(CLLocationCoordinate2D(latitude: 0, longitude: -180))
        let p = f.place(SIMD2(r.west + x * r.width - f.x, f.y - r.north - y * r.height) / f.metre)
        return [p.longitude, p.latitude]
    }
    private static func land(_ k: TileKey = key, _ n: Int = 9) throws -> TileBlob {
        try LandMesh(
            QuantizedMesh(LandTests.tile(n, low: 3400, high: 3600, normals: true) { x, y in 3420 + 100 * x + 60 * y }),
            k
        ).blob()
    }
    /// An L, with corners on no point of the mesh.
    private static let shape = [(0.21, 0.2), (0.74, 0.23), (0.7, 0.52), (0.47, 0.49), (0.44, 0.81), (0.18, 0.78)]
    private static func isInside(_ x: Double, _ y: Double) -> Bool {
        var inside = false
        for i in shape
            .indices
        { let a = shape[i], b = shape[(i + 1) % shape.count]; if (a.1 > y) != (b.1 > y),
                                                                 x < a
                                                                     .0 + (y - a.1) / (b.1 - a.1) *
                                                                     (b.0 - a.0) { inside.toggle() }
        }
        return inside
    }

    /// Each edge between two triangles belongs to both, and together they cover the tile once.
    private func isWhole(_ m: LandMesh) -> Bool {
        var edges: [SIMD2<UInt32>: Int] = [:], area = 0.0
        for t in stride(from: 0, to: Int(m.parts[16].first), by: 3) {
            let c = [m.triangles[t], m.triangles[t + 1], m.triangles[t + 2]]
            for k in 0 ..< 3 { edges[SIMD2(min(c[k], c[(k + 1) % 3]), max(c[k], c[(k + 1) % 3])), default: 0] += 1 }
            let p = c.map { SIMD2(Double(m.points[Int($0)].x), Double(m.points[Int($0)].y)) }
            area += simd_cross(p[1] - p[0], p[2] - p[0]).z / 2
        }
        let open = edges.filter { $0.value != 2 }.keys
        let atTheEdge = open.allSatisfy { e in
            let a = m.points[Int(e.x)], b = m.points[Int(e.y)]
            return a.x == b.x && (a.x == 0 || a.x == 32767) || a.y == b.y && (a.y == 0 || a.y == 32767)
        }
        return atTheEdge && abs(abs(area) / (32767 * 32767) - 1) < 1e-6
    }

    @Test func theLandIsLoweredInsideThePolygonOnly() throws {
        let blob = try Self.land(), cut = try #require(LandCut(
            most: 3450,
            least: nil,
            polygon: Self.shape.map { Self.place($0.0, $0.1) }
        ))
        let new = LandCut.apply([cut], to: blob, Self.key), before = try #require(LandSheet(Self.key, blob)),
            after = try #require(LandSheet(
                Self.key,
                new
            ))
        let mesh = try #require(LandMesh(new))
        #expect(isWhole(mesh))
        // (some 150 × 300 m: a hundredth is further from the polygon's edge than the slope)
        for i in 0 ... 200 { for j in 0 ... 200 {
            let x = Double(i) / 200, y = Double(j) / 200, a = try #require(before.spot(x, y)).height,
                b = try #require(after.spot(
                    x,
                    y
                )).height
            let near = [(-0.01, 0.0), (0.01, 0), (0, -0.01), (0, 0.01)].map { Self.isInside(x + $0.0, y + $0.1) }
            // (the points lie on a grid of 5 mm: right at the edge the slope of 70 m in 0.25 m may begin that much early)
            if Self.isInside(x, y) { #expect(b <= (near.allSatisfy(\.self) ? 3450.01 : 3451.5)) }
            if near.allSatisfy(\.self), a < 3449 { #expect(b <= a + 0.02) }
            if !near.contains(true) { #expect(abs(a - b) < 0.02, "\(x) \(y)") }
        } }
    }

    @Test func theLandIsRaisedToo() throws {
        let cut = try #require(LandCut(
            most: nil,
            least: 3700,
            polygon: Self.shape.reversed().map { Self.place($0.0, $0.1) }
        ))
        let s = try #require(LandSheet(Self.key, LandCut.apply([cut], to: try Self.land(), Self.key)))
        let inside = try #require(s.spot(0.3, 0.3)), outside = try #require(s.spot(0.9, 0.9))
        #expect(abs(inside.height - 3700) < 0.02 && abs(outside.height - 3516) < 0.05)
        #expect(simd_length(inside.lean) < 0.01, "and it is level")
    }

    /// A polygon over the edge between two tiles: both have the same points there.
    @Test func twoTilesAreCutAlike() throws {
        let east = TileKey(16, Int(Self.key.x) + 1, Int(Self.key.y))
        let cut = try #require(LandCut(
            most: 3430,
            least: nil,
            polygon: [(0.8, 0.31), (1.27, 0.33), (1.24, 0.66), (0.83, 0.61)].map { Self.place($0.0, $0.1) }
        ))
        func edge(_ k: TileKey, _ x: UInt16, _ land: @escaping (Double, Double) -> Double) throws -> [SIMD2<Float>] {
            let b = try LandMesh(QuantizedMesh(LandTests.tile(9, low: 3400, high: 3600, normals: true, land)), k).blob(
            ),
                m = try #require(LandMesh(LandCut.apply(
                    [cut],
                    to: b,
                    k
                )))
            #expect(isWhole(m))
            return Set(m.points.filter { $0.x == x }.map { SIMD2(
                Float($0.y),
                ((m.low + Float($0.h) / 65535 * m.range) * 20).rounded() / 20
            ) }).sorted { $0.x < $1.x }
        }
        let a = try edge(Self.key, 32767) { x, y in 3420 + 100 * x + 60 * y },
            b = try edge(east, 0) { x, y in 3520 - 80 * x + 60 * y }
        #expect(a.count == b.count && a.count == 14)
        for (p, q) in zip(a, b) { #expect(abs(p.x - q.x) <= 1 && abs(p.y - q.y) < 0.11) }
    }

    /// However it lies there, and also where a corner of it or of the mesh is some millimetres beside the edge: along that the land is as high in the one tile as in the other. (A point that was close to the edge was taken for one on it: so the one tile's edge
    /// went on over the cut, and in the other it went down.)
    @Test func nearTheEdgeTheyAreCutAlikeToo() throws {
        let west = LandGrid.key(18, CLLocationCoordinate2D(latitude: 46.5475, longitude: 7.985)), east = TileKey(
            18,
            Int(west.x) + 1,
            Int(west.y)
        ), r = LandGrid.rect(west)
        let corner = CLLocationCoordinate2D(
            latitude: atan(sinh(.pi * (1 - 2 * r.north))) * 180 / .pi,
            longitude: r.east * 360 - 180
        ), frame = LocalFrame(corner), long = r.height / frame.metre, wide = r.width / frame.metre
        var worst = 0.0, off = 0, high = 0.0
        for i in stride(from: 0, to: 240, by: 4) {
            // A slab, turned ever further, with one corner up to 6 mm to this or that side of the edge.
            let turn = Double(i) * 0.137, way = SIMD2(cos(turn), sin(turn)), side = SIMD2(-way.y, way.x), at = SIMD2(
                Double(i % 13 - 6) * 0.001,
                -8 - Double(i) * 0.171
            ), most = 3448.0
            guard let cut = LandCut(
                most: most,
                least: nil,
                frame,
                [at, at + way * 5, at + way * 5 + side * 3.3, at + side * 3.3]
            ) else { Issue.record("no cut \(i)"); continue }
            /// Its edge as it is drawn: metres from the north, and above the sea.
            func edge(_ k: TileKey, _ x: UInt16) throws -> [SIMD2<Double>] {
                // (the same land in both, some three metres over the cut)
                let from = k.x == west.x ? -wide : 0,
                    land = LandTests
                    .tile(48, low: 3400, high: 3500, normals: true) { x, y in
                        3451 + 0.05 * (from + x * wide) + 0.7 * sin(y * 40)
                    }
                let m = try #require(LandMesh(LandCut.apply([cut], to: try LandMesh(QuantizedMesh(land), k).blob(), k)))
                #expect(isWhole(m), "\(i)")
                var ends: [SIMD2<UInt32>: Int] = [:]
                for t in stride(from: 0, to: Int(m.parts[16].first), by: 3) { for n in 0 ..< 3 {
                    let (a, b) = (m.triangles[t + n], m.triangles[t + (n + 1) % 3]), (p, q) = (
                        m.points[Int(a)],
                        m.points[Int(b)]
                    )
                    if p.x == x, q.x == x, p.y != q.y { ends[SIMD2(min(a, b), max(a, b)), default: 0] += 1 }
                } }
                let on = Set(ends.filter { $0.value == 1 }.keys.flatMap { [$0.x, $0.y] })
                return on.map { let p = m.points[Int($0)]; return SIMD2(
                    Double(p.y) / 32767 * long,
                    Double(m.low) + Double(p.h) / 65535 * Double(m.range)
                ) }.sorted { $0.x < $1.x }
            }
            let a = try edge(west, 32767), b = try edge(east, 0)
            // (2 cm along the edge is the same place, and the step is steep)
            func reach(_ line: [SIMD2<Double>],
                       _ y: Double) -> (Double, Double)
            {
                let all = [-0.02, 0, 0.02].map { TunnelFile.Front.height(
                    line,
                    y + $0
                ) }; return (all.min()!, all.max()!)
            }
            for y in stride(from: max(1, -at.y - 7), to: min(long - 1, -at.y + 7), by: 0.03) {
                let (p, q) = (reach(a, y), reach(b, y)), more = max(p.0 - q.1, q.0 - p.1)
                high = max(high, 3451.7 - p.0)
                if more > 0.1 { off += 1; worst = max(worst, more) }
            }
        }
        #expect(off == 0 && high > 3, "\(off) places, up to \(worst) m; the cuts are \(high) m deep")
    }

    /// The step round a cut is a wall, and the ground's picture is not drawn down it; the level land inside is none, nor the land outside.
    @Test func theStepOfACutIsAWall() throws {
        let cut = try #require(LandCut(most: 3450, least: nil, polygon: Self.shape.map { Self.place($0.0, $0.1) })),
            blob = try Self.land()
        #expect(try #require(LandMesh(blob)).points.allSatisfy { $0.wall == 0 })
        let m = try #require(LandMesh(LandCut.apply([cut], to: blob, Self.key))), rect = LandGrid.rect(Self.key),
            metre = LocalFrame(CLLocationCoordinate2D(
                latitude: 46.5475,
                longitude: 7.985
            )).metre
        func place(_ p: LandMesh.Point) -> SIMD3<Double> {
            SIMD3(
                Double(p.x) / 32767 * rect.width / metre,
                Double(p.y) / 32767 * rect.height / metre,
                Double(m.low) + Double(p.h) / 65535 * Double(m.range)
            )
        }
        var steps = 0, isAll = true, near: Set<UInt32> = []
        for t in stride(from: 0, to: Int(m.parts[16].first), by: 3) {
            let c = [m.triangles[t], m.triangles[t + 1], m.triangles[t + 2]], p = c.map { place(m.points[Int($0)]) },
                n = simd_cross(
                    p[1] - p[0],
                    p[2] - p[0]
                ), high = p.map(\.z).max()! - p.map(\.z).min()!, slope = simd_length(SIMD2(n.x, n.y)) / max(
                    1e-9,
                    abs(n.z)
                )
            // (just at a metre and at 60° it may be either)
            if slope > 1.6, high > 0.9 { near.formUnion(c) }
            if slope > 1.9, high > 1.1 { steps += 1; isAll = isAll && c.allSatisfy { m.points[Int($0)].wall == 2 } }
        }
        #expect(steps > 20 && isAll)
        #expect(m.points.indices
            .allSatisfy { m.points[$0].x >= LandMesh.hang || m.points[$0].wall == 0 || near.contains(UInt32($0)) })
    }

    @Test func otherTilesStayAsTheyAre() throws {
        let blob = try Self.land(), away = LandGrid.key(16, CLLocationCoordinate2D(latitude: 46.6, longitude: 7.985))
        let cut = try #require(LandCut(most: 3450, least: nil, polygon: Self.shape.map { Self.place($0.0, $0.1) }))
        #expect(LandCut.apply([cut], to: blob, away).data == blob.data && LandCut.apply([], to: blob, Self.key)
            .data == blob.data)
        #expect(
            LandCut.apply([cut], to: blob, LandGrid.parent(Self.key, up: 4)).data == blob.data,
            "nor those seen from afar"
        )
        // …and written again a tile is the one it was.
        let again = try #require(LandMesh(blob)), written = try again.blob()
        #expect(written.data == blob.data)
    }

    /// A tile on the disk that is damaged is no tile: neither read nor cut.
    @Test func brokenTilesAreNotCut() throws {
        let good = try #require(LandMesh(try Self.land())), cut = try #require(LandCut(
            most: 3450,
            least: nil,
            polygon: Self.shape.map { Self.place($0.0, $0.1) }
        )), surface = good.points.firstIndex { $0.x > 32767 }!
        func isRead(_ change: (inout LandMesh) -> Void) throws -> Bool {
            var m = good
            change(&m)
            let blob = try m.blob(), isThere = LandMesh(blob) != nil
            #expect((LandCut.apply([cut], to: blob, Self.key).data == blob.data) != isThere)
            return isThere
        }
        #expect(try isRead { _ in })
        let changes: [(inout LandMesh) -> Void] = [
            { $0.parts[15].count += 3 },
            { $0.parts[0].count -= 1 },
            { $0.parts[3].first += 3 },
            { $0.parts[16].first -= 3 },
            { $0.parts[16].first -= 1 },
            { $0.parts[16].count -= 3 },
            { $0.parts[16].count = 1 << 30 },
            { $0.parts[16].first = 1 << 31 },
            { $0.triangles[4] = UInt32(surface) },
            { $0.triangles[4] = 60_000 },
            { $0.points[7].y = 40_000 },
            { $0.points[7].x = 40_000 },
            { $0.parts[2].east = 90_000 },
            { $0.parts[2].west = .nan },
            { $0.parts.removeLast() },
            { $0.points.removeLast() },
            { $0.low = .nan }
        ]
        for (i, change) in changes.enumerated() { #expect(try !isRead(change), "\(i)") }
    }

    @Test func whatIsNoPolygonCutsNothing() {
        #expect(LandCut(most: nil, least: nil, polygon: Self.shape.map { Self.place($0.0, $0.1) }) == nil)
        #expect(LandCut(most: 1, least: nil, polygon: []) == nil && LandCut(
            most: 1,
            least: nil,
            polygon: [[7, 46], [7.1, 46]]
        ) == nil)
        #expect(LandCut(most: 1, least: nil, polygon: [[7], [7.1, 46], [7, 46.1]]) == nil)
    }

    @Test func aLandmarksListCarriesTheCuts() throws {
        let json = #"{"version":1,"materials":[],"landmarks":[{"id":"a","name":"A","place":"B","lat":46.5,"lon":7.9,"foot":1,"top":2,"reach":3,"bytes":4,"replaces":[]},"#
            + #"{"id":"c","name":"C","place":"D","lat":46.5,"lon":7.9,"foot":1,"top":2,"reach":3,"bytes":4,"replaces":[],"ground":[{"max":3560.5,"polygon":[[7.9,46.5],[7.901,46.5],[7.901,46.501]]}]}]}"#
        let cuts = try LandmarkIndex(Data(json.utf8)).cuts
        #expect(cuts.count == 1 && cuts[0].most == 3560.5 && cuts[0].least == nil && cuts[0].inner.count == 3)
    }
}
