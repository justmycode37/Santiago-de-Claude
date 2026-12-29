// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// The openings of covered bridges: their file, and the faces they are drawn as.
struct BridgeMouthTests {
    static let whole = (try? RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/bridge-mouths.txt"))
        .map { BridgeMouths(String(
            decoding: $0,
            as: UTF8.self
        )) }

    @Test func aLineReadsBack() throws {
        let m =
            BridgeMouths(
                "7.4282275 46.9733576 486.62 205.5 4.67 2.32,4.20,4.10,1.07 0 4DEC9C32\n8.3108800 47.4727600 359.60 69.0 5.00 4.20 38 77159FC9\n"
            )
        #expect(m.all.count == 2)
        let a = m.all[0], b = m.all[1]
        #expect(a.left == 2.32 && a.peak == 4.2 && a.right == 4.1 && a.apex == 1.07 && a.through == 0 && a
            .house == 0x4DEC9C32 && a.floor == 486.62 && a.wide == 4.67)
        #expect(b.left == 4.2 && b.peak == 4.2 && b.right == 4.2 && b.apex == 0 && b.through == 38)
        // (69°: to the east, and a little to the north)
        #expect(abs(b.out.x - 0.934) < 0.001 && abs(b.out.y - 0.358) < 0.001)
        #expect(m[BridgeMouths.square(b.place)] == [b] && m[TileKey(BridgeIndex.level, 0, 0)].isEmpty)
    }

    @Test(arguments: [
        "",
        "7.4 46.9",
        "7.4 46.9 486 205 4.6 4.2 0 house",
        "7.4 460.9 486 205 4.6 4.2 0 4DEC9C32",
        "7.4 46.9 nan 205 4.6 4.2 0 4DEC9C32",
        "7.4 46.9 486 205 4.6 4.2,4.3 0 4DEC9C32",
        "7.4 46.9 486 inf 4.6 4.2 0 4DEC9C32",
        "7.4 46.9 486 205 0 4.2 0 4DEC9C32",
        "7.4 46.9 486 205 4.6 400 0 4DEC9C32",
        "7.4 46.9 486 205 4.6 4,4,4,9 0 4DEC9C32",
        "7.4 46.9 486 205 4.6 4.2 -3 4DEC9C32"
    ]) func whatCannotBeIsLeftOut(_ line: String) {
        #expect(BridgeMouths(line + "\n8.31088 47.47276 359.60 69.0 5.00 4.20 38 77159FC9").all.count == 1)
    }

