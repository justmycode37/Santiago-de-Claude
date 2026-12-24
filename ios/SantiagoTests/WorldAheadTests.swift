// LOGIC_TEST
import Foundation
import Metal
import Testing
@testable import Santiago

/// The world made behind another page: for whom, and that it is there when the map is opened.
struct WorldAheadTests {
    @Test func whoNeverOpensTheMapPaysForItAFewTimes() {
        var a = WorldAhead()
        for n in 1...WorldAhead.unused { a.start(build: "1"); #expect(a.may(isSparing: false), "start \(n)") }
        a.start(build: "1")
        #expect(!a.may(isSparing: false))
        let looks = [a.looked(), a.looked()]
        #expect(looks == [true, false], "only the first look is news")
        a.start(build: "1")
        #expect(a.may(isSparing: false) && !a.may(isSparing: true))
    }

    /// The app went while it was being made: the next start leaves it, the one after that tries again.
    @MainActor @Test func aFallIsNotRepeatedAtOnce() {
        let d = UserDefaults(suiteName: "world-ahead-\(UUID())")!
        func start(_ build: String) -> WorldAhead { var a = WorldAhead.last(in: d); a.start(build: build); a.keep(in: d); return a }
        var a = start("1")
        let news = [a.making(true), a.making(true)]
        #expect(news == [true, false])
        a.keep(in: d)
        #expect(!start("1").may(isSparing: false))
        a = start("1")
        #expect(a.may(isSparing: false))
        _ = a.making(true)
        a.keep(in: d)
        a = start("2")
        #expect(a.may(isSparing: false), "an update ends the app, too")
        for now in [true, false] { _ = a.making(now) }
        a.keep(in: d)
        #expect(start("2").may(isSparing: false))
    }
}

/// The renderer behind another page.
@MainActor @Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) struct WorldBehindTests {
    private var feed: TileFeed { TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "behind-\(UUID())"), fetch: { _ in (Data(), 404) }) }

    /// Keeps what it was given as the real ones do: all of it goes when nobody is to see it.
    private final class Loads: WorldPart {
        var isReady = false, has = true
        private weak var world: WorldContext?
        func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool { self.world = world; return false }
        func encode(_ pass: WorldPass, _ encoder: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}
        func shrink() { if world?.isSeen == false { has = false } }
    }

    private func world(_ part: Loads) async throws -> WorldPicture {
        let made = await WorldPicture(feed: feed) { $0.add(GridPart(.init(latitude: 46.6, longitude: 7.9))); $0.add(part) }
        let p = try #require(made)
        (p.renderer.fades, p.renderer.entry.waits, p.renderer.entry.most) = (true, 1000, 1000)
        return p
    }

    /// It is whole once it has come in with everything, and is then there in the first frame after its sleep.
    @Test func whatWasMadeBehindIsThereInTheFirstFrame() async throws {
        let part = Loads(), p = try await world(part), r = p.renderer, camera = p.camera(46.6, 7.9, 15, 50)
        r.isBehind = true
        await p.draw(camera)
        #expect(!r.isWhole, "the houses are missing")
        part.isReady = true
        #expect(await p.rest(camera, within: 10) { r.isWhole })
        #expect(r.blend == 1)
        r.isBehind = false
        r.sleep()
        await p.draw(camera)
        #expect(r.blend == 1 && r.context.isSeen && part.has)
    }

    /// Opened and left before it had come in: what has come so far is not thrown away.
    @Test func whatHasComeStaysOverItsSleep() async throws {
        let part = Loads(), p = try await world(part), r = p.renderer
        await p.draw(p.camera(46.6, 7.9, 15, 50))
        r.sleep()
        #expect(part.has && !r.context.isSeen)
        await p.draw(p.camera(46.6, 7.9, 15, 0))
        #expect(r.isWhole, "a flat map waits for nothing")
        r.sleep()
        #expect(!part.has, "nobody is to see it")
    }

    /// Nobody looks at 3D: were the app to go now, that says nothing against it.
    @Test func theDiaryIsNotOpenBehindAnotherPage() async throws {
        let d = UserDefaults(suiteName: "world-behind-\(UUID())")!, part = Loads(), p = try await world(part), r = p.renderer, camera = p.camera(46.6, 7.9, 15, 50)
        part.isReady = true
        r.isBehind = true
        r.watch = WorldWatch(d)
        #expect(await p.rest(camera, within: 10) { r.blend == 1 })
        #expect(WorldDiary.last(in: d)?.isOpen != true)
        r.isBehind = false
        await p.draw(camera)
        #expect(WorldDiary.last(in: d)?.isOpen == true, "from the first frame somebody sees")
        r.isBehind = true
        #expect(WorldDiary.last(in: d)?.isOpen == false)
    }
}
