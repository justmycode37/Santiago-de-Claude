// LOGIC_TEST
import Foundation
import Metal
import os
import Testing
@testable import Santiago

/// The world made behind another page: for whom, and that it is there when the map is opened.
struct WorldAheadTests {
    @Test func whoNeverOpensTheMapPaysForItAFewTimes() {
        var a = WorldAhead()
        for n in 1 ... WorldAhead.unused { a.start(build: "1"); #expect(a.may(isSparing: false), "start \(n)") }
        a.start(build: "1")
        #expect(!a.may(isSparing: false))
        let looks = [a.looked(), a.looked()]
        #expect(looks == [true, false], "only the first look is news")
        a.start(build: "1")
        #expect(a.may(isSparing: false) && !a.may(isSparing: true))
    }

    /// Somebody who opens the map each time, on a phone that always ends the app over it: two times, and this build leaves it.
    @Test func twoFallsInARowAreEnough() {
        var a = WorldAhead(), tries = 0
        for _ in 0 ..< 12 {
            a.start(build: "1")
            if a.may(isSparing: false) { tries += 1; _ = a.making(true); continue }
            // The start that leaves it: the map falls asleep behind the page without a world, …
            let slept = a.made()
            // … or is opened, and what was made for that comes to its end behind the page.
            _ = a.looked()
            _ = a.making(true)
            let left = a.made()
            #expect(!slept && !left, "that is no world made ahead")
            _ = a.making(false)
        }
        #expect(tries == WorldAhead.most)
        a.start(build: "2")
        #expect(a.may(isSparing: false), "another build may do better")
        // One that came to its end lies between.
        _ = a.making(true)
        a.start(build: "2")
        a.start(build: "2")
        // (at last nothing is being made)
        let news = [a.making(true), a.made(), a.made(), a.making(false), a.made()]
        #expect(news == [true, true, false, true, false])
        _ = a.making(true)
        a.start(build: "2")
        a.start(build: "2")
        #expect(a.may(isSparing: false))
    }

    /// On mobile data only who uses the map has it loaded ahead.
    @Test func whoLookedTheLastTimeIsKnown() {
        var a = WorldAhead()
        a.start(build: "1")
        #expect(!a.wasUsed, "the first start of all")
        _ = a.looked()
        a.start(build: "2")
        #expect(a.wasUsed)
        a.start(build: "2")
        #expect(!a.wasUsed)
    }

    /// The app went while it was being made: the next start leaves it, the one after that tries again.
    @MainActor @Test func aFallIsNotRepeatedAtOnce() {
        let d = UserDefaults(suiteName: "world-ahead-\(UUID())")!
        func start(_ build: String) -> WorldAhead {
            var a = WorldAhead.last(in: d); a.start(build: build); a
                .keep(in: d); return a
        }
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

/// What the world may fetch while nobody looks at it.
struct WorldDoorTests {
    @Test func noDataIsSpentThatSomebodyPaysFor() {
        func isOpen(_ path: WorldDoor.Path?, away: Bool = true, used: Bool = false) -> Bool {
            WorldDoor.isOpen(
                isAway: away,
                path: path,
                isUsed: used
            )
        }
        let wifi = WorldDoor.Path(), mobile = WorldDoor.Path(isExpensive: true),
            low = WorldDoor.Path(isConstrained: true)
        #expect(isOpen(wifi) && isOpen(mobile, used: true))
        #expect(!isOpen(mobile) && !isOpen(low) && !isOpen(low, used: true) && !isOpen(nil, used: true))
        for p in [wifi, mobile, low, nil] { #expect(isOpen(p, away: false), "somebody looks") }
    }

    private struct Tiles: TileSource {
        let name = "door", version = 1, isMapped = false
        func url(_ key: TileKey) -> URL? {
            URL(string: "https://example.org/\(key.x)")
        }
        func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
            nil
        }
    }

    /// One tile cannot be had while another request hangs: the map gets a frame at once, in which something else is asked for in its place. Not at each further try.
    @MainActor @Test func aTileThatFailsWakesTheMapOnce() async throws {
        let now = OSAllocatedUnfairLock(initialState: 0.0), asked = OSAllocatedUnfairLock(initialState: 0)
        let feed = TileFeed(
            folder: FileManager.default.temporaryDirectory.appending(path: "fails-\(UUID())"),
            clock: { now.withLock { $0 } }
        ) { url in
            if url.lastPathComponent == "1" { try await Task.sleep(for: .seconds(600)) }
            asked.withLock { $0 += 1 }
            throw URLError(.notConnectedToInternet)
        }
        var frames = 0
        feed.arrived = { frames += 1 }
        let source = feed.add(Tiles()) { _, _ in }
        let list = [TileQueue.Wish(key: TileKey(10, 1, 1), rank: 0), TileQueue.Wish(key: TileKey(10, 2, 1), rank: 1)]
        feed.want(source, list)
        for _ in 0 ..< 5000 where feed.counts.failed == 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(feed.isBusy && feed.counts.failed == 1 && frames == 1)
        now.withLock { $0 = 100 }
        feed.want(source, list)
        for _ in 0 ..< 5000 where feed.counts.failed == 1 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(feed.isBusy && feed.counts.failed == 2 && asked.withLock { $0 } == 2 && frames == 1)
        feed.rest()
    }

    /// Closed nothing goes out, and what was wished for comes as soon as it opens.
    @MainActor @Test func whatWasWishedForComesOnceItOpens() async throws {
        let asked = OSAllocatedUnfairLock(initialState: 0), door = WorldDoor { _ in asked.withLock { $0 += 1 }; return (
            Data([1]),
            200
        ) }
        // (a clock that stands: nothing is tried again by itself)
        let feed = TileFeed(
            folder: FileManager.default.temporaryDirectory.appending(path: "door-\(UUID())"),
            clock: { 0 },
            fetch: door.fetch
        )
        var came = 0
        let source = feed.add(Tiles()) { _, _ in came += 1 }
        feed.want(source, [.init(key: TileKey(10, 1, 1), rank: 0)])
        for _ in 0 ..< 5000 where feed.counts.failed == 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(feed.counts.failed == 1 && asked.withLock { $0 } == 0 && !feed.isBusy)
        #expect(door.open(true))
        feed.again()
        for _ in 0 ..< 5000 where came == 0 { feed.deliver(); try await Task.sleep(for: .milliseconds(2)) }
        #expect(came == 1 && asked.withLock { $0 } == 1)
        #expect(!door.open(true) && !door.open(false) && !door.isOpen)
        feed.rest()
    }
}

/// The renderer behind another page.
@MainActor @Suite(.enabled(
    if: MTLCreateSystemDefaultDevice() != nil,
    "there is no graphics chip"
)) struct WorldBehindTests {
    private var feed: TileFeed { TileFeed(
        folder: FileManager.default.temporaryDirectory.appending(path: "behind-\(UUID())"),
        fetch: { _ in (Data(), 404) }
    ) }

    /// Keeps what it was given as the real ones do: all of it goes when nobody is to see it.
    private final class Loads: WorldPart {
        var isReady = false, has = true
        private weak var world: WorldContext?
        func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
            self.world = world; return false
        }
        func encode(
            _ pass: WorldPass,
            _ encoder: any MTLRenderCommandEncoder,
            _ frame: WorldFrame,
            _ world: WorldContext
        ) {}
        func shrink() {
            if world?.isSeen == false { has = false }
        }
    }

    private func world(_ part: Loads, on ground: GridPart? = nil) async throws -> WorldPicture {
        let ground = ground ?? GridPart(.init(latitude: 46.6, longitude: 7.9)),
            made = await WorldPicture(feed: feed) { $0.add(ground); $0.add(part) }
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
        #expect(await p.rest(camera, within: 60) { r.isWhole })
        #expect(r.blend == 1)
        r.isBehind = false
        r.sleep()
        await p.draw(camera)
        #expect(r.blend == 1 && r.context.isSeen && part.has)
    }

    /// Nobody sees it grow behind another page, where frames are few: it stands in the first frame it is shown in. In front it grows, and leaving the map meanwhile ends that.
    @Test func behindAnotherPageItStandsAtOnce() async throws {
        for isBehind in [true, false] {
            let part = Loads(), p = try await world(part), r = p.renderer, camera = p.camera(46.6, 7.9, 15, 50),
                full = WorldFrame.rise(pitch: 50)
            (part.isReady, r.isBehind) = (true, isBehind)
            var frames = 0
            while r.blend == 0, frames < 200 { frames += 1; await p.draw(camera) }
            try #require(r.blend > 0)
            #expect((r.blend == 1) == isBehind)
            await p.draw(camera)
            #expect(((r.frame?.rise ?? 0) == full) == isBehind)
            guard !isBehind else { continue }
            r.isBehind = true
            for _ in 0 ..< 2 { await p.draw(camera) }
            #expect(r.blend == 1 && r.frame?.rise == full)
        }
    }

    /// With the flat map's picture on the land it is shown, but the map does not fall asleep over it: the ground's own pictures are still to come. Should it have to
    /// (there is no network), it is there again at once as it was.
    @Test func theFlatMapsPictureOnTheLandIsNotAllOfIt() async throws {
        let part = Loads(), ground = GridPart(.init(latitude: 46.6, longitude: 7.9)), p = try await world(
            part,
            on: ground
        ), r = p.renderer, camera = p.camera(46.6, 7.9, 15, 50)
        (part.isReady, r.isBehind) = (true, true)
        for few in [GroundPictures.few, .most] {
            ground.pictures = few
            // (all else has come, the land stands at its full height: it is these that are waited for)
            #expect(
                await p
                    .rest(camera, within: 60) {
                        r.blend == 1 && r.frame?.rise == WorldFrame.rise(pitch: 50) && !r.context.feed.isBusy
                    },
                "it is shown"
            )
            await p.draw(camera)
            #expect(!r.isWhole)
        }
        r.sleep()
        await p.draw(camera)
        #expect(r.blend == 1 && part.has)
        ground.pictures = .all
        await p.draw(camera)
        #expect(r.isWhole)
    }

    /// Without a network the houses never come, and nothing is on its way: the map does not fall asleep before the world has come in without them.
    @Test func withoutANetworkItComesInBeforeItSleeps() async throws {
        let part = Loads(), p = try await world(part), r = p.renderer, camera = p.camera(46.6, 7.9, 15, 50)
        r.isBehind = true
        #expect(await p
            .rest(camera, within: 60) { r.context.ground?.isThere == true && r.isBuilt && !r.context.feed.isBusy })
        await p.draw(camera)
        #expect(r.blend == 0 && r.hasWhatThereIs && !r.isDone(alone: true), "it waits for the houses still")
        r.entry.waits = 0
        #expect(await p.rest(camera, within: 60) { r.isDone(alone: true) })
        #expect(r.blend == 1 && !r.isWhole && !r.isDone(alone: false))
    }

