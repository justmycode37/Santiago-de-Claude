// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The land: swisstopo's meshes read, heights on them, and which tiles are drawn. Without a network: the meshes are made here, in swisstopo's format.
@MainActor struct LandTests {
    /// A tile in the format "quantized-mesh": a grid of `n` × `n` squares over a land given by a function of 0…1 from the west and the south.
    static func tile(_ n: Int, low: Float, high: Float, normals: Bool = false, _ land: (Double, Double) -> Double) -> Data {
        var d = Data()
        func add<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        for _ in 0..<3 { add(Double(0)) }
        add(low); add(high)
        for _ in 0..<7 { add(Double(0)) }
        let side = n + 1
        add(UInt32(side * side))
        func deltas(_ v: [Int]) { var last = 0; for x in v { let k = x - last; last = x; add(UInt16(k >= 0 ? k * 2 : -k * 2 - 1)) } }
        // The points in the order the triangles first use them: "high water mark" can name no other.
        var triangles: [Int] = [], order: [Int] = [], number = [Int](repeating: -1, count: side * side)
        for r in 0..<n { for c in 0..<n { let i = r * side + c; triangles += [i, i + 1, i + side, i + 1, i + side + 1, i + side] } }
        for t in triangles where number[t] < 0 { number[t] = order.count; order.append(t) }
        let at = order.map { (Double($0 % side) / Double(n), Double($0 / side) / Double(n)) }
        deltas(at.map { Int(($0.0 * 32767).rounded()) })
        deltas(at.map { Int(($0.1 * 32767).rounded()) })
        deltas(at.map { Int(((land($0.0, $0.1) - Double(low)) / Double(high - low) * 32767).rounded()) })
        add(UInt32(triangles.count / 3))
        var next = 0
        for t in triangles { let code = next - number[t]; add(UInt16(code)); if code == 0 { next += 1 } }
        for _ in 0..<4 { add(UInt32(0)) }
        if normals { add(UInt8(1)); add(UInt32(side * side * 2)); for _ in 0..<side * side { add(UInt8(255)); add(UInt8(127)) } }
        return d
    }

    @Test func anOctahedronUnfolds() {
        #expect(simd_distance(QuantizedMesh.unfold(255, 128), SIMD3(1, 0, 0)) < 0.02)
        #expect(simd_distance(QuantizedMesh.unfold(128, 128), SIMD3(0, 0, 1)) < 0.02)
        #expect(simd_distance(QuantizedMesh.unfold(0, 0), SIMD3(0, 0, -1)) < 0.02)
    }

    @Test func damagedTilesAreRefused() {
        #expect(throws: QuantizedMesh.Failure.self) { try QuantizedMesh(Data(count: 50)) }
        #expect(throws: QuantizedMesh.Failure.self) { try QuantizedMesh(Data(count: 200)) }
    }

    @Test func theTilesOfAPlace() {
        // (as asked of the server on 23 December 2026)
        #expect(LandGrid.key(13, CLLocationCoordinate2D(latitude: 46.9466, longitude: 7.4442)) == TileKey(13, 8530, 6232))
        let k = TileKey(13, 8530, 6232), r = LandGrid.rect(k)
        #expect(LandGrid.exists(k) && !LandGrid.exists(TileKey(10, 1037, 789)))
        for q in 0..<4 {
            let c = LandGrid.child(k, q), s = LandGrid.rect(c)
            #expect(LandGrid.parent(c) == k)
            #expect(abs((q & 1 == 0 ? s.west - r.west : s.east - r.east)) < 1e-12)
            #expect(abs((q >> 1 == 0 ? s.north - r.north : s.south - r.south)) < 1e-12)
        }
    }

    static func sheet(_ k: TileKey, _ n: Int = 4, low: Float = 0, high: Float = 1000, _ land: (Double, Double) -> Double) throws -> LandSheet {
        try #require(LandSheet(k, LandMesh(QuantizedMesh(tile(n, low: low, high: high, land)), k).blob()))
    }

    @Test func aTileIsReadAsItWasWritten() throws {
        let m = try QuantizedMesh(Self.tile(6, low: 400, high: 1400, normals: true) { x, y in 400 + 600 * x + 400 * y })
        #expect(m.u.count == 49 && m.triangles.count == 6 * 6 * 6 && m.normals.count == 49)
        for i in 0..<49 {
            let h = 400 + Double(m.h[i]) / 32767 * 1000
            #expect(abs(h - (400 + 600 * Double(m.u[i]) / 32767 + 400 * Double(m.v[i]) / 32767)) < 0.1)
        }
    }

