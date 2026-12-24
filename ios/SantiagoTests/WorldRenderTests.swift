// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// The world drawn into a picture: the shaders compile, and things are where the camera has them.
@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) struct WorldRenderTests {
    private func grid(_ picture: (WorldPicture) async throws -> Void) async throws {
        let p = await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))) {
            $0.add(GridPart(CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391), height: 540))
        }
        try await picture(try #require(p))
    }

    /// A mistake in a shader shows here, not on a phone: every part of the app's world is built.
    @Test func everyPartIsBuilt() async throws {
        let made = await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))) { WorldParts.add(to: $0) }
        let p = try #require(made)
        #expect(p.renderer.isBuilt && p.renderer.troubles == [])
    }

    /// Rails before decks, decks before the land; and a train does not climb onto a road's bridge.
    @MainActor @Test func aWayStandsOnRailsOnDecksOrOnTheLand() async throws {
        final class Over: WorldRails, WorldDecks {
            let railsVersion = 0
            func rail(at p: CLLocationCoordinate2D) -> (height: Double, before: Float)? { p.longitude < 7 ? (600, 2) : nil }
            func deck(at p: CLLocationCoordinate2D, toward: SIMD2<Double>, on way: WorldWay) -> (height: Double, before: Float)? { way == .road ? (580, 1) : nil }
        }
        let feed = TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world")), over = Over()
        let station = CLLocationCoordinate2D(latitude: 46.9, longitude: 6.9), valley = CLLocationCoordinate2D(latitude: 46.9, longitude: 7.1), ground = GridPart(valley, height: 540)
        let p = try #require(await WorldPicture(feed: feed) { $0.add(ground) }), world = p.renderer.context
        world.ground = ground
        func height(_ at: CLLocationCoordinate2D, _ way: WorldWay) -> Double? { world.way(at: at, toward: .zero, on: way)?.height }
        #expect(height(station, .rail) == 540 && height(valley, .road) == 540)
        (world.rails, world.decks) = (over, over)
        #expect(height(station, .rail) == 600 && height(station, .road) == 580 && height(station, .path) == 540)
        #expect(height(valley, .rail) == 540 && height(valley, .road) == 580)
    }

    /// The camera jumps 5 km on, up to a mountain or not: the place is in the middle of the screen in the next frame, and still when the land there is
    /// known finely. In the lowland the plane does not move at all.
    @MainActor @Test(arguments: [("Jungfraujoch", 46.5475, 7.985, 1800.0, 3440.0, 3466.0), ("Landwasser", 46.6808, 9.6757, 900, 1010, 1030), ("Zürich", 47.37, 8.542, 408, 408, 408)])
    func aJumpEndsInTheMiddle(name: String, lat: Double, lon: Double, before: Double, coarse: Double, fine: Double) async throws {
        final class Steps: WorldPart, WorldGround {
            let there: LocalFrame, before: Double, coarse: Double, fine: Double
            var isFine = false { didSet { version += 1 } }
            private(set) var version = 0
            init(_ there: CLLocationCoordinate2D, _ before: Double, _ coarse: Double, _ fine: Double) { (self.there, self.before, self.coarse, self.fine) = (LocalFrame(there), before, coarse, fine) }
            private func isThere(_ p: CLLocationCoordinate2D) -> Bool { simd_length(there.metres(p)) < 2500 }
            func height(at p: CLLocationCoordinate2D) -> Double? { isThere(p) ? (isFine ? fine : coarse) : before }
            func off(at p: CLLocationCoordinate2D) -> Double? { isThere(p) && !isFine ? abs(fine - coarse) : 0 }
            var heights: @Sendable (CLLocationCoordinate2D) -> Double? { { [before] _ in before } }
            var isThere: Bool { true }
            func bind(_ encoder: any MTLRenderCommandEncoder) {}
            func build(_ gpu: WorldGPU) async throws {}
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool { false }
            func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}
        }
        let place = CLLocationCoordinate2D(latitude: lat, longitude: lon), land = Steps(place, before, coarse, fine)
        let made = await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))) { $0.add(land) }, p = try #require(made)
        p.renderer.context.ground = land
        let from = p.camera(lat + 0.045, lon, 16, 60), to = p.camera(lat, lon, 16, 60)
        for _ in 0..<5 { await p.draw(from) }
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
        let c = try #require(device.makeCommandQueue()?.makeCommandBuffer()), e = try #require(c.makeComputeCommandEncoder())
        let out = try #require(device.makeBuffer(length: 64, options: .storageModeShared))
        var u = WorldUniforms(), p = WorldPlace(offset: .zero, scale: 1, rise: 9)
        (u.focal, u.rise) = (17, 5)
        e.setComputePipelineState(state)
        e.setBuffer(out, offset: 0, index: 0)
        e.setBytes(&u, length: MemoryLayout<WorldUniforms>.stride, index: 1)
        e.setBytes(&p, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        e.endEncoding()
        await withCheckedContinuation { done in c.addCompletedHandler { _ in done.resume() }; c.commit() }
        let v = out.contents().bindMemory(to: UInt32.self, capacity: 5)
        #expect((0..<5).map { Int(v[$0]) } == [MemoryLayout<WorldUniforms>.stride, MemoryLayout<WorldPlace>.stride, 17, 5, 9])
    }

    /// A red post of 100 m at the middle of the map stands on the middle of the screen, as tall as the camera says.
    @Test(arguments: [(60.0, 0.0), (35, 200)]) func thePostStandsWhereItShould(pitch: Double, bearing: Double) async throws {
        try await grid { p in
            let c = p.camera(46.9489, 7.4391, 16, pitch, bearing), out = await p.draw(c)
            #expect(out.error == nil && p.renderer.blend == 1)
            let f = try #require(p.renderer.frame), at = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
            @MainActor func red(_ height: Double) throws -> Bool { let v = p.colour(try #require(f.point(f.metres(at, height: 540 + height)))); return v.x > 0.4 && v.y < 0.3 && v.z < 0.3 }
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
            for _ in 0..<200 where arena.held > 0 { try await Task.sleep(for: .milliseconds(5)) }
            #expect(arena.held == 0 && arena.used == 0)
            // …and the world is there again in the next frame.
            #expect(await p.draw(c).error == nil)
        }
    }

    /// All of the world's memory is taken by one part that could do with less: another that finds no room is given some, soon after.
    @MainActor @Test func whoKeepsTheMostMakesRoom() async throws {
        final class Keeps: WorldPart {
            var slices: [WorldArena.Slice] = [], gpu: WorldGPU?, asked = 0
            func build(_ gpu: WorldGPU) async throws { self.gpu = gpu; while let s = gpu.arena.take(4 << 20) { slices.append(s) } }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool { false }
            func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}
            func makeRoom(_ bytes: Int) {
                asked += 1
                for s in slices.suffix(bytes / (4 << 20)) { gpu?.arena.give(s, after: gpu?.ring.frame ?? 0) }
                slices.removeLast(bytes / (4 << 20))
            }
        }
        final class Wants: WorldPart {
            var slice: WorldArena.Slice?
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool { slice = slice ?? w.gpu.arena.take(6 << 20); return false }
            func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}
        }
        let keeps = Keeps(), wants = Wants(), at = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let p = try #require(await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))) { $0.add(GridPart(at, height: 540)); $0.add(keeps); $0.add(wants) })
        let c = p.camera(at.latitude, at.longitude, 16, 60), arena = p.renderer.gpu.arena, all = keeps.slices.count
        #expect(all > 40 && arena.held <= arena.limit)
        await p.draw(c)
        #expect(wants.slice == nil && keeps.asked == 1 && keeps.slices.count == all - 4 && p.renderer.context.pause != nil)
        for _ in 0..<5 where wants.slice == nil { await p.draw(c) }
        #expect(wants.slice != nil && keeps.asked == 1 && arena.held <= arena.limit)
    }

    /// All there is is in the picture and nothing can be given back: on a map at rest it is asked for less and less often, and soon again once the map moves.
    @MainActor @Test func aFullMapComesToRest() async throws {
        final class Keeps: WorldPart {
            var slices: [WorldArena.Slice] = [], asked = 0
            func build(_ gpu: WorldGPU) async throws { while let s = gpu.arena.take(4 << 20) { slices.append(s) } }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool { false }
            func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}
            func makeRoom(_ bytes: Int) { asked += 1 }
        }
        final class Wants: WorldPart {
            var full = -Double.infinity, tries = 0
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
                guard f.time - full > w.gpu.arena.pause else { return false }
                tries += 1
                if w.gpu.arena.take(6 << 20) == nil { full = f.time }
                return false
            }
            func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}
        }
        let keeps = Keeps(), wants = Wants(), at = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let made = await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))) { $0.add(GridPart(at, height: 540)); $0.add(keeps); $0.add(wants) }
        let p = try #require(made), c = p.camera(at.latitude, at.longitude, 16, 60), arena = p.renderer.gpu.arena
        var wanted = true, frames = 0
        p.renderer.wantsFrame = { wanted = true }
        let began = ContinuousClock.now
        while began.duration(to: .now) < .seconds(3.5) { if wanted { wanted = false; frames += 1; await p.draw(c) } else { try await Task.sleep(for: .milliseconds(10)) } }
        #expect(frames <= 6 && wants.tries == 2 && keeps.asked == 2 && arena.pause == 4, "\(frames) frames, \(wants.tries) tries, \(arena.pause) s")
        await p.draw(p.camera(at.latitude + 0.001, at.longitude, 16, 60))
        #expect(arena.pause == WorldArena.soonest)
    }

    /// Too much for the chip's own memory: less is drawn, for a while with a copy outside; and it is said once, not for ever.
    @Test func aLostFrameTakesAStepDown() {
        var b = Budget()
        b.lost()
        #expect(b.step == 1)
        for _ in 0..<600 { b.frame(interval: 1 / 60, due: 1 / 60) }
        #expect(b.step == 1, "not back up within ten seconds")
        for _ in 0..<2400 { b.frame(interval: 1 / 60, due: 1 / 60) }
        #expect(b.step == 0)
    }

    @Test func flatThereIsNoWorld() async throws {
        try await grid { p in
            await p.draw(p.camera(46.9489, 7.4391, 16, 1))
            #expect(p.renderer.blend == 0 && p.colour(CGPoint(x: 100, y: 100)) == SIMD3(1, 0, 1))
        }
    }
}