    /// Pages of the ground that are being drawn go through no feed: before they are in the picture the map does not fall asleep, it would throw them away.
    @Test func whatIsBeingMadeIsWaitedFor() async throws {
        let part = Loads(), ground = GridPart(.init(latitude: 46.6, longitude: 7.9)), p = try await world(
            part,
            on: ground
        ), r = p.renderer, camera = p.camera(46.6, 7.9, 15, 50)
        (part.isReady, r.isBehind, ground.pictures, ground.isAtWork) = (true, true, .most, true)
        // (the names are the world's by then too, and seen: it is the ground alone that is waited for)
        var isNamed = false
        r.naming = { isNamed = $0 }
        #expect(await p.rest(camera, within: 60) { r.blend == 1 && !r.context.feed.isBusy && isNamed })
        await p.draw(camera)
        #expect(!r.isDone(alone: true))
        ground.isAtWork = false
        #expect(r.isDone(alone: true))
        // (nor is it whole while finer land is being copied, though all of the ground's pictures are there)
        (ground.pictures, ground.isAtWork) = (.all, true)
        #expect(!r.isWhole)
        ground.isAtWork = false
        #expect(r.isWhole)
    }

    /// Only the coarsest land is there, and without a network it stays so: the world does not come in over that, and nothing is waited for.
    @Test func whereTheLandIsMissingItSleepsAtOnce() async throws {
        let part = Loads(), ground = GridPart(.init(latitude: 46.6, longitude: 7.9)), p = try await world(
            part,
            on: ground
        ), r = p.renderer, camera = p.camera(46.6, 7.9, 15, 50)
        ground.isOff = { _ in 1000 }
        (part.isReady, r.isBehind, r.entry.waits) = (true, true, 0)
        #expect(await p.rest(camera, within: 60) { r.isBuilt && r.hasWhatThereIs })
        await p.draw(camera)
        #expect(r.blend == 0 && r.isDone(alone: true) && !r.isDone(alone: false))
        // The network is back, the land comes, and the world with it.
        ground.isOff = nil
        #expect(await p.rest(camera, within: 60) { r.isWhole })
        #expect(r.blend == 1)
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

    /// Opened while it is being built, one second after the start: all that is under way is lifted, also what a part has begun for itself. Not when the map only falls asleep.
    @Test func anEarlyLookLiftsWhatIsUnderWay() async throws {
        final class Slow: WorldPart {
            var saw: [TaskPriority] = [], mayEnd = false
            func build(_ gpu: WorldGPU) async throws {
                let inside = Task {
                    saw.append(Task.currentPriority)
                    while !mayEnd,
                          Task.currentPriority < .userInitiated { try? await Task.sleep(for: .milliseconds(2)) }
                    saw.append(Task.currentPriority)
                }
                await inside.value
            }
            func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ encoder: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
        }
        let slow = Slow(), device = try #require(MTLCreateSystemDefaultDevice()), feed = feed
        let made = await Task(priority: .utility) {
            let r = WorldRenderer(device: device, feed: feed)
            r?.isBehind = true
            r?.add(slow)
            return r
        }.value
        let r = try #require(made)
        for _ in 0 ..< 5000 where slow.saw.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        try #require(slow.saw == [.utility])
        r.isBehind = false
        r.sleep()
        for _ in 0 ..< 50 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(slow.saw == [.utility], "nobody has asked for the map")
        r.hurry()
        for _ in 0 ..< 5000 where slow.saw.count < 2 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(slow.saw.count == 2 && slow.saw.last ?? .background >= .userInitiated)
        slow.mayEnd = true
    }

    /// The map needs it no more, but its parts are being built still: that ends, and nothing of it stays.
    @Test func aWorldNobodyNeedsDoesNotStay() async throws {
        final class Steps: WorldPart {
            static var begun = 0, stops = false
            func build(_ gpu: WorldGPU) async throws {
                Self.begun += 1
                // (one program after another)
                while !Self
                    .stops
                {
                    _ = try await gpu.library(WorldShaders.compose); try? await Task.sleep(for: .milliseconds(2))
                }
            }
            func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ encoder: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
        }
        weak var gone: WorldRenderer?
        do {
            let device = try #require(MTLCreateSystemDefaultDevice()), r = try #require(WorldRenderer(
                device: device,
                feed: feed
            ))
            gone = r
            r.add(Steps())
            for _ in 0 ..< 5000 where Steps.begun == 0 { try await Task.sleep(for: .milliseconds(2)) }
            r.end()
        }
        for _ in 0 ..< 5000 where gone != nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(gone == nil && Steps.begun == 1)
        Steps.stops = true
    }

    /// One part cannot be built, another is on its way still: that is not all of it.
    @Test func aWorldInTheMakingIsNotWhole() async throws {
        final class Broken: WorldPart {
            func build(_ gpu: WorldGPU) async throws {
                throw CocoaError(.featureUnsupported)
            }
            func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ encoder: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
        }
        final class Late: WorldPart {
            var go: CheckedContinuation<Void, Never>?
            func build(_ gpu: WorldGPU) async throws {
                await withCheckedContinuation { go = $0 }
            }
            func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ encoder: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
        }
        let late = Late(), device = try #require(MTLCreateSystemDefaultDevice()), r = try #require(WorldRenderer(
            device: device,
            feed: feed
        ))
        r.add(Broken())
        r.add(late)
        for _ in 0 ..< 5000 where late.go == nil || r.troubles.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!r.isWhole && !r.hasWhatThereIs)
        late.go?.resume()
        for _ in 0 ..< 5000 where !r.isBuilt { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!r.isWhole && !r.hasWhatThereIs, "the map has not drawn a frame yet, so nobody has asked for anything")
    }

    /// The world does not come in while one of its parts is being built still: the map's lines and names would go before the world has its own.
    @Test func nothingIsShownBeforeAllIsBuilt() async throws {
        final class Late: WorldPart {
            var go: CheckedContinuation<Void, Never>?
            func build(_ gpu: WorldGPU) async throws {
                await withCheckedContinuation { go = $0 }
            }
            func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ encoder: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
        }
        let part = Loads(), late = Late(), p = try await world(part), r = p.renderer, camera = p.camera(
            46.6,
            7.9,
            15,
            50
        )
        part.isReady = true
        r.add(late)
        for _ in 0 ..< 30 { await p.draw(camera) }
        #expect(r.blend == 0 && r.frame != nil, "what it needs is asked for all the same")
        for _ in 0 ..< 5000 where late.go == nil { try await Task.sleep(for: .milliseconds(2)) }
        late.go?.resume()
        #expect(await p.rest(camera, within: 60) { r.blend == 1 })
    }

    /// Nobody looks at 3D: were the app to go now, that says nothing against it.
    @Test func theDiaryIsNotOpenBehindAnotherPage() async throws {
        let d = UserDefaults(suiteName: "world-behind-\(UUID())")!, part = Loads(), p = try await world(part),
            r = p.renderer, camera = p.camera(
                46.6,
                7.9,
                15,
                50
            )
        part.isReady = true
        r.isBehind = true
        r.watch = WorldWatch(d)
        #expect(await p.rest(camera, within: 60) { r.blend == 1 })
        #expect(WorldDiary.last(in: d)?.isOpen != true)
        r.isBehind = false
        await p.draw(camera)
        #expect(WorldDiary.last(in: d)?.isOpen == true, "from the first frame somebody sees")
        r.isBehind = true
        #expect(WorldDiary.last(in: d)?.isOpen == false)
    }
}
