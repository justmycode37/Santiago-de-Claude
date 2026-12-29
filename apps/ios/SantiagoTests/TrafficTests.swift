// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// The vehicles as the world draws them: hidden where something is in front, and pale there.
@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) struct TrafficTests {
    private static let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)

    /// Coaches of 25 m from west to east, the first beginning at a place.
    private static func train(
        _ n: Int,
        east: Double,
        north: Double,
        sea: Double,
        colour: UInt32 = 0xE3000F,
        there: Double = 1,
        flags: UInt32 = 0
    ) -> [Traffic.Coach] {
        (0 ..< n).map { i in
            let x = Float(east + Double(i) * 25.9)
            var c = Traffic.Coach(
                rear: SIMD3(x, Float(north), Float(sea)),
                width: 3,
                front: SIMD3(x + 25, Float(north), Float(sea)),
                height: 4,
                colour: Traffic.colour(colour, there),
                flags: flags,
                before: 0.7
            )
            if i < n - 1 { c.link = 0.9 } else { c.flags |= Traffic.Coach.cabFront }
            if i == 0 { c.flags |= Traffic.Coach.cabRear }
            return c
        }
    }

    @Test func whatIsFurtherAwayComesFirst() {
        let t = Traffic()
        t.begin(round: Self.bern)
        t.add(Self.train(4, east: -50, north: 10, sea: 0))
        t.add(Self.train(3, east: 0, north: 200, sea: 0))
        var order: [Int] = []
        t.order(from: SIMD2(0, -100)) { n, c in #expect(n == order.count); order.append(c) }
        #expect(Set(order) == Set(0 ..< 7) && Set(order.prefix(3)) == [4, 5, 6])
        let away = order.suffix(4).map { abs(Double($0) * 25.9 - 50 + 12.5) }
        #expect(away == away.sorted(by: >))
        // one frame's are gone in the next
        t.begin(round: Self.bern)
        #expect(t.coaches.isEmpty && t.vehicles.isEmpty)
    }

    /// Up a mountain nothing is drawn out: each part and each gap is as long along the slope as it is in the plain, the parts join as before, and the middle one stays where it is.
    @Test func aSlopeMakesNothingLonger() {
        // (the slope gets steeper on the way: 0, 20, 45, 100 and 110 in a hundred)
        for slopes in [[0, 0, 0], [0.45], [1.1], [0, 0.2, 0.45, 1, 1.1], [-0.45, 0.45], [-1, -1, -1, -1]] as [[Float]] {
            var c = Self.train(slopes.count, east: 0, north: 5, sea: 0), sea: Float = 500
            for i in c.indices {
                if i > 0 { sea += (c[i].rear.x - c[i - 1].front.x) * slopes[i] }
                let rear = SIMD3(c[i].rear.x, 5, sea)
                sea += 25 * slopes[i]
                c[i].lies(from: rear, to: SIMD3(c[i].front.x, 5, sea))
            }
            let before = c, k = c.count / 2
            Traffic.closeUp(&c)
            for i in c.indices {
                #expect(
                    abs(simd_distance(c[i].rear, c[i].front) - 25) < 0.001 && c[i].width == 3 && c[i].height == 4,
                    "\(slopes) \(i)"
                )
                #expect(
                    simd_distance(simd_normalize(c[i].front - c[i].rear),
                                  simd_normalize(before[i].front - before[i].rear)) < 0.001,
                    "it lies as steep as before"
                )
                if i > 0 { #expect(abs(simd_distance(c[i - 1].front, c[i].rear) - 0.9) < 0.001, "\(slopes) \(i)") }
            }
            #expect(simd_distance(c[k].rear + c[k].front, before[k].rear + before[k].front) < 0.002)
            if slopes
                .allSatisfy({ $0 == 0 })
            {
                #expect(zip(c, before).allSatisfy { simd_distance($0.rear, $1.rear) < 0.001 && simd_distance(
                    $0.front,
                    $1.front
                ) < 0.001 })
            }
        }
        var none: [Traffic.Coach] = []
        Traffic.closeUp(&none)
        #expect(none.isEmpty)
    }

    /// Where the ground has a step between two cars, each stays on its own height, and as far from the next one as on a level way.
    @Test func aStepMovesNoCar() {
        for (slope, step) in [(0, 1.5), (0, -2), (0.45, 1.5), (0.45, -1.5)] as [(Float, Float)] {
            var c = Self.train(4, east: 0, north: 5, sea: 0)
            for i in c.indices {
                func sea(_ x: Float) -> Float {
                    500 + x * slope + (i >= 3 ? step : 0) + (i == 0 ? -step : 0)
                }
                c[i].lies(from: SIMD3(c[i].rear.x, 5, sea(c[i].rear.x)), to: SIMD3(c[i].front.x, 5, sea(c[i].front.x)))
            }
            let before = c, flat = 1 / (1 + slope * slope).squareRoot()
            Traffic.closeUp(&c)
            for i in 1 ..< 4 {
                let gap = c[i].rear - c[i - 1].front, was = before[i].rear - before[i - 1].front
                #expect(abs(gap.x - was.x * flat) < 0.001, "\(slope) \(step) \(i)")
                #expect(abs(gap.z - was.x * slope * flat - (i == 2 ? 0 : step)) < 0.001, "\(slope) \(step) \(i)")
            }
        }
    }

    /// The world is drawn for them only when there is something new to see.
    @Test func whatStandsStillAsksForNoFrame() {
        let t = Traffic(), part = TrafficPart()
        func hand(_ trains: [[Traffic.Coach]],
                  _ place: CLLocationCoordinate2D = Self.bern) -> Bool
        {
            t.begin(round: place); trains.forEach(
                t.add
            ); part
                .drive(t); return t.hasChanged
        }
        #expect(!hand([]) && !hand([]) && !part.isNew)
        let one = Self.train(4, east: 0, north: 0, sea: 540)
        #expect(hand([one]) && part.isNew)
        #expect(!hand([one]) && part.isNew, "no frame has shown it yet")
        #expect(hand([Self.train(4, east: 0.01, north: 0, sea: 540)]))
        #expect(hand([one], CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44)))
        #expect(hand([]) && !hand([]))
    }

    @Test func fromFurtherAwayTheyAreRougher() {
        let t = Traffic()
        t.begin(round: Self.bern)
        t.add(Self.train(4, east: 0, north: 900, sea: 0))
        t.add(Self.train(3, east: 0, north: 100, sea: 0))
        #expect(t.order(from: .zero, beyond: 500) { _, _ in } == 4 && t.order(from: .zero, beyond: 50) { _, _ in
        } == 7 && t.order(
            from: .zero,
            beyond: 2000
        ) { _, _ in } == 0)
        // (all of a big station twice, at its roughest)
        #expect(TrafficShader
            .triangles(TrafficShader.round) == 78 && 1500 * (TrafficShader.triangles(TrafficShader.rough) + 14) <=
            Budget.triangles.vehicles)
    }

    /// The shader reads what Swift writes.
    @Test func bothSidesAgreeOnAPart() async throws {
        let gpu = try #require(MTLCreateSystemDefaultDevice().flatMap { WorldGPU($0) })
        let l = try await gpu
            .library(TrafficShader
                .source +
                "\nkernel void size(device float* out [[buffer(0)]], const device Coach* c [[buffer(1)]]) { out[0] = sizeof(Coach); out[1] = c[1].height; out[2] = c[1].link; out[3] = c[1].doors[2]; }")
        let state = try await gpu.device.makeComputePipelineState(function: try #require(l.makeFunction(name: "size")))
        var two = [Traffic.Coach(), Traffic.Coach(height: 4, link: 0.9, doors: SIMD4(1, 2, 3, 4))]
        let c = try #require(gpu.device.makeCommandQueue()?.makeCommandBuffer()),
            e = try #require(c.makeComputeCommandEncoder()), out = try #require(gpu.device.makeBuffer(length: 16))
        e.setComputePipelineState(state)
        e.setBuffer(out, offset: 0, index: 0)
        e.setBytes(&two, length: 2 * MemoryLayout<Traffic.Coach>.stride, index: 1)
        e.dispatchThreadgroups(
            MTLSize(width: 1, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1)
        )
        e.endEncoding()
        await withCheckedContinuation { done in c.addCompletedHandler { _ in done.resume() }; c.commit() }
        let v = out.contents().bindMemory(to: Float.self, capacity: 4)
        #expect(Int(v[0]) == MemoryLayout<Traffic.Coach>.stride && v[1] == 4 && v[2] == 0.9 && v[3] == 3)
    }

    private static func saturation(_ c: SIMD3<Double>) -> Double {
        c.max() - c.min()
    }

    /// A post stands before a train: there the same train is seen, half of it, and no stronger where two lie behind each other. Beside it, it is all there, and nothing shines
    /// through between two coaches.
    @MainActor @Test(arguments: [false, true]) func behindAHouseItIsPale(isDark: Bool) async throws {
        let part = TrafficPart(), traffic = Traffic(), land = GridPart(Self.bern, height: 540)
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world")))
            {
                $0.add(land)
                $0.add(part)
            }
        let p = try #require(made), camera = p.camera(Self.bern.latitude, Self.bern.longitude, 18, 60)
        #expect(p.renderer.troubles == [])
        p.renderer.context.look = isDark ? .dark : .light
        part.blend = { 1 }
        func look(_ trains: [[Traffic.Coach]]) async {
            traffic.begin(round: Self.bern)
            trains.forEach(traffic.add)
            part.drive(traffic)
            for _ in 0 ..< 3 { await p.draw(camera) }
        }
        func colour(_ east: Double, _ north: Double, _ up: Double) throws -> SIMD3<Double> {
            let f = try #require(p.renderer.frame), m = LocalFrame(Self.bern).place(SIMD2(east, north))
            return p.colour(try #require(f.point(f.metres(m, height: 540 + up))))
        }
        await look([])
        let post = try colour(0, 12, 1), ground = try colour(-20, 12, 1)
        await look([Self.train(4, east: -51.8, north: 12, sea: 540)])
        let hidden = try colour(0, 12, 1), open = try colour(-20, 10.4, 1)
        #expect(Self.saturation(open) > 0.5 && simd_distance(open, ground) > 0.2)
        // half of the pixel is the post's, and the other half the train as it is there without the post
        land.hasPost = false
        await look([Self.train(4, east: -51.8, north: 12, sea: 540)])
        let free = try colour(0, 12, 1)
        land.hasPost = true
        #expect(
            simd_distance(hidden, post) > 0.03 && simd_distance(2 * hidden - post, free) < 0.03,
            "\(post) \(hidden) \(free)"
        )
        // where two coaches meet there is a joint, and no ground
        #expect(Self.saturation(try colour(-26.3, 10.4, 1)) > 0.25)
        await look([
            Self.train(4, east: -51.8, north: 12, sea: 540),
            Self.train(4, east: -51.8, north: 12.5, sea: 540),
            Self.train(4, east: -51.8, north: 13, sea: 540)
        ])
        #expect(simd_distance(try colour(0, 12, 1), hidden) < 0.06)
        // one that is only half there in the open (not heard of) is as strong as the others behind something, and nowhere stronger than in the open; with Increase Contrast the others are
        await look([Self.train(4, east: -51.8, north: 12, sea: 540, there: 0.5, flags: Traffic.Coach.faded)])
        let (halfHidden, half) = (try colour(0, 12, 1), try colour(-20, 10.4, 1))
        #expect(simd_distance(halfHidden, hidden) < 0.02 && simd_distance(half, open) > 0.1)
        p.renderer.context.look.strong = true
        await look([Self.train(4, east: -51.8, north: 12, sea: 540)])
        let strong = try colour(0, 12, 1)
        #expect(simd_distance(strong, post) > 1.2 * simd_distance(hidden, post))
        await look([Self.train(4, east: -51.8, north: 12, sea: 540, there: 0.5, flags: Traffic.Coach.faded)])
        #expect(simd_distance(try colour(0, 12, 1), hidden) < 0.02)
        // (one that steps back from another is as faint as in the open)
        await look([Self.train(4, east: -51.8, north: 12, sea: 540, there: 0.25, flags: Traffic.Coach.aside)])
        #expect(simd_distance(try colour(0, 12, 1), post) < 0.6 * simd_distance(hidden, post))
        p.renderer.context.look.strong = false
        if let folder = ProcessInfo.processInfo
            .environment["WORLD_PICTURES"] { p.write("\(folder)/traffic-\(isDark).png") }
    }

    /// Round a station that is looked into everything steps back, but not the train at the platform one looks at.
    @MainActor @Test(arguments: [false, true]) func onTheLevelThatIsOpenItIsClear(isDark: Bool) async throws {
        let part = TrafficPart(), traffic = Traffic()
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world")))
            { $0.add(GridPart(
                Self.bern,
                height: 540
            )); $0.add(part) }
        let p = try #require(made), camera = p.camera(Self.bern.latitude, Self.bern.longitude, 18, 60),
            d = MTLTextureDescriptor()
        #expect(p.renderer.troubles == [])
        p.renderer.context.look = isDark ? .dark : .light
        part.blend = { 1 }
        (d.textureType, d.pixelFormat, d.width, d.height, d.usage) = (.type2DArray, .r8Unorm, 1, 1, .shaderRead)
        let mask = try #require(MTLCreateSystemDefaultDevice()?.makeTexture(descriptor: d))
        func side(_ dim: Double?, isOn: Bool = false) async throws -> SIMD3<Double> {
            p.renderer.context.cut = dim.map { WorldCut(
                frame: LocalFrame(Self.bern),
                low: SIMD2(900, 900),
                size: SIMD2(1, 1),
                mask: mask,
                was: 0,
                now: 0,
                share: 1,
                tops: (nil, nil),
                dim: $0
            ) }
            traffic.begin(round: Self.bern)
            traffic.add(Self.train(4, east: -51.8, north: 12, sea: 540).map {
                var c = $0
                if isOn { (c.cut, c.clear) = (0, (1, 1)) }
                return c
            })
            part.drive(traffic)
            for _ in 0 ..< 3 { await p.draw(camera) }
            let f = try #require(p.renderer.frame)
            return p.colour(try #require(f.point(f.metres(LocalFrame(Self.bern).place(SIMD2(-20, 10.4)), height: 541))))
        }
        let ever = try await side(nil), pale = try await side(LevelPart.dim), clear = try await side(
            LevelPart.dim,
            isOn: true
        )
        #expect(
            simd_distance(clear, ever) < 0.02 && Self.saturation(pale) < 0.7 * Self.saturation(ever),
            "\(ever) \(pale) \(clear)"
        )
        // (what one shape is while it takes another's place is kept beside it)
        var c = Traffic.Coach(flags: Traffic.Coach.tail | 7 << 16)
        for mix: UInt32 in [0, 255, 128] {
            c
                .mix = mix; #expect(abs(Int(c.mix) - Int(mix)) < 3 && c.model == 6 && c.flags & 0x1ff == Traffic.Coach
                    .tail)
        }
        c.mix = 255
        #expect(c.mix == 255)
    }

    /// What the shader leaves of a train at the rim of an open level: all of it outside, none within, and in between softly, each pixel by itself, in the middle of a coach too. By the mask of that level and of no other: by another one's it is there where it must not be.
    @MainActor @Test func aTrainEndsAtTheRimOfItsLevel() async throws {
        let part = TrafficPart(), traffic = Traffic(), low = SIMD2(-100.0, -60), wide = 200, high = 120
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world")))
            { $0.add(GridPart(
                Self.bern,
                height: 540
            )); $0.add(part) }
        let p = try #require(made), camera = p.camera(Self.bern.latitude, Self.bern.longitude, 18, 60),
            d = MTLTextureDescriptor()
        part.blend = { 1 }
        (d.textureType, d.pixelFormat, d.width, d.height, d.arrayLength, d.usage) = (
            .type2DArray, .r8Unorm, wide, high, 3, .shaderRead
        )
        let mask = try #require(MTLCreateSystemDefaultDevice()?.makeTexture(descriptor: d))
        // (nothing; a pit east of the rim; another level's, west of it)
        let rim = 20.0
        for n in 0 ..< 3 {
            let row = (0 ..< wide).map { i in
                let inside = (low.x + Double(i) + 0.5 - rim) * (n == 1 ? 1 : -1)
                return n == 0 ? UInt8(0) : UInt8(max(0, min(255, 128 + 127 * inside / Double(LevelField.reach))))
            }
            mask.replace(
                region: MTLRegionMake2D(0, 0, wide, high), mipmapLevel: 0, slice: n,
                withBytes: (0 ..< high).flatMap { _ in row }, bytesPerRow: wide, bytesPerImage: wide * high
            )
        }
        let places = [-35.0, -20, 10, 16, 18.75, 21, 30, 40]
        /// The colours along its side.
        func side(_ level: (was: Int, now: Int, share: Double)?, isThere: Bool = true) async throws -> [SIMD3<Double>] {
            p.renderer.context.cut = level.map { WorldCut(
                frame: LocalFrame(Self.bern),
                low: low,
                size: SIMD2(Double(wide), Double(high)),
                mask: mask,
                was: $0.was,
                now: $0.now,
                share: $0.share,
                tops: (545, 545),
                dim: 0
            ) }
            traffic.begin(round: Self.bern)
            if isThere {
                traffic.add(Self.train(4, east: -51.8, north: 12, sea: 540).map { var c = $0; c.cut = 1; return c })
            }
            part.drive(traffic)
            for _ in 0 ..< 3 { await p.draw(camera) }
            let f = try #require(p.renderer.frame)
            return try places.map { x in
                // (a little of its side, not one pixel)
                let all = p.colours(try stride(from: -0.3, through: 0.3, by: 0.1).map { try #require(f.point(f.metres(
                    LocalFrame(Self.bern).place(SIMD2(x + $0, 10.4)),
                    height: 541
                ))) })
                return all.reduce(.zero, +) / Double(all.count)
            }
        }
        let empty = try await side(nil, isThere: false), full = try await side(nil)
        func there(_ level: (was: Int, now: Int, share: Double)) async throws -> [Double] {
            try await zip(side(level), zip(empty, full)).map { simd_distance($0, $1.0) / simd_distance($1.1, $1.0) }
        }
        #expect(zip(empty, full).allSatisfy { simd_distance($0, $1) > 0.2 })
        let own = try await there((0, 1, 1)), other = try await there((0, 2, 1)), half = try await there((0, 1, 0.5))
        #expect(
            own[...3].allSatisfy { $0 > 0.9 } && (0.15 ... 0.85).contains(own[4]) && own[5...].allSatisfy { $0 < 0.1 },
            "\(own)"
        )
        #expect(
            other[...3].allSatisfy { $0 < 0.1 } && other[6...].allSatisfy { $0 > 0.9 },
            "by another level's: \(other)"
        )
        #expect(
            half[...3].allSatisfy { $0 > 0.9 } && half[6...].allSatisfy { (0.25 ... 0.75).contains($0) },
            "half open: \(half)"
        )
    }

    /// The shade under a train lies on its tracks, on a map that lies nearly flat too: what is above a train in a tunnel or under a bridge has none of it.
    @MainActor @Test func aShadeStaysUnderItsTrainOnAFlatMap() async throws {
        let part = TrafficPart(), traffic = Traffic()
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world")))
            { $0.add(GridPart(
                Self.bern,
                height: 540
            )); $0.add(part) }
        let p = try #require(made), camera = p.camera(Self.bern.latitude, Self.bern.longitude, 20, 2.5)
        part.blend = { 1 }
        /// Beside the train, a little beyond its side.
        func beside(_ trains: [[Traffic.Coach]]) async throws -> [Double] {
            traffic.begin(round: Self.bern)
            trains.forEach(traffic.add)
            part.drive(traffic)
            for _ in 0 ..< 3 { await p.draw(camera) }
            let f = try #require(p.renderer.frame)
            return try [-8.0, -7, 7, 8].map { p.colour(try #require(f.point(f.metres(
                LocalFrame(Self.bern).place(SIMD2($0, 12 - 1.65)),
                height: 540
            )))).y }
        }
        func train(_ sea: Double) -> [Traffic.Coach] {
            Self.train(4, east: -51.8, north: 12, sea: sea)
        }
        let none = try await beside([]), under = try await beside([train(536)]), on = try await beside([train(540)])
        #expect(zip(none, under).allSatisfy { abs($0 - $1) < 0.01 }, "\(none) \(under)")
        #expect(zip(none, on).allSatisfy { $0 - $1 > 0.05 }, "\(none) \(on)")
    }

    /// Pale is what is hidden, and nothing else: one from the timetable only is as solid in the open as one with live data, and as pale as that behind a post.
    @MainActor @Test func withoutLiveDataItIsSolidInTheOpen() async throws {
        let part = TrafficPart(), traffic = Traffic()
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world")))
            {
                $0.add(GridPart(Self.bern, height: 540))
                $0.add(part)
            }
        let p = try #require(made), camera = p.camera(Self.bern.latitude, Self.bern.longitude, 18, 60)
        part.blend = { 1 }
        func colours(isLive: Bool, isStale: Bool = false) async throws -> (open: SIMD3<Double>, hidden: SIMD3<Double>) {
            let hop = VehicleHop(from: Self.bern, to: Self.bern, dep: 0, arr: 1, nextSeq: 1, way: nil, mode: .rail)
            let v = MapVehicle(
                id: "a",
                hop: hop,
                make: .of(mode: .rail, category: "IC", operator: "", name: "8"),
                line: ShownLine(category: "IC", number: "8"),
                headsign: "",
                live: isLive
            )
            let look = VehicleLook.inWorld(v, isAside: false, isStale: isStale)
            traffic.begin(round: Self.bern)
            traffic.add(Self.train(4, east: -51.8, north: 12, sea: 540, there: look.share, flags: look.flags))
            part.drive(traffic)
            for _ in 0 ..< 3 { await p.draw(camera) }
            func at(_ east: Double, _ north: Double) throws -> SIMD3<Double> {
                p.colour(try #require(p.renderer.frame.flatMap { f in f.point(f.metres(
                    LocalFrame(Self.bern).place(SIMD2(east, north)),
                    height: 541
                )) }))
            }
            return (try at(-20, 10.4), try at(0, 12))
        }
        let live = try await colours(isLive: true), planned = try await colours(isLive: false),
            unheard = try await colours(
                isLive: true,
                isStale: true
            )
        #expect(
            simd_distance(planned.open, live.open) < 0.02 && simd_distance(planned.hidden, live.hidden) < 0.02,
            "\(planned) \(live)"
        )
        #expect(Self.saturation(planned.open) > 0.5 && simd_distance(planned.open, planned.hidden) > 0.12, "\(planned)")
        // (while nothing is heard of any they fade, before they go)
        #expect(simd_distance(unheard.open, live.open) > 0.1 && simd_distance(unheard.hidden, live.hidden) < 0.02)
    }

    /// While the map is being tilted all heights grow together, or a house would come up through a tram that is there already.
    @MainActor @Test func itGrowsWithTheTown() async throws {
        let part = TrafficPart(), traffic = Traffic()
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world")))
            {
                $0.add(GridPart(Self.bern, height: 540))
                $0.add(part)
            }
        let p = try #require(made), camera = p.camera(Self.bern.latitude, Self.bern.longitude, 18, 7)
        part.blend = { 1 }
        // (as high as a house, for a few degrees to show it)
        func colours(_ coaches: [Traffic.Coach]) async throws -> (low: SIMD3<Double>, high: SIMD3<Double>) {
            traffic.begin(round: Self.bern)
            traffic.add(coaches)
            part.drive(traffic)
            for _ in 0 ..< 3 { await p.draw(camera) }
            let f = try #require(p.renderer.frame), place = LocalFrame(Self.bern).place(SIMD2(-18, 13))
            #expect(f.rise > 0.05 && f.rise < 0.6)
            func at(_ up: Double) throws -> SIMD3<Double> {
                p.colour(try #require(f.point(f.metres(
                    place,
                    height: 540 + up
                ))))
            }
            return (try at(34), try at(34 / f.rise))
        }
        let empty = try await colours([]), with = try await colours([Traffic.Coach(
            rear: SIMD3(-30, 12, 540),
            width: 3,
            front: SIMD3(-5, 12, 540),
            height: 40,
            colour: Traffic.colour(0xE3000F, 1)
        )])
        #expect(simd_distance(with.low, empty.low) > 0.2)
        #expect(simd_distance(with.high, empty.high) < 0.02, "as high as if all had grown already")
    }

    /// The big stations as the app has them, on a flat ground a little under their tracks.
    @MainActor private struct Station {
        let row: StationFile.Row, plan: WorldStationPlan, mesh: WorldStationMesh, part: StationPart,
            traffic = TrafficPart(), list = Traffic(), picture: WorldPicture

        /// - Parameters:
        ///   - at: the smallest one round a place, instead of the one of that name
        ///   - land: how high the ground is, instead of a little under its level
        ///   - off: how far off the land may be at a place
        init(
            _ name: String = "",
            at: CLLocationCoordinate2D? = nil,
            land: Double? = nil,
            off: ((CLLocationCoordinate2D) -> Double)? = nil
        ) async throws {
            let file =
                try StationFile(Data(contentsOf: RepoFiles.root
                        .appendingPathComponent("apps/ios/Santiago/Resources/Stations/stations.bin")))
            let round = at
                .map { at in
                    file.rows.indices.filter { LiveGeo.distM(file.rows[$0].place, at) < file.rows[$0].reach }
                        .min { file.rows[$0].reach < file.rows[$1].reach }
                }
            let i = try #require(try round ?? file.rows.indices.first { try file.plan($0).name == name }),
                row = file.rows[i]
            (self.row, plan, part) = (row, try file.plan(i), StationPart(file: { file }))
            mesh = WorldStationMesh(plan, reach: Float(row.reach))
            let made =
                await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                        .appending(path: "no-world")))
                { [
                    part,
                    traffic
                ] in
                    // (at a place the grid's post stands out of the picture; the stations' own tests keep the fields they were measured on: each has another colour)
                    let ground = GridPart(
                        at == nil ? row.place : row.frame.place(SIMD2(0, -900)),
                        height: land ?? row.level - 3
                    )
                    ground.isOff = off
                    $0.add(ground)
                    $0.add(part)
                    $0.add(traffic)
                }
            picture = try #require(made)
            #expect(picture.renderer.troubles == [])
            traffic.blend = { 1 }
        }

        /// A corner of its triangles, metres round it.
        func corner(_ k: Int) -> SIMD3<Double> {
            let v = mesh.vertices[Int(mesh.indices[k])]; return SIMD3(
                Double(v.x),
                Double(v.y),
                Double(v.z)
            ) * Double(mesh.step)
        }

        /// The colour at a point, seen from the south, with a coach round some place or without.
        func colour(_ at: SIMD3<Double>, pitch: Double, _ coach: Traffic.Coach?) async throws -> SIMD3<Double> {
            let place = row.frame.place(SIMD2(at.x, at.y)), camera = picture.camera(
                place.latitude,
                place.longitude,
                18.5,
                pitch
            )
            list.begin(round: place)
            if let coach { list.add([coach]) }
            traffic.drive(list)
            #expect(await picture.rest(camera, isStill: true) { part.numbers.standing > 0 && part.numbers.coming == 0 })
            for _ in 0 ..< 3 { await picture.draw(camera) }
            let f = try #require(picture.renderer.frame)
            return picture.colour(try #require(f.point(f.metres(place, height: row.level + at.z))))
        }
    }

    /// The tracks of a station count as nearer than they are, for the land not to come through: the train on them does by as much, and is seen down to its wheels.
    @MainActor @Test func onAStationsTrackItIsAllThere() async throws {
        let s = try await Station("Bern")
        // Places on its tracks with nothing else near them.
        let others = s.plan.platforms.flatMap { $0.rings.flatMap { $0 } } + s.plan.bodies.flatMap(\.points)
        let free = s.plan.tracks.filter { !$0.inStreet && !$0.onBridge }.compactMap { t -> SIMD3<Float>? in
            // (the ground of these pictures is flat, and at its ends a track fades out)
            t.line.dropFirst().dropLast().filter { p in abs(p.z) < 1.5 && others.allSatisfy { simd_distance(
                SIMD2($0.x, $0.y),
                SIMD2(p.x, p.y)
            ) > 30 } }
                .min { simd_length(SIMD2($0.x, $0.y)) < simd_length(SIMD2($1.x, $1.y)) }
        }
        let some = free.prefix(5)
        #expect(some.count == 5)
        var reds: [Double] = []
        for p in some {
            let rail = Double(p.z), place = s.row.frame.place(SIMD2(Double(p.x), Double(p.y)))
            let before = s.part.rail(at: place)?.before ?? 1.25, sea = Float(s.row.level + rail)
            // (30 cm over the rails, on the side that looks at us; the coach is measured from there)
            let at = SIMD3(Double(p.x), Double(p.y) - 1.5, rail + 0.3)
            let coach = Traffic.Coach(
                rear: SIMD3(-12, 1.5, sea),
                width: 3,
                front: SIMD3(12, 1.5, sea),
                height: 4,
                colour: Traffic.colour(0xE3000F, 1),
                before: before
            )
            let c = try await s.colour(at, pitch: 60, coach)
            if let folder = ProcessInfo.processInfo
                .environment["WORLD_PICTURES"] { s.picture.write("\(folder)/traffic-track-\(reds.count).png") }
            // (red, whatever the colour of the ground under it)
            reds.append(c.x - max(c.y, c.z))
        }
        #expect(reds.min()! > 0.35, "\(reds)")
    }

    /// Whichever of two stations is asked first; of tracks above each other only the first counts.
    @Test func ofTwoStationsTheLargerCounts() {
        func one(_ found: [(height: Double, before: Float)]) -> [Double] {
            StationPart.one(of: found).map { [
                $0.height,
                Double($0.before)
            ] } ?? []
        }
        #expect(one([]) == [])
        #expect(one([(430, 1.25)]) == [430, 1.25])
        #expect(one([(430, 1.25), (430.5, 4)]) == [430, 4])
        #expect(one([(430.5, 4), (430, 1.25)]) == [430.5, 4])
        #expect(one([(430, 1.25), (438, 4)]) == [430, 1.25])
    }

    /// Two stations that both draw one track, and places on it with nothing beside them, near enough from west to east to be seen from the side; where the file has the most of them.
    private static func twice(_ file: StationFile) throws
        -> (stations: (CLLocationCoordinate2D, CLLocationCoordinate2D), places: [(
            rear: CLLocationCoordinate2D,
            middle: CLLocationCoordinate2D,
            front: CLLocationCoordinate2D,
            height: Double
        )])?
    {
        var known: [Int: (plan: WorldStationPlan, rails: StationRails)] = [:], best: (
            Int,
            Int,
            [(
                rear: CLLocationCoordinate2D,
                middle: CLLocationCoordinate2D,
                front: CLLocationCoordinate2D,
                height: Double
            )]
        )?
        func station(_ i: Int) throws -> (plan: WorldStationPlan, rails: StationRails) {
            if let s = known[i] { return s }
            let plan = try file.plan(i), s = (
                plan,
                StationRails(plan.tracks, frame: file.rows[i].frame, level: file.rows[i].level)
            )
            known[i] = s
            return s
        }
        let order = file.rows.indices.sorted { file.rows[$0].place.latitude < file.rows[$1].place.latitude }
        for (n, a) in order.enumerated() {
            let A = file.rows[a]
            for b in order[(n + 1)...].prefix(while: { file.rows[$0].place.latitude - A.place.latitude < 0.01 }) {
                let B = file.rows[b], apart = LiveGeo.distM(A.place, B.place)
                guard apart > 40, apart < min(A.reach + B.reach, 400) else { continue }
                let (one, other) = (try station(a), try station(b)), away = B.frame.metres(A.place)
                // (what stands beside the tracks, round the first one's middle)
                func things(_ p: WorldStationPlan)
                    -> [SIMD2<Double>]
                {
                    (p.platforms.flatMap { $0.rings.flatMap { $0 } } + p.bodies.flatMap(\.points) + p.flights
                        .flatMap(\.line)).map { SIMD2(
                        Double($0.x),
                        Double($0.y)
                    ) }
                }
                let beside = things(one.plan) + things(other.plan).map { $0 - away }
                var places: [(
                    rear: CLLocationCoordinate2D,
                    middle: CLLocationCoordinate2D,
                    front: CLLocationCoordinate2D,
                    height: Double
                )] = []
                for t in one.plan.tracks where !t.inStreet { for (p, q) in zip(t.line, t.line.dropFirst()) {
                    let d = SIMD2(Double(q.x - p.x), Double(q.y - p.y)), length = simd_length(d), m = SIMD2(
                        Double(p.x + q.x),
                        Double(p.y + q.y)
                    ) / 2
                    guard length > 0, abs(d.x) > 0.85 * length,
                          beside.allSatisfy({ simd_distance($0, m) > 15 }) else { continue }
                    let u = d / length * (d.x < 0 ? -4.4 : 4.4), three = [m - u, m, m + u].map(A.frame.place)
                    guard three
                        .allSatisfy({ c in one.rails.height(at: c).flatMap { h in
                            other.rails.height(at: c).map { abs($0 - h) < 0.3 }
                        } == true }),
                        min(LiveGeo.distM(three[1], A.place), LiveGeo.distM(three[1], B.place)) > 15,
                        places.allSatisfy({ LiveGeo.distM(
                            $0.middle,
                            three[1]
                        ) > 5 }) else { continue }
                    places.append((three[0], three[1], three[2], one.rails.height(at: three[1])!))
                } }
                if places.count > best?.2.count ?? 0 { best = (a, b, places) }
            }
        }
        return best.map { ((file.rows[$0.0].place, file.rows[$0.1].place), $0.2) }
    }

    /// Stations beside each other both have the track between them, and each counts as nearer by as much as the land may be off at its own place: a car there does by the larger of both.
    @MainActor @Test(arguments: [
        true,
        false
    ]) func whereTwoStationsHaveATrackItIsAllThere(isSecond: Bool) async throws {
        let file =
            try StationFile(Data(contentsOf: RepoFiles.root
                    .appendingPathComponent("apps/ios/Santiago/Resources/Stations/stations.bin")))
        let found = try #require(try Self.twice(file)), isOff = isSecond ? found.stations.1 : found.stations.0
        // (nothing is off where the camera looks: the world waits for the land there)
        let s = try await Station(at: found.places[0].middle, land: found.places.map(\.height).min()! - 8) {
            LiveGeo.distM(
                $0,
                isOff
            ) < 5 ? 3 : 0
        }, frame = s.row.frame
        var reds: [Double] = []
        for (n, place) in found.places.prefix(3).enumerated() {
            #expect(await s.picture
                .rest(s.picture.camera(place.middle.latitude, place.middle.longitude, 18.5, 60)) {
                    s.part.drawn.count { $0.height(at: place.middle) != nil } == 2 && s.part.numbers.coming == 0
                })
            let (ra, rb, r) = (
                try #require(s.part.rail(at: place.rear)),
                try #require(s.part.rail(at: place.front)),
                try #require(s.part.rail(at: place.middle))
            ), middle = frame.metres(place.middle)
            #expect(r.before > 3.5, "1.3 times the 3 metres")
            let p = frame.metres(place.rear) - middle, q = frame.metres(place.front) - middle, right = SIMD2(
                q.y - p.y,
                p.x - q.x
            ) / simd_distance(p, q)
            let coach = Traffic.Coach(
                rear: SIMD3(Float(p.x), Float(p.y), Float(ra.height)),
                width: 2.2,
                front: SIMD3(Float(q.x), Float(q.y), Float(rb.height)),
                height: 3.4,
                colour: Traffic.colour(0xE3000F, 1),
                before: max(ra.before, rb.before)
            )
            // (40 cm over the rails, on the side that looks at us)
            let side = middle + right * 1.1, c = try await s.colour(
                SIMD3(side.x, side.y, r.height + 0.4 - s.row.level),
                pitch: 60,
                coach
            )
            if let folder = ProcessInfo.processInfo
                .environment["WORLD_PICTURES"] { s.picture.write("\(folder)/traffic-two-\(isSecond)-\(n).png") }
            reds.append(c.x - max(c.y, c.z))
        }
        #expect(reds.count == 3 && reds.min()! > 0.35, "\(reds)")
    }

    /// A platform's roof is a sheet through which a quarter of what is under it is seen: a train there is as pale as behind a wall.
    @MainActor @Test func underARoofItIsPale() async throws {
        let s = try await Station("Bern")
        // The largest flat pieces of such roofs.
        let roofs = stride(from: s.mesh.panes.lowerBound, to: s.mesh.panes.upperBound, by: 3).compactMap { k -> (
            at: SIMD3<Double>,
            size: Double
        )? in
            let (a, b, c) = (s.corner(k), s.corner(k + 1), s.corner(k + 2)), n = simd_cross(b - a, c - a),
                size = simd_length(n)
            return size > 0 && abs(n.z) / size > 0.95 ? ((a + b + c) / 3, size) : nil
        }.sorted { $0.size > $1.size }.prefix(5)
        #expect(roofs.count == 5)
        var gains: [Double] = [], strong: [Double] = []
        for (at, _) in roofs {
            // (what is seen through that point is a metre and a half further on)
            let sea = Float(s.row.level + at.z - 5.5), coach = Traffic.Coach(
                rear: SIMD3(-12, 1.5, sea),
                width: 3,
                front: SIMD3(12, 1.5, sea),
                height: 4,
                colour: Traffic.colour(0xE3000F, 1),
                before: 0.7
            )
            let roof = try await s.colour(at, pitch: 45, nil), alone = s.part.triangles, with = try await s.colour(
                at,
                pitch: 45,
                coach
            )
            // (the roofs are gone through once more for those under them, and only for them)
            #expect(s.part.triangles - alone == s.mesh.panes.count / 3)
            gains.append(Self.saturation(with) - Self.saturation(roof))
            s.picture.renderer.context.look.strong = true
            strong.append(Self.saturation(try await s.colour(at, pitch: 45, coach)) - Self.saturation(roof))
            s.picture.renderer.context.look.strong = false
            if let folder = ProcessInfo.processInfo
                .environment["WORLD_PICTURES"] { s.picture.write("\(folder)/traffic-roof-\(gains.count).png") }
        }
        // (red in the open has more than 0.6: half of that, and three quarters)
        #expect(
            gains.sorted()[2] > 0.15 && gains.sorted()[4] < 0.45 && strong.sorted()[2] > gains
                .sorted()[2] + 0.08 && strong.sorted()[4] < 0.65,
            "\(gains) \(strong)"
        )
    }
}