    /// Heights no mountain has, or upside down: refused, not made into slopes of no number.
    @Test func brokenHeightsAreRefused() {
        for (low, high) in [(-3e38, 3e38), (0, 20_000), (900, 100), (0, Float.nan), (-Float.infinity, 0)] as [(Float, Float)] {
            var d = Self.tile(3, low: 0, high: 100) { x, _ in 100 * x }
            d.replaceSubrange(24..<32, with: [low, high].flatMap { v in withUnsafeBytes(of: v) { Array($0) } })
            #expect(throws: QuantizedMesh.Failure.self) { try QuantizedMesh(d) }
        }
    }

    /// What lies on the disk is not trusted either: a triangle with a corner that is not there.
    @Test func aKeptTileWithAWrongCornerIsRefused() throws {
        let k = TileKey(13, 8530, 6232), good = try LandMesh(QuantizedMesh(Self.tile(4, low: 0, high: 100) { x, _ in 100 * x }), k).blob()
        #expect(LandSheet(k, good) != nil && good.size(3) > 40)
        var bad = good.data
        let at = good.offset(3)
        bad[at + 20] = 0xff; bad[at + 21] = 0xff
        #expect(try LandSheet(k, TileBlob(bad)) == nil)
    }

    /// Cut off anywhere, or with any byte wrong, a tile is refused or read: never a crash.
    @Test func brokenTilesDoNotCrash() {
        let good = Self.tile(5, low: 0, high: 100, normals: true) { x, _ in 100 * x }
        for n in stride(from: 0, to: good.count, by: 7) { _ = try? QuantizedMesh(good.prefix(n)) }
        for i in 0..<good.count { var d = good; d[i] = d[i] &+ 0x81; if let m = try? QuantizedMesh(d) { #expect(m.triangles.allSatisfy { Int($0) < m.u.count }) } }
    }

    /// Heights between the points, on the mesh itself, within a metre: a slope even in degrees, asked for by its place on the map.
    @Test(arguments: [8, 11, 14]) func heightsWithinAMetre(_ level: Int) throws {
        let k = LandGrid.key(level, CLLocationCoordinate2D(latitude: 46.6, longitude: 7.9)), n = Double(1 << level)
        let s = try Self.sheet(k, 32) { x, y in 1000 * (0.3 * x + 0.7 * y) }
        for i in 0...20 { for j in 0...20 {
            let (x, y) = (Double(i) / 20, Double(j) / 20)
            let lon = (Double(k.x) + x) / n * 180 - 180, lat = (Double(k.y) + y) / n * 180 - 90
            let h = try #require(s.spot(mercator: LocalFrame.x(lon), LocalFrame.y(lat))).height
            #expect(abs(Double(h) - 1000 * (0.3 * x + 0.7 * y)) < 1)
        } }
    }

    /// The vertices of a child know how far the parent is from them: with that step added they lie on it.
    @Test func aChildStartsOnItsParent() throws {
        let k = LandGrid.key(12, CLLocationCoordinate2D(latitude: 46.6, longitude: 7.9)), c = LandGrid.child(k, 2)
        let above = try Self.sheet(k, 4) { x, y in 500 + 400 * x * y }, mine = try Self.sheet(c, 8) { x, y in 100 + 800 * x * (1 - y) }
        let out = UnsafeMutablePointer<LandVertex>.allocate(capacity: mine.points)
        defer { out.deallocate() }
        let steps = mine.write(to: out, above: above)
        #expect(steps.most > 10 && steps.usual <= steps.most && steps.edge <= steps.most)
        for i in 0..<mine.points {
            let v = out[i], x = Double(v.x & 0x7fff) / 32767, y = Double(v.y) / 32767
            let h = mine.low + Float(v.h) / 65535 * mine.range + Float(v.step)
            let want = try #require(above.spot(mercator: mine.rect.west + x * mine.rect.width, mine.rect.north + y * mine.rect.height)).height
            #expect(abs(h - want) < 0.5)
        }
    }

    /// A quay or a ramp of some metres in otherwise even land has next to no light of its own; a hillside keeps its.
    @Test func lowSlopesAreQuiet() throws {
        let k = TileKey(15, 34120, 24928)
        /// (as the tiles of these tests have it, every point is said to look to the side: what is left of that is the measured share)
        func lean(_ rise: Double, over width: Double) throws -> Float {
            var m = try LandMesh(QuantizedMesh(Self.tile(64, low: 400, high: 500, normals: true) { x, _ in 420 + rise * min(1, max(0, (x - 0.5) / width + 0.5)) }), k).points
            if rise > 10 { m = m.prefix(65 * 65).map { var p = $0; p.lean = .zero; return p }; LandMesh.calm(&m, try QuantizedMesh(Self.tile(64, low: 400, high: 500) { _, _ in 420 }).triangles, range: 100, wide: 418, tall: 611) }
            let there = m.filter { $0.x < 0x8000 && abs(Int($0.x) - 16384) < 400 && $0.y > 4000 && $0.y < 28000 }
            #expect(there.count > 20)
            return there.map { simd_length(SIMD2(Float($0.lean.x), Float($0.lean.y)) / 127) }.max() ?? 0
        }
        let (quay, hill) = (try lean(4, over: 0.03), try lean(60, over: 0.3))
        #expect(quay < 0.12 && hill > 0.12)
    }

    /// Tests are not optimised, as the simulator's builds are: there too a big tile has to be ready in a moment (processor time, so other work on the Mac does not count).
    @Test func aBigTileIsQuickWithoutOptimising() throws {
        let k = LandGrid.key(11, CLLocationCoordinate2D(latitude: 46.56, longitude: 7.89)), c = LandGrid.child(k, 1)
        let above = try Self.sheet(k, 90) { x, y in 500 + 400 * sin(x * 9) * cos(y * 7) }, mine = try Self.sheet(c, 90) { x, y in 500 + 400 * sin(x * 5) * cos(y * 4) }
        let out = UnsafeMutablePointer<LandVertex>.allocate(capacity: mine.points)
        defer { out.deallocate() }
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        _ = mine.write(to: out, above: above)
        let took = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
        print("a tile of \(mine.points) points and \(mine.corners / 3) triangles took \(took) s")
        #expect(took < 0.5)
    }

    /// (Every other time the tiles are as flat as a lake's, two triangles each.)
    /// Whatever tiles are there, each place on the ground is drawn by exactly one of them: no hole, nothing twice.
    @Test(arguments: 0..<6) func oneTileForEachPlace(_ seed: Int) throws {
        var random = Seeded(state: UInt64(seed) &* 7919 &+ 1)
        let at = CLLocationCoordinate2D(latitude: 46.6, longitude: 7.9)
        let camera = MapCamera(middle: at, zoom: 12.5, pitch: 60, bearing: Double(seed) * 60, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(camera, anchor: LocalFrame(at), shift: 0, rise: 1, time: 100)
        var slots: [TileKey: LandSlot] = [:]
        func add(_ k: TileKey) throws { slots[k] = LandSlot(try Self.sheet(k, seed % 2 + 1, high: 1) { _, _ in 0 }, steps: .init(), place: slots.count, born: 0) }
        let roots = LandGrid.bounds(LandTree.first)
        for y in roots.y { for x in roots.x { try add(TileKey(LandTree.first, x, y)) } }
        var tree = LandTree()
        for _ in 0..<14 {
            tree.choose(frame, error: 1, slots: slots, empty: [])
            for _ in 0..<100 {
                guard let hit = frame.meet(CGPoint(x: .random(in: 0..<402, using: &random), y: .random(in: 300..<874, using: &random)), land: { _ in 0 }) else { continue }
                let p = SIMD2<Float>(SIMD2(frame.metres(hit.place, height: 0).x, frame.metres(hit.place, height: 0).y) - SIMD2(frame.eye.x, frame.eye.y))
                let n = tree.places.count { t in
                    let q = SIMD2((p.x - t.place.x) / t.place.z, (t.place.y - p.y) / t.place.w)
                    return q.x >= 0 && q.x < 1 && q.y >= 0 && q.y < 1 && (q.x - t.cut.x) * t.cut.z >= 0 && (q.y - t.cut.y) * t.cut.w >= 0
                }
                #expect(n == 1)
            }
            // Some of what is missing comes, in any order.
            if tree.wishes.isEmpty { break }
            for w in tree.wishes where Bool.random(using: &random) && slots[w.key] == nil { try add(w.key) }
        }
        #expect(tree.tiles > 10 && tree.triangles <= LandTree.most)
    }

    /// In a flight the land is coarser, by small steps; when it is over it gets as fine as it was, and then no more frames are asked for.
    @Test func aFlightTakesCoarserLand() throws {
        let start = CLLocationCoordinate2D(latitude: 46.9, longitude: 7.5)
        var slots: [TileKey: LandSlot] = [:], tree = LandTree(), before = 1.0, most = 1.0, longitude = start.longitude, i = 0
        let roots = LandGrid.bounds(LandTree.first)
        for y in roots.y { for x in roots.x { let k = TileKey(LandTree.first, x, y); slots[k] = LandSlot(try Self.sheet(k) { _, _ in 0 }, steps: .init(), place: slots.count, born: 0) } }
        func frame(_ step: Double) {
            longitude += step
            i += 1
            // (the anchor goes along, as in the app: that is no movement)
            let at = CLLocationCoordinate2D(latitude: start.latitude, longitude: longitude), anchor = CLLocationCoordinate2D(latitude: start.latitude, longitude: start.longitude + Double(i / 20) * 0.02)
            let camera = MapCamera(middle: at, zoom: 13, pitch: 60, bearing: 0, size: CGSize(width: 402, height: 874))
            tree.choose(WorldFrame(camera, anchor: LocalFrame(anchor), shift: 0, rise: 1, time: 100 + Double(i) / 60), error: 1, slots: slots, empty: [])
            #expect(tree.strain / before < 1.061 && tree.strain / before > 0.98)
            before = tree.strain
            most = max(most, before)
        }
        for _ in 0..<60 { frame(0.00002) }
        #expect(tree.haste < 0.25 && most == 1, "a slow drag, \(tree.haste)")
        for _ in 0..<60 { frame(0.0015) }
        #expect(tree.haste > 1 && abs(tree.strain - 1.6) < 0.01, "\(tree.haste)")
        for _ in 0..<90 { frame(0) }
        #expect(tree.strain == 1 && !tree.moving)
    }

    /// Lighter land: under its triangles after a while, and the fine strokes on rock go little by little; then all of it comes back.
    @Test func lighterLandGoesAndComesBySmallSteps() throws {
        let at = CLLocationCoordinate2D(latitude: 46.6, longitude: 7.9), camera = MapCamera(middle: at, zoom: 12.5, pitch: 60, bearing: 0, size: CGSize(width: 402, height: 874))
        var slots: [TileKey: LandSlot] = [:], tree = LandTree(), time = 100.0
        // (every tile the view asks for, with so many triangles that they are too many for lighter land and not for the full one)
        let first = TileKey(LandTree.first, 0, 0), blob = try LandMesh(QuantizedMesh(Self.tile(64, low: 0, high: 1) { _, _ in 0 }), first).blob()
        func add(_ k: TileKey) throws { slots[k] = LandSlot(try #require(LandSheet(k, blob)), steps: .init(), place: slots.count, born: 0) }
        let roots = LandGrid.bounds(LandTree.first)
        for y in roots.y { for x in roots.x { try add(TileKey(LandTree.first, x, y)) } }
        func frame(_ isLight: Bool) { time += 1 / 60; tree.choose(WorldFrame(camera, anchor: LocalFrame(at), shift: 0, rise: 1, time: time), error: 1, isLight: isLight, slots: slots, empty: []) }
        for _ in 0..<14 { frame(false); if tree.wishes.isEmpty { break }; for w in tree.wishes { try add(w.key) } }
        for _ in 0..<60 { frame(false) }
        let full = tree.triangles
        #expect(full > Budget.light.land && full < LandTree.most && tree.strokes == 1, "\(full) in \(tree.tiles) tiles, \(slots.count) there, \(tree.strain)")
        frame(true)
        #expect(tree.strokes > 0.9 && tree.strokes < 1 && tree.moving)
        for _ in 0..<200 { frame(true) }
        #expect(tree.triangles <= Budget.light.land && tree.strokes == 0 && tree.places.allSatisfy { $0.morph.w == 0 }, "\(tree.triangles)")
        for _ in 0..<300 { frame(false) }
        #expect(tree.triangles == full && tree.strokes == 1 && !tree.moving)
    }

    struct Seeded: RandomNumberGenerator { var state: UInt64; mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ state >> 29 } }

    // MARK: The land in the app

    static func overview() throws -> LandOverview {
        if let o = LandOverview.app { return o }
        let file = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"].map { $0 + "/Map/land-overview.bin" } ?? ""
        return try #require(LandOverview(Data(contentsOf: URL(filePath: file))))
    }

    /// All of Switzerland down to level 9, each tile whole, and as high as the mountains are (coarse: a summit may be some 150 m too low).
    @Test func theOverviewIsWhole() throws {
        let o = try Self.overview()
        for level in LandTree.first...9 { let b = LandGrid.bounds(level); for x in b.x { for y in b.y { #expect(o.keys.contains(TileKey(level, x, y))) } } }
        for k in o.keys { let d = try #require(o.tile(k)), m = try QuantizedMesh(d); #expect(m.normals.count == m.u.count && m.u.count > 3) }
        for (name, lat, lon, want, off) in [("Bern", 46.9480, 7.4474, 540.0, 60.0), ("Zürich", 47.3779, 8.5403, 408, 60), ("Genève", 46.2044, 6.1432, 375, 60), ("Jungfraujoch", 46.5475, 7.9851, 3463, 300), ("Lugano", 46.0037, 8.9511, 273, 150)] {
            let p = CLLocationCoordinate2D(latitude: lat, longitude: lon), k = LandGrid.key(9, p)
            let d = try #require(o.tile(k)), blob = try LandMesh(QuantizedMesh(d), k).blob(), s = try #require(LandSheet(k, blob))
            let h = try #require(s.spot(mercator: LocalFrame.x(lon), LocalFrame.y(lat))).height
            #expect(abs(Double(h) - want) < off, "\(name) \(h)")
        }
    }

    @Test func aBrokenOverviewIsRefused() {
        #expect(LandOverview(Data()) == nil && LandOverview(Data(count: 100)) == nil)
        var d = Data("SNLO".utf8)
        for v: UInt32 in [1, 9, 2, 3, 28, 500] { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        #expect(LandOverview(d) == nil)
    }

    /// High-triangle Alpine tiles stop speculative virtual prediction once projected triangles fill the 85% land budget, and over-budget frames suppress doomed `>= z11` wishes while `strain` ramps up.
    @Test func highTriangleTerrainCapsSpeculativePrediction() throws {
        let laut = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)
        let camera = MapCamera(middle: laut, zoom: 14.2, pitch: 60, bearing: 180, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(camera, anchor: LocalFrame(laut), shift: 800, rise: 1, time: 100)
        // Dense mesh (~24,200 tris per tile, typical of swisstopo Lauterbrunnen z10..z13) vs light mesh (~128 tris, typical of Bern/Zürich).
        let first = TileKey(LandTree.first, 0, 0)
        let denseBlob = try LandMesh(QuantizedMesh(Self.tile(110, low: 800, high: 2800) { x, y in 800 + 1800 * x * y }), first).blob()
        let lightBlob = try LandMesh(QuantizedMesh(Self.tile(8, low: 400, high: 500) { x, _ in 400 + 80 * x }), first).blob()

        var alpineSlots: [TileKey: LandSlot] = [:], flatSlots: [TileKey: LandSlot] = [:]
        func seed(_ slots: inout [TileKey: LandSlot], blob: TileBlob) throws {
            let roots = LandGrid.bounds(LandTree.first)
            for y in roots.y { for x in roots.x {
                let k = TileKey(LandTree.first, x, y)
                slots[k] = LandSlot(try #require(LandSheet(k, blob)), steps: .init(), place: slots.count, born: 0)
            } }
            var probe = LandTree()
            for _ in 0..<4 {
                probe.choose(frame, error: 1, slots: slots, empty: [], allowPredict: false)
                for w in probe.wishes where w.key.level <= 10 && slots[w.key] == nil {
                    slots[w.key] = LandSlot(try #require(LandSheet(w.key, blob)), steps: .init(), place: slots.count, born: 0)
                }
            }
        }
        try seed(&alpineSlots, blob: denseBlob)
        try seed(&flatSlots, blob: lightBlob)

        var alpine = LandTree()
        alpine.choose(frame, error: 1, slots: alpineSlots, empty: [], allowPredict: true)
        var flat = LandTree()
        flat.choose(frame, error: 1, slots: flatSlots, empty: [], allowPredict: true)

        let alpineDeep = alpine.wishes.count { $0.key.level >= 14 }
        let flatDeep = flat.wishes.count { $0.key.level >= 14 }
        #expect(flatDeep > 0, "flat terrain must still predict deep z14+ tiles in parallel (got \(flatDeep))")
        #expect(alpineDeep == 0, "high-triangle Alpine terrain must stop speculative prediction before queuing doomed z14+ tiles (got \(alpineDeep), total wishes \(alpine.wishes.count))")
        #expect(alpine.wishes.contains { $0.key.level == 11 }, "coarse z11 Alpine tiles must still be requested")

        // When drawn triangles already exceed 86% of the budget (`load > 0.86`) while `strain == 1`, speculative prediction is skipped and doomed `>= z11` wishes are trimmed.
        for _ in 0..<2 {
            alpine.choose(frame, error: 1, slots: alpineSlots, empty: [], allowPredict: false)
            for w in alpine.wishes where w.key.level <= 12 && alpineSlots[w.key] == nil {
                alpineSlots[w.key] = LandSlot(try #require(LandSheet(w.key, denseBlob)), steps: .init(), place: alpineSlots.count, born: 0)
            }
        }
        var over = LandTree()
        over.choose(frame, error: 1, slots: alpineSlots, empty: [], allowPredict: true)
        if over.triangles > Int(Double(LandTree.most) * 0.86) {
            #expect(over.wishes.allSatisfy { $0.rank < 6000 }, "over-budget frames must not append speculative predicted wishes")
        }
    }

    /// Triangle-budget-aware prediction converges to the exact same resting tile set, triangle count, and `strain` as unpredicted level-by-level loading
    /// across five places (Zürich, Bern, Lauterbrunnen, flat Seeland, steep Zermatt), normal and light triangle budgets, shuffled arrival order, and after a flight.
    @Test(arguments: [
        ("Zürich", 47.3779, 8.5402, 15.5, 60.0, 15.0, 408.0, 8, 0.0),
        ("Bern", 46.9489, 7.4391, 15.5, 55.0, 90.0, 540.0, 16, 0.0),
        ("Lauterbrunnen", 46.5935, 7.9091, 14.2, 60.0, 173.0, 800.0, 48, 0.0),
        ("Seeland-flat", 46.9700, 7.1200, 14.5, 60.0, 45.0, 430.0, 4, 0.0),
        ("Zermatt-steep", 45.9766, 7.6585, 13.8, 60.0, 220.0, 1620.0, 32, 900.0),
    ]) func budgetAwarePredictionMatchesRestingTileSetAndStrain(_ name: String, _ lat: Double, _ lon: Double, _ zoom: Double, _ pitch: Double, _ bearing: Double, _ shift: Double, _ grid: Int, _ relief: Double) throws {
        let place = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        let camera = MapCamera(middle: place, zoom: zoom, pitch: pitch, bearing: bearing, size: CGSize(width: 402, height: 874))
        let first = TileKey(LandTree.first, 0, 0)
        // Geometrically consistent terrain surface with tight per-tile `[lo, hi]` headers (matching swisstopo quantized-mesh) so child boxes lie within their parent quarter's elevation.
        let flatBlob: TileBlob? = relief == 0 ? try LandMesh(QuantizedMesh(Self.tile(grid, low: Float(shift), high: Float(shift) + 1) { _, _ in shift }), first).blob() : nil
        var tileCache: [TileKey: TileBlob] = [:]
        func blobFor(_ k: TileKey) throws -> TileBlob {
            if let flatBlob { return flatBlob }
            if let cached = tileCache[k] { return cached }
            let n = Double(1 << Int(k.level))
            func elev(_ u: Double, _ v: Double) -> Double {
                let tLon = (Double(k.x) + u) / n * 180 - 180
                let tLat = (Double(k.y) + v) / n * 180 - 90
                return shift + relief * sin((tLon - lon) * 140) * cos((tLat - lat) * 140)
            }
            var lo = Double.infinity, hi = -Double.infinity
            for r in 0...grid { for c in 0...grid {
                let h = elev(Double(c) / Double(grid), Double(r) / Double(grid))
                lo = min(lo, h); hi = max(hi, h)
            } }
            if hi - lo < 1 { hi = lo + 1 }
            let data = Self.tile(grid, low: Float(lo), high: Float(hi), elev)
            let b = try LandMesh(QuantizedMesh(data), k).blob()
            tileCache[k] = b
            return b
        }

        func settle(predict: Bool, isLight: Bool, shuffled: Bool = false, afterFlight: Bool = false) throws -> (keys: Set<TileKey>, triangles: Int, strain: Double, rested: Bool) {
            var slots: [TileKey: LandSlot] = [:], placeToKey: [Int: TileKey] = [:], tree = LandTree(), time = 100.0
            var rng = Seeded(state: 0xC0FFEE ^ UInt64(abs(name.hashValue)))
            func add(_ k: TileKey) throws {
                guard slots[k] == nil else { return }
                let idx = slots.count
                slots[k] = LandSlot(try #require(LandSheet(k, try blobFor(k))), steps: .init(), place: idx, born: 0)
                placeToKey[idx] = k
            }
            let roots = LandGrid.bounds(LandTree.first)
            for y in roots.y { for x in roots.x { try add(TileKey(LandTree.first, x, y)) } }
            if afterFlight {
                var curLon = lon - 0.06
                for step in 0..<40 {
                    curLon += 0.0015
                    time += 1.0 / 60.0
                    let p = CLLocationCoordinate2D(latitude: lat, longitude: curLon)
                    let f = WorldFrame(MapCamera(middle: p, zoom: zoom, pitch: pitch, bearing: bearing, size: CGSize(width: 402, height: 874)), anchor: LocalFrame(place), shift: shift, rise: 1, time: time)
                    tree.choose(f, error: 1, isLight: isLight, slots: slots, empty: [], allowPredict: predict)
                    if step % 6 == 0 { for w in tree.wishes.prefix(8) { try add(w.key) } }
                }
            }
            var rested = false
            for _ in 0..<400 {
                time += 1.0 / 60.0
                let f = WorldFrame(camera, anchor: LocalFrame(place), shift: shift, rise: 1, time: time)
                tree.choose(f, error: 1, isLight: isLight, slots: slots, empty: [], allowPredict: predict)
                if !tree.wishes.isEmpty {
                    if shuffled {
                        var list = tree.wishes.map(\.key)
                        list.shuffle(using: &rng)
                        for k in list.prefix(max(1, list.count / 2)) { try add(k) }
                    } else {
                        for w in tree.wishes { try add(w.key) }
                    }
                } else if !tree.moving && tree.haste < 0.25 {
                    rested = true
                    break
                }
            }
            let drawn = Set(tree.runs.compactMap { placeToKey[$0.place] })
            return (drawn, tree.triangles, tree.strain, rested)
        }

        for isLight in [false, true] {
            let tag = "\(name)[\(isLight ? "light" : "full")]"
            let ref = try settle(predict: false, isLight: isLight)
            let pred = try settle(predict: true, isLight: isLight)
            #expect(ref.rested && pred.rested, "\(tag): both runs must genuinely rest")
            #expect(pred.keys == ref.keys, "\(tag): resting tile set must match reference (pred=\(pred.keys.count), ref=\(ref.keys.count), predStrain=\(pred.strain), refStrain=\(ref.strain))")
            #expect(pred.triangles == ref.triangles, "\(tag): resting triangles must match reference (pred=\(pred.triangles), ref=\(ref.triangles))")
            #expect(abs(pred.strain - ref.strain) < 1e-6, "\(tag): resting strain must match reference (pred=\(pred.strain), ref=\(ref.strain))")

            let refShuffled = try settle(predict: false, isLight: isLight, shuffled: true)
            let predShuffled = try settle(predict: true, isLight: isLight, shuffled: true)
            #expect(refShuffled.rested && predShuffled.rested, "\(tag) shuffled: both runs must genuinely rest")
            if ref.strain == 1.0 {
                #expect(predShuffled.keys == ref.keys && refShuffled.keys == ref.keys, "\(tag) shuffled: resting tile set must match reference (pred=\(predShuffled.keys.count), ref=\(ref.keys.count))")
                #expect(predShuffled.strain == 1.0, "\(tag) shuffled: resting strain must stay 1.0")
            } else {
                let limit = isLight ? Budget.light.land : LandTree.most
                #expect(predShuffled.triangles <= limit, "\(tag) shuffled: resting triangles must stay within budget")
                #expect(abs(predShuffled.strain - refShuffled.strain) < 0.06, "\(tag) shuffled: resting strain must match reference within one hysteresis step (pred=\(predShuffled.strain), ref=\(refShuffled.strain))")
            }
        }

        if name == "Lauterbrunnen" {
            let refFlight = try settle(predict: false, isLight: false, afterFlight: true)
            let predFlight = try settle(predict: true, isLight: false, afterFlight: true)
            #expect(refFlight.rested && predFlight.rested, "Lauterbrunnen after flight: both runs must genuinely rest")
            #expect(predFlight.keys == refFlight.keys, "Lauterbrunnen after flight: resting tile set must match reference (pred=\(predFlight.keys.count), ref=\(refFlight.keys.count), predStrain=\(predFlight.strain), refStrain=\(refFlight.strain))")
            #expect(predFlight.triangles == refFlight.triangles, "Lauterbrunnen after flight: resting triangles must match reference")
            #expect(abs(predFlight.strain - refFlight.strain) < 1e-6, "Lauterbrunnen after flight: resting strain must match reference")
        }
    }

    /// Moving the camera slowly around the 86% triangle-budget edge must never cause direct wishes to swing `wished -> dropped -> wished` due to `nextStrain` trimming.
    @Test func slowCameraNearLoadThresholdDoesNotSwingDirectWishes() throws {
        let laut = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)
        let first = TileKey(LandTree.first, 0, 0)
        // Dense mesh (~21,632 tris/tile) so loading through z12..partial z13 pushes drawn triangles genuinely over 86% of `Budget.light.land` (220,000) while z13/z14 direct wishes exist.
        let blob = try LandMesh(QuantizedMesh(Self.tile(104, low: 800, high: 1600) { x, y in 800 + 600 * x * y }), first).blob()
        var slots: [TileKey: LandSlot] = [:], probe = LandTree(), time = 100.0
        func add(_ k: TileKey) throws {
            guard slots[k] == nil else { return }
            slots[k] = LandSlot(try #require(LandSheet(k, blob)), steps: .init(), place: slots.count, born: 0)
        }
        let roots = LandGrid.bounds(LandTree.first)
        for y in roots.y { for x in roots.x { try add(TileKey(LandTree.first, x, y)) } }
        let baseCam = MapCamera(middle: laut, zoom: 13.8, pitch: 60, bearing: 173, size: CGSize(width: 402, height: 874))
        // Seed coarse tiles and partial z12/z13 tiles until `load > 0.88` at `strain == 1` while finer `>= z11` direct wishes remain missing.
        for _ in 0..<10 {
            probe.choose(WorldFrame(baseCam, anchor: LocalFrame(laut), shift: 800, rise: 1, time: time), error: 1, isLight: true, slots: slots, empty: [], allowPredict: false)
            if Double(probe.triangles) / Double(Budget.light.land) > 0.88 { break }
            var added = 0
            for w in probe.wishes where w.key.level <= 13 {
                try add(w.key)
                added += 1
                if w.key.level >= 12 && added >= 4 { break }
            }
            if added == 0 { break }
        }
        // Start a fresh `LandTree` (`strain == 1`) right above the 86% load threshold and drift slowly (~3 m/frame).
        var tree = LandTree()
        var crossedAbove86 = false
        var everWished: Set<TileKey> = [], droppedAfterWish: Set<TileKey> = [], swungKeys: Set<TileKey> = []
        var prevWishes: Set<TileKey> = []
        for step in 0..<120 {
            time += 1.0 / 60.0
            let p = CLLocationCoordinate2D(latitude: laut.latitude - Double(step) * 0.000025, longitude: laut.longitude)
            let f = WorldFrame(MapCamera(middle: p, zoom: 13.8, pitch: 60, bearing: 173, size: CGSize(width: 402, height: 874)), anchor: LocalFrame(laut), shift: 800, rise: 1, time: time)
            tree.choose(f, error: 1, isLight: true, slots: slots, empty: [], allowPredict: false)
            let load = Double(tree.triangles) / Double(Budget.light.land)
            if load > 0.86 { crossedAbove86 = true }
            let cur = Set(tree.wishes.filter { $0.key.level >= 11 }.map(\.key))
            for k in prevWishes where !cur.contains(k) { droppedAfterWish.insert(k) }
            for k in cur where droppedAfterWish.contains(k) { swungKeys.insert(k) }
            everWished.formUnion(cur)
            prevWishes = cur
        }
        #expect(crossedAbove86 && tree.strain > 1.0 && !everWished.isEmpty, "test must actually cross load > 0.86 and engage nextStrain trimming while >= z11 wishes exist (crossed=\(crossedAbove86), strain=\(tree.strain), wished=\(everWished.count))")
        #expect(swungKeys.isEmpty, "direct wishes must never swing asked -> dropped -> asked near load 0.86 (swung=\(swungKeys))")
    }
}
