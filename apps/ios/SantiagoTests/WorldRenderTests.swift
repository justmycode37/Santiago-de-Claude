// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// Rails in the west, a road's bridge everywhere.
@MainActor private final class Over: WorldRails, WorldDecks {
    let railsVersion = 0
    func rail(at p: CLLocationCoordinate2D) -> (height: Double, before: Float)? {
        p.longitude < 7 ? (600, 2) : nil
    }
    func deck(at p: CLLocationCoordinate2D, toward: SIMD2<Double>,
              on way: WorldWay) -> (height: Double, before: Float)?
    {
        way == .road ? (
            580,
            1
        ) : nil
    }
}

/// Land that is one height round a place, coarsely known at first, and another further away.
@MainActor private final class Steps: WorldPart, WorldGround {
    let there: LocalFrame, before: Double, coarse: Double, fine: Double
    var isFine = false { didSet { version += 1 } }
    private(set) var version = 0
    init(_ there: CLLocationCoordinate2D, _ before: Double, _ coarse: Double, _ fine: Double) {
        (
            self.there,
            self.before,
            self.coarse,
            self.fine
        ) = (LocalFrame(there), before, coarse, fine)
    }
    private func isThere(_ p: CLLocationCoordinate2D) -> Bool {
        simd_length(there.metres(p)) < 2500
    }
    func height(at p: CLLocationCoordinate2D) -> Double? {
        isThere(p) ? (isFine ? fine : coarse) : before
    }
    func off(at p: CLLocationCoordinate2D) -> Double? {
        isThere(p) && !isFine ? abs(fine - coarse) : 0
    }
    var heights: WorldHeights { WorldHeights { [before] _ in before } }
    var isThere: Bool { true }
    func bind(_ encoder: any MTLRenderCommandEncoder) {}
    func build(_ gpu: WorldGPU) async throws {}
    func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
        false
    }
    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}
}

/// Takes all memory there is, and gives it back when it is told to.
@MainActor private final class Hoard: WorldPart {
    private var slices: [WorldArena.Slice] = [], gpu: WorldGPU?
    var gives = false
    func build(_ gpu: WorldGPU) async throws {
        self.gpu = gpu; while let s = gpu.arena.take(4 << 20) { slices.append(s) }
    }
    func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
        false
    }
    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}
    func makeRoom(_ bytes: Int) {
        guard gives, let gpu else { return }
        for s in slices.suffix(8) { gpu.arena.give(s, after: gpu.ring.frame) }
        slices.removeLast(min(8, slices.count))
    }
}

