// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import os
import Testing
@testable import Santiago

/// The land and the trees with a service that does not answer, or not in time.
@MainActor struct WorldRestTests {
    private static func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: "rest-\(UUID().uuidString)") }

    /// Without the app's overview, as in the logic tests on the Mac, there is no land offline, and without land nothing to draw or to put trees on.
    private static var hasLand: Bool { MTLCreateSystemDefaultDevice() != nil && LandOverview.app != nil }

    /// Without a connection the land that is in the app is drawn, and then the map rests, although nearly all of its tiles are missing.
    @Test func offlineTheMapRests() async throws {
        guard Self.hasLand else { return }
        let folder = Self.folder(), feed = TileFeed(folder: folder) { _ in throw URLError(.notConnectedToInternet) }, land = LandPart(pictures: 24 << 20)
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = await WorldPicture(feed: feed) { $0.add(land); $0.add(TreePart()) }, p = try #require(made)
        #expect(p.renderer.troubles == [])
        var wants = true, frames = 0, quiet = ContinuousClock.now
        p.renderer.wantsFrame = { wants = true }
        let c = p.camera(46.9466, 7.4442, 15, 60), began = ContinuousClock.now
        while quiet.duration(to: .now) < .seconds(1.5), began.duration(to: .now) < .seconds(30) {
            if wants { wants = false; frames += 1; await p.draw(c); quiet = .now } else { try await Task.sleep(for: .milliseconds(4)) }
        }
        #expect(quiet.duration(to: .now) >= .seconds(1.5), "\(frames) frames, and no end")
        #expect(land.isThere && feed.counts.failed > 0 && feed.counts.network > 0)
    }

    /// Another page was in front of the map, and the world gave back what it could: the first frame after that is the last one before, all of it.
    @Test func theWorldWakesAsItWas() async throws {
        guard Self.hasLand else { return }
        let folder = Self.folder(), feed = TileFeed(folder: folder) { _ in throw URLError(.notConnectedToInternet) }, land = LandPart(pictures: 24 << 20)
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = await WorldPicture(feed: feed) { $0.add(land) }, p = try #require(made), c = p.camera(46.5935, 7.9091, 14.2, 60, 180)
        var last: [UInt8] = [], same = 0
        let isAtRest = await p.rest(c) {
            let now = p.bytes
            same = now == last ? same + 1 : 0
            last = now
            return land.isThere && p.renderer.blend == 1 && same >= 3
        }
        // (a map at rest asks for no more frames)
        if !isAtRest { #expect(land.isThere && p.renderer.blend == 1) }
        await p.draw(c)
        let before = p.bytes
        p.renderer.sleep()
        try await Task.sleep(for: .milliseconds(1200))
        await p.draw(c)
        let after = p.bytes, other = zip(before, after).count { abs(Int($0) - Int($1)) > 3 }
        #expect(p.renderer.blend == 1 && Double(other) < Double(before.count) * 0.001, "\(other) of \(before.count)")
    }

    /// The trees of a tile that is given up while they are being placed take no memory.
    @Test func treesThatAreGivenUpLeaveNothing() async throws {
        guard Self.hasLand else { return }
        let places = [(46.9466, 7.4442), (46.9466, 7.5442)], folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = Dictionary(uniqueKeysWithValues: places.map { p in
            let k = TreeGrid.key(CLLocationCoordinate2D(latitude: p.0, longitude: p.1))
            return ("/\(k.level)/\(k.x)/\(k.y).i3dm", TreeFileTests.both([TreeFileTests.file([(p.0, p.1, 540, 20), (p.0 + 0.0002, p.1, 543, 12)])]))
        })
        let second = TreeGrid.key(CLLocationCoordinate2D(latitude: places[1].0, longitude: places[1].1)), comes = OSAllocatedUnfairLock(initialState: false)
        let feed = TileFeed(folder: folder) { url in
            if url.path.hasSuffix(".terrain") { throw URLError(.notConnectedToInternet) }
            if url.path.hasSuffix("/\(second.level)/\(second.x)/\(second.y).i3dm") { while !comes.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) } }
            if url.path.hasSuffix(".i3dm") { return files.first { url.path.hasSuffix($0.key) }.map { ($0.value, 200) } ?? (Data(), 403) }
            return (Data(), 200)
        }
        let trees = TreePart(), made = await WorldPicture(feed: feed) { $0.add(LandPart(pictures: 24 << 20)); $0.add(trees) }, p = try #require(made)
        // The first tile's trees are placed for as long as the test wants.
        var isHeld = false, goesOn = false, isDone = false
        trees.slowly = {
            guard !isHeld else { return }
            isHeld = true
            while !goesOn { try? await Task.sleep(for: .milliseconds(2)) }
            isDone = true
        }
        func look(_ i: Int, until: () -> Bool) async throws {
            for _ in 0..<2000 where !until() { await p.draw(p.camera(places[i].0, places[i].1, 16.5, 55)); try await Task.sleep(for: .milliseconds(2)) }
            #expect(until())
        }
        try await look(0) { isHeld }
        trees.limit = 1
        // (a tile seen in the last 8 frames is not given up: the second one comes when the first is out of sight for longer)
        for _ in 0..<20 { await p.draw(p.camera(places[1].0, places[1].1, 16.5, 55)) }
        comes.withLock { $0 = true }
        try await look(1) { trees.numbers.placed == 1 }
        #expect(trees.numbers.tiles == 1)
        let one = trees.numbers.bytes
        goesOn = true
        try await look(1) { isDone }
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(trees.numbers.bytes == one && one > 0)
    }
}
