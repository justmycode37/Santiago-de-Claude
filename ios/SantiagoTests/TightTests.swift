// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import Testing
@testable import Santiago

/// (Side branch only.) A store so small that all which is not in use goes at once: does a map that stands still come to rest?
@MainActor struct TightTests {
    @Test func aFullStore() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let valleys = LandTests.tile(64, low: 400, high: 1500) { x, _ in 1434 - 900 * pow(sin(8 * .pi * x), 2) }, flat = LandTests.tile(2, low: 1400, high: 1500) { _, _ in 1434 }
        for (name, coarse) in [("flat", flat), ("valleys", valleys)] { for limit in [96 << 20, 1] {
            let folder = FileManager.default.temporaryDirectory.appending(path: "tight-\(UUID().uuidString)"), feed = TileFeed(folder: folder, fetch: { url in
                guard url.path.hasSuffix(".terrain") else { return (Data(), 200) }
                return ((url.pathComponents.dropLast(2).last.flatMap { Int($0) } ?? 99) <= 9 ? coarse : flat, 200)
            })
            defer { try? FileManager.default.removeItem(at: folder) }
            let land = LandPart(pictures: 24 << 20), made = await WorldPicture(feed: feed) { $0.add(land) }, p = try #require(made), c = p.camera(47.051514, 8.310127, 18, 60, 270)
            land.store.limit = limit
            var wants = true, frames = 0, came = 0, half = false
            let began = ContinuousClock.now
            p.renderer.wantsFrame = { wants = true }
            while began.duration(to: .now) < .seconds(14) {
                if !half, began.duration(to: .now) > .seconds(8) { (half, frames, came) = (true, 0, land.store.version) }
                if wants { wants = false; frames += 1; await p.draw(c) } else { try await Task.sleep(for: .milliseconds(4)) }
            }
            print("TIGHT \(name), limit \(limit): in the last 6 s \(frames) frames, \(land.store.version - came) tiles came; \(land.store.bytes >> 10) kB, \(land.store.slots.count) tiles there")
            p.renderer.end(); feed.rest()
        } }
    }
}