/// The world drawn into a picture: the shaders compile, and things are where the camera has them.
@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) struct WorldRenderTests {
    private func grid(_ picture: (WorldPicture) async throws -> Void) async throws {
        let p =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world")))
            {
                $0.add(GridPart(CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391), height: 540))
            }
        try await picture(try #require(p))
    }

    /// A mistake in a shader shows here, not on a phone: every part of the app's world is built.
    @Test func everyPartIsBuilt() async throws {
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world"))) { WorldParts.add(to: $0) }
        let p = try #require(made)
        #expect(p.renderer.isBuilt && p.renderer.troubles == [])
    }

    /// No part waits for another to be built, and they are drawn in the order they were added in: a landmark comes before the houses it stands for.
    @MainActor @Test func partsAreBuiltAtOnceAndKeepTheirOrder() async throws {
        final class Waits: WorldPart {
            let name: String, others: Meeting
            init(_ name: String, _ others: Meeting) {
                (self.name, self.others) = (name, others)
            }
            func build(_ gpu: WorldGPU) async throws {
                await others.all(name)
            }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ e: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
        }
        /// Goes on once all have come, the last one first.
        final class Meeting {
            private var here: [CheckedContinuation<Void, Never>] = []
            func all(_ name: String) async {
                await withCheckedContinuation { here.append($0) }
            }
            var count: Int { here.count }
            func goOn(_ r: WorldRenderer) async {
                for (n, c) in here.reversed().enumerated() {
                    c.resume()
                    for _ in 0 ..< 5000 where r.parts.count <= n { try? await Task.sleep(for: .milliseconds(2)) }
                }
            }
        }
        let meeting = Meeting(), device = try #require(MTLCreateSystemDefaultDevice())
        let r = try #require(WorldRenderer(
            device: device,
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))
        ))
        for n in ["a", "b", "c"] { r.add(Waits(n, meeting)) }
        for _ in 0 ..< 2000 where meeting.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        try #require(meeting.count == 3, "each is being built while the others are")
        #expect(!r.isBuilt && r.parts.isEmpty)
        await meeting.goOn(r)
        for _ in 0 ..< 2000 where !r.isBuilt { try await Task.sleep(for: .milliseconds(5)) }
        #expect(r.parts.compactMap { ($0 as? Waits)?.name } == ["a", "b", "c"])
    }

    /// The bridges are known before the first frame with them, in which the ground comes first; until then its fine pages wait: they would be drawn twice.
    @MainActor @Test func theGroundWaitsForTheBridges() async throws {
        final class Late: WorldPart, WorldDecks {
            var go: CheckedContinuation<Void, Never>?, isBroken = false
            func build(_ gpu: WorldGPU) async throws {
                await withCheckedContinuation { go = $0 }; if isBroken { throw CocoaError(.featureUnsupported) }
            }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ e: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
            func deck(at p: CLLocationCoordinate2D, toward: SIMD2<Double>,
                      on way: WorldWay) -> (height: Double, before: Float)?
            {
                nil
            }
        }
        for isBroken in [false, true] {
            let device = try #require(MTLCreateSystemDefaultDevice()), late = Late()
            let r = try #require(WorldRenderer(
                device: device,
                feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))
            ))
            late.isBroken = isBroken
            r.add(late)
            #expect(r.context.awaitsDecks && r.context.decks == nil)
            for _ in 0 ..< 5000 where late.go == nil { try await Task.sleep(for: .milliseconds(2)) }
            late.go?.resume()
            for _ in 0 ..< 5000 where r.context.awaitsDecks { try await Task.sleep(for: .milliseconds(2)) }
            #expect(!r.context.awaitsDecks && (r.context.decks === late) == !isBroken)
        }
        let all = (14 ... 18).map { GroundPages.Wish(key: TileKey($0, 0, 0), rank: 0) }
        func levels(_ kind: GroundMaker.Kind, _ awaits: Bool) -> [Int] {
            GroundPicture.due(
                all,
                kind,
                awaitsDecks: awaits
            ).map { Int($0.key.level) }
        }
        #expect(levels(.map(dark: false, decks: true), true) == [14, 15, 16] && levels(
            .map(dark: false, decks: true),
            false
        ).count == 5 && levels(.photo, true).count == 5)
    }

    /// The stations and the stops have the same letters: they are drawn once.
    @MainActor @Test func theLettersAreDrawnOnce() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), alphabet = StationAlphabet()
        async let a: Void = alphabet.make(device), b: Void = alphabet.make(device)
        _ = await (a, b)
        #expect(alphabet.made == 1 && alphabet.picture != nil && alphabet.letters["Z"] != nil)
    }

    /// The stations and the stops are drawn with the same programs: they are made once.
    @MainActor @Test func theSameProgramIsMadeOnce() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        async let a = gpu.library(LineShader.source), b = gpu.library(LineShader.source)
        let (one, two) = try await (a, b)
        #expect(one === two)
        async let c = gpu.pipeline(one, "lineVertex", "lineFragment", blend: .over), d = gpu.pipeline(
            two,
            "lineVertex",
            "lineFragment",
            blend: .over
        )
        let (first, second) = try await (c, d)
        #expect(first === second && gpu.made == (1, 1))
        _ = try await gpu.pipeline(one, "lineVertex", "lineFragment")
        #expect(gpu.made == (1, 2), "without its blending it is another")
        _ = try await gpu.pipeline(one, "lineVertex", "lineFragment", isSilent: true)
        #expect(gpu.made == (1, 3), "and one that draws nothing, too")
    }

    /// Rails before decks, decks before the land; and a train does not climb onto a road's bridge.
    @MainActor @Test func aWayStandsOnRailsOnDecksOrOnTheLand() async throws {
        let feed = TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world")), over = Over()
        let station = CLLocationCoordinate2D(latitude: 46.9, longitude: 6.9), valley = CLLocationCoordinate2D(
            latitude: 46.9,
            longitude: 7.1
        ), ground = GridPart(valley, height: 540)
        let p = try #require(await WorldPicture(feed: feed) { $0.add(ground) }), world = p.renderer.context
        world.ground = ground
        func height(_ at: CLLocationCoordinate2D, _ way: WorldWay) -> Double? {
            world.way(
                at: at,
                toward: .zero,
                on: way
            )?.height
        }
        #expect(height(station, .rail) == 540 && height(valley, .road) == 540)
        (world.rails, world.decks) = (over, over)
        #expect(height(station, .rail) == 600 && height(station, .road) == 580 && height(station, .path) == 540)
        #expect(height(valley, .rail) == 540 && height(valley, .road) == 580)
    }

    /// The camera jumps 5 km on, up to a mountain or not: the place is in the middle of the screen in the next frame, and still when the land there is
    /// known finely. In the lowland the plane does not move at all.
    @MainActor @Test(arguments: [
        ("Jungfraujoch", 46.5475, 7.985, 1800.0, 3440.0, 3466.0),
        ("Landwasser", 46.6808, 9.6757, 900, 1010, 1030),
        ("Zürich", 47.37, 8.542, 408, 408, 408)
    ])
    func aJumpEndsInTheMiddle(
        name: String,
        lat: Double,
        lon: Double,
        before: Double,
        coarse: Double,
        fine: Double
    ) async throws {
        let place = CLLocationCoordinate2D(latitude: lat, longitude: lon), land = Steps(place, before, coarse, fine)
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world"))) { $0.add(land) }, p = try #require(made)
        p.renderer.context.ground = land
        let from = p.camera(lat + 0.045, lon, 16, 60), to = p.camera(lat, lon, 16, 60)
        for _ in 0 ..< 5 { await p.draw(from) }
        #expect(p.renderer.blend == 1 && p.renderer.frame?.shift == before)
        /// How far from the middle of the screen the place is, in points.
        func astray(_ height: Double) throws -> Double {
            let f = try #require(p.renderer.frame), at = try #require(f.point(f.metres(place, height: height)))
            return hypot(at.x - p.size.width / 2, at.y - p.size.height / 2)
        }
        p.renderer.fly(to: place, takes: 0)
        await p.draw(to)
        #expect(try astray(coarse) < 0.5 && p.renderer.frame?.shift == coarse)
        land.isFine = true
        await p.draw(to)
        let isThere = try await p.rest(to) { try astray(fine) < 0.5 }
        #expect(isThere, "\(name)")
        if before == fine { #expect(p.renderer.frame?.shift == before && p.renderer.raised == 0) }
    }

    /// The numbers in the shaders' own structures lie where Swift puts them.
    @Test func bothSidesAgreeOnTheLayout() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let l = try await device.makeLibrary(source: WorldShaders.common + """
        kernel void sizes(device uint* out [[buffer(0)]], constant World& w [[buffer(1)]], constant Place& p [[buffer(2)]]) {
            out[0] = sizeof(World); out[1] = sizeof(Place); out[2] = uint(w.focal); out[3] = uint(w.rise); out[4] = uint(p.rise);
        }
        """, options: nil)
        let state = try await device.makeComputePipelineState(function: try #require(l.makeFunction(name: "sizes")))
        let c = try #require(device.makeCommandQueue()?.makeCommandBuffer()),
            e = try #require(c.makeComputeCommandEncoder())
        let out = try #require(device.makeBuffer(length: 64, options: .storageModeShared))
        var u = WorldUniforms(), p = WorldPlace(offset: .zero, scale: 1, rise: 9)
        (u.focal, u.rise) = (17, 5)
        e.setComputePipelineState(state)
        e.setBuffer(out, offset: 0, index: 0)
        e.setBytes(&u, length: MemoryLayout<WorldUniforms>.stride, index: 1)
        e.setBytes(&p, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.dispatchThreadgroups(
            MTLSize(width: 1, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1)
        )
        e.endEncoding()
        await withCheckedContinuation { done in c.addCompletedHandler { _ in done.resume() }; c.commit() }
        let v = out.contents().bindMemory(to: UInt32.self, capacity: 5)
        #expect((0 ..< 5).map { Int(v[$0]) } == [
            MemoryLayout<WorldUniforms>.stride,
            MemoryLayout<WorldPlace>.stride,
            17,
            5,
            9
        ])
    }

    /// Land is drawn in triangles of up to 26 km: on a map that lies nearly flat their corners may be beside the eye or behind it, and what is between them has its right depth all the same.
    @Test(arguments: [2.01, 2.5, 2.76, 3]) func aLargeTriangleKeepsItsDepthOnAFlatMap(pitch: Double) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let l = try await device.makeLibrary(
            source: WorldShaders
                .common +
                "kernel void clips(device float4* out [[buffer(0)]], constant World& w [[buffer(1)]], constant float4* p [[buffer(2)]], uint i [[thread_position_in_grid]]) { out[i] = clipOf(w, p[i].xyz); }",
            options: nil
        )
        let state = try await device.makeComputePipelineState(function: try #require(l.makeFunction(name: "clips")))
        let place = CLLocationCoordinate2D(latitude: 46.6, longitude: 8), camera = MapCamera(
            middle: place,
            zoom: 15.5,
            pitch: pitch,
            bearing: 0,
            size: CGSize(width: 402, height: 874)
        )
        let f = WorldFrame(camera, anchor: LocalFrame(place), shift: 600), eye = SIMD3<Float>(f.eye)
        func at(_ x: Float, _ y: Float, _ height: Float) -> SIMD4<Float> {
            SIMD4(
                SIMD3(x, y, height * Float(f.order)) - eye,
                1
            )
        }
        // Corners: far in the south and high, where the eye's own plane cuts the land; the middle of the picture lies between them. Then a place of 10 m and one of the ground, seen in one pixel.
        let corners = [at(-9000, -16_000, 1500), at(9000, -16_000, 1500), at(0, 16_000, 0)], p = corners + [
            (corners[0] + corners[1]) / 4 + corners[2] / 2,
            at(20, 30, 10),
            at(20, 30, 0),
            at(300, 500, 1500)
        ]
        var u = WorldUniforms()
        (u.clip, u.eyeHeight, u.rise) = (f.clip, Float(f.eye.z), Float(f.rise))
        let c = try #require(device.makeCommandQueue()?.makeCommandBuffer()),
            e = try #require(c.makeComputeCommandEncoder()), out = try #require(device.makeBuffer(
                length: p.count * 16,
                options: .storageModeShared
            ))
        e.setComputePipelineState(state)
        e.setBuffer(out, offset: 0, index: 0)
        e.setBytes(&u, length: MemoryLayout<WorldUniforms>.stride, index: 1)
        e.setBytes(p, length: p.count * 16, index: 2)
        e.dispatchThreads(
            MTLSize(width: p.count, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1)
        )
        e.endEncoding()
        await withCheckedContinuation { done in c.addCompletedHandler { _ in done.resume() }; c.commit() }
        let v = (0 ..< p.count).map { out.contents().bindMemory(to: SIMD4<Float>.self, capacity: p.count)[$0] },
            between = (v[0] + v[1]) / 4 + v[2] / 2
        #expect(f.rise < WorldFrame.least || pitch > 2.7)
        // On the screen a height of 1500 m is where the camera sees it, and not where a hundredth of it would be.
        let seen = CGPoint(x: Double(v[6].x / v[6].w + 1) / 2 * 402, y: Double(1 - v[6].y / v[6].w) / 2 * 874),
            high = f.anchor.place(SIMD2(
                300,
                500
            )), there = try #require(f.point(f.metres(high, height: 2100)))
        #expect(hypot(seen.x - there.x, seen.y - there.y) < 0.05, "\(seen) \(there)")
        // The graphics chip mixes the corners: that is what the middle has itself.
        #expect(
            abs(between.z - v[3].z) < 0.002 * abs(v[3].z) && abs(between.w - v[3].w) < 0.002 * v[3].w,
            "\(between) \(v[3])"
        )
        // What is 10 m higher is nearer, by 10 m of those heights.
        let nearer = (v[4].z / v[4].w) / (v[5].z / v[5].w) - 1, right = 10 * Float(f.order) / Float(f.eye.z)
        #expect(abs(nearer / right - 1) < 0.1, "\(nearer) \(right)")
    }

    /// A red post of 100 m at the middle of the map stands on the middle of the screen, as tall as the camera says.
    @Test(arguments: [(60.0, 0.0), (35, 200)]) func thePostStandsWhereItShould(
        pitch: Double,
        bearing: Double
    ) async throws {
        try await grid { p in
            let c = p.camera(46.9489, 7.4391, 16, pitch, bearing), out = await p.draw(c)
            #expect(out.error == nil && p.renderer.blend == 1)
            let f = try #require(p.renderer.frame), at = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
            @MainActor func red(_ height: Double) throws -> Bool {
                let v = p.colour(try #require(f.point(f.metres(
                    at,
                    height: 540 + height
                )))); return v.x > 0.4 && v.y < 0.3 && v.z < 0.3
            }
            #expect(try red(3) && red(50) && red(96) && !red(108))
        }
    }

    /// What a frame on its way still reads is free after it, and then the memory goes back to the system: blocks nothing is in any more, and the pictures it draws into.
    @MainActor @Test func aWarningGivesMemoryBack() async throws {
        try await grid { @MainActor p in
            let c = p.camera(46.9489, 7.4391, 16, 60), arena = p.renderer.gpu.arena
            await p.draw(c)
            let slice = try #require(arena.take(1 << 20)), held = arena.held
            // (given back in the frame that is not even begun yet: nothing may take it before that one is done)
            arena.give(slice, after: p.renderer.gpu.ring.frame + 1)
            p.renderer.shrink()
            #expect(arena.held == held && arena.used >= 1 << 20)
            await p.draw(c)
            p.renderer.shrink()
            for _ in 0 ..< 200 where arena.held > 0 { try await Task.sleep(for: .milliseconds(5)) }
            #expect(arena.held == 0 && arena.used == 0)
            // …and the world is there again in the next frame.
            #expect(await p.draw(c).error == nil)
        }
    }

    /// All of the world's memory is taken by one part that could do with less: another that finds no room is given some, soon after.
    @MainActor @Test func whoKeepsTheMostMakesRoom() async throws {
        final class Keeps: WorldPart {
            var slices: [WorldArena.Slice] = [], gpu: WorldGPU?, asked = 0
            func build(_ gpu: WorldGPU) async throws {
                self.gpu = gpu; while let s = gpu.arena.take(4 << 20) { slices.append(s) }
            }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ e: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
            func makeRoom(_ bytes: Int) {
                asked += 1
                for s in slices.suffix(bytes / (4 << 20)) { gpu?.arena.give(s, after: gpu?.ring.frame ?? 0) }
                slices.removeLast(bytes / (4 << 20))
            }
        }
        final class Wants: WorldPart {
            var slice: WorldArena.Slice?
            func prepare(_ f: WorldFrame,
                         _ w: WorldContext) -> Bool
            {
                slice = slice ?? w.gpu.arena.take(6 << 20); return false
            }
            func encode(
                _ pass: WorldPass,
                _ e: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
        }
        let keeps = Keeps(), wants = Wants(), at = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let p =
            try #require(await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world")))
            { $0.add(GridPart(
                at,
                height: 540
            )); $0.add(keeps); $0.add(wants) })
        let c = p.camera(at.latitude, at.longitude, 16, 60), arena = p.renderer.gpu.arena, all = keeps.slices.count
        #expect(all > 40 && arena.held <= arena.limit)
        await p.draw(c)
        #expect(wants.slice == nil && keeps.asked == 1 && keeps.slices.count == all - 4 && p.renderer.context
            .pause != nil)
        for _ in 0 ..< 5 where wants.slice == nil { await p.draw(c) }
        #expect(wants.slice != nil && keeps.asked == 1 && arena.held <= arena.limit)
    }

    /// All there is is in the picture and nothing can be given back: on a map at rest it is asked for less and less often, and soon again once the map moves.
    @MainActor @Test func aFullMapComesToRest() async throws {
        final class Keeps: WorldPart {
            var slices: [WorldArena.Slice] = [], asked = 0
            func build(_ gpu: WorldGPU) async throws {
                while let s = gpu.arena.take(4 << 20) { slices.append(s) }
            }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ e: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
            func makeRoom(_ bytes: Int) {
                asked += 1
            }
        }
        final class Wants: WorldPart {
            var full = -Double.infinity, tries = 0
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
                guard f.time - full > w.gpu.arena.pause else { return false }
                tries += 1
                if w.gpu.arena.take(6 << 20) == nil { full = f.time }
                return false
            }
            func encode(
                _ pass: WorldPass,
                _ e: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
        }
        let keeps = Keeps(), wants = Wants(), at = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world")))
            { $0.add(GridPart(
                at,
                height: 540
            )); $0.add(keeps); $0.add(wants) }
        let p = try #require(made), c = p.camera(at.latitude, at.longitude, 16, 60), arena = p.renderer.gpu.arena
        var wanted = true, frames = 0
        p.renderer.wantsFrame = { wanted = true }
        let began = ContinuousClock.now
        while wants.tries < 2,
              began
                  .duration(to: .now) <
                  .seconds(30)
        {
            if wanted { wanted = false; frames += 1; await p.draw(c) }
            else { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(
            frames <= 6 && wants.tries == 2 && keeps.asked == 2 && arena.pause == 4 && began
                .duration(to: .now) > .seconds(2),
            "\(frames) frames, \(wants.tries) tries, \(arena.pause) s"
        )
        await p.draw(p.camera(at.latitude + 0.001, at.longitude, 16, 60))
        #expect(arena.pause == WorldArena.soonest)
    }

    /// Town, flat map, and then the 3D button on a mountain: the world comes in at the mountain's height.
    @MainActor @Test func tiltingElsewhereStartsAtThatLand() async throws {
        let place = CLLocationCoordinate2D(latitude: 46.5475, longitude: 7.985), land = Steps(place, 500, 3440, 3466)
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world"))) { $0.add(land) }, p = try #require(made)
        for _ in 0 ..< 5 { await p.draw(p.camera(46.5925, 7.985, 16, 60)) }
        #expect(p.renderer.blend == 1 && p.renderer.frame?.shift == 500)
        for _ in 0 ..< 9 where p.renderer.blend > 0 { await p.draw(p.camera(46.5925, 7.985, 16, 0)) }
        await p.draw(p.camera(46.5475, 7.985, 16, 0))
        #expect(p.renderer.blend == 0)
        p.renderer.fly(to: place, takes: 0.8)
        await p.draw(p.camera(46.5475, 7.985, 16, 12))
        #expect(p.renderer.frame?.shift == 3440)
        land.isFine = true
        let isThere = await p
            .rest(p.camera(46.5475, 7.985, 16, 60)) { abs((p.renderer.frame?.shift ?? 0) - 3466) < 0.1 }
        #expect(isThere)
    }

    /// No room for a real tile of land and one of houses: on a map that stands still both come once there is some. Flat, after a while, nothing of them is kept.
    @MainActor @Test func realPartsComeOnceThereIsRoom() async throws {
        let cell = BuildingCell(BuildingSets.built.sets[0], 1320, 1630),
            houses = try Data(contentsOf: RepoFiles.root
                .appendingPathComponent("shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm"))
        let ground = LandTests.tile(4, low: 200, high: 340) { _, _ in 300 },
            folder = FileManager.default.temporaryDirectory.appending(path: "room-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(folder: folder, fetch: { url in
            if url.path
                .hasSuffix(".terrain")
            {
                return (url.pathComponents.dropLast(2).last.flatMap { Int($0) } ?? 99) <= 12 ? (
                    ground,
                    200
                ) : (Data(), 403)
            }
            if url.path.hasSuffix("/1320/1630.b3dm") { return (houses, 200) }
            return url.path.hasSuffix(".b3dm") ? (Data(), 404) : (Data(), 200)
        })
        let hoard = Hoard(), land = LandPart(pictures: 24 << 20), buildings = BuildingPart(sets: .built)
        let made = await WorldPicture(feed: feed) { $0.add(hoard); $0.add(land); $0.add(buildings) },
            p = try #require(made)
        #expect(p.renderer.troubles == [])
        let c = p.camera(cell.middle.latitude, cell.middle.longitude, 16, 60), arena = p.renderer.gpu.arena
        var wanted = true
        p.renderer.wantsFrame = { wanted = true }
        func look(_ seconds: Double, until isDone: () -> Bool) async throws {
            let began = ContinuousClock.now
            while !isDone(),
                  began
                      .duration(to: .now) <
                      .seconds(seconds)
            {
                if wanted { wanted = false; await p.draw(c) } else { try await Task.sleep(for: .milliseconds(5)) }
            }
        }
        try await look(20) { land.store.full > -.infinity }
        #expect(land.store.full > -.infinity && !land.isThere)
        hoard.gives = true
        try await look(40) { land.isThere && buildings.numbers.bytes > 0 }
        #expect(land.isThere && buildings.numbers.bytes > 0, "\(land.numbers) \(buildings.numbers) \(arena.pause)")
        for _ in 0 ..< 9 where p.renderer.blend > 0 { await p.draw(p.camera(
            cell.middle.latitude,
            cell.middle.longitude,
            16,
            0
        )) }
        p.renderer.shrink()
        #expect(p.renderer.blend == 0 && buildings.numbers.bytes == 0 && land.store.slots.keys
            .allSatisfy { $0.level <= LandSource.inside } && land.store.height(at: cell.middle) != nil)
        wanted = true
        try await look(20) { buildings.numbers.bytes > 0 }
        #expect(buildings.numbers.bytes > 0, "and they are there again")
    }

    /// Roofs on posts are drawn once more for what stands under them, and only while there is a vehicle.
    @MainActor @Test func openRoofsAreDrawnOnceMoreForVehiclesOnly() async throws {
        let cell = BuildingCell(BuildingSets.built.sets[0], 1320, 1630),
            houses = try Data(contentsOf: RepoFiles.root
                .appendingPathComponent("shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm"))
        let folder = FileManager.default.temporaryDirectory.appending(path: "roofs-\(UUID())"),
            buildings = BuildingPart(sets: .built)
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(
            folder: folder,
            fetch: { url in url.path.hasSuffix("/1320/1630.b3dm") ? (houses, 200) : url.path.hasSuffix(".b3dm") ? (
                Data(),
                404
            ) : (Data(), 200) }
        )
        let made = await WorldPicture(feed: feed) { $0.add(GridPart(cell.middle, height: 540)); $0.add(buildings) },
            p = try #require(made)
        let c = p.camera(cell.middle.latitude, cell.middle.longitude, 16, 60), world = p.renderer.context
        func triangles(_ vehicles: Int) async -> Int {
            world.vehicles = vehicles
            var last = -1
            // (until the houses have the level they keep)
            for _ in 0 ..< 50 where last != world.triangles { last = world.triangles; await p.draw(c) }
            return world.triangles
        }
        let isThere = await p.rest(c) { buildings.numbers.drawn > 0 && world.triangles > 0 }
        #expect(isThere, "\(buildings.numbers), \(world.triangles) triangles, \(p.renderer.troubles)")
        try #require(buildings.store.cells.values.contains { $0.canopies.contains(true) })
        let without = await triangles(0), with = await triangles(1)
        #expect(with > without && with <= 2 * without, "\(without), \(with)")
        #expect(await triangles(0) == without)
    }

    /// On a map that lies flat a roof is still above the floor of its house: else all of the old town of Bern flickered, best seen in dark, while 3D was left.
    @MainActor @Test func aRoofStaysOverItsFloorOnAFlatMap() async throws {
        let cell = BuildingCell(BuildingSets.built.sets[0], 1320, 1630),
            houses = try Data(contentsOf: RepoFiles.root
                .appendingPathComponent("shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm"))
        let folder = FileManager.default.temporaryDirectory.appending(path: "floors-\(UUID())"),
            buildings = BuildingPart(sets: .built)
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(
            folder: folder,
            fetch: { url in url.path.hasSuffix("/1320/1630.b3dm") ? (houses, 200) : url.path.hasSuffix(".b3dm") ? (
                Data(),
                404
            ) : (Data(), 200) }
        )
        let made = await WorldPicture(feed: feed) { $0.add(GridPart(cell.middle, height: 540)); $0.add(buildings) },
            p = try #require(made), world = p.renderer.context
        world.look = .dark
        func camera(_ pitch: Double) -> MapCamera {
            p.camera(cell.middle.latitude, cell.middle.longitude, 16, pitch)
        }
        var points: [CGPoint] = []
        for x in stride(from: 8.0, to: 394, by: 4) { for y in stride(from: 8.0, to: 866, by: 4) { for (a, b) in [
            (0.0, 0.0),
            (3, 0),
            (-3, 0),
            (0, 3),
            (0, -3)
        ] { points.append(CGPoint(x: x + a, y: y + b)) } } }
        #expect(await p.rest(camera(3.5), isStill: true) { buildings.numbers.drawn > 0 && world.triangles > 0 })
        let tilted = p.colours(points).map(\.y)
        #expect(await p.rest(camera(WorldFrame.flat + 0.01), isStill: true) { buildings.numbers.drawn > 0 })
        let flat = p.colours(points).map(\.y)
        // Tilted a little more the heights are clear: where that picture has one colour all round a point, the flat one has the same.
        let even = stride(from: 0, to: points.count, by: 5)
            .filter { i in (1 ..< 5).allSatisfy { abs(tilted[i + $0] - tilted[i]) < 0.01 } },
            wrong = even.count { abs(flat[$0] - tilted[$0]) > 0.02 }
        #expect(even.count > 5000 && Double(wrong) < Double(even.count) * 0.005, "\(wrong) of \(even.count)")
    }

    /// Too much for the chip's own memory: less is drawn, for a while with a copy outside; and it is said once, not for ever.
    @Test func aLostFrameTakesAStepDown() {
        var b = Budget()
        b.lost()
        #expect(b.step == 1)
        for _ in 0 ..< 600 { b.frame(interval: 1 / 60, due: 1 / 60) }
        #expect(b.step == 1, "not back up within ten seconds")
        for _ in 0 ..< 2400 { b.frame(interval: 1 / 60, due: 1 / 60) }
        #expect(b.step == 0)
    }

    @Test func flatThereIsNoWorld() async throws {
        try await grid { p in
            await p.draw(p.camera(46.9489, 7.4391, 16, 1))
            #expect(p.renderer.blend == 0 && p.colour(CGPoint(x: 100, y: 100)) == SIMD3(1, 0, 1))
        }
    }
}