    /// The whole country's: nearly every covered bridge has its two ends, and each lies in a square whose bridges are drawn: only those are looked at.
    @Test func theCountrysAreThere() throws {
        let all = try #require(Self.whole).all, bridges = try #require(BridgeTests.whole), houses = Dictionary(
            grouping: all,
            by: \.house
        )
        #expect(all.count > 640 && houses.count > 325, "\(all.count) \(houses.count)")
        #expect(houses.values.filter { $0.count >= 2 }.count > 300)
        #expect(all.filter { bridges.cells[BridgeMouths.square($0.place)] == nil }.map(\.house) == [])
        // (Baden, Thun, Bern, Fribourg, Olten, Aarberg, and in the Emmental)
        for id in [0x77159FC9, 0x7F031E3A, 0x13E52B1D, 0x4DEC9C32, 0x7BD18372, 0x13D7FD8D, 0xBA497FD8,
                   0x1A394CB4] as [UInt32]
        {
            let two = try #require(houses[id]),
                far = two.flatMap { a in two.map { simd_dot(a.out, $0.out) } }.min() ?? 1
            #expect(two.count >= 2 && far < -0.4, "\(String(id, radix: 16)): \(two.count), \(far)")
        }
    }

    /// A landmark stands in place of its houses: an opening would hang before it in the air.
    @Test func noneIsWhereALandmarkStands() throws {
        struct File: Decodable { struct One: Decodable { var replaces: [String]? }; var landmarks: [One] }
        let gone = Set(try JSONDecoder().decode(
            File.self,
            from: RepoFiles.data("apps/ios/Santiago/Resources/Landmarks/landmarks.json")
        ).landmarks.flatMap { $0.replaces ?? [] }.compactMap { UInt32($0.dropFirst(3).prefix(8), radix: 16) })
        #expect(gone.count > 250)
        let all = try #require(Self.whole).all
        #expect(all.filter { gone.contains($0.house) || $0.house == 0xFFE549D1 }.map(\.house) == [])
    }

    /// Whatever runs over the bridge runs at an opening's floor, and there is room for it. (Some ways go below their bridge: those run on no deck there.)
    @Test func whatRunsThereGoesIn() throws {
        let all = try #require(Self.whole).all, bridges = try #require(BridgeTests.whole)
        var on = 0, off: [String] = []
        for m in all {
            let frame = LocalFrame(m.place), p = frame.place(m.out * -1.5)
            guard let s = bridges.carries([.roads, .paths, .rails], at: p, toward: m.out) else { continue }
            let up = bridges.height(s, at: p) { _ in nil } - m.floor
            guard abs(up) < 2.5 else { continue }
            on += 1
            if abs(up) > 0.7 { off.append("\(String(m.house, radix: 16)) \(up)") }
        }
        #expect(on > 480 && off.count < on / 50, "\(on), \(off.count) of them off: \(off.prefix(20))")
    }

    /// Two triangles, or three up to a gable, just before the wall, that look out of it; near by only.
    @Test func anOpeningIsAFaceOnItsWall() throws {
        let t = BridgeTests.self, index = try t.index([t.across]), key = BridgeIndex.key(t.middle, BridgeIndex.level),
            at = t.frame.place(SIMD2(
                60,
                0
            ))
        let flat = BridgeMouths.Mouth(
            place: at,
            floor: 540.5,
            out: SIMD2(1, 0),
            wide: 5,
            left: 4,
            peak: 4,
            right: 4,
            apex: 0,
            through: 120,
            house: 1
        )
        var gable = flat
        (gable.left, gable.peak, gable.right, gable.apex, gable.through) = (2.5, 4.2, 3, 0.5, 0)
        func faces(_ some: [BridgeMouths.Mouth], isWhole: Bool = true) -> (all: Int, corners: [(
            p: SIMD3<Double>,
            v: BridgeMesh.Vertex
        )]) {
            let m = BridgeMesh(index, key, isLong: true, isWhole: isWhole, mouths: some) { _, _ in 510 },
                c = t.corners(m),
                near = m.runs.flatMap { $0[BridgeMesh.Layer.near.rawValue] }.map { c[Int(m.indices[$0])] }
            return (
                m.indices.filter { m.vertices[Int($0)].tone == BridgeMesh.mouth }.count,
                near.filter { $0.v.tone == BridgeMesh.mouth }
            )
        }
        #expect(faces([]).all == 0 && faces([flat], isWhole: false).all == 0)
        let one = faces([flat]), two = faces([gable])
        #expect(one.all == 6 && one.corners.count == 6 && two.all == 9 && two.corners.count == 9)
        for c in one.corners + two.corners {
            #expect(abs(c.p.x - 60.05) < 0.04 && abs(c.p.y) < 2.54 && c.v.nx == 127 && c.v.ny == 0)
            // (to the right for whoever stands before it and looks in: he looks to the west, so to the north)
            #expect(abs(Double(c.v.beside) / 100 - c.p.y) < 0.04 && abs(Double(c.v.high) / 10 - (c.p.z - 540.5)) < 0.08)
        }
        // (half of 5 m in steps of 2 cm; 4 m and 4.2 m high in steps of 20)
        #expect(one.corners.allSatisfy { $0.v.edge == 125 + 20 * 1024 } && two.corners
            .allSatisfy { $0.v.edge == 125 + 21 * 1024 })
        #expect(one.corners.allSatisfy { $0.v.nz == Int8(120 / BridgeMesh.deep * 127) } && two.corners
            .allSatisfy { $0.v.nz == 0 })
        func top(_ some: [(p: SIMD3<Double>, v: BridgeMesh.Vertex)],
                 _ y: Double) -> Double
        {
            (some.filter { abs($0.p.y - y) < 0.05 }.map(\.p.z).max() ?? 0) - 540.5
        }
        #expect(abs(top(one.corners, -2.5) - 4) < 0.04 && abs(top(one.corners, 2.5) - 4) < 0.04)
        #expect(abs(top(two.corners, -2.5) - 2.5) < 0.04 && abs(top(two.corners, 0.5) - 4.2) < 0.04 && abs(top(
            two.corners,
            2.5
        ) - 3) < 0.04)
        #expect(abs((one.corners.map(\.p.z).min() ?? 0) - (540.5 - BridgeMesh.below)) < 0.04)
    }

    /// How wide and how high it is fits into one number, and it is never lower than its own upper edge.
    @Test func itsSizeFitsIntoItsCorners() throws {
        for m in try #require(Self.whole).all {
            let n = BridgeMesh.size(half: m.wide / 2, high: m.peak), half = Double(n & 1023) * BridgeMesh.fine,
                high = Double(n >> 10) * BridgeMesh.coarse
            #expect(
                n <= 65_535 && abs(half - m.wide / 2) < 0.011 && high > m.peak - 0.001 && high < m.peak + 0.2,
                "\(m)"
            )
        }
    }

    /// One that is said to be far over or under all decks of its square is left out: it would make every corner of the square coarser.
    @Test func aFloorFarFromTheDecksIsLeftOut() throws {
        let t = BridgeTests.self, index = try t.index([t.across]), key = BridgeIndex.key(t.middle, BridgeIndex.level),
            at = t.frame.place(SIMD2(
                60,
                0
            ))
        func mesh(_ floors: [Double]) -> BridgeMesh {
            BridgeMesh(
                index,
                key,
                isLong: true,
                mouths: floors.map { BridgeMouths.Mouth(
                    place: at,
                    floor: $0,
                    out: SIMD2(1, 0),
                    wide: 5,
                    left: 4,
                    peak: 4,
                    right: 4,
                    apex: 0,
                    through: 0,
                    house: 1
                ) }
            ) { _, _ in 510 }
        }
        let bare = mesh([]), all = mesh([540.5, 4999, -400, 480])
        #expect(all.indices.count == bare.indices.count + 6 && all.step == bare.step)
    }

    /// An opening goes with its house, when something else stands for that, and comes back with it, both in the same mesh.
    @Test func itGoesWithItsHouse() throws {
        let t = BridgeTests.self, index = try t.index([t.across]), key = BridgeIndex.key(t.middle, BridgeIndex.level)
        func one(_ x: Double, _ house: UInt32) -> BridgeMouths.Mouth {
            BridgeMouths.Mouth(
                place: t.frame.place(SIMD2(x, 0)),
                floor: 540.5,
                out: SIMD2(x > 0 ? 1 : -1, 0),
                wide: 5,
                left: 4,
                peak: 4,
                right: 4,
                apex: 0,
                through: 0,
                house: house
            )
        }
        let some = [one(60, 7), one(-60, 7), one(50, 8)]
        func shown(_ m: BridgeMesh,
                   _ without: Set<UInt32>) -> Int
        {
            BridgeMesh.shown(m.runs, m.swaps, without: without)
                .flatMap { $0[BridgeMesh.Layer.near.rawValue] }
                .filter { m.vertices[Int(m.indices[$0])].tone == BridgeMesh.mouth }.count
        }
        let m = BridgeMesh(index, key, isLong: true, swaps: [7], mouths: some) { _, _ in 510 }, never = BridgeMesh(
            index,
            key,
            isLong: true,
            without: [7],
            mouths: some
        ) { _, _ in 510 }
        #expect(m.swaps.count == 1 && shown(m, []) == 18 && shown(m, [7]) == 6 && shown(m, [8]) == 18 && shown(
            never,
            []
        ) == 6)
        let file =
            BridgeMouths(
                "7.4282275 46.9733576 486.62 205.5 4.67 2.32,4.20,4.10,1.07 0 4DEC9C32\n8.3108800 47.4727600 359.60 69.0 5.00 4.20 38 77159FC9"
            ),
            id = BuildingMesh.key("ID_77159FC9-0000-0000-0000-000000000000")
        #expect(file.squares(of: [id, 1 << 16]) == [BridgeMouths.square(file.all[1].place): [0x77159FC9]])
    }

    /// In the app they are there as far as parapets are, also on a small phone, on which short bridges themselves are gone long before; and they go with their house.
    @MainActor @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) func theyAreSeenAsFarAsParapets() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device)),
            queue = try #require(device.makeCommandQueue()), t = BridgeTests.self
        let folder = FileManager.default.temporaryDirectory.appending(path: "bridge-mouths-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        // (a short bridge, as most of the covered ones: 30 m)
        let data = try t.file([BridgeTests.Piece(way: 3, line: [SIMD3(-15, 0, 530), SIMD3(15, 0, 530)])]),
            tile = LandTests.tile(
                4,
                low: 500,
                high: 540
            ) { _, _ in 520 }, id = "ID_00000007-0000-0000-0000-000000000000"
        let mouth = BridgeMouths.Mouth(
            place: t.frame.place(SIMD2(15, 0)),
            floor: 530,
            out: SIMD2(1, 0),
            wide: 5,
            left: 4,
            peak: 4,
            right: 4,
            apex: 0,
            through: 0,
            house: 7
        )
        let feed = TileFeed(folder: folder, fetch: { url in
            guard url.path.hasSuffix(".terrain") else { return (Data(), url.path.hasSuffix(".json") ? 200 : 404) }
            return (url.pathComponents.dropLast(2).last.flatMap(Int.init) ?? 99) <= 9 ? (tile, 200) : (Data(), 403)
        })
        let line = "\(mouth.place.longitude) \(mouth.place.latitude) 530 90 5 4 0 00000007"
        let ctx = WorldContext(gpu: gpu, feed: feed), land = LandPart(pictures: 24 << 20), bridges = BridgePart(
            file: { BridgeFile(data) },
            stands: { [] },
            openings: { BridgeMouths(line) }
        )
        try await land.build(gpu)
        ctx.ground = land
        try await bridges.build(gpu)
        /// The triangles of the bridges, as a small phone sees them from so many metres.
        func step(_ metres: Double, _ time: Double,
                  bridgesToo: Bool = true) async throws -> (triangles: Int, away: Double, short: Double)
        {
            feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            let size = CGSize(width: 375, height: 667), near = WorldFrame(
                MapCamera(middle: t.middle, zoom: 15, pitch: 60, bearing: 0, size: size),
                anchor: LocalFrame(t.middle),
                shift: 520,
                rise: 1,
                scale: 2,
                time: time,
                step: 0.02
            )
            let cam = MapCamera(
                middle: t.middle,
                zoom: 15 - log2(metres / simd_length(near.eye)),
                pitch: 60,
                bearing: 0,
                size: size
            ), f = WorldFrame(cam, anchor: LocalFrame(t.middle), shift: 520, rise: 1, scale: 2, time: time, step: 0.02)
            _ = land.prepare(f, ctx)
            if bridgesToo { _ = bridges.prepare(f, ctx) }
            let n = bridges.numbers.triangles
            cmd.commit(); await cmd.completed()
            return (
                n,
                simd_length(f.eye),
                GroundPages.distance(f, sharp: land.picture.sharp) / Double(1 << (BridgePart.level - 1)) + 300
            )
        }
        for i in 0 ..< 400 {
            _ = try await step(1500, 1 + Double(i) * 0.01, bridgesToo: false)
            if land.store.slots.keys.contains(where: { $0.level == 9 }), !land.store.isBusy,
               land.lastWishes.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        var time = 10.0
        /// … once all of it is made and there.
        func settled(_ metres: Double) async throws -> (triangles: Int, away: Double, short: Double) {
            for _ in 0 ..< 40 {
                _ = try await step(metres, time)
                time += 0.05
                for _ in 0 ..< 1000 where bridges.numbers.making > 0 { try await Task.sleep(for: .milliseconds(2)) }
            }
            return try await step(metres, time)
        }
        let there = try await settled(1600)
        #expect(there.short < 1300 && there.away > 1500 && there.triangles == 2, "\(there)")
        ctx.replace([id])
        let gone = try await settled(1600)
        #expect(gone.triangles == 0)
        ctx.replace([id], false)
        let back = try await step(1600, time)
        #expect(back.triangles == 2)
        let far = try await settled(2100)
        #expect(far.triangles == 0, "\(far)")
        feed.rest()
    }

    /// The old wooden bridge of Baden, as the app makes it: the edge between two squares runs over it, and each has the opening on its side.
    @Test func badensBridgeIsOpen() throws {
        let mouths = try #require(Self.whole), index = try #require(BridgeTests.whole),
            own = mouths.all.filter { $0.house == 0x77159FC9 }
        #expect(own.count == 2)
        for o in own {
            let key = BridgeMouths.square(o.place),
                m = BridgeMesh(index, key, isLong: true, mouths: mouths[key]) { _, _ in 350 }, at = LocalFrame(o.place)
            let c = m.vertices.filter { $0.tone == BridgeMesh.mouth }.map { at.metres(m.frame.place(SIMD2(
                Double($0.x),
                Double($0.y)
            ) * m.step)) }.filter { simd_length($0) < o.wide / 2 + 0.2 }
            // (in line with its wall, 5 cm before it)
            #expect(c.count == 4 && c.allSatisfy { abs(simd_dot($0, o.out) - BridgeMesh.before) < 0.05 }, "\(c)")
            #expect(m.low.z < o.floor && m.high.z > o.floor + 4)
        }
    }
}
