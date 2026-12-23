// LOGIC_TEST
import CoreLocation
import Foundation
import os
import simd
import Testing
@testable import Santiago

/// Unit tests for the fast 3D world loading path: availability bitmaps, separated local/network lanes,
/// shared-source deduplication, coalesced proofs, Low Data Mode caps, parallel terrain prediction,
/// building availability filtering, and opportunistic prefetching.
@Suite(.serialized) struct WorldLoadTests {

    private static func restoreFastMode() { WorldLoadMode.legacy = false }

    // MARK: - WorldIndex

    @Test func worldIndexCoversSwissHubsAndRejectsInvalidData() throws {
        let index = try #require(WorldIndex.app)
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let lauterbrunnen = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)

        // Terrain availability at levels 10..18 for key hubs
        for place in [bern, zurich, lauterbrunnen] {
            for lvl in 10...16 {
                let k = LandGrid.key(lvl, place)
                #expect(index.hasLand(k) == true, "expected terrain at z\(lvl) for \(place)")
            }
        }
        // Outside Switzerland: terrain absent
        #expect(index.hasLand(TileKey(12, 10, 10)) == false)
        // Wrong terrain tag safely falls back to nil (unknown -> do not filter)
        #expect(index.hasLand(LandGrid.key(12, bern), day: 19990101) == nil)

        // Building availability for Bern & Zürich in sb3_0
        let sb3 = BuildingSets.built.sets[0]
        for place in [bern, zurich] {
            let cell = try #require(sb3.cell(at: place))
            #expect(index.hasBuilding(set: sb3.name, day: sb3.day, x: Int(cell.key.x), y: Int(cell.key.y)) == true)
        }
        // Out-of-bounds cell returns false; mismatched release date returns nil
        #expect(index.hasBuilding(set: "sb3_0", day: sb3.day, x: 0, y: 0) == false)
        #expect(index.hasBuilding(set: "sb3_0", day: 20990101, x: 1000, y: 1000) == nil)

        // Trees at Bern / Zürich (check nearby 3x3 neighborhood has vegetation)
        let tk = TreeGrid.key(bern)
        var anyTree = false
        for dy in -1...1 { for dx in -1...1 {
            if index.hasTree(x: Int(tk.x) + dx, y: Int(tk.y) + dy) == true { anyTree = true }
        } }
        #expect(anyTree)
        #expect(index.hasTree(x: 0, y: 0) == false)

