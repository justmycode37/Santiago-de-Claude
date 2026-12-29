// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import os
import Testing
@testable import Santiago

/// The land and the trees with a service that does not answer, or not in time.
@MainActor struct WorldRestTests {
    private static func folder() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "rest-\(UUID().uuidString)")
    }

    /// Without the app's overview, as in the logic tests on the Mac, there is no land offline, and without land nothing to draw or to put trees on.
    private static var hasLand: Bool { MTLCreateSystemDefaultDevice() != nil && LandOverview.app != nil }

    /// Without a connection the land that is in the app is drawn, and then the map rests, although nearly all of its tiles are missing.
    @Test func offlineTheMapRests() async throws {
        guard Self.hasLand else { return }
        let folder = Self.folder(), feed = TileFeed(
            folder: folder,
            fetch: { _ in throw URLError(.notConnectedToInternet) }
        ), land = LandPart(pictures: 24 << 20)
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = await WorldPicture(feed: feed) { $0.add(land); $0.add(TreePart()) }, p = try #require(made)
        #expect(p.renderer.troubles == [])
        var wants = true, frames = 0, quiet = ContinuousClock.now
        p.renderer.wantsFrame = { wants = true }
        let c = p.camera(46.9466, 7.4442, 15, 60), began = ContinuousClock.now
        while quiet.duration(to: .now) < .seconds(1.5), began.duration(to: .now) < .seconds(30) {
            if wants { wants = false; frames += 1; await p.draw(c); quiet = .now }
            else { try await Task.sleep(for: .milliseconds(4)) }
        }
        #expect(quiet.duration(to: .now) >= .seconds(1.5), "\(frames) frames, and no end")
        #expect(land.isThere && feed.counts.failed > 0 && feed.counts.network > 0)
    }

    /// All that is asked for has come: the map rests, also after a turn and after another page was in front of it. (The houses wait for finer land while some is on its way: whether that is so may not change by itself.)
    @Test func withHousesOnItTheMapRests() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        // (valleys in the coarse land, 900 m deep and an eighth of its tile wide: a big tile beside the picture reaches into it from below, none of the small ones in it does, and so the levels between are left out for good)
        let coarse = LandTests.tile(64, low: 400, high: 1500) { x, _ in 1434 - 900 * pow(sin(8 * .pi * x), 2) },
            fine = LandTests.tile(
                2,
                low: 1400,
                high: 1500
            ) { _, _ in 1434 }
        // (Luzern, Zürich)
        for (lat, lon, bearing) in [(47.051514, 8.310127, 270.0), (47.377490, 8.542071, 180)] {
            let folder = Self.folder(), feed = TileFeed(folder: folder, fetch: { url in
                guard url.path.hasSuffix(".terrain") else { return (Data(), 200) }
                return ((url.pathComponents.dropLast(2).last.flatMap { Int($0) } ?? 99) <= 9 ? coarse : fine, 200)
            })
            defer { try? FileManager.default.removeItem(at: folder) }
            let land = LandPart(pictures: 24 << 20), houses = BuildingPart(sets: .built),
                made = await WorldPicture(feed: feed) { $0.add(land); $0.add(houses) }, p = try #require(made)
            var leavesOut = false
            for (what, turn) in [("at first", 0.0), ("after a turn", 90), ("after another page", 90)] {
                if what == "after another page" { p.renderer.sleep(); try await Task.sleep(for: .milliseconds(100)) }
                let c = p.camera(lat, lon, 20, 45, bearing + turn), began = ContinuousClock.now
                var wants = true, frames = 0, quiet = began
                p.renderer.wantsFrame = { wants = true }
                while quiet.duration(to: .now) < .seconds(0.6), began.duration(to: .now) < .seconds(20) {
                    if wants { wants = false; frames += 1; await p.draw(c); quiet = .now }
                    else { try await Task.sleep(for: .milliseconds(4)) }
                }
                #expect(quiet.duration(to: .now) >= .seconds(0.6), "\(lat), \(what): \(frames) frames, and no end")
                #expect(land.isThere && !land.isComing, "\(lat), \(what)")
                // (frames one right after the other: most of them do not ask, and their list names what is left out)
                for _ in 0 ..< 12 { await p.draw(c); leavesOut = leavesOut || !land.lastWishes.isEmpty }
                #expect(!land.isComing, "\(lat), \(what): what is left out for good is waited for")
            }
            #expect(leavesOut, "\(lat): the test shows nothing, no tile is left out")
            feed.rest()
        }
    }

    /// Another page comes in front of the map while its houses are still on their way: back at the same place they are asked for again.
    @Test func housesOnTheirWayAreAskedForAgain() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let folder = Self.folder(), asked = OSAllocatedUnfairLock(initialState: 0), at = CLLocationCoordinate2D(
            latitude: 46.9489,
            longitude: 7.4391
        )
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(folder: folder, fetch: { url in
            guard url.path.contains("swissbuildings3d"), !url.path.hasSuffix(".json") else { return (Data(), 200) }
            asked.withLock { $0 += 1 }
            try await Task.sleep(for: .seconds(60))
            return (Data(), 200)
        })
        let made = await WorldPicture(feed: feed) {
            $0.add(GridPart(at, height: 540)); $0.add(BuildingPart(sets: .built))
        }, p = try #require(made),
              c = p.camera(
                  at.latitude,
                  at.longitude,
                  16,
                  60
              )
        let isAsked = await p.rest(c) { asked.withLock { $0 } > 0 }
        #expect(isAsked)
        // (until the map has come to rest, the houses still loading)
        for _ in 0 ..< 60 { await p.draw(c); try await Task.sleep(for: .milliseconds(5)) }
        p.renderer.sleep()
        try await Task.sleep(for: .milliseconds(100))
        asked.withLock { $0 = 0 }
        let isAskedAgain = await p.rest(c) { asked.withLock { $0 } > 0 }
        #expect(isAskedAgain)
        feed.rest()
    }

    /// A train on a high bridge is let go of: the map's middle goes to the land in the middle of the picture, and its plane down to that with the next frame. What stands on the land (a sign, a
    /// vehicle) is put by the new plane at once: by the old one it leapt for one frame, by 65 points once.
    @Test func nothingLeapsAsTheMapComesToRest() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let folder = Self.folder(), at = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = await WorldPicture(feed: TileFeed(folder: folder, fetch: { _ in (Data(), 200) })) { $0.add(GridPart(
            at,
            height: 540
        )) }, p = try #require(made), c = p.camera(at.latitude, at.longitude, 16, 45), r = p.renderer
        for _ in 0 ..< 4 { await p.draw(c) }
        r.follow(.at(600))
        for _ in 0 ..< 400
            where (r.frame?.shift ?? 0) < 580 { await p.draw(c); try await Task.sleep(for: .milliseconds(10)) }
        r.follow(.none)
        await p.draw(c)
        let was = try #require(r.frame), rest = try #require(r.rest(c)), now = p.camera(
            rest.latitude,
            rest.longitude,
            rest.zoom,
            45
        )
        #expect(was.shift > 575 && abs(rest.shift - 540) < 0.1 && r.plane(was) == rest.shift)
        await p.draw(now)
        let f = try #require(r.frame)
        #expect(f.shift == rest.shift && r.plane(f) == f.shift)
        // (and the picture is the same)
        let a = try #require(was.point(was.metres(at, height: 540))), b = try #require(f.point(f.metres(
            at,
            height: 540
        )))
        #expect(hypot(a.x - b.x, a.y - b.y) < 1)
    }

    /// Hills, with a tile on every level down to the 12th. (The app's overview alone is too coarse here for the world to be shown.)
    private static func hills(_ folder: URL) async -> (WorldPicture, LandPart)? {
        let hills = LandTests.tile(8, low: 500, high: 900) { x, y in 500 + 400 * sin(.pi * x) * sin(.pi * y) }
        let feed = TileFeed(folder: folder, fetch: { url in
            guard url.path.hasSuffix(".terrain") else { return (Data(), 200) }
            return (url.pathComponents.dropLast(2).last.flatMap { Int($0) } ?? 99) <= 12 ? (hills, 200) : (Data(), 403)
        })
        // (a level grid at the height of the land in the middle: half of the picture is land, which without a map drawn on it has one colour)
        let land = LandPart(pictures: 24 << 20)
        return await WorldPicture(feed: feed) { $0.add(GridPart(
            CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091),
            height: 545
        )); $0.add(land) }.map { ($0, land) }
    }
    /// Every 5th byte: all four of a pixel in turn.
    private static func seen(_ p: WorldPicture) -> [UInt8] {
        let all = p.bytes
        return stride(from: 0, to: all.count, by: 5).map { all[$0] }
    }

    /// Behind another page the map falls asleep as soon as the world says that it is done. All levels of the land may have come at once then: each waits for the one above it to come in, and
    /// until its turn the picture stands still, although it is not the last one.
    @Test func theWorldIsNotDoneBeforeItsLandHasComeIn() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = await Self.hills(folder), (p, land) = try #require(made), c = p.camera(
            46.5935,
            7.9091,
            14.2,
            60,
            180
        )
        #expect(await p.rest(c) { land.isThere && p.renderer.blend == 1 && p.renderer.isDone(alone: true) })
        let last = Self.seen(p)
        p.renderer.sleep()
        try await Task.sleep(for: .milliseconds(1200))
        await p.draw(c)
        let other = zip(last, Self.seen(p)).count { abs(Int($0) - Int($1)) > 3 }
        #expect(Double(other) < Double(last.count) * 0.001, "\(other) of \(last.count)")
    }

    /// Another page was in front of the map, and the world gave back what it could: the first frame after that is the last one before, all of it.
    @Test func theWorldWakesAsItWas() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = await Self.hills(folder), (p, land) = try #require(made), c = p.camera(
            46.5935,
            7.9091,
            14.2,
            60,
            180
        )
        func seen() -> [UInt8] {
            Self.seen(p)
        }
        var last: [UInt8] = [], same = 0
        for n in 0 ..< 3000 where same < 3 {
            await p.draw(c)
            if n % 10 == 0, land.isThere, p.renderer.blend == 1 {
                let now = seen()
                // (a picture that stays the same is not at rest yet: finer land may still be being copied, and would be in the first frame after the sleep)
                same = now == last && p.renderer.isDone(alone: true) ? same + 1 : 0
                last = now
            }
            try await Task.sleep(for: .milliseconds(4))
        }
        #expect(same == 3 && Set(last).count > 8, "\(p.renderer.blend), \(Set(last).count) shades")
        if let to = ProcessInfo.processInfo.environment["WORLD_PICTURES"] { p.write(to + "/wakes.png") }
        p.renderer.sleep()
        try await Task.sleep(for: .milliseconds(1200))
        await p.draw(c)
        let other = zip(last, seen()).count { abs(Int($0) - Int($1)) > 3 }
        #expect(p.renderer.blend == 1 && Double(other) < Double(last.count) * 0.001, "\(other) of \(last.count)")
    }

    /// Bridges that are not in the picture give their memory back, those in it stay; all of them when nobody sees the world. Each comes again when it is looked at.
    @Test func bridgesGiveTheirMemoryBack() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        // Two bridges 3 km apart, on flat land with a tile on every level down to the 12th.
        let line = BridgeTests.across.line, file = try BridgeTests.file([
            BridgeTests.across,
            BridgeTests.Piece(way: 3, id: 2, line: line.map { $0 + SIMD3(3000, 0, 0) })
        ])
        let land = LandTests.tile(4, low: 500, high: 540) { _, _ in 520 }, folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(folder: folder, fetch: { url in
            // (a tile that is missing is only believed when the file that is always there is)
            guard url.path.hasSuffix(".terrain") else { return (Data(), 200) }
            return (url.pathComponents.dropLast(2).last.flatMap { Int($0) } ?? 99) <= 12 ? (land, 200) : (Data(), 403)
        })
        let bridges = BridgePart { BridgeFile(file) },
            made = await WorldPicture(feed: feed) { $0.add(LandPart(pictures: 24 << 20)); $0.add(bridges) },
            p = try #require(made)
        #expect(p.renderer.troubles == [])
        // (from above the first to the west, from above the second to the east: the other one is behind)
        let views = [(0.0, 270.0), (3000, 90)]
            .map { v in let at = BridgeTests.frame.place(SIMD2(v.0, 0)); return p.camera(
                at.latitude,
                at.longitude,
                17,
                60,
                v.1
            ) }
        func look(_ i: Int, until: () -> Bool) async throws {
            // (and until the land is known well enough for the world to be shown, and the bridges stand on the finest of it. A square is looked at again after a second,
            // `BridgeUpkeep`: for longer than that nothing new)
            func isThere() -> Bool {
                p.renderer.blend == 1 && bridges.numbers.making == 0 && until()
            }
            var last = bridges.numbers, since = ContinuousClock.now
            let began = since
            while since.duration(to: .now) < .seconds(1.5), began.duration(to: .now) < .seconds(12) {
                await p.draw(views[i])
                if !isThere() || bridges.numbers != last { (last, since) = (bridges.numbers, .now) }
                try await Task.sleep(for: .milliseconds(4))
            }
            #expect(isThere(), "\(bridges.numbers), \(p.renderer.blend)")
        }
        try await look(0) { bridges.numbers.triangles > 0 }
        let one = bridges.numbers
        try await look(1) { bridges.numbers.bytes > one.bytes * 3 / 2 && bridges.numbers.triangles > 0 }
        let both = bridges.numbers
        p.renderer.shrink()
        let seen = bridges.numbers
        #expect(seen.squares == 1 && seen.triangles == both.triangles)
        #expect(seen.bytes < both.bytes && seen.bytes > 0, "\(seen) \(both)")
        // What was in the picture is still drawn, without being made again.
        await p.draw(views[1])
        #expect(bridges.numbers.triangles == both.triangles)
        try await look(0) { bridges.numbers.triangles == one.triangles }
        // Flat, nobody sees any of them. (The world stays for a few frames, until the flat map is back under it.)
        for _ in 0 ..< 9 where p.renderer.blend > 0 { await p.draw(p.camera(
            BridgeTests.middle.latitude,
            BridgeTests.middle.longitude,
            17,
            0
        )) }
        #expect(p.renderer.blend == 0)
        p.renderer.shrink()
        let none = bridges.numbers
        #expect(none.squares == 0 && none.triangles == 0 && none.bytes == 0)
        try await look(0) { bridges.numbers.triangles == one.triangles }
    }

    /// More tiles of trees than are kept: only those go that are not in the picture, neither before the world is shown nor while it is.
    @Test func treesInThePictureStay() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let at = CLLocationCoordinate2D(latitude: 46.9466, longitude: 7.4442), here = TreeGrid.key(at),
            folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A tree in the middle of every tile within reach.
        var files: [String: Data] = [:]
        for x in here.x - 9 ... here.x + 9 { for y in here.y - 13 ... here.y + 13 {
            let r = TreeGrid.rect(TileKey(TreeGrid.level, Int(x), Int(y))), lon = (r.west + r.east) * 180 - 180,
                lat = atan(sinh(.pi * (1 - r.north - r.south))) * 180 / .pi
            files["/\(TreeGrid.level)/\(x)/\(y).i3dm"] = TreeFileTests.file([(lat, lon, 520, 20)])
        } }
        let land = LandTests.tile(4, low: 500, high: 540) { _, _ in 520 }, holds = OSAllocatedUnfairLock(initialState: (
            land: true,
            trees: false
        ))
        let feed = TileFeed(folder: folder, fetch: { [files] url in
            if url.path.hasSuffix(".terrain") {
                let level = url.pathComponents.dropLast(2).last.flatMap { Int($0) } ?? 99
                while level > 6, holds.withLock({ $0.land }) { try await Task.sleep(for: .milliseconds(2)) }
                return level <= 12 ? (land, 200) : (Data(), 403)
            }
            guard url.path.hasSuffix(".i3dm") else { return (Data(), 200) }
            while holds.withLock({ $0.trees }) { try await Task.sleep(for: .milliseconds(2)) }
            return files.first { url.path.hasSuffix($0.key) }.map { ($0.value, 200) } ?? (Data(), 403)
        })
        let trees = TreePart(),
            made = await WorldPicture(feed: feed) { $0.add(LandPart(pictures: 24 << 20)); $0.add(trees) },
            p = try #require(made)
        trees.most = 4
        func look(_ bearing: Double, until: () -> Bool) async throws {
            let began = ContinuousClock.now
            while !until(), began.duration(to: .now) < .seconds(20) { await p.draw(p.camera(
                at.latitude,
                at.longitude,
                16.5,
                60,
                bearing
            )); try await Task.sleep(for: .milliseconds(2)) }
            #expect(until(), "\(trees.numbers), \(p.renderer.blend)")
        }
        // The land is only known coarsely yet, so the world is not shown.
        try await look(0) { trees.numbers.tiles > 3 * trees.most }
        #expect(p.renderer.blend == 0 && !p.renderer.context.isSeen)
        holds.withLock { $0.land = false }
        try await look(0) {
            p.renderer.blend == 1 && trees.numbers.seen > 3 * trees.most && trees.numbers.placed >= trees.numbers.seen
        }
        #expect(p.renderer.context.isSeen)
        // Round to the other side, where the trees come when those of the first are long out of the picture.
        holds.withLock { $0.trees = true }
        for _ in 0 ..< 20 { await p.draw(p.camera(at.latitude, at.longitude, 16.5, 60, 180)) }
        let before = trees.numbers.tiles
        holds.withLock { $0.trees = false }
        var most = 0, fell = false
        try await look(180) {
            let n = trees.numbers
            (fell, most) = (fell || n.seen < most / 2, max(most, n.seen))
            // (with those of the first side there would be about twice as many tiles as before)
            return n.seen > 3 * trees.most && n.placed >= n.seen && n.tiles < before + n.seen / 2
        }
        #expect(!fell && before > 3 * trees.most, "\(before), \(most), \(trees.numbers)")
    }

    /// The trees of a tile that is given up while they are being placed take no memory.
    @Test func treesThatAreGivenUpLeaveNothing() async throws {
        guard Self.hasLand else { return }
        let places = [(46.9466, 7.4442), (46.9466, 7.5442)], folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = Dictionary(uniqueKeysWithValues: places.map { p in
            let k = TreeGrid.key(CLLocationCoordinate2D(latitude: p.0, longitude: p.1))
            return (
                "/\(k.level)/\(k.x)/\(k.y).i3dm",
                TreeFileTests.both([TreeFileTests.file([(p.0, p.1, 540, 20), (p.0 + 0.0002, p.1, 543, 12)])])
            )
        })
        let second = TreeGrid.key(CLLocationCoordinate2D(latitude: places[1].0, longitude: places[1].1)),
            comes = OSAllocatedUnfairLock(initialState: false)
        let feed = TileFeed(folder: folder, fetch: { url in
            if url.path.hasSuffix(".terrain") { throw URLError(.notConnectedToInternet) }
            if url.path
                .hasSuffix("/\(second.level)/\(second.x)/\(second.y).i3dm")
            {
                while !comes.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) }
            }
            if url.path
                .hasSuffix(".i3dm")
            { return files.first { url.path.hasSuffix($0.key) }.map { ($0.value, 200) } ?? (
                Data(),
                403
            ) }
            return (Data(), 200)
        })
        let trees = TreePart(),
            made = await WorldPicture(feed: feed) { $0.add(LandPart(pictures: 24 << 20)); $0.add(trees) },
            p = try #require(made)
        // The first tile's trees are placed for as long as the test wants.
        var isHeld = false, goesOn = false, isDone = false
        trees.slowly = {
            guard !isHeld else { return }
            isHeld = true
            while !goesOn { try? await Task.sleep(for: .milliseconds(2)) }
            isDone = true
        }
        func look(_ i: Int, until: () -> Bool) async throws {
            for _ in 0 ..< 2000
                where !until()
            {
                await p.draw(p.camera(places[i].0, places[i].1, 16.5, 55)); try await Task.sleep(for: .milliseconds(2))
            }
            #expect(until())
        }
        try await look(0) { isHeld }
        trees.limit = 1
        // (a tile seen in the last 8 frames is not given up: the second one comes when the first is out of sight for longer)
        for _ in 0 ..< 20 { await p.draw(p.camera(places[1].0, places[1].1, 16.5, 55)) }
        comes.withLock { $0 = true }
        try await look(1) { trees.numbers.placed == 1 }
        #expect(trees.numbers.tiles == 1)
        let one = trees.numbers.bytes
        goesOn = true
        try await look(1) { isDone }
        for _ in 0 ..< 20 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(trees.numbers.bytes == one && one > 0)
    }
}
