// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import os
import Testing
@testable import Santiago

/// The ground's pages of an earlier visit are on the disk, the tiles they were drawn from are not, and there is no network.
@MainActor @Suite(
    .serialized,
    .enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")
) struct GroundShelfTests {
    /// Seconds that are only used up when something does not come at all: on a busy Mac all takes many times longer.
    private static let long = 120.0
    /// A map tile with nothing in it.
    private nonisolated static let tile = Data([0x1a, 0x0b, 0x0a, 0x09]) + Data("landcover".utf8)
    private static let light = GroundMaker.Kind.map(dark: false, decks: false)

    /// What a first visit left on the disk.
    private struct Shelf {
        /// The folder of its pages, and one that is in it.
        let name: String, page: Data
        /// The pages it was made of.
        let wanted: [TileKey]
        /// A folder with these pages and nothing else. (What is in them does not matter here. A new one each time: the app remembers what it wrote into the old one.)
        func folder(_ keys: some Sequence<TileKey>, damaged: TileKey? = nil) throws -> URL {
            let folder = FileManager.default.temporaryDirectory.appending(path: "pages-\(UUID())"),
                pages = folder.appending(path: name)
            try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
            for k in keys {
                try (k == damaged ? Data("no page".utf8) : page)
                    .write(to: pages.appending(path: "\(k.level)-\(k.x)-\(k.y)"))
            }
            return folder
        }
    }

    private func visit(_ folder: URL,
                       tiles: @escaping TileFeed.Fetch) async throws -> (p: WorldPicture, land: LandPart)
    {
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let heights = try LandTests.overview(), land = LandPart(pictures: 64 << 20)
        let feed = TileFeed(folder: folder, fetch: { url in
            guard url.path.contains("terrain") else { return try await tiles(url) }
            let n = url.path.split(separator: "/").suffix(3).compactMap { Int($0.prefix { $0.isNumber }) }
            if n.count == 3, let d = heights.tile(TileKey(n[0], n[1], n[2])) { return (d, 200) }
            // (a tile there is none of; or the file that says whether the service answers)
            return (Data(), n.count == 3 ? 404 : 200)
        })
        let p = try #require(await WorldPicture(feed: feed) { $0.add(land) })
        return (p, land)
    }
    private func alone(_ folder: URL) async throws -> (p: WorldPicture, land: LandPart) {
        try await visit(folder) { _ in
            throw URLError(.notConnectedToInternet)
        }
    }

    /// It is so, and still is after half a second of a map at rest, as the map itself asks before it falls asleep: between a tile and what is made of it nothing is on its way for a moment.
    private func settles(_ p: WorldPicture, _ camera: MapCamera, until isDone: () -> Bool) async -> Bool {
        let began = ContinuousClock.now
        while began.duration(to: .now) < .seconds(Self.long), await p.rest(camera, within: Self.long, until: isDone) {
            _ = await p.rest(camera, within: 0.5) { false }
            if isDone() { return true }
        }
        return false
    }

    private static func wanted(_ land: LandPart) -> [TileKey] {
        let all = land.picture.pages.layers.compactMap { $0 }, last = all.map(\.used).max()
        return all.filter { $0.used == last }.map(\.key)
    }

    private func shelf(_ camera: (WorldPicture) -> MapCamera) async throws -> Shelf {
        let folder = FileManager.default.temporaryDirectory.appending(path: "first-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let (p, land) = try await visit(folder) { _ in (Self.tile, 200) }
        try #require(
            await settles(p, camera(p)) { land.pictures == .all && !p.renderer.context.feed.isBusy && !land.isAtWork },
            "\(land.picture.numbers)"
        )
        let wanted = Self.wanted(land)
        p.renderer.context.feed.rest()
        // (they are written after they are seen)
        for _ in 0 ..< 4000 {
            if let name = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
                .first(where: { $0.hasPrefix("ground-page-") }),
               let file = try? FileManager.default.contentsOfDirectory(
                   at: folder.appending(path: name),
                   includingPropertiesForKeys: nil
               ).first(where: { $0.lastPathComponent.first?.isNumber ?? false })
            {
                return Shelf(name: name, page: try Data(contentsOf: file), wanted: wanted)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw CocoaError(.fileNoSuchFile)
    }

    private static let bern = CLLocationCoordinate2D(latitude: 46.948, longitude: 7.449)
    private static func isUnder(_ k: TileKey, _ up: TileKey) -> Bool {
        k.level >= up.level && GroundPages.parent(
            k,
            up: Int(k.level - up.level)
        ) == up
    }
    /// That page itself, and those above it that would be seen in its place: all are drawn from its tile.
    private static func isIn(_ k: TileKey, theWayOf lost: TileKey) -> Bool {
        k.level >= 14 && isUnder(lost, k)
    }
    /// The finest page of the place in the middle.
    private static func middle(_ keys: [TileKey]) -> TileKey? {
        keys
            .filter { k in
                let n = Double(1 << Int(k.level)); return Int32(LocalFrame.x(bern.longitude) * n) == k
                    .x && Int32(LocalFrame.y(bern.latitude) * n) == k.y
            }.max { $0.level < $1.level }
    }

    /// One page is not on the disk, or is damaged, and one of the others was drawn from the very tile it lacks: they come all the same, and in its place the
    /// next one above it that is there. Nothing gets coarser over it, and the map can fall asleep.
    @Test(arguments: [false, true]) func whatWasDrawnBeforeCanBeHadWithoutItsTiles(_ isDamaged: Bool) async throws {
        let s = try await shelf { $0.camera(46.948, 7.449, 16, 55, 80) }
        let lost = try #require(Self.middle(s.wanted)), stead = GroundPages.parent(lost, up: GroundPages.stead)
        #expect(stead.level >= 14, "they have a tile in common")
        let others = s.wanted.filter { !Self.isIn($0, theWayOf: lost) }
        let folder = try s.folder(others + [stead] + (isDamaged ? [lost] : []), damaged: lost)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (p, land) = try await alone(folder), feed = p.renderer.context.feed
        #expect(await settles(p, p.camera(46.948, 7.449, 16, 55, 80)) {
            feed.counts.failed > 0 && !feed.isBusy && !land.isAtWork && land.picture.pages.has(stead) && !land.picture
                .pages.moving
        }, "\(land.picture.numbers)")
        let pages = land.picture.pages
        #expect(others.filter { !pages.has($0) } == [] && !pages.has(lost) && pages.strain == 1)
        #expect(pages.look(LocalFrame.x(Self.bern.longitude), LocalFrame.y(Self.bern.latitude), level: Int(lost.level))?
            .key == stead)
        #expect(p.renderer.hasWhatThereIs)
        // The other look has no pages at all: those that are there stay, and nothing is waited for.
        p.renderer.context.look = .dark
        await p.draw(p.camera(46.948, 7.449, 16, 55, 80))
        #expect(await settles(p, p.camera(46.948, 7.449, 16, 55, 80)) { p.renderer.hasWhatThereIs })
        #expect(
            others.filter { !land.picture.pages.has($0) } == [] && !land.isBare && land.picture.numbers.strain == 1,
            "\(land.picture.pages.bare) bare, \(land.picture.numbers)"
        )
        feed.rest()
    }

    /// Many cannot be had, and the one page that is on the disk is the last of all: its turn comes.
    @Test func whatIsOnTheDiskDoesNotWaitBehindWhatCannotBeHad() async throws {
        let s = try await shelf { $0.camera(46.948, 7.449, 16.3, 65, 80) }, empty = try s.folder([])
        defer { try? FileManager.default.removeItem(at: empty) }
        // (in the order they are asked for)
        let (first, bare) = try await alone(empty)
        #expect(await settles(first, first.camera(46.948, 7.449, 16.3, 65, 80)) {
            first.renderer.context.feed.counts.failed > 0 && first.renderer.hasWhatThereIs
        })
        first.renderer.context.feed.rest()
        let wishes = bare.picture.pages.wishes, last = try #require(wishes.last?.key), folder = try s.folder([last])
        defer { try? FileManager.default.removeItem(at: folder) }
        // (more than a few: the first ones alone would never let it come)
        try #require(wishes.count > 33, "\(wishes.count)")
        let (p, land) = try await alone(folder), feed = p.renderer.context.feed
        #expect(
            await settles(p, p.camera(46.948, 7.449, 16.3, 65, 80)) {
                feed.counts.failed > 0 && p.renderer.hasWhatThereIs && land.picture.pages.has(last)
            },
            "\(land.picture.numbers)"
        )
        feed.rest()
    }

    /// Behind another page, with nothing let out to the network: the map falls asleep once all pages are in the picture, not when the last tile is, and is whole in the first frame somebody sees.
    @Test func aWarmStartIsWholeBeforeItSleeps() async throws {
        let s = try await shelf { $0.camera(46.948, 7.449, 16, 55, 80) }, folder = try s.folder(s.wanted)
        defer { try? FileManager.default.removeItem(at: folder) }
        let door = WorldDoor { _ in throw URLError(.notConnectedToInternet) }
        let (p, land) = try await visit(folder, tiles: door.fetch), r = p.renderer, camera = p.camera(
            46.948,
            7.449,
            16,
            55,
            80
        )
        (r.isBehind, r.entry.waits) = (true, 0)
        #expect(await settles(p, camera) { r.isDone(alone: true) })
        #expect(!land.isAtWork && land.picture.numbers.missing == 0, "\(land.picture.numbers)")
        r.sleep()
        r.isBehind = false
        await p.draw(camera)
        #expect(land.pictures == .all, "\(land.picture.numbers), \(r.blend)")
        r.context.feed.rest()
    }

    /// The map stands still, one tile is given up and another request hangs: what comes in the place of the page comes at once, and then no frame is drawn any more, also when the tile is asked for again.
    @Test func whatTakesItsPlaceComesOnAStillMap() async throws {
        let s = try await shelf { $0.camera(46.948, 7.449, 16, 55, 80) }
        let lost = try #require(Self.middle(s.wanted)), stead = GroundPages.parent(lost, up: GroundPages.stead),
            tile = GroundPages.parent(
                lost,
                up: Int(lost.level) - 14
            )
        let hangs = try #require(s.wanted.first { !Self.isUnder(lost, $0) && !Self.isUnder($0, tile) }),
            isOpen = OSAllocatedUnfairLock(initialState: false)
        let folder = try s.folder(s.wanted.filter { !Self.isIn($0, theWayOf: lost) && $0 != hangs } + [stead])
        defer { try? FileManager.default.removeItem(at: folder) }
        let (p, land) = try await visit(folder) { url in
            guard url.path.hasSuffix("/14/\(tile.x)/\(tile.y).pbf")
            else { try await Task.sleep(for: .seconds(3600)); throw URLError(.timedOut) }
            while !isOpen.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            throw URLError(.timedOut)
        }
        let r = p.renderer, feed = r.context.feed, camera = p.camera(46.948, 7.449, 16, 55, 80)
        var isWanted = true
        r.wantsFrame = { isWanted = true }
        /// Draws what is asked for, until nothing has been for so long. - Returns: how many frames
        func still(_ seconds: Double) async throws -> Int {
            var frames = 0, last = ContinuousClock.now
            while last.duration(to: .now) < .seconds(seconds), frames < 5000 {
                if isWanted { isWanted = false; await p.draw(camera); frames += 1; last = .now }
                else { try await Task.sleep(for: .milliseconds(5)) }
            }
            return frames
        }
        for _ in 0 ..< 20 where land.picture.numbers.missing != 2 { _ = try await still(1) }
        try #require(
            land.picture.numbers.missing == 2 && feed.counts.failed == 0 && feed.isBusy && !land.picture.pages
                .has(stead),
            "\(land.picture.numbers), \(land.picture.pages.wishes.map(\.key)), lost \(lost), hangs \(hangs), stead \(stead), \(feed.counts), \(feed.isBusy)"
        )
        isOpen.withLock { $0 = true }
        for _ in 0 ..< 20 where !land.picture.pages.has(stead) { _ = try await still(1) }
        #expect(land.picture.pages.has(stead) && feed.isBusy)
        _ = try await still(1)
        let failed = feed.counts.failed
        var frames = 0
        for _ in 0 ..< 20 where feed.counts.failed == failed { frames += try await still(1) }
        #expect(frames == 0 && feed.counts.failed > failed)
        feed.rest()
    }

    /// Which bridges stand for themselves is not known yet: whether a fine page is on the disk isn't either, and it is not given up. A coarse one looks the same with and without them.
    @Test func whatIsNotKnownYetIsNotGivenUp() async throws {
        let s = try await shelf { $0.camera(46.948, 7.449, 16, 55, 80) }
        let x = LocalFrame.x(Self.bern.longitude), y = LocalFrame.y(Self.bern.latitude)
        func key(_ level: Int) -> TileKey {
            TileKey(level, Int(x * Double(1 << level)), Int(y * Double(1 << level)))
        }
        let folder = try s.folder([key(15)])
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device)),
            feed = TileFeed(
                folder: folder,
                fetch: { _ in throw URLError(.notConnectedToInternet) }
            )
        let world = WorldContext(gpu: gpu, feed: feed), maker = GroundMaker(),
            wishes = [14, 15, 16, BridgePart.level].map { GroundPages.Wish(
                key: key($0),
                rank: 1
            ) }
        maker.styleHashes = await GroundMaker.resolvedStyleHashes()
        #expect(maker.build(gpu))
        let camera = MapCamera(
            middle: Self.bern,
            zoom: 16,
            pitch: 55,
            bearing: 80,
            size: CGSize(width: 402, height: 874)
        ), frame = WorldFrame(camera, anchor: LocalFrame(Self.bern), shift: 540, rise: 1, time: 1)
        func lacks(_ kind: GroundMaker.Kind) -> [Bool] {
            wishes.map { maker.lacks(kind, $0.key, feed) }
        }
        let decks = GroundMaker.Kind.map(dark: false, decks: true)
        #expect(lacks(decks) == [false, false, false, false], "nothing was asked for")
        for _ in 0 ..< 4000 where feed.counts.failed < 2 { _ = maker.prepare(
            decks,
            wishes,
            frame,
            world,
            isBusy: false
        ); try await Task.sleep(for: .milliseconds(5)) }
        #expect(lacks(decks) == [true, false, true, false])
        #expect(lacks(Self.light) == [true, false, true, true], "without bridges all is known")
        maker.clear()
        feed.rest()
    }

    /// The memory is short: what pages come through goes back to the system, and is made again for the next one.
    @Test func whatWasGivenBackIsMadeAgain() async throws {
        let s = try await shelf { $0.camera(46.948, 7.449, 16, 55, 80) }
        let key = TileKey(
            15,
            Int(LocalFrame.x(Self.bern.longitude) * Double(1 << 15)),
            Int(LocalFrame.y(Self.bern.latitude) * Double(1 << 15))
        )
        let folder = try s.folder([key])
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device)),
            feed = TileFeed(folder: folder, fetch: { _ in throw URLError(.notConnectedToInternet) })
        let world = WorldContext(gpu: gpu, feed: feed), maker = GroundMaker()
        maker.styleHashes = await GroundMaker.resolvedStyleHashes()
        #expect(maker.build(gpu) && maker.idle == 10 && maker.given == 0)
        maker.giveBack()
        #expect(maker.idle == 0 && maker.given == 10)
        let camera = MapCamera(
            middle: Self.bern,
            zoom: 16,
            pitch: 55,
            bearing: 80,
            size: CGSize(width: 402, height: 874)
        ), frame = WorldFrame(camera, anchor: LocalFrame(Self.bern), shift: 540, rise: 1, time: 1)
        let wishes = [GroundPages.Wish(key: key, rank: 1)]
        var ready: [TileKey] = []
        for _ in 0 ..< 4000 where ready.isEmpty {
            _ = maker.prepare(Self.light, wishes, frame, world, isBusy: false)
            maker.collectReady(wishes, into: &ready)
            if ready.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(ready == [key] && maker.given == 9)
        // (the page that waits to be copied keeps its own)
        maker.giveBack()
        #expect(maker.takeReady(key, frame: 1)?.length == GroundPages.full * GroundPages.full * 4)
        #expect(maker.given == 9 && maker.idle == 0)
        maker.clear()
        feed.rest()
    }

    /// A world nobody has any more goes, with all it holds, also after the ground has asked for its tiles.
    @Test func aWorldThatIsGoneFreesItsMemory() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-gone-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device)),
            maker = GroundMaker()
        maker.styleHashes = await GroundMaker.resolvedStyleHashes()
        #expect(maker.build(gpu))
        weak var gone: WorldContext?
        do {
            let feed = TileFeed(folder: folder, fetch: { _ in throw URLError(.notConnectedToInternet) }),
                world = WorldContext(
                    gpu: gpu,
                    feed: feed
                )
            gone = world
            let camera = MapCamera(
                middle: Self.bern,
                zoom: 14,
                pitch: 55,
                bearing: 0,
                size: CGSize(width: 402, height: 874)
            ), frame = WorldFrame(camera, anchor: LocalFrame(Self.bern), shift: 540, rise: 1, time: 1)
            let page = TileKey(
                14,
                Int(LocalFrame.x(Self.bern.longitude) * Double(1 << 14)),
                Int(LocalFrame.y(Self.bern.latitude) * Double(1 << 14))
            )
            _ = maker.prepare(Self.light, [.init(key: page, rank: 1)], frame, world, isBusy: false)
            maker.clear()
            feed.rest()
        }
        for _ in 0 ..< 200 where gone != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(gone == nil)
    }

    /// So does the feed itself, and with it the graphics chip's memory: what each part does with a tile is kept by the feed, and must not keep that.
    @Test(arguments: ["land", "houses", "trees"]) func aFeedThatIsGoneFreesItsMemory(_ which: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "feed-gone-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = try #require(MTLCreateSystemDefaultDevice())
        weak var gone: TileFeed?
        weak var chip: WorldGPU?
        do {
            let gpu = try #require(WorldGPU(device)), feed = TileFeed(
                folder: folder,
                fetch: { _ in throw URLError(.notConnectedToInternet) }
            ), world = WorldContext(gpu: gpu, feed: feed)
            let part: any WorldPart
            switch which {
            case "land": part = LandPart(pictures: 24 << 20)
            case "houses": part = BuildingPart(sets: .built)
            default: part = TreePart()
            }
            (gone, chip) = (feed, gpu)
            try await part.build(gpu)
            let camera = MapCamera(
                middle: Self.bern,
                zoom: 16,
                pitch: 55,
                bearing: 0,
                size: CGSize(width: 402, height: 874)
            )
            for n in 1 ... 3 { _ = part.prepare(
                WorldFrame(camera, anchor: LocalFrame(Self.bern), shift: 540, rise: 1, time: Double(n)),
                world
            ) }
            feed.rest()
        }
        for _ in 0 ..< 500 where gone != nil || chip != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(gone == nil && chip == nil)
    }

    /// All of the app's world, drawn and then let go, as when memory is short behind another page (`MapHost`): nothing of it stays.
    @Test func aWorldThatWasDrawnIsGone() async throws {
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "world-gone-\(UUID().uuidString)"),
            heights = try LandTests.overview()
        defer { try? FileManager.default.removeItem(at: folder) }
        weak var world: WorldRenderer?
        weak var tiles: TileFeed?
        weak var chip: WorldGPU?
        do {
            let feed = TileFeed(folder: folder, fetch: { url in
                let n = url.path.split(separator: "/").suffix(3).compactMap { Int($0.prefix { $0.isNumber }) }
                guard url.path.contains("terrain"), n.count == 3,
                      let d = heights.tile(TileKey(n[0], n[1], n[2])) else { throw URLError(.notConnectedToInternet) }
                return (d, 200)
            })
            let p =
                try #require(await WorldPicture(feed: feed) {
                    WorldParts.add(to: $0); $0.add(LinePart()); $0.add(TrafficPart()); $0.add(NamePart())
                })
            #expect(p.renderer.troubles == [])
            (world, tiles, chip) = (p.renderer, feed, p.renderer.context.gpu)
            // (until there is land, which lies in the graphics chip's memory)
            _ = await p
                .rest(p.camera(Self.bern.latitude, Self.bern.longitude, 16, 55), within: Self.long) {
                    p.renderer.context.gpu.arena.used > 0
                }
            #expect(p.renderer.context.gpu.arena.used > 0)
            p.renderer.end()
        }
        for _ in 0 ..< 3000
            where world != nil || tiles != nil || chip != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(world == nil, "the world is still there")
        #expect(tiles == nil, "its feed is still there")
        #expect(chip == nil, "the graphics chip's memory is still there")
    }
}