        // Corrupt files safely refused
        #expect(WorldIndex(Data()) == nil)
        #expect(WorldIndex(Data("SNWI".utf8) + Data(count: 32)) == nil)
    }

    // MARK: - TileFeed Fast Path

    private struct SlowSource: TileSource {
        let name: String, version = 1
        func url(_ k: TileKey) -> URL? { URL(string: "https://3d.geo.admin.ch/\(name)/\(k.x)") }
        func decode(_ data: Data, _ k: TileKey) throws -> TileBlob? {
            var w = TileBlob.Writer()
            w.add([UInt8](data))
            return try w.blob()
        }
    }

    private struct BundledSource: TileSource {
        let name = "bundled-local", version = 1
        func hasInside(_ k: TileKey) -> Bool { true }
        func inside(_ k: TileKey) -> Data? { Data("local-\(k.x)".utf8) }
        func url(_ k: TileKey) -> URL? { nil }
        func decode(_ data: Data, _ k: TileKey) throws -> TileBlob? {
            var w = TileBlob.Writer()
            w.add([UInt8](data))
            return try w.blob()
        }
    }

    private struct EmptyProofSource: TileSource {
        let name = "proof-test", version = 1
        func url(_ k: TileKey) -> URL? { URL(string: "https://3d.geo.admin.ch/miss/\(k.x)") }
        func proof(_ k: TileKey) -> URL? { URL(string: "https://3d.geo.admin.ch/proof") }
        func decode(_ data: Data, _ k: TileKey) throws -> TileBlob? { nil }
    }

    /// Stored / bundled tiles use their own local lane and deliver immediately even when all network slots are busy.
    @Test @MainActor func localLaneNeverWaitsBehindNetwork() async throws {
        Self.restoreFastMode()
        let folder = FileManager.default.temporaryDirectory.appending(path: "world-local-lane-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let feed = TileFeed(folder: folder, fetch: { _ in
            try await Task.sleep(for: .seconds(10))
            return (Data("slow".utf8), 200)
        })
        let netSrc = feed.add(SlowSource(name: "slow-net")) { _, _ in }
        var gotLocal = false
        let localSrc = feed.add(BundledSource()) { _, blob in
            if blob != nil { gotLocal = true }
        }
        // Saturate network lane with 30 slow wishes, then ask for 1 local bundled tile.
        feed.want(netSrc, (0..<30).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        try await Task.sleep(for: .milliseconds(20))
        feed.want(localSrc, [TileQueue.Wish(key: TileKey(6, 1, 1), rank: 100)])

        for _ in 0..<200 where !gotLocal {
            try await Task.sleep(for: .milliseconds(5))
            feed.deliver()
        }
        feed.rest()
        #expect(gotLocal)
    }

    /// Two sources sharing `(name, version)` deduplicate in-flight fetches and both receive the decoded tile.
    @Test @MainActor func sharedSourcesDeduplicateInFlightRequests() async throws {
        Self.restoreFastMode()
        let folder = FileManager.default.temporaryDirectory.appending(path: "world-dedup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let fetches = OSAllocatedUnfairLock(initialState: 0)
        let feed = TileFeed(folder: folder, fetch: { _ in
            fetches.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(40))
            return (Data("shared-tile".utf8), 200)
        })
        var gotA = false, gotB = false
        let srcA = feed.add(SlowSource(name: "shared-vec")) { _, b in if b != nil { gotA = true } }
        let srcB = feed.add(SlowSource(name: "shared-vec")) { _, b in if b != nil { gotB = true } }
        let k = TileKey(14, 8530, 5770)
        feed.want(srcA, [TileQueue.Wish(key: k, rank: 10)])
        feed.want(srcB, [TileQueue.Wish(key: k, rank: 20)])

        for _ in 0..<300 where !(gotA && gotB) {
            try await Task.sleep(for: .milliseconds(5))
            feed.deliver()
        }
        #expect(gotA && gotB)
        #expect(fetches.withLock { $0 } == 1)
    }

    /// Concurrent 403s coalesce onto a single proof request instead of flooding the proof URL.
    @Test @MainActor func concurrentEmptyResponsesCoalesceProofRequests() async throws {
        Self.restoreFastMode()
        let folder = FileManager.default.temporaryDirectory.appending(path: "world-proof-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let proofCount = OSAllocatedUnfairLock(initialState: 0)
        let feed = TileFeed(folder: folder, fetch: { url in
            if url.path == "/proof" {
                proofCount.withLock { $0 += 1 }
                try await Task.sleep(for: .milliseconds(30))
                return (Data("ok".utf8), 200)
            }
            return (Data(), 403)
        })
        var empties = 0
        let src = feed.add(EmptyProofSource()) { _, blob in if blob == nil { empties += 1 } }
        feed.want(src, (0..<12).map { TileQueue.Wish(key: TileKey(11, $0, 0), rank: Float($0)) })
        for _ in 0..<400 where empties < 12 {
            try await Task.sleep(for: .milliseconds(5))
            feed.deliver()
        }
        #expect(empties == 12)
        #expect(proofCount.withLock { $0 } == 1)
    }

    /// Low Data Mode reduces network concurrency to at most 6 simultaneous fetches.
    @Test @MainActor func constrainedNetworkCapsConcurrency() async throws {
        Self.restoreFastMode()
        let folder = FileManager.default.temporaryDirectory.appending(path: "world-lean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let tracker = OSAllocatedUnfairLock(initialState: (active: 0, peak: 0))
        let feed = TileFeed(folder: folder, fetch: { _ in
            tracker.withLock { s in s.active += 1; s.peak = max(s.peak, s.active) }
            try await Task.sleep(for: .milliseconds(35))
            tracker.withLock { $0.active -= 1 }
            return (Data("ok".utf8), 200)
        })
        feed.isConstrained = true
        try await Task.sleep(for: .milliseconds(10))
        var done = 0
        let src = feed.add(SlowSource(name: "lean-cap")) { _, _ in done += 1 }
        feed.want(src, (0..<14).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        for _ in 0..<400 where done < 14 {
            try await Task.sleep(for: .milliseconds(5))
            feed.deliver()
        }
        #expect(done == 14)
        #expect(tracker.withLock { $0.peak } <= 6)
    }

    // MARK: - Parallel Terrain Prediction & Building Filtering

    @Test func landTreePredictsDescendantsWithoutSequentialWaterfall() {
        Self.restoreFastMode()
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1)
        var tree = LandTree()
        tree.choose(frame, error: 0.25, slots: [:], empty: [])
        let levels = Set(tree.wishes.map { Int($0.key.level) })
        // Predicts z6 roots plus bundled z7..9 and z10 in a single pass instead of waiting for z6 to arrive first.
        #expect(levels.contains(6) && levels.contains(9) && levels.contains(10))
    }

    @Test func buildingChoiceFiltersUnavailableCellsAndRespectsLean() {
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1)
        let sets = BuildingSets.built.sets

        let corners = BuildingChoice.seen(frame, reach: BuildingChoice.reach, low: 150)
        var rawCells = Set<TileKey>()
        for s in sets {
            let ground = BuildingChoice.Ground(s, frame, land: 540)
            s.each(in: corners) { x, y in
                if ground.away(x, y).eye <= BuildingChoice.reach { rawCells.insert(TileKey(s.level, x, y)) }
            }
        }
        let fastWishes = BuildingChoice.wishes(frame, sets, .init(most: 2000), reach: BuildingChoice.reach, land: 540, isKnown: { _ in false })

        // Availability bitmap eliminates unavailable cells so fast wishes are strictly fewer and every key is unique.
        #expect(fastWishes.count < rawCells.count)
        #expect(Set(fastWishes.map(\.key)).count == fastWishes.count)

        // Panning ahead adds lookahead cells when not in Low Data Mode, and skips them when lean == true.
        let panWishes = BuildingChoice.wishes(frame, sets, .init(most: 2000), reach: BuildingChoice.reach, land: 540, panVel: SIMD2(120, 0), lean: false, isKnown: { _ in false })
        let leanWishes = BuildingChoice.wishes(frame, sets, .lean, reach: BuildingChoice.Limits.lean.reach, land: 540, panVel: SIMD2(120, 0), lean: true, isKnown: { _ in false })
        #expect(panWishes.count >= fastWishes.count)
        #expect(leanWishes.count <= BuildingChoice.Limits.lean.most)
    }

    // MARK: - Prefetch Planning & Low Data Mode Guard

    @Test @MainActor func prefetchPlansSwissPlacesAndStopsInLowDataMode() async throws {
        Self.restoreFastMode()
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let nearBern = CLLocationCoordinate2D(latitude: 46.9495, longitude: 7.4395) // within 350 m -> deduplicated
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let ocean = CLLocationCoordinate2D(latitude: 10, longitude: 10)

        let plan = WorldPrefetch.plan(places: [bern, nearBern, zurich, ocean], sets: .built, index: WorldIndex.app)
        #expect(!plan.land.isEmpty && !plan.base.isEmpty && !plan.relief.isEmpty && !plan.buildings.isEmpty)
        // Deduplication kept 2 Swiss hubs (Bern + Zürich), skipped ocean & nearBern
        #expect(plan.base.count == 2 && plan.relief.count == 2)
        // Every prefetch wish stays strictly behind visible tiles (rank >= 50_000)
        #expect((plan.land + plan.base + plan.relief + plan.buildings).allSatisfy { $0.rank >= 50_000 })

        // Low Data Mode must prevent any prefetch fetch from executing
        let folder = FileManager.default.temporaryDirectory.appending(path: "world-prefetch-lean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetched = OSAllocatedUnfairLock(initialState: 0)
        let feed = TileFeed(folder: folder, fetch: { _ in
            fetched.withLock { $0 += 1 }
            return (Data(), 403)
        })
        let prefetch = WorldPrefetch(feed: feed, sets: .built)
        prefetch.setNetwork(offline: false, lean: true)
        prefetch.setDestination(bern)
        try await Task.sleep(for: .milliseconds(150))
        #expect(fetched.withLock { $0 } == 0)
        prefetch.stop()
    }
}
