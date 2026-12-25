// LOGIC_TEST
import Foundation
import Metal
import Testing
@testable import Santiago

/// What of the world stays while the map sleeps.
@MainActor @Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) struct WorldSleepTests {
    private var feed: TileFeed { TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "sleep-\(UUID())"), fetch: { _ in (Data(), 404) }) }

    /// Keeps what it was given as the real ones do: all of it goes when nobody is to see it.
    private final class Loads: WorldPart {
        var isReady = false, has = true
        private weak var world: WorldContext?
        func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool { self.world = world; return false }
        func encode(_ pass: WorldPass, _ encoder: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}
        func shrink() { if world?.isSeen == false { has = false } }
    }

    private func world(_ part: Loads, on ground: GridPart? = nil) async throws -> WorldPicture {
        let ground = ground ?? GridPart(.init(latitude: 46.6, longitude: 7.9)), made = await WorldPicture(feed: feed) { $0.add(ground); $0.add(part) }
        let p = try #require(made)
        (p.renderer.fades, p.renderer.entry.waits, p.renderer.entry.most) = (true, 1000, 1000)
        return p
    }

    /// Once it has come in with everything it is there in the first frame after its sleep.
    @Test func whatWasMadeIsThereInTheFirstFrame() async throws {
        let part = Loads(), p = try await world(part), r = p.renderer, camera = p.camera(46.6, 7.9, 15, 50)
        await p.draw(camera)
        #expect(r.blend < 1, "the houses are missing")
        part.isReady = true
        #expect(await p.rest(camera, within: 60) { r.blend == 1 })
        r.sleep()
        await p.draw(camera)
        #expect(r.blend == 1 && r.context.isSeen && part.has)
    }

    /// With the flat map's picture on the land it is shown while the ground's own pictures are still to come, and after a sleep it is there again at once as it was.
    @Test func theFlatMapsPictureOnTheLandIsEnough() async throws {
        let part = Loads(), ground = GridPart(.init(latitude: 46.6, longitude: 7.9)), p = try await world(part, on: ground), r = p.renderer, camera = p.camera(46.6, 7.9, 15, 50)
        part.isReady = true
        for few in [GroundPictures.few, .most] {
            ground.pictures = few
            #expect(await p.rest(camera, within: 60) { r.blend == 1 && r.frame?.rise == WorldFrame.rise(pitch: 50) && !r.context.feed.isBusy }, "it is shown")
        }
        r.sleep()
        await p.draw(camera)
        #expect(r.blend == 1 && part.has)
    }

    /// Opened and left before it had come in: what has come so far is not thrown away.
    @Test func whatHasComeStaysOverItsSleep() async throws {
        let part = Loads(), p = try await world(part), r = p.renderer
        await p.draw(p.camera(46.6, 7.9, 15, 50))
        r.sleep()
        #expect(part.has && !r.context.isSeen)
        await p.draw(p.camera(46.6, 7.9, 15, 0))
        r.sleep()
        #expect(!part.has, "nobody is to see it")
    }

    /// The map needs it no more, but its parts are being built still: that ends, and nothing of it stays.
    @Test func aWorldNobodyNeedsDoesNotStay() async throws {
        final class Steps: WorldPart {
            static var begun = 0, stops = false
            func build(_ gpu: WorldGPU) async throws {
                Self.begun += 1
                // (one program after another)
                while !Self.stops { _ = try await gpu.library(WorldShaders.compose); try? await Task.sleep(for: .milliseconds(2)) }
            }
            func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool { false }
            func encode(_ pass: WorldPass, _ encoder: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}
        }
        weak var gone: WorldRenderer?
        do {
            let device = try #require(MTLCreateSystemDefaultDevice()), r = try #require(WorldRenderer(device: device, feed: feed))
            gone = r
            r.add(Steps())
            for _ in 0..<5000 where Steps.begun == 0 { try await Task.sleep(for: .milliseconds(2)) }
            r.end()
        }
        for _ in 0..<5000 where gone != nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(gone == nil && Steps.begun == 1)
        Steps.stops = true
    }

    /// The world does not come in while one of its parts is being built still: the map's lines and names would go before the world has its own.
    @Test func nothingIsShownBeforeAllIsBuilt() async throws {
        final class Late: WorldPart {
            var go: CheckedContinuation<Void, Never>?
            func build(_ gpu: WorldGPU) async throws { await withCheckedContinuation { go = $0 } }
            func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool { false }
            func encode(_ pass: WorldPass, _ encoder: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}
        }
        let part = Loads(), late = Late(), p = try await world(part), r = p.renderer, camera = p.camera(46.6, 7.9, 15, 50)
        part.isReady = true
        r.add(late)
        for _ in 0..<30 { await p.draw(camera) }
        #expect(r.blend == 0 && r.frame != nil, "what it needs is asked for all the same")
        for _ in 0..<5000 where late.go == nil { try await Task.sleep(for: .milliseconds(2)) }
        late.go?.resume()
        #expect(await p.rest(camera, within: 60) { r.blend == 1 })
    }
}
