// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import Metal
import os
import simd
import Testing
@testable import Santiago

/// Unit tests for Piece 1 of fast 3D world loading: separated local/network lanes, HTTP/2 host concurrency,
/// `isSlow` reservation across lanes/host/decoders, coalesced proofs, Low Data Mode cap, priority upload delivery,
/// and non-blocking async disk writes.
@Suite struct WorldLoadTests {
    private struct NetSource: TileSource {
        let name: String, version = 1, isSlow: Bool, host: String, countsTowardUpload: Bool
        var networkHost: String { host }
        init(name: String, isSlow: Bool = false, host: String = "3d.geo.admin.ch", countsTowardUpload: Bool = true) {
            (self.name, self.isSlow, self.host, self.countsTowardUpload) = (name, isSlow, host, countsTowardUpload)
        }
        func url(_ k: TileKey) -> URL? {
            URL(string: "https://\(host)/\(name)/\(k.x)")
        }
        func decode(_ data: Data, _ k: TileKey) throws -> TileBlob? {
            var w = TileBlob.Writer()
            w.add([UInt8](data))
            return try w.blob()
        }
    }

    private struct BundledSource: TileSource {
        let name = "bundled-local", version = 1
        func hasInside(_ k: TileKey) -> Bool {
            true
        }
        func inside(_ k: TileKey) -> Data? {
            Data("local-\(k.x)".utf8)
        }
        func url(_ k: TileKey) -> URL? {
            nil
        }
        func decode(_ data: Data, _ k: TileKey) throws -> TileBlob? {
            var w = TileBlob.Writer()
            w.add([UInt8](data))
            return try w.blob()
        }
    }

    private struct EmptyProofSource: TileSource {
        let name = "proof-test", version = 1
        func url(_ k: TileKey) -> URL? {
            URL(string: "https://3d.geo.admin.ch/miss/\(k.x)")
        }
        func proof(_ k: TileKey) -> URL? {
            URL(string: "https://3d.geo.admin.ch/proof")
        }
        func decode(_ data: Data, _ k: TileKey) throws -> TileBlob? {
            nil
        }
    }

    /// A service asks for five minutes without a question: what is on the disk comes all the same, and of what is not it is known that it cannot be had, so that something else comes in its place.
    @Test @MainActor func aServiceThatWantsQuietDoesNotHoldBackTheDisk() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-quiet-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = OSAllocatedUnfairLock(initialState: 0.0), isQuiet = OSAllocatedUnfairLock(initialState: false),
            asked = OSAllocatedUnfairLock(initialState: 0)
        let source = NetSource(name: "quiet"), kept = TileKey(12, 1, 0), first = TileKey(12, 2, 0), second = TileKey(
            12,
            3,
            0
        )
        let fetch: TileFeed.Fetch = { _ in
            asked.withLock { $0 += 1 }
            if isQuiet.withLock({ $0 }) { throw TileFeed.Busy(seconds: 300) }
            return (Data([1]), 200)
        }
        func wait(_ feed: TileFeed, until isDone: () -> Bool) async throws {
            for _ in 0 ..< 4000 where !isDone() { feed.deliver(); try await Task.sleep(for: .milliseconds(2)) }
        }
        let seed = TileFeed(folder: folder, fetch: fetch)
        var seeded = false
        let from = seed.add(source) { _, _ in seeded = true }
        seed.want(from, [TileQueue.Wish(key: kept, rank: 0)])
        try await wait(seed) { seeded }
        let file = folder.appending(path: "quiet-1/12-1-0")
        for _ in 0 ..< 4000
            where !FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(for: .milliseconds(2)) }

        isQuiet.withLock { $0 = true }
        let feed = TileFeed(folder: folder, clock: { now.withLock { $0 } }, fetch: fetch)
        var got: [TileKey] = [], frames = 0
        feed.arrived = { frames += 1 }
        let n = feed.add(source) { key, _ in got.append(key) }
        func hasFailed(_ k: TileKey) -> Bool {
            feed.hasFailed(TileQueue.Job(source: n, key: k))
        }
        #expect(!feed.hasFailures && !hasFailed(first))
        feed.want(n, [TileQueue.Wish(key: first, rank: 0)])
        try await wait(feed) { feed.counts.failed == 1 && !feed.isBusy }
        #expect(feed.hasFailures && hasFailed(first) && hasFailed(second) && !hasFailed(kept) && frames > 0)
        feed.want(n, [TileQueue.Wish(key: first, rank: 0), TileQueue.Wish(key: kept, rank: 1)])
        try await wait(feed) { !got.isEmpty }
        #expect(got == [kept] && asked.withLock { $0 } == 2, "it is not asked")
        // The time is over: it is asked again.
        isQuiet.withLock { $0 = false }
        now.withLock { $0 = 301 }
        feed.want(n, [TileQueue.Wish(key: first, rank: 0)])
        try await wait(feed) { got.count == 2 }
        #expect(got.last == first && !feed.hasFailures)
        feed.rest()
    }

    /// Stored and bundled tiles run in the local lane and deliver immediately even when all network slots are blocked.
    @Test @MainActor func localLaneNeverWaitsBehindNetwork() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-local-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let feed = TileFeed(folder: folder, fetch: { _ in
            try await Task.sleep(for: .seconds(10))
            return (Data("slow".utf8), 200)
        })
        let netSrc = feed.add(NetSource(name: "slow-net")) { _, _ in }
        var gotLocal = false
        let localSrc = feed.add(BundledSource()) { _, blob in if blob != nil { gotLocal = true } }
        feed.want(netSrc, (0 ..< 30).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        try await Task.sleep(for: .milliseconds(20))
        feed.want(localSrc, [TileQueue.Wish(key: TileKey(6, 1, 1), rank: 500)])

        for _ in 0 ..< 200 where !gotLocal {
            try await Task.sleep(for: .milliseconds(5))
            feed.deliver()
        }
        feed.rest()
        #expect(gotLocal)
    }

    /// HTTP/2 multiplexing allows more than the legacy 6 concurrent requests on 3d.geo.admin.ch.
    @Test @MainActor func networkConcurrencyExceedsLegacySix() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-h2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let tracker = OSAllocatedUnfairLock(initialState: (active: 0, peak: 0))
        let feed = TileFeed(folder: folder, fetch: { _ in
            tracker.withLock { s in s.active += 1; s.peak = max(s.peak, s.active) }
            try await Task.sleep(for: .milliseconds(60))
            tracker.withLock { $0.active -= 1 }
            return (Data("ok".utf8), 200)
        })
        var done = 0
        let src = feed.add(NetSource(name: "h2-land")) { _, _ in done += 1 }
        feed.want(src, (0 ..< 16).map { TileQueue.Wish(key: TileKey(12, $0, 0), rank: Float($0)) })
        for _ in 0 ..< 400 where done < 16 {
            try await Task.sleep(for: .milliseconds(5))
            feed.deliver()
        }
        #expect(done == 16)
        #expect(tracker.withLock { $0.peak } >= 10)
    }

    /// Slow sources (`isSlow = true`, houses/trees) never take more than half of the host gate or queue, so land on the same host runs immediately.
    @Test @MainActor func slowBuildingsNeverStarveFastLandOnSameHost() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-slow-host-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let feed = TileFeed(folder: folder, fetch: { url in
            if url.path.contains("houses") {
                try await Task.sleep(for: .seconds(10))
            }
            return (Data("ok".utf8), 200)
        })
        let houses = feed.add(NetSource(name: "houses", isSlow: true, host: "3d.geo.admin.ch")) { _, _ in }
        var gotLand = 0
        let land = feed
            .add(NetSource(name: "land-fast", isSlow: false, host: "3d.geo.admin.ch")) { _, _ in gotLand += 1 }
        feed.want(houses, (0 ..< 30).map { TileQueue.Wish(key: TileKey(11, $0, 0), rank: Float($0)) })
        try await Task.sleep(for: .milliseconds(30))
        feed.want(land, (0 ..< 8).map { TileQueue.Wish(key: TileKey(12, $0, 0), rank: 1000 + Float($0)) })

        for _ in 0 ..< 250 where gotLand < 8 {
            try await Task.sleep(for: .milliseconds(5))
            feed.deliver()
        }
        feed.rest()
        #expect(gotLand == 8)
    }

    /// Concurrent 403s coalesce onto one single proof check instead of flooding the proof URL.
    @Test @MainActor func concurrentEmptyResponsesCoalesceProofRequests() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-proof-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let proofCount = OSAllocatedUnfairLock(initialState: 0)
        let feed = TileFeed(folder: folder, fetch: { url in
            if url.path == "/proof" {
                proofCount.withLock { $0 += 1 }
                try await Task.sleep(for: .milliseconds(35))
                return (Data("ok".utf8), 200)
            }
            return (Data(), 403)
        })
        var empties = 0
        let src = feed.add(EmptyProofSource()) { _, blob in if blob == nil { empties += 1 } }
        feed.want(src, (0 ..< 12).map { TileQueue.Wish(key: TileKey(11, $0, 0), rank: Float($0)) })
        for _ in 0 ..< 400 where empties < 12 {
            try await Task.sleep(for: .milliseconds(5))
            feed.deliver()
        }
        #expect(empties == 12)
        #expect(proofCount.withLock { $0 } == 1)
    }

    /// Low Data Mode caps network concurrency to at most 6 simultaneous fetches.
    @Test @MainActor func constrainedNetworkCapsConcurrency() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-lean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let tracker = OSAllocatedUnfairLock(initialState: (active: 0, peak: 0))
        let feed = TileFeed(folder: folder, fetch: { _ in
            tracker.withLock { s in s.active += 1; s.peak = max(s.peak, s.active) }
            try await Task.sleep(for: .milliseconds(40))
            tracker.withLock { $0.active -= 1 }
            return (Data("ok".utf8), 200)
        })
        feed.isConstrained = true
        try await Task.sleep(for: .milliseconds(15))
        var done = 0
        let src = feed.add(NetSource(name: "lean-cap")) { _, _ in done += 1 }
        feed.want(src, (0 ..< 14).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        for _ in 0 ..< 400 where done < 14 {
            try await Task.sleep(for: .milliseconds(5))
            feed.deliver()
        }
        #expect(done == 14)
        #expect(tracker.withLock { $0.peak } <= 6)
    }

    /// Per-host seat accounting prevents 3d.geo.admin.ch land jobs from blocking vectortiles.geo.admin.ch ground tiles, and reserves a quarter of shared 3d seats for houses even when land ranks ahead.
    @Test @MainActor func perHostSeatsNeverStarveVectortilesOrNearHouses() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-perhost-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let feed = TileFeed(folder: folder, fetch: { url in
            if url.path.contains("blocked-land") { try await Task.sleep(for: .seconds(10)) }
            return (Data("ok".utf8), 200)
        })
        let land = feed.add(NetSource(name: "blocked-land", isSlow: false, host: "3d.geo.admin.ch")) { _, _ in }
        var gotHouses = 0, gotGround = 0
        let houses = feed
            .add(NetSource(name: "near-houses", isSlow: true, host: "3d.geo.admin.ch")) { _, _ in gotHouses += 1 }
        let ground = feed
            .add(NetSource(name: "ground-vec", isSlow: false, host: "vectortiles.geo.admin.ch")) { _, _ in
                gotGround += 1
            }

        feed.want(land, (0 ..< 30).map { TileQueue.Wish(key: TileKey(12, $0, 0), rank: Float($0)) })
        feed.want(houses, (0 ..< 8).map { TileQueue.Wish(key: TileKey(11, $0, 0), rank: 500 + Float($0)) })
        feed.want(ground, (0 ..< 8).map { TileQueue.Wish(key: TileKey(14, $0, 0), rank: 600 + Float($0)) })

        for _ in 0 ..< 250 where gotHouses < 8 || gotGround < 8 {
            try await Task.sleep(for: .milliseconds(5))
            feed.deliver()
        }
        feed.rest()
        #expect(gotHouses == 8, "reserved quarter of 3d host must let near houses finish even behind 30 land jobs")
        #expect(gotGround == 8, "vectortiles host must never sit idle behind 3d.geo.admin.ch")
    }

    /// Every production `TileSource` declares a non-empty `networkHost` matching its tile URLs so per-host caps, Low Data Mode, and rate-limit pauses apply uniformly.
    @Test func everyWorldTileSourceNamesItsNetworkHost() async throws {
        await WorldIndex.app?.warm()
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let sb3 = BuildingSets.built.sets[0]
        let bCell = try #require(sb3.cell(at: bern))
        let samples: [(any TileSource, TileKey)] = [
            (LandSource(), LandGrid.key(14, bern)),
            (BuildingSource(sets: .built), TileKey(sb3.level, Int(bCell.key.x), Int(bCell.key.y))),
            (TreeSource(), TreeGrid.key(bern)),
            (VectorSource(name: "base"), TileKey(14, 8530, 5774)),
            (VectorSource(name: "relief"), TileKey(14, 8530, 5774)),
            (PhotoSource(), TileKey(14, 8530, 5774)),
            (GlyphSource(), TileKey(0, 0, 0)),
        ]
        for (source, key) in samples {
            #expect(!source.networkHost.isEmpty, "\(source.name) must declare networkHost")
            let url = try #require(try await source.url(key), "\(source.name) must produce a sample URL")
            #expect(
                url.host == source.networkHost,
                "\(source.name) networkHost (\(source.networkHost)) must match URL host (\(url.host ?? "nil"))"
            )
        }
    }

    /// Low Data Mode applies before LandPart's first request; 429/Retry-After pauses the whole host at once; bare 503 backs off the failing tile and pauses the host only after 3 in a row (2 s, then longer), never reset by local/disk hits.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func lowDataModeCapsFirstFrameAndBusyPausesWholeHost() async throws {
        // 1. 429 (`TileFeed.Busy`) pauses every source on 3d.geo.admin.ch immediately while vectortiles continues.
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-hostpause-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let hits = OSAllocatedUnfairLock(initialState: (houses: 0, vectortiles: 0))
        let feed = TileFeed(folder: folder, fetch: { url in
            if url.path.contains("land-429") { throw TileFeed.Busy(seconds: 30) }
            if url.path.contains("houses-3d") { hits.withLock { $0.houses += 1 }; return (Data("h".utf8), 200) }
            hits.withLock { $0.vectortiles += 1 }
            return (Data("v".utf8), 200)
        })
        let land = feed.add(NetSource(name: "land-429", isSlow: false, host: "3d.geo.admin.ch")) { _, _ in }
        let houses = feed.add(NetSource(name: "houses-3d", isSlow: true, host: "3d.geo.admin.ch")) { _, _ in }
        var gotVec = 0
        let vec = feed
            .add(NetSource(name: "vec-ok", isSlow: false, host: "vectortiles.geo.admin.ch")) { _, _ in gotVec += 1 }

        feed.want(land, [TileQueue.Wish(key: TileKey(12, 1, 1), rank: 1)])
        for _ in 0 ..< 100 where feed.counts.failed == 0 { try await Task.sleep(for: .milliseconds(5)) }
        feed.want(houses, [TileQueue.Wish(key: TileKey(11, 1, 1), rank: 10)])
        feed.want(vec, [TileQueue.Wish(key: TileKey(14, 1, 1), rank: 20)])
        for _ in 0 ..< 100 where gotVec == 0 { try await Task.sleep(for: .milliseconds(5)); feed.deliver() }
        try await Task.sleep(for: .milliseconds(40))
        feed.rest()
        let h = hits.withLock { $0 }
        #expect(h.houses == 0, "429 on 3d.geo.admin.ch must pause sibling sources on the same host")
        #expect(gotVec == 1 && h.vectortiles == 1, "other hosts must keep running when 3d.geo.admin.ch is paused")

        // 2. Bare 503 (without Retry-After) backs off that tile as `.failed` without pausing the host until 3 occur in a row (2 s, then 4 s).
        var q = TileQueue()
        q.host = [0: "3d.geo.admin.ch", 1: "3d.geo.admin.ch", 2: "vectortiles.geo.admin.ch"]
        q.want(0, (0 ..< 5).map { TileQueue.Wish(key: TileKey(12, $0, 0), rank: Float($0)) })
        q.want(1, [TileQueue.Wish(key: TileKey(11, 9, 0), rank: 50)])
        q.want(2, [TileQueue.Wish(key: TileKey(14, 9, 0), rank: 60)])
        let j0 = q.start(now: 10, upTo: 1, maxSlow: 0, matching: { $0.source == 0 })
        #expect(j0.count == 1)
        // 1st bare 503: tile 0 backed off until 12, sibling source 1 on same host still starts at t=10!
        q.finish(j0[0], .unavailable, now: 10)
        let sib1 = q.start(now: 10, upTo: 1, maxSlow: 0, matching: { $0.source == 1 })
        #expect(sib1.count == 1, "a single bare 503 must not pause the whole host")
        // 2nd bare 503 on tile 1: still no host pause; a local/disk completion must NOT reset the bare-503 streak!
        let j1 = q.start(now: 10, upTo: 1, maxSlow: 0, matching: { $0.source == 0 })
        #expect(j1.first?.key.x == 1, "failed tile 0 must be backed off and not asked first again")
        q.finish(j1[0], .unavailable, now: 10)
        q.finish(sib1[0], .tile, now: 10, fromNetwork: false)
        // 3rd bare 503 in a row -> pauses 3d.geo.admin.ch for 2 s (until t=12) despite the disk hit, while vectortiles keeps running!
        let j2 = q.start(now: 10, upTo: 1, maxSlow: 0, matching: { $0.source == 0 })
        #expect(j2.first?.key.x == 2)
        q.finish(j2[0], .unavailable, now: 10)
        #expect(
            q.start(now: 11, upTo: 4, maxSlow: 0, matching: { $0.source == 0 || $0.source == 1 }).isEmpty,
            "3rd bare 503 must pause host for 2 s"
        )
        #expect(
            q.start(now: 11, upTo: 1, maxSlow: 0, matching: { $0.source == 2 }).count == 1,
            "other host must stay unpaused"
        )
        // At t=12, host unpauses; a 4th consecutive bare 503 extends the host pause to 4 s (until t=16).
        let j3 = q.start(now: 12, upTo: 1, maxSlow: 0, matching: { $0.source == 0 })
        #expect(j3.count == 1)
        q.finish(j3[0], .unavailable, now: 12)
        #expect(
            q.start(now: 15, upTo: 4, maxSlow: 0, matching: { $0.source == 0 }).isEmpty,
            "4th bare 503 must lengthen host pause to 4 s"
        )
        let j4 = q.start(now: 16, upTo: 1, maxSlow: 0, matching: { $0.source == 0 })
        #expect(j4.count == 1)
        // A successful response resets the bare-503 streak.
        q.finish(j4[0], .tile, now: 16)
        let j5 = q.start(now: 16, upTo: 1, maxSlow: 0, matching: { $0.source == 0 })
        let first = try #require(j5.first)
        q.finish(first, .unavailable, now: 16)
        #expect(
            !q.start(now: 16, upTo: 1, maxSlow: 0, matching: { $0.source == 0 }).isEmpty,
            "streak must reset after a tile succeeds"
        )

        // 2b. Burst of 16 simultaneous bare 503s counts as one pause (2 s), NOT 30 s; the next failure after that pause extends to 4 s.
        var burst = TileQueue()
        burst.host = [0: "3d.geo.admin.ch", 1: "3d.geo.admin.ch"]
        burst.want(0, (0 ..< 20).map { TileQueue.Wish(key: TileKey(12, $0, 0), rank: Float($0)) })
        burst.want(1, [TileQueue.Wish(key: TileKey(11, 99, 0), rank: 50)])
        let wave = burst.start(now: 100, upTo: 16, maxSlow: 0, matching: { $0.source == 0 })
        #expect(wave.count == 16)
        // All 16 in-flight requests return bare 503 together at t=100 (and even a straggler returning at t=102.1 must not escalate).
        for job in wave.prefix(15) { burst.finish(job, .unavailable, now: 100) }
        #expect(
            burst.start(now: 101, upTo: 4, maxSlow: 0, matching: { $0.source == 0 || $0.source == 1 }).isEmpty,
            "burst of 503s must pause host for 2 s"
        )
        // Straggler from the same pre-pause wave returning after t=102 must NOT escalate to 4 s.
        burst.finish(wave[15], .unavailable, now: 102.1)
        let afterTwoSec = burst.start(now: 102.2, upTo: 1, maxSlow: 0, matching: { $0.source == 1 })
        #expect(afterTwoSec.count == 1, "16 simultaneous bare 503s must pause only 2 s, not escalate to 30 s")
        // A NEW request started after the 2 s pause failing with bare 503 escalates to 4 s (until t=106.2).
        if let afterTwo = afterTwoSec.first {
            burst.finish(afterTwo, .unavailable, now: 102.2)
            #expect(
                burst.start(now: 105.5, upTo: 4, maxSlow: 0, matching: { $0.source == 0 || $0.source == 1 }).isEmpty,
                "next failure after 2 s pause must escalate to 4 s"
            )
            #expect(burst.start(now: 106.3, upTo: 1, maxSlow: 0, matching: { $0.source == 0 }).count == 1)
        }

        // 3. WorldContext.lean updates feed.isConstrained immediately (even before the first LandPart.prepare frame).
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let leanFolder = FileManager.default.temporaryDirectory.appending(path: "load-firstlean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: leanFolder) }
        let leanFeed = TileFeed(folder: leanFolder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: leanFeed)
        ctx.lean = true
        #expect(leanFeed.isConstrained == true, "setting WorldContext.lean must update feed.isConstrained immediately")
        ctx.lean = false
        #expect(leanFeed.isConstrained == false)
        ctx.lean = true
        let landPart = LandPart(pictures: 8 << 20)
        try await landPart.build(gpu)
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1)
        _ = landPart.prepare(frame, ctx)
        #expect(leanFeed.isConstrained == true)
        leanFeed.rest()
    }

    /// Vector/photo sources (`countsTowardUpload = false`) are never blocked behind a large GPU-uploading tile in `deliver()`.
    @Test @MainActor func nonUploadSourcesBypassUploadByteBudget() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-deliver-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let bigData = Data(repeating: 7, count: 1_200_000)
        let vecData = Data(repeating: 3, count: 200_000)
        let feed = TileFeed(folder: folder, fetch: { url in
            url.path.contains("big") ? (bigData, 200) : (vecData, 200)
        })
        var gotBig = 0, gotVec = 0
        let bigSrc = feed
            .add(NetSource(name: "big-gpu", countsTowardUpload: true)) { _, b in if b != nil { gotBig += 1 } }
        let vecSrc = feed
            .add(NetSource(name: "vec-bg", countsTowardUpload: false)) { _, b in if b != nil { gotVec += 1 } }
        feed.want(bigSrc, [TileQueue.Wish(key: TileKey(11, 1, 1), rank: 10)])
        feed.want(vecSrc, [TileQueue.Wish(key: TileKey(14, 1, 1), rank: 20)])

        // Wait until both tiles finished loading into `ready` before calling a single `deliver`.
        for _ in 0 ..< 200 where feed.counts.decoded < 2 { try await Task.sleep(for: .milliseconds(5)) }
        feed.deliver(TileFeed.uploads)
        #expect(gotBig == 1 && gotVec == 1)
    }

    /// Async disk writes are immediately visible to a subsequent offline `TileFeed` and physically persisted to disk (verified from a copied folder with no in-memory journal).
    @Test @MainActor func asyncDiskWritesAreImmediatelyVisibleAcrossFeeds() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-journal-\(UUID().uuidString)")
        let copied = FileManager.default.temporaryDirectory.appending(path: "load-disk-copy-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: copied)
        }

        let feed1 = TileFeed(folder: folder, fetch: { url in (Data(url.path.utf8), 200) })
        var got1 = 0
        let s1 = feed1.add(NetSource(name: "journal-test")) { _, b in if b != nil { got1 += 1 } }
        feed1.want(s1, (0 ..< 6).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        for _ in 0 ..< 200 where got1 < 6 { try await Task.sleep(for: .milliseconds(5)); feed1.deliver() }
        #expect(got1 == 6)

        // Immediately open a second offline feed on the same folder (even if async disk writes are still flushing).
        let feed2 = TileFeed(folder: folder, fetch: { _ in throw URLError(.notConnectedToInternet) })
        var got2 = 0
        let s2 = feed2.add(NetSource(name: "journal-test")) { _, b in if b != nil { got2 += 1 } }
        feed2.want(s2, (0 ..< 6).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        for _ in 0 ..< 200 where got2 < 6 { try await Task.sleep(for: .milliseconds(5)); feed2.deliver() }
        #expect(got2 == 6 && feed2.counts.disk == 6 && feed2.counts.failed == 0)

        // Flush all queued async disk writes for this folder, copy the folder to a new URL (empty ShelfJournal), and verify offline reads from real disk files.
        TileShelf(folder: folder, name: "journal-test", version: 1, limit: 10_000_000).flush()
        let sub = folder.appending(path: "journal-test-1")
        // (each by its name: a file that is still being written lies beside them under another)
        func areThere() -> Bool {
            (0 ..< 6)
                .allSatisfy { FileManager.default.fileExists(atPath: sub.appending(path: "10-\($0)-0").path) }
        }
        for _ in 0 ..< 2000 where !areThere() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(areThere())
        try FileManager.default.copyItem(at: folder, to: copied)
        let feed3 = TileFeed(folder: copied, fetch: { _ in throw URLError(.notConnectedToInternet) })
        var got3 = 0
        let s3 = feed3.add(NetSource(name: "journal-test")) { _, b in if b != nil { got3 += 1 } }
        feed3.want(s3, (0 ..< 6).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        for _ in 0 ..< 200 where got3 < 6 { try await Task.sleep(for: .milliseconds(5)); feed3.deliver() }
        #expect(got3 == 6 && feed3.counts.disk == 6 && feed3.counts.failed == 0)
    }

    /// Its tiles are not known to be here when a round of the feed begins, and are here a moment later, as when the look into a folder ends just then.
    private struct LateSource: TileSource {
        let name = "late", version = 1, isSlow: Bool, asked = OSAllocatedUnfairLock(initialState: [TileKey: Int]())
        func hasInside(_ k: TileKey) -> Bool {
            asked.withLock { $0[k, default: 0] += 1; return $0[k]! > 1 }
        }
        func inside(_ k: TileKey) -> Data? {
            Data([1])
        }
        func url(_ k: TileKey) -> URL? {
            nil
        }
        func decode(_ data: Data, _ k: TileKey) throws -> TileBlob? {
            var w = TileBlob.Writer()
            w.add([UInt8](data))
            return try w.blob()
        }
        var questions: Int { asked.withLock { $0.values.reduce(0, +) } }
    }

    /// Tiles that turn out to be on the disk while the feed picks what to load are loaded all the same: they were in neither lane, and on a still map nobody asked
    /// again. More than the local lane has seats: with all of them taken, and once all is loaded, the feed is at rest.
    @Test(arguments: [false, true]) @MainActor func whatIsFoundBetweenTheLanesIsLoaded(isSlow: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-late-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        // No tile is decoded for now: all the pool's places are taken, by somebody who sleeps. (A decode that waits by itself holds a thread, and with it, on a small Mac, the test that is to let it go.)
        // The pool is this test's own: all others decode in the one of the app, and would stand still meanwhile.
        let pool = DecodePool(total: 3, maxSlow: 2), held = OSAllocatedUnfairLock(initialState: (
            isHeld: true,
            places: 0
        ))
        let feed = TileFeed(folder: folder, pool: pool, fetch: { _ in throw URLError(.notConnectedToInternet) }),
            source = LateSource(isSlow: isSlow)
        defer { held.withLock { $0.isHeld = false } }
        for _ in 0 ..< pool.total {
            Task {
                try await pool.run(rank: -1) {
                    held.withLock { $0.places += 1 }
                    while held.withLock({ $0.isHeld }) { try await Task.sleep(for: .milliseconds(5)) }
                }
            }
        }
        for _ in 0 ..< 2000
            where held.withLock({ $0.places }) < pool.total { try await Task.sleep(for: .milliseconds(5)) }
        #expect(held.withLock { $0.places } == pool.total, "the pool's places are not to be had")
        var got = 0
        let s = feed.add(source) { _, b in if b != nil { got += 1 } }
        feed.want(s, (0 ..< 30).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        func rests() async throws -> Bool {
            try await Task.sleep(for: .milliseconds(100))
            let before = source.questions
            try await Task.sleep(for: .milliseconds(200))
            return source.questions == before
        }
        for _ in 0 ..< 1000 where !feed.isBusy { try await Task.sleep(for: .milliseconds(5)) }
        #expect(feed.isBusy, "nothing is loaded")
        // (after the first wish for land or houses it looks twice more: when its gates are over)
        if isSlow { try await Task.sleep(for: .seconds(TileFeed.slowGateLimit)) }
        #expect(try await rests(), "it goes round and round while its seats are taken")
        #expect(feed.counts.decoded == 0 && got == 0, "decoded while all places were taken")
        held.withLock { $0.isHeld = false }
        for _ in 0 ..< 2000 where got < 30 { try await Task.sleep(for: .milliseconds(5)); feed.deliver() }
        #expect(got == 30, "\(feed.counts), \(feed.isBusy)")
        #expect(try await rests(), "it goes round and round with nothing left to load")
    }

    /// Its decodes take a while, and all sources with the same count note how many of them there are at a time.
    private struct CountedSource: TileSource {
        let name: String, version = 1, count: OSAllocatedUnfairLock<(now: Int, most: Int)>
        func hasInside(_ k: TileKey) -> Bool {
            true
        }
        func inside(_ k: TileKey) -> Data? {
            Data([1])
        }
        func url(_ k: TileKey) -> URL? {
            nil
        }
        func decode(_ data: Data, _ k: TileKey) throws -> TileBlob? {
            count.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
            usleep(20_000)
            count.withLock { $0.now -= 1 }
            var w = TileBlob.Writer()
            w.add([UInt8](data))
            return try w.blob()
        }
    }

    /// All feeds together leave Swift's tasks a thread, not each of them for itself: with a pool for each, two at once had a decode on every thread.
    @Test @MainActor func feedsTogetherLeaveAThread() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-together-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let count = OSAllocatedUnfairLock(initialState: (now: 0, most: 0)),
            cores = ProcessInfo.processInfo.activeProcessorCount
        let feeds = (0 ..< 2).map { _ in TileFeed(
            folder: folder,
            fetch: { _ in throw URLError(.notConnectedToInternet) }
        ) }
        var got = 0
        for (n, feed) in feeds.enumerated() {
            let s = feed.add(CountedSource(name: "together-\(n)", count: count)) { _, b in if b != nil { got += 1 } }
            feed.want(s, (0 ..< 20).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        }
        for _ in 0 ..< 2000
            where got < 40 { try await Task.sleep(for: .milliseconds(5)); feeds.forEach { $0.deliver() } }
        let most = count.withLock { $0.most }
        #expect(got == 40, "\(feeds.map(\.counts))")
        #expect(most >= 1 && most <= max(1, cores - 1), "\(most) decodes at a time on \(cores) cores")
        #expect(
            most <= DecodePool.sizing(cores: cores).total,
            "\(most) decodes at a time: each feed has a pool of its own"
        )
    }

    /// `TileShelf` enforces its disk byte limit on the very first write of a session, trimming oversized folders from earlier runs even after a single tiny write.
    @Test func tileShelfEnforcesLimitOnFirstWrite() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-limit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let sub = folder.appending(path: "trim-1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        // Pre-populate 20 KB across 10 existing tiles (twice the 10 KB limit), oldest first.
        let payload = [UInt8](repeating: 42, count: 1900)
        var writer = TileBlob.Writer()
        writer.add(payload)
        let existing = try writer.blob()
        let baseDate = Date().addingTimeInterval(-3600)
        for i in 0 ..< 10 {
            let file = sub.appending(path: "10-\(i)-0")
            try existing.data.write(to: file)
            try FileManager.default.setAttributes(
                [.modificationDate: baseDate.addingTimeInterval(Double(i) * 10)],
                ofItemAtPath: file.path
            )
        }

        // Open a fresh shelf with limit = 10 KB and write one tiny tile (< 10% of limit); background `tidy()` trims promptly without blocking the write.
        let shelf = TileShelf(folder: folder, name: "trim", version: 1, limit: 10_000)
        var tinyW = TileBlob.Writer()
        tinyW.add([UInt8](repeating: 1, count: 64))
        shelf.write(TileKey(10, 99, 0), try tinyW.blob())

        var totalBytes = Int.max
        for _ in 0 ..< 3000 { // (30 s at most: a busy Mac is no fault of the app)
            let urls = try FileManager.default.contentsOfDirectory(at: sub, includingPropertiesForKeys: [.fileSizeKey])
            totalBytes = urls.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            if totalBytes <= 10_000 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(totalBytes <= 10_000, "oversized folder (\(totalBytes) B) must be trimmed to <= 10 KB on first write")
        // Oldest tiles evicted; newest tile kept.
        #expect(shelf.read(TileKey(10, 0, 0)) == nil)
        #expect(shelf.read(TileKey(10, 99, 0)) != nil)
    }

    // MARK: Piece 2 — Availability bitmaps + middle-first ranking

    /// Bundled `world-index.bin` covers major Swiss hubs, rejects corrupt headers, and degrades to nil on unknown release dates.
    @Test func worldIndexCoversSwissHubsAndRejectsInvalidData() async throws {
        #expect(WorldIndex(Data()) == nil)
        #expect(WorldIndex(Data("BAD!".utf8) + Data(count: 64)) == nil)
        let idx = try #require(WorldIndex.app)
        await idx.warm()
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let lauterbrunnen = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)
        let sb3 = BuildingSets.built.sets[0]
        for place in [bern, zurich, lauterbrunnen] {
            let cell = try #require(sb3.cell(at: place))
            #expect(idx.hasBuilding(set: sb3.name, day: sb3.day, x: Int(cell.key.x), y: Int(cell.key.y)) == true)
            let lk = LandGrid.key(14, place)
            #expect(idx.hasLand(lk, day: DatedSet.land.now.day) == true)
        }
        // Unknown release date degrades cleanly to nil so future swisstopo updates still load from the network.
        let bernCell = try #require(sb3.cell(at: bern))
        #expect(idx.hasBuilding(set: sb3.name, day: 20990101, x: Int(bernCell.key.x), y: Int(bernCell.key.y)) == nil)
        #expect(idx.hasLand(LandGrid.key(14, bern), day: 20990101) == nil)
        #expect(idx.hasTree(x: 220, y: 816, day: 20990101) == nil)
    }

    /// `BuildingChoice.wishes` skips known-absent Alpine cells (cutting >50% of 403s in Lauterbrunnen) and ranks screen-center cells ahead of edge cells.
    @Test func buildingChoiceFiltersAbsentCellsAndRanksMiddleFirst() async throws {
        await WorldIndex.app?.warm()
        let lauter = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)
        let cam = MapCamera(middle: lauter, zoom: 14.2, pitch: 60, bearing: 180, size: CGSize(width: 402, height: 874))
        let f = WorldFrame(cam, anchor: LocalFrame(lauter), shift: 800, rise: 1)
        let corners = BuildingChoice.seen(f, reach: BuildingChoice.reach, low: 150)
        var rawCount = 0
        for s in BuildingSets.built.sets {
            let ground = BuildingChoice.Ground(s, f, land: 800)
            s.each(in: corners) { x, y in if ground.away(x, y).eye <= BuildingChoice.reach { rawCount += 1 } }
        }
        let filtered = BuildingChoice.wishes(
            f,
            BuildingSets.built.sets,
            .init(most: .max),
            reach: BuildingChoice.reach,
            land: 800
        ) { _ in false }
        #expect(rawCount > 500)
        #expect(
            filtered.count < rawCount / 2,
            "expected index to eliminate >50% of absent cells (\(filtered.count) vs \(rawCount))"
        )

        // Verify screen-center cell beats edge cell at similar distance in Bern.
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let bCam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let bf = WorldFrame(bCam, anchor: LocalFrame(bern), shift: 540, rise: 1)
        let wishes = BuildingChoice.wishes(
            bf,
            [BuildingSets.built.sets[0]],
            .init(most: .max),
            reach: BuildingChoice.reach,
            land: 540
        ) { _ in false }
        let sb3 = BuildingSets.built.sets[0], ground = BuildingChoice.Ground(sb3, bf, land: 540)
        var centerSample: (away: Double, rank: Float)?, edgeSample: (away: Double, rank: Float)?
        for w in wishes where w.rank < 25_000 {
            let away = ground.away(Int(w.key.x), Int(w.key.y)).eye
            guard away > 1500, away < 2000 else { continue }
            let mid = ground.midpoint(Int(w.key.x), Int(w.key.y))
            guard let pt = bf.point(mid) else { continue }
            let nx = abs(Double(pt.x) / Double(bf.size.width) * 2 - 1)
            let ny = abs(Double(pt.y) / Double(bf.size.height) * 2 - 1)
            let side = max(nx, ny)
            if side < 0.25 { centerSample = (away, w.rank) } else if side > 0.8 { edgeSample = (away, w.rank) }
        }
        let c = try #require(centerSample), e = try #require(edgeSample)
        #expect(
            c.rank / Float(c.away) < e.rank / Float(e.away) * 0.85,
            "center cell should have strictly lower rank/distance ratio than edge cell"
        )
    }

    /// `BuildingSource` and `TreeSource` return `nil` for cells proven absent in `world-index.bin`, preventing 403 fetches.
    @Test func sourcesSkipAbsentCellsInWorldIndex() async throws {
        let idx = try #require(WorldIndex.app)
        await idx.warm()
        let sb3 = BuildingSets.built.sets[0]
        let bSrc = BuildingSource(sets: .built)
        let lauter = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)
        let present = try #require(sb3.cell(at: lauter))
        #expect(bSrc.url(TileKey(sb3.level, Int(present.key.x), Int(present.key.y))) != nil)
        // Find an absent cell near Lauterbrunnen (high-altitude rock without buildings).
        var absentKey: TileKey?
        sb3.each(round: lauter, radius: 5000) { x, y in
            if absentKey == nil, idx.hasBuilding(set: sb3.name, day: sb3.day, x: x, y: y) == false {
                absentKey = TileKey(sb3.level, x, y)
            }
        }
        let absent = try #require(absentKey)
        #expect(bSrc.url(absent) == nil)
        // Absent tree tile outside vegetation (e.g. grid corner 0,0) returns nil.
        let tSrc = TreeSource()
        #expect(tSrc.url(TileKey(TreeGrid.level, 0, 0)) == nil)
        #expect(tSrc.url(TreeGrid.key(CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391))) != nil)
    }

    /// When swisstopo publishes a new dated release (or a new terrain version within the same day), `WorldIndex` degrades to nil so tiles absent from the bundled bitmap are requested normally and never stay permanent holes.
    @Test func newSwisstopoReleaseBypassesWorldIndex() async throws {
        let idx = try #require(WorldIndex.app)
        await idx.warm()
        let lauter = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)

        // 1. Buildings: find a cell marked absent in the bundled 20261116 index, then switch to a newer swisstopo release day.
        let builtSB3 = BuildingSets.built.sets[0]
        var absentBuilding: TileKey?
        builtSB3.each(round: lauter, radius: 5000) { x, y in
            if absentBuilding == nil, idx.hasBuilding(set: builtSB3.name, day: builtSB3.day, x: x, y: y) == false {
                absentBuilding = TileKey(builtSB3.level, x, y)
            }
        }
        let missingCell = try #require(absentBuilding)
        #expect(BuildingSource(sets: .built).url(missingCell) == nil)
        let newerSets = BuildingSets(sets: BuildingSets.built.sets.map { s in
            var copy = s
            copy.base = s.base.replacingOccurrences(of: "/\(s.day)/", with: "/20270301/")
            return copy
        })
        #expect(BuildingSource(sets: newerSets).url(missingCell) != nil)
        let cam = MapCamera(middle: lauter, zoom: 14.2, pitch: 60, bearing: 180, size: CGSize(width: 402, height: 874))
        let f = WorldFrame(cam, anchor: LocalFrame(lauter), shift: 800, rise: 1)
        let builtWishes = Set(BuildingChoice.wishes(
            f,
            BuildingSets.built.sets,
            .init(most: .max),
            reach: BuildingChoice.reach,
            land: 800
        ) { _ in false }.map(\.key))
        let newerWishes = Set(BuildingChoice.wishes(
            f,
            newerSets.sets,
            .init(most: .max),
            reach: BuildingChoice.reach,
            land: 800
        ) { _ in false }.map(\.key))
        #expect(
            newerWishes.count > builtWishes.count * 2,
            "new building release must bypass bundled bitmap and ask for all seen cells"
        )

        // 2. Trees: grid corner (0,0) is absent in bundled 20250728 index, but asked for once swisstopo moves to a new release day.
        let absentTree = TileKey(TreeGrid.level, 0, 0)
        #expect(TreeSource().url(absentTree) == nil)
        let treeSuite = "load-index-trees-\(UUID().uuidString)"
        let treeSet = DatedSet.trees { UserDefaults(suiteName: treeSuite)! }
        await treeSet.ask { url in
            if url.path.hasSuffix(".i3dm") { return (Data(), url.path.contains("/20250728/") ? 403 : 200) }
            return (Data(#"{"uri":"20260901/10/220/816.i3dm"}"#.utf8), 200)
        }
        #expect(treeSet.now.day == 20260901)
        #expect(TreeSource(dated: treeSet).url(absentTree) != nil)

        // 3. Terrain: a tile absent in bundled (20250101, v1.43646.0) is asked for on EITHER a new version within 20250101 OR a new day.
        let b10 = LandGrid.bounds(10)
        var absentLand: TileKey?
        for y in b10.y where absentLand == nil {
            for x in b10.x where absentLand == nil {
                let k = TileKey(10, x, y)
                if idx.hasLand(k, day: 20250101, version: WorldIndex.landVersion) == false { absentLand = k }
            }
        }
        let missingLand = try #require(absentLand)
        #expect(LandSource().url(missingLand) == nil)
        let landSuite = "load-index-land-\(UUID().uuidString)"
        let landSet = DatedSet.land { UserDefaults(suiteName: landSuite)! }
        await landSet.ask { url in
            if url.path.contains("/20250101/layer.json") { return (Data(), 200) }
            return (Data(#"{"tiles":["20250101/{z}/{x}/{y}.terrain?v={version}"],"version":"1.44000.0"}"#.utf8), 200)
        }
        let nextStartLand = DatedSet.land { UserDefaults(suiteName: landSuite)! }
        #expect(nextStartLand.now.day == 20250101 && nextStartLand.now.version == "1.44000.0")
        #expect(LandSource(dated: nextStartLand).url(missingLand) != nil)
        #expect(idx.hasLand(missingLand, day: 20250101, version: "1.44000.0") == nil)
        #expect(idx.hasLand(missingLand, day: 20260101, version: WorldIndex.landVersion) == nil)

        let landSuite2 = "load-index-land2-\(UUID().uuidString)"
        let landSet2 = DatedSet.land { UserDefaults(suiteName: landSuite2)! }
        await landSet2.ask { url in
            if url.path.contains("/20250101/layer.json") { return (Data(), 403) }
            if url.path.contains("/20260601/layer.json") { return (Data(), 200) }
            return (Data(#"{"tiles":["20260601/{z}/{x}/{y}.terrain?v={version}"],"version":"1.50000.0"}"#.utf8), 200)
        }
        #expect(landSet2.now.day == 20260601)
        #expect(LandSource(dated: landSet2).url(missingLand) != nil)

        // 4. Damaged land section in a synthetic SNWI file returns nil immediately without crashing or re-unpacking, and warming off-main makes main-thread queries O(1).
        var bad = Data("SNWI".utf8)
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian; withUnsafeBytes(of: &le) { bad.append(contentsOf: $0) }
        }
        let garbage = Data([0xde, 0xad, 0xbe, 0xef, 0x00, 0x01, 0x02, 0x03])
        appendU32(1); appendU32(1); appendU32(0) // version=1, count=1, reserved=0
        appendU32(4); appendU32(20250101); appendU32(10); appendU32(64); appendU32(40); appendU32(UInt32(garbage.count))
        bad.append(garbage)
        let damaged = try #require(WorldIndex(bad))
        #expect(damaged.hasLand(missingLand, day: 20250101) == nil)
        #expect(damaged.hasLand(missingLand, day: 20250101) == nil)

        // 5. Concurrent `warm()` calls share a single Task so bundled tables are never unpacked twice in parallel.
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 6 { group.addTask { await damaged.warm() } }
        }
        #expect(damaged.warmRunCount == 1, "concurrent warm() calls must share one Task")
        #expect(idx.warmRunCount == 1, "WorldIndex.app background warm and LandPart.build warm() must share one Task")
    }

    // MARK: Piece 3 — Parallel multi-level terrain descent + GPU-layout disk cache

    /// `LandTree.choose` predicts missing descendant levels in a single pass so terrain loads in parallel instead of level-by-level.
    @Test @MainActor func landTreePredictsDescendantsInOnePass() async throws {
        await WorldIndex.app?.warm()
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let f = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 10)
        // With empty slots, direct-to-target requests bundled z6 roots + visible z9 overview tiles in one pass (skipping z7/z8).
        var tree = LandTree()
        tree.choose(f, error: 0.5, slots: [:], empty: [])
        let emptyLevels = Set(tree.wishes.map { Int($0.key.level) })
        #expect(emptyLevels.contains(6) && emptyLevels.contains(9) && !emptyLevels.contains(7) && !emptyLevels
            .contains(8))

        // Once z6 + z9 overview tiles are loaded, one single choose() jumps directly to settled target leaves (z14/z15 near, z10..z13 mid/horizon)
        // and SKIPS covered intermediate z10..z13 ancestors directly under Bern!
        var slots: [TileKey: LandSlot] = [:]
        let z9Bern = LandGrid.key(9, bern)
        for y in LandGrid.bounds(LandTree.first).y { for x in LandGrid.bounds(LandTree.first).x {
            let rk = TileKey(LandTree.first, x, y)
            let s = try LandTests.sheet(rk, 2, low: 500, high: 600) { _, _ in 540 }
            slots[rk] = LandSlot(s, steps: .init(), place: slots.count, born: 0)
        } }
        let s9 = try LandTests.sheet(z9Bern, 2, low: 500, high: 600) { _, _ in 540 }
        slots[z9Bern] = LandSlot(s9, steps: .init(), place: slots.count, born: 0, aboveLevel: 6)
        tree.choose(f, error: Budget.Quality().error, slots: slots, empty: [])
        let wishedKeys = Set(tree.wishes.map(\.key))
        let deepLevels = Set(tree.wishes.map { Int($0.key.level) })
        #expect(deepLevels.contains(14))
        #expect(
            !wishedKeys.contains(LandGrid.key(10, bern)),
            "covered z10 ancestor directly under Bern must be skipped"
        )
        #expect(
            !wishedKeys.contains(LandGrid.key(11, bern)),
            "covered z11 ancestor directly under Bern must be skipped"
        )
        #expect(
            !wishedKeys.contains(LandGrid.key(12, bern)),
            "covered z12 ancestor directly under Bern must be skipped"
        )
        // A tile whose far end goes over to the one above it by distance comes after that one: a second round, and there are the finest.
        for w in tree.wishes { slots[w.key] = LandSlot(
            try LandTests.sheet(w.key, 2, low: 500, high: 600) { _, _ in 540 },
            steps: .init(),
            place: slots.count,
            born: 0,
            aboveLevel: 9
        ) }
        tree.choose(f, error: Budget.Quality().error, slots: slots, empty: [])
        #expect(tree.wishes.contains { $0.key.level == 15 }, "\(tree.wishes.map(\.key))")
    }

    /// Direct-to-target skips covered Alpine ancestors under Lauterbrunnen and orders wishes strictly near-before-far
    /// and land-before-houses-before-names (both tilted urban and mountain cameras), so the first N wishes cover the
    /// lower half of the screen while far `z14+` terrain stays behind near buildings.
    @Test @MainActor func predictedTerrainRanksBehindNearBuildings() async throws {
        await WorldIndex.app?.warm()
        func checkOrder(
            name: String,
            at place: CLLocationCoordinate2D,
            zoom: Double,
            pitch: Double,
            bearing: Double,
            landH: Double
        ) throws {
            let cam = MapCamera(
                middle: place,
                zoom: zoom,
                pitch: pitch,
                bearing: bearing,
                size: CGSize(width: 402, height: 874)
            )
            let f = WorldFrame(cam, anchor: LocalFrame(place), shift: landH, rise: 1, time: 10)
            var slots: [TileKey: LandSlot] = [:]
            for y in LandGrid.bounds(LandTree.first).y { for x in LandGrid.bounds(LandTree.first).x {
                let rk = TileKey(LandTree.first, x, y)
                let s = try LandTests.sheet(rk, 2, low: Float(landH - 100), high: Float(landH + 100)) { _, _ in landH }
                slots[rk] = LandSlot(s, steps: .init(), place: slots.count, born: 0)
            } }
            let z9 = LandGrid.key(9, place)
            let s9 = try LandTests.sheet(z9, 2, low: Float(landH - 100), high: Float(landH + 100)) { _, _ in landH }
            slots[z9] = LandSlot(s9, steps: .init(), place: slots.count, born: 0, aboveLevel: 6)
            var essential: Set<TileKey> = []
            var col = LandGrid.key(LandTree.last, place)
            while col.level >= LandTree.first { essential.insert(col); col = LandGrid.parent(col) }

            var tree = LandTree()
            tree.choose(f, error: 0.5, slots: slots, empty: [], essential: essential)
            let wishes = tree.wishes.sorted { $0.rank < $1.rank }
            let networkWishes = wishes.filter { $0.key.level >= 10 }
            #expect(!networkWishes.isEmpty, "\(name): expected network land wishes")

            // 1. Covered intermediate ancestors directly under `place` are skipped.
            let wishedKeys = Set(wishes.map(\.key))
            #expect(
                !wishedKeys.contains(LandGrid.key(10, place)) && !wishedKeys
                    .contains(LandGrid.key(11, place)) && !wishedKeys.contains(LandGrid.key(
                        12,
                        place
                    )),
                "\(name): covered z10..z12 ancestors must be skipped"
            )

            // 2. Essential `isClear` column precedes near buildings.
            let bWishes = BuildingChoice.wishes(
                f,
                BuildingSets.built.sets,
                .init(most: 300),
                reach: BuildingChoice.reach,
                land: landH
            ) { _ in false }
            let nearBuildingRank = try #require(bWishes.map(\.rank).min())
            let essentialWish = try #require(networkWishes.first { essential.contains($0.key) })
            #expect(
                essentialWish.rank < nearBuildingRank,
                "\(name): essential leaf (\(essentialWish.rank)) must precede near buildings (\(nearBuildingRank))"
            )

            // 3. Land < Houses < Names at equal distance, and far `z14+` terrain stays strictly behind near buildings.
            for away in [400.0, 1200.0, 2500.0] {
                let houseRank = TileQueue.rank(away: away)
                let nameRank = NamePart.rank(away)
                #expect(
                    houseRank < nameRank,
                    "\(name): houses (\(houseRank)) must precede names (\(nameRank)) at \(away) m"
                )
            }
            let farCutoff = Double(nearBuildingRank) * 1.4
            let farFine = networkWishes.filter { w in
                guard w.key.level >= 14, !essential.contains(w.key) else { return false }
                let r = LandGrid.rect(w.key)
                let mid = SIMD3(
                    (r.west + r.width * 0.5 - f.anchor.x) / f.anchor.metre,
                    (f.anchor.y - (r.north + r.height * 0.5)) / f.anchor.metre,
                    f.up(landH)
                )
                return simd_length(mid - f.eye) > farCutoff
            }
            if let minFarFine = farFine.map(\.rank).min() {
                #expect(
                    minFarFine > nearBuildingRank,
                    "\(name): far z14+ terrain (\(minFarFine)) must rank behind near buildings (\(nearBuildingRank))"
                )
            }

            // 4. Lower-half-of-screen rule: the first N wishes cover every network wish whose center projects into the lower half of the screen
            //    (allowing at most a small margin for side-by-side boundary tiles at identical distance).
            let lowerHalf = networkWishes.filter { w in
                let r = LandGrid.rect(w.key)
                let mid = SIMD3(
                    (r.west + r.width * 0.5 - f.anchor.x) / f.anchor.metre,
                    (f.anchor.y - (r.north + r.height * 0.5)) / f.anchor.metre,
                    f.up(landH)
                )
                guard let pt = f.point(mid) else { return false }
                return pt.x >= 0 && pt.x <= f.size.width && pt.y >= f.size.height * 0.5 && pt.y <= f.size.height
            }
            #expect(!lowerHalf.isEmpty, "\(name): expected target wishes in lower half of screen")
            let upperHalf = networkWishes.filter { w in
                let r = LandGrid.rect(w.key)
                let mid = SIMD3(
                    (r.west + r.width * 0.5 - f.anchor.x) / f.anchor.metre,
                    (f.anchor.y - (r.north + r.height * 0.5)) / f.anchor.metre,
                    f.up(landH)
                )
                guard let pt = f.point(mid) else { return false }
                return pt.x >= 0 && pt.x <= f.size.width && pt.y >= 0 && pt.y < f.size.height * 0.35
            }
            if !upperHalf.isEmpty {
                let lowerMedian = lowerHalf[lowerHalf.count / 2].rank
                let upperMedian = upperHalf[upperHalf.count / 2].rank
                #expect(
                    lowerMedian < upperMedian,
                    "\(name): lower-half land median (\(lowerMedian)) must strictly precede upper-horizon median (\(upperMedian))"
                )
            }
            let prefixN = min(networkWishes.count, max(lowerHalf.count * 2, lowerHalf.count + 12))
            let firstNKeys = Set(networkWishes.prefix(prefixN).map(\.key))
            let coveredLower = lowerHalf.filter { firstNKeys.contains($0.key) }.count
            #expect(
                coveredLower == lowerHalf.count,
                "\(name): first \(prefixN) wishes must cover all \(lowerHalf.count) lower-half tiles (covered \(coveredLower))"
            )
        }

        try checkOrder(
            name: "Bern",
            at: CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391),
            zoom: 15.5,
            pitch: 55,
            bearing: 90,
            landH: 540
        )
        try checkOrder(
            name: "Lauterbrunnen",
            at: CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091),
            zoom: 14.2,
            pitch: 60,
            bearing: 180,
            landH: 800
        )
    }

    /// `LandStore` persists pre-baked GPU-layout meshes on disk, holds baked children until their parent is in `slots`, opens `LandSheet` off-main, enforces `limit` after warm sheet attach, and renders through `LandTree.choose`.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func landStoreCachesGPULayoutMeshesForWarmStart() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-gpu-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let parent = LandGrid.key(6, bern)
        let child = LandGrid.child(parent, 0)
        let parentBlob = try LandMesh(
            QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { x, y in 520 + 80 * x + 40 * y }),
            parent
        ).blob()
        let childBlob = try LandMesh(
            QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { x, y in 540 + 60 * x + 20 * y }),
            child
        ).blob()

        // Cold store writes both tiles and persists baked GPU-layout files on disk.
        let cold = LandStore()
        cold.configureCache(folder: folder)
        var coldDone = 0
        cold.put(parent, parentBlob, gpu, now: { 1 }) { coldDone += 1 }
        for _ in 0 ..< 200 where cold.slots[parent] == nil { try await Task.sleep(for: .milliseconds(5)) }
        cold.put(child, childBlob, gpu, now: { 2 }) { coldDone += 1 }
        for _ in 0 ..< 200 where cold.slots[child] == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(cold.slots[child] != nil && coldDone == 2)

        // Flush the baked cache shelf so the baked file physically exists on disk even under heavy CPU load.
        cold.flushCache()
        var bakedFile: URL?
        for _ in 0 ..< 200 where bakedFile == nil {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("land-gpu-") }) {
                let f = dir.appending(path: "\(child.level)-\(child.x)-\(child.y)")
                if FileManager.default.fileExists(atPath: f.path) { bakedFile = f }
            }
            if bakedFile == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(bakedFile != nil)

        // Warm store holds a baked child in `early` until its parent is in `slots`, so `height(at:)` and `off(at:)` never expose undrawn fine land.
        let childRect = LandGrid.rect(child)
        let mid = CLLocationCoordinate2D(
            latitude: atan(sinh(.pi * (1 - (childRect.north + childRect.south)))) * 180 / .pi,
            longitude: (childRect.west + childRect.east) * 180 - 180
        )
        let warm = LandStore()
        warm.configureCache(folder: folder)
        warm.put(child, childBlob, gpu, now: { 3 }) {}
        try await Task.sleep(for: .milliseconds(40))
        #expect(warm.slots[child] == nil, "baked child without parent in slots must not publish as fine land")
        #expect(
            warm.height(at: mid) == nil && warm.off(at: mid) == nil,
            "height/off must not report an undrawn orphan child"
        )
        #expect(warm.isComing(child), "baked child awaiting parent must wait in early")

        // Loading parent cascades the pre-baked child straight from disk (reusing its pre-opened sheet) and renders through `LandTree.choose`.
        warm.put(parent, parentBlob, gpu, now: { 3 }) {}
        for _ in 0 ..< 200 where warm.slots[child]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        let warmSlot = try #require(warm.slots[child])
        let sheet = try #require(warmSlot.sheet)
        let warmPlace = try #require(warm.places[warmSlot.place])
        #expect(warmSlot.key == child && warmSlot.steps.most > 0)
        #expect(
            warmPlace.bytes >= warmPlace.slice.bytes + sheet.bytes,
            "off-main LandSheet memory must be counted in LandStore place bytes"
        )
        #expect(
            warm.bytes >= warmPlace.slice.bytes + sheet.bytes,
            "off-main LandSheet memory must be counted in LandStore.bytes"
        )

        let cam = MapCamera(middle: mid, zoom: 10, pitch: 55, bearing: 0, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(mid), shift: 560, rise: 1, time: 10)
        var tree = LandTree()
        tree.choose(frame, error: 0.5, slots: warm.slots, empty: warm.empty)
        #expect(tree.tiles >= 1 && !tree.runs.isEmpty && tree.visited.contains(warmSlot.place))
        let h = try #require(warm.height(at: mid))
        #expect(h > 530 && h < 640)
    }

    /// Corrupt baked `land-gpu` files (NaN header, out-of-range index, out-of-range part) and damaged source tiles alongside a valid baked file never trap and fall back cleanly.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func damagedBakedLandAndSourceFallBackWithoutCrash() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-bad-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let parent = LandGrid.key(6, CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391))
        let child = LandGrid.child(parent, 0)
        let parentBlob = try LandMesh(
            QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { x, y in 520 + 80 * x + 40 * y }),
            parent
        ).blob()
        let childBlob = try LandMesh(
            QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { x, y in 540 + 60 * x + 20 * y }),
            child
        ).blob()

        // Seed a valid baked file first.
        let cold = LandStore()
        cold.configureCache(folder: folder)
        cold.put(parent, parentBlob, gpu, now: { 1 }) {}
        for _ in 0 ..< 200 where cold.slots[parent] == nil { try await Task.sleep(for: .milliseconds(5)) }
        cold.put(child, childBlob, gpu, now: { 2 }) {}
        for _ in 0 ..< 400 where cold.slots[child] == nil { try await Task.sleep(for: .milliseconds(5)) }
        cold.flushCache()

        var bakedFile: URL?
        for _ in 0 ..< 200 where bakedFile == nil {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("land-gpu-") }) {
                let f = dir.appending(path: "\(child.level)-\(child.x)-\(child.y)")
                if FileManager.default.fileExists(atPath: f.path) { bakedFile = f }
            }
            if bakedFile == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        let file = try #require(bakedFile)
        let validBaked = try Data(contentsOf: file)
        let validBlob = try TileBlob(validBaked)

        // Helper: overwrite baked file with mutated bytes and verify warm store rejects it before GPU upload and falls back to `putStandard`.
        func verifyCorruptBakedFallsBack(_ mutate: (inout Data) -> Void) async throws {
            let copyFolder = FileManager.default.temporaryDirectory.appending(path: "land-corrupt-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: copyFolder) }
            try FileManager.default.copyItem(at: folder, to: copyFolder)
            let target = copyFolder.appending(path: file.deletingLastPathComponent().lastPathComponent)
                .appending(path: file.lastPathComponent)
            var bad = validBaked
            mutate(&bad)
            try bad.write(to: target, options: .atomic)

            let store = LandStore()
            store.configureCache(folder: copyFolder)
            store.put(parent, parentBlob, gpu, now: { 1 }) {}
            for _ in 0 ..< 200 where store.slots[parent]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
            store.put(child, childBlob, gpu, now: { 2 }) {}
            for _ in 0 ..< 200 where store.slots[child]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
            let slot = try #require(store.slots[child])
            let sheet = try #require(slot.sheet)
            let place = try #require(store.places[slot.place])
            #expect(
                slot.parts.allSatisfy { Int($0.first) + Int($0.count) <= sheet.corners },
                "corrupt baked parts must be rejected before publish"
            )
            let idxPtr = (place.slice.contents + place.triangles).bindMemory(to: UInt16.self, capacity: sheet.corners)
            let allIndicesValid = (0 ..< sheet.corners).allSatisfy { Int(idxPtr[$0]) < sheet.points }
            #expect(allIndicesValid, "corrupt baked vertex index 0xFFFF must never be uploaded to GPU")
        }

        // 1. NaN in head[2] (points) must not trap `Int(head[2])`.
        try await verifyCorruptBakedFallsBack { data in
            let nan = Float.nan
            let off = validBlob.offset(0) + 2 * MemoryLayout<Float>.stride
            withUnsafeBytes(of: nan) { data.replaceSubrange(off ..< off + 4, with: $0) }
        }
        // 2. Out-of-range vertex index 0xFFFF in section 3 must be rejected before GPU upload.
        try await verifyCorruptBakedFallsBack { data in
            let off = validBlob.offset(3)
            data[off] = 0xff; data[off + 1] = 0xff
        }
        // 3. Out-of-range part count in section 1 must be rejected.
        try await verifyCorruptBakedFallsBack { data in
            let huge: UInt32 = 999_999
            let off = validBlob.offset(1) + 4
            withUnsafeBytes(of: huge) { data.replaceSubrange(off ..< off + 4, with: $0) }
        }

        // 4. Corrupt mapped `starts` / `touching` grid in `land-gpu` (blocks 4 and 5) must be rejected before publish and fall back cleanly.
        try await verifyCorruptBakedFallsBack { data in
            let badStart: UInt32 = 999_999
            let off = validBlob.offset(4)
            withUnsafeBytes(of: badStart) { data.replaceSubrange(off ..< off + 4, with: $0) }
        }
        try await verifyCorruptBakedFallsBack { data in
            let badTri: UInt32 = 999_999
            let off = validBlob.offset(5)
            withUnsafeBytes(of: badTri) { data.replaceSubrange(off ..< off + 4, with: $0) }
        }

        // 5. Damaged sourceBlob without a valid baked file never traps and cleanly marks empty (falling back to parent).
        let badSourceFolder = FileManager.default.temporaryDirectory.appending(path: "land-badsrc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: badSourceFolder) }
        var brokenSrc = childBlob.data
        let idxOff = childBlob.offset(3)
        brokenSrc[idxOff + 2] = 0xff; brokenSrc[idxOff + 3] = 0xff
        let damagedSourceBlob = try TileBlob(brokenSrc)

        let badSrcStore = LandStore()
        badSrcStore.configureCache(folder: badSourceFolder)
        badSrcStore.put(parent, parentBlob, gpu, now: { 1 }) {}
        for _ in 0 ..< 200 where badSrcStore.slots[parent]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        let parentBytes = badSrcStore.bytes
        badSrcStore.put(child, damagedSourceBlob, gpu, now: { 3 }) {}
        for _ in 0 ..< 200 where !badSrcStore.empty.contains(child) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(badSrcStore.empty.contains(child) && badSrcStore.slots[child] == nil && badSrcStore
            .bytes == parentBytes)
        #expect(badSrcStore.height(at: CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)) != nil)
        #expect(badSrcStore.sheets(in: LandGrid.rect(child)).count == 1)
    }

    /// A two-triangle lake tile has empty sixteenths with `low = +∞, high = -∞` (`LandMesh.init`); `parseBaked` must accept it instead of rejecting and deleting it on every warm visit.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func bakedLandCacheAcceptsTwoTriangleLakeTileWithEmptyParts() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-lake-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let parent = LandGrid.key(6, CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391))
        let child = LandGrid.child(parent, 0)
        let parentBlob = try LandMesh(QuantizedMesh(LandTests.tile(1, low: 400, high: 401) { _, _ in 400 }), parent)
            .blob()
        let lakeBlob = try LandMesh(QuantizedMesh(LandTests.tile(1, low: 400, high: 401) { _, _ in 400 }), child).blob()
        let lakeSheet = try #require(LandSheet(child, lakeBlob))
        #expect(lakeSheet.parts.prefix(16).contains { $0.count == 0 && !$0.low.isFinite && !$0.high.isFinite })

        let cold = LandStore()
        cold.configureCache(folder: folder)
        cold.put(parent, parentBlob, gpu, now: { 1 }) {}
        for _ in 0 ..< 200 where cold.slots[parent]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        cold.put(child, lakeBlob, gpu, now: { 2 }) {}
        for _ in 0 ..< 200 where cold.slots[child]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        cold.flushCache()

        var bakedFile: URL?
        for _ in 0 ..< 200 where bakedFile == nil {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("land-gpu-") }) {
                let f = dir.appending(path: "\(child.level)-\(child.x)-\(child.y)")
                if FileManager.default.fileExists(atPath: f.path) { bakedFile = f }
            }
            if bakedFile == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        let file = try #require(bakedFile)

        // Warm store with parent in `slots` (sheet nil): child succeeds ONLY if the baked lake file is accepted (rejecting falls back to `putStandard`, which stalls in `early` and deletes the file).
        let warm = LandStore()
        warm.configureCache(folder: folder)
        warm.slots[parent] = LandSlot(
            key: parent,
            low: 400,
            range: 1,
            parts: lakeSheet.parts,
            steps: .init(),
            place: 0,
            born: 0
        )
        warm.put(child, lakeBlob, gpu, now: { 3 }) {}
        for _ in 0 ..< 200 where warm.slots[child]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(warm.slots[child]?.sheet != nil)
        #expect(FileManager.default.fileExists(atPath: file.path), "valid baked lake file must not be deleted")
    }

    /// `LandStore.off(at:)` counts only slots whose `sheet` is ready so `WorldRenderer.isClear` cannot lock in a coarse parent height while a warm child's `LandSheet` is still opening.
    @Test @MainActor func landStoreOffWaitsForWarmSlotSheet() throws {
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let parent = LandGrid.key(6, bern)
        let child = LandGrid.key(7, bern)
        let parentSheet = try LandTests.sheet(parent, 2, low: 500, high: 600) { _, _ in 540 }
        let childSheet = try LandTests.sheet(child, 2, low: 500, high: 600) { _, _ in 545 }

        let store = LandStore()
        store.slots[parent] = LandSlot(parentSheet, steps: .init(), place: 0, born: 0)
        // Publish warm child with GPU geometry only (`sheet == nil`).
        store.slots[child] = LandSlot(
            key: child,
            low: childSheet.low,
            range: childSheet.range,
            parts: childSheet.parts,
            steps: .init(),
            place: 1,
            born: 0
        )

        let offBefore = try #require(store.off(at: bern))
        let expectedParentOff = LandGrid.nominal(Int(parent.level)) * LandTree.share
        let expectedChildOff = LandGrid.nominal(Int(child.level)) * LandTree.share
        #expect(
            abs(offBefore - expectedParentOff) < 0.01,
            "off(at:) must report parent error (\(expectedParentOff)) while child sheet is still nil, got \(offBefore)"
        )

        // Once the off-main LandSheet attaches, off(at:) reflects the child's finer accuracy.
        store.slots[child]?.sheet = childSheet
        let offAfter = try #require(store.off(at: bern))
        #expect(abs(offAfter - expectedChildOff) < 0.01)
    }

    /// Calling `LandStore.clear(_:)` keeps overview tiles (z6–z9), so an in-flight off-main `LandSheet` for a retained overview tile must still attach (guarded by slot `serial`, not `generation`).
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func clearKeepsPendingSheetForRetainedOverviewTile() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-serial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let overview = LandGrid.key(6, bern)
        let overviewBlob = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { _, _ in 540 }), overview)
            .blob()

        // Seed baked cache for overview z6.
        let cold = LandStore()
        cold.configureCache(folder: folder)
        cold.put(overview, overviewBlob, gpu, now: { 1 }) {}
        for _ in 0 ..< 400 where cold.slots[overview]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        cold.flushCache()
        var bakedExists = false
        for _ in 0 ..< 200 where !bakedExists {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("land-gpu-") }) {
                bakedExists = FileManager.default
                    .fileExists(atPath: dir.appending(path: "\(overview.level)-\(overview.x)-\(overview.y)").path)
            }
            if !bakedExists { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(bakedExists)

        // Warm store pauses right before attaching overview's off-main LandSheet while `clear(gpu)` runs.
        let warm = LandStore()
        warm.configureCache(folder: folder)
        var releaseSheet = false
        warm.beforeWarmSheetAttach = {
            while !releaseSheet { try? await Task.sleep(for: .milliseconds(5)) }
        }
        warm.put(overview, overviewBlob, gpu, now: { 2 }) {}
        for _ in 0 ..< 200 where warm.slots[overview] == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(warm.slots[overview]?.sheet == nil)

        // Clear keeps overview z6–z9; releasing the pending off-main sheet must still attach it so heights & children work.
        warm.clear(gpu)
        #expect(warm.slots[overview] != nil)
        releaseSheet = true
        for _ in 0 ..< 200 where warm.slots[overview]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(warm.slots[overview]?.sheet != nil)
        let h = try #require(warm.height(at: bern))
        #expect(abs(h - 540) < 1)
    }

    // MARK: Piece 4 — Kept rendered ground pages (LZ4) + background prefetch

    /// `GroundMaker` caches rendered map pages on disk (LZ4) and unpacks them on a subsequent offline visit without fetching or decoding vector tiles.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func groundMakerUnpacksCachedPagesWithoutVectorTiles() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1)
        let pageKey = TileKey(
            14,
            Int(LocalFrame.x(bern.longitude) * Double(1 << 14)),
            Int(LocalFrame.y(bern.latitude) * Double(1 << 14))
        )
        let wishes = [GroundPages.Wish(key: pageKey, rank: 10)]
        let kind = GroundMaker.Kind.map(dark: false, decks: false)

        // Minimal valid MVT containing an empty "landcover" layer so VectorSource.decode produces a real TileBlob.
        let minimalPbf = Data([0x1a, 0x0b, 0x0a, 0x09]) + Data("landcover".utf8)
        let coldFeed = TileFeed(folder: folder, fetch: { _ in (minimalPbf, 200) })
        let coldCtx = WorldContext(gpu: gpu, feed: coldFeed)
        let precomputedHashes = await GroundMaker.resolvedStyleHashes()
        let coldMaker = GroundMaker()
        coldMaker.styleHashes = precomputedHashes
        #expect(coldMaker.build(gpu))
        var coldReady: (key: TileKey, buffer: any MTLBuffer)?
        for _ in 0 ..< 200 where coldReady == nil {
            coldFeed.deliver()
            _ = coldMaker.prepare(kind, wishes, frame, coldCtx, isBusy: false)
            coldReady = coldMaker.next(wishes)
            if coldReady == nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(coldReady?.key == pageKey)
        // Wait for the detached LZ4 packPage task to persist the rendered page file on disk under the hashed ground-page-2-* folder.
        var pageFile: URL?
        for _ in 0 ..< 200 where pageFile == nil {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("ground-page-2-") }) {
                let f = dir.appending(path: "\(pageKey.level)-\(pageKey.x)-\(pageKey.y)")
                if FileManager.default.fileExists(atPath: f.path) { pageFile = f }
            }
            if pageFile == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(pageFile != nil)

        // Open a brand-new maker + offline feed on the same folder (with vector tiles deleted) to prove LZ4 page cache serves it alone.
        for sub in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where sub.lastPathComponent.hasPrefix("base-") || sub.lastPathComponent.hasPrefix("relief-")
        {
            try? FileManager.default.removeItem(at: sub)
        }
        let warmFeed = TileFeed(folder: folder, fetch: { _ in throw URLError(.notConnectedToInternet) })
        let warmCtx = WorldContext(gpu: gpu, feed: warmFeed)
        let warmMaker = GroundMaker()
        warmMaker.styleHashes = precomputedHashes
        #expect(warmMaker.build(gpu))
        var warmReady: (key: TileKey, buffer: any MTLBuffer)?
        for _ in 0 ..< 200 where warmReady == nil {
            warmFeed.deliver()
            _ = warmMaker.prepare(kind, wishes, frame, warmCtx, isBusy: false)
            warmReady = warmMaker.next(wishes)
            if warmReady == nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(warmReady?.key == pageKey)
        #expect(warmFeed.counts.network == 0 && warmFeed.counts.failed == 0 && warmFeed.counts.disk == 0)

        // Cancelling an in-flight cached page load (e.g. after a jump) must still wake a frame via `feed.arrived()`.
        let jumpFeed = TileFeed(folder: folder, fetch: { _ in throw URLError(.notConnectedToInternet) })
        var woke = 0
        jumpFeed.arrived = { woke += 1 }
        let jumpCtx = WorldContext(gpu: gpu, feed: jumpFeed)
        let jumpMaker = GroundMaker()
        jumpMaker.styleHashes = precomputedHashes
        #expect(jumpMaker.build(gpu))
        _ = jumpMaker.prepare(kind, wishes, frame, jumpCtx, isBusy: false)
        // Immediately jump away (empty wishes cancels the in-flight cached unpack).
        _ = jumpMaker.prepare(kind, [], frame, jumpCtx, isBusy: false)
        for _ in 0 ..< 100 where woke == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(woke > 0, "cancelling an in-flight cached ground page must still wake a frame")
        jumpMaker.clear()
    }

    /// Cache version keys for both `ground-page` and `land-gpu` change whenever style files, bridge data, landmark cuts (even with same count), or app build number change.
    @Test func cacheVersionsInvalidateOnInputsOrAppUpdate() throws {
        let s1 = Data(#"{"layers":["a"]}"#.utf8), s2 = Data(#"{"layers":["b"]}"#.utf8)
        let gBase = GroundMaker.cacheVersion(look: 2, styleData: [s1], bridgeFingerprint: 10, build: "1.0-100")
        let gStyle = GroundMaker.cacheVersion(look: 2, styleData: [s2], bridgeFingerprint: 10, build: "1.0-100")
        let gBridge = GroundMaker.cacheVersion(look: 2, styleData: [s1], bridgeFingerprint: 11, build: "1.0-100")
        let gBuild = GroundMaker.cacheVersion(look: 2, styleData: [s1], bridgeFingerprint: 10, build: "1.0-101")
        #expect(gBase != gStyle && gBase != gBridge && gBase != gBuild)

        let polyA = [[7.44, 46.94], [7.45, 46.94], [7.45, 46.95], [7.44, 46.95]]
        let polyB = [[7.44, 46.94], [7.46, 46.94], [7.46, 46.95], [7.44, 46.95]]
        let cutA = try #require(LandCut(most: 550, least: nil, polygon: polyA))
        let cutB = try #require(LandCut(most: 550, least: nil, polygon: polyB))
        let lBase = LandStore.cacheVersion(
            day: 20250101,
            version: "1.43646.0",
            meshVersion: 7,
            build: "1.0-100",
            cuts: [cutA]
        )
        let lMovedCut = LandStore.cacheVersion(
            day: 20250101,
            version: "1.43646.0",
            meshVersion: 7,
            build: "1.0-100",
            cuts: [cutB]
        )
        let lBuild = LandStore.cacheVersion(
            day: 20250101,
            version: "1.43646.0",
            meshVersion: 7,
            build: "1.0-101",
            cuts: [cutA]
        )
        let lVer = LandStore.cacheVersion(
            day: 20250101,
            version: "1.44000.0",
            meshVersion: 7,
            build: "1.0-100",
            cuts: [cutA]
        )
        #expect(lBase != lMovedCut, "moving a landmark cut with the same cut count must invalidate land-gpu")
        #expect(lBase != lBuild && lBase != lVer)
    }

    /// `prepare()` never reads style JSON files or computes bridge/cut fingerprints on the main thread: versions are precomputed off-main in `LandPart.build()` and `BridgeFile.init()`.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func prepareUsesPrecomputedCacheVersionsWithoutReadingFiles() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")

        // 1. Precompute hashes off-main via `resolvedStyleHashes()`.
        let precomputed = await GroundMaker.resolvedStyleHashes()
        #expect(precomputed.light != 0 && precomputed.dark != 0 && precomputed.light != precomputed.dark)
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-precomp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1)
        let pageKey = TileKey(
            14,
            Int(LocalFrame.x(bern.longitude) * Double(1 << 14)),
            Int(LocalFrame.y(bern.latitude) * Double(1 << 14))
        )

        // With `styleHashes == nil`, `prepare()` must NOT synchronously read style files or open a page cache shelf.
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let maker = GroundMaker()
        #expect(maker.build(gpu))
        _ = maker.prepare(
            .map(dark: false, decks: false),
            [GroundPages.Wish(key: pageKey, rank: 10)],
            frame,
            ctx,
            isBusy: false
        )
        let subsBefore = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        #expect(
            maker.openPageShelfCount == 0 && !subsBefore.contains { $0.hasPrefix("ground-page-") },
            "prepare() must not synchronously hash or open page shelves before off-main styleHashes are ready"
        )
        maker.clear()

        // 2. `BridgeFile.fingerprint` is computed once on `BridgeFile.init` from raw file bytes and changes when bridge bytes change.
        let b1 = try #require(BridgeFile(try BridgeTests.file([BridgeTests.across])))
        let b2 = try #require(BridgeFile(try BridgeTests.file([
            BridgeTests.across,
            BridgeTests.Piece(way: 3, id: 2, line: BridgeTests.across.line.map { $0 + SIMD3(100, 0, 0) })
        ])))
        #expect(b1.fingerprint != 0 && b1.fingerprint != b2.fingerprint)

        // 3. `LandPart.build()` itself populates both `landGPUVersion` and `picture` style hashes off-main (checked directly on `part`).
        let part = LandPart(pictures: 8 << 20)
        #expect(!part.hasPrecomputedCacheVersions)
        try await part.build(gpu)
        #expect(
            part.hasPrecomputedCacheVersions,
            "LandPart.build() must install precomputed land-gpu and ground-page versions"
        )
    }

    /// Orphaned `early` / `earlySheets` land children purge on `nothing(at:)` and `pruneEarly`, pause at 32 with hysteresis down to 16, and wire end-to-end through `LandPart.prepare` (including skipping prediction on `!due` frames).
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func earlyLandClearsOnMissingParentAndPrune() async throws {
        await WorldIndex.app?.warm()
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let parent = LandGrid.key(6, CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391))
        let child = LandGrid.child(parent, 0)
        let grand = LandGrid.child(child, 1)
        let childBlob = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { _, _ in 540 }), child)
            .blob()
        let grandBlob = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { _, _ in 540 }), grand)
            .blob()

        let store = LandStore()
        store.put(child, childBlob, gpu, now: { 1 }) {}
        store.put(grand, grandBlob, gpu, now: { 1 }) {}
        try await Task.sleep(for: .milliseconds(30))
        #expect(store.earlyCount > 0)

        // Marking parent absent must drop all buffered descendants under it.
        store.nothing(at: parent)
        #expect(store.earlyCount == 0 && !store.isComing(child) && !store.isComing(grand))

        // Re-buffer child, then prune wishes without child or its ancestors -> must drop immediately.
        store.put(child, childBlob, gpu, now: { 2 }) {}
        try await Task.sleep(for: .milliseconds(20))
        #expect(store.earlyCount > 0)
        store.pruneEarly(keeping: [TileKey(Int(parent.level), Int(parent.x) + 1, Int(parent.y))])
        #expect(store.earlyCount == 0 && !store.isComing(child))

        // Hysteresis: pause prediction at 32 (`maxEarly`), STAY paused while draining to 17, resume at 16 (`resumeEarly`).
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let bernZ10 = LandGrid.key(10, bern)
        let dummyBlob = try LandMesh(QuantizedMesh(LandTests.tile(2, low: 500, high: 600) { _, _ in 540 }), bernZ10)
            .blob()
        let z13Keys = (0 ..< LandStore.maxEarly).map { TileKey(
            13,
            Int(bernZ10.x) * 8 + ($0 % 8),
            Int(bernZ10.y) * 8 + ($0 / 8)
        ) }
        for k in z13Keys { store.put(k, dummyBlob, gpu, now: { 3 }) {} }
        #expect(store.isEarlyFull)
        // Deeper z14 tile arriving while `early` is full of z13 tiles must NOT evict any z13 tile.
        let deepExtra = TileKey(14, Int(bernZ10.x) * 16, Int(bernZ10.y) * 16)
        store.put(deepExtra, dummyBlob, gpu, now: { 3 }) {}
        #expect(!store.isComing(deepExtra) && store.isComing(z13Keys[0]))
        // Prune down to 17 tiles: hysteresis must keep `isEarlyFull == true` (no oscillation at 32).
        store.pruneEarly(keeping: Set(z13Keys.prefix(LandStore.resumeEarly + 1)))
        #expect(store.isEarlyFull, "prediction pause must hold until early drains to resumeEarly (16)")
        // Prune one more down to 16 tiles: prediction resumes cleanly.
        store.pruneEarly(keeping: Set(z13Keys.prefix(LandStore.resumeEarly)))
        #expect(!store.isEarlyFull, "prediction must resume once early drains to 16")

        // End-to-end wiring through `LandPart.prepare`: when roots are absent, full `early` at Bern stops deeper prediction;
        // once a different root is present and camera jumps, `LandPart.prepare` prunes Bern's orphan tiles and resumes prediction.
        let folder = FileManager.default.temporaryDirectory.appending(path: "landpart-early-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let part = LandPart(pictures: 8 << 20)
        try await part.build(gpu)
        // Leave Bern's root z6 unloaded so z13Keys buffer in `early` and trigger `isEarlyFull`.
        for k in z13Keys { part.store.put(k, dummyBlob, gpu, now: { 3 }) {} }
        #expect(part.store.isEarlyFull)

        let bernFrame = WorldFrame(
            MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874)),
            anchor: LocalFrame(bern),
            shift: 540,
            rise: 1,
            time: 10
        )
        _ = part.prepare(bernFrame, ctx)
        #expect(
            part.lastWishes.allSatisfy { $0.key.level <= 6 },
            "LandPart.prepare must disable prediction while early is full"
        )
        #expect(
            part.store.isEarlyFull,
            "LandPart.prepare pruneEarly must keep Bern's tiles while Bern's z6 root is still wished"
        )

        // Now load z6 + z9 overview for Zürich (and mark Bern's z6 empty so Bern's orphans are no longer relevant) and jump to Zürich:
        // `LandPart.prepare` prunes Bern's 32 tiles -> `isEarlyFull` clears and next `due` frame resumes direct-to-target prediction!
        let z6Zurich = LandGrid.key(6, zurich), z9Zurich = LandGrid.key(9, zurich)
        for tk in [z6Zurich, z9Zurich] {
            let b = try LandMesh(QuantizedMesh(LandTests.tile(2, low: 400, high: 450) { _, _ in 410 }), tk).blob()
            part.store.put(tk, b, gpu, now: { 0 }) {}
            for _ in 0 ..< 200 where part.store.slots[tk]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        let bernRoot = LandGrid.key(6, bern)
        if bernRoot != z6Zurich { part.store.nothing(at: bernRoot) }
        let zurichFrame1 = WorldFrame(
            MapCamera(middle: zurich, zoom: 15.5, pitch: 55, bearing: 15, size: CGSize(width: 402, height: 874)),
            anchor: LocalFrame(zurich),
            shift: 410,
            rise: 1,
            time: 10.2
        )
        _ = part.prepare(zurichFrame1, ctx)
        #expect(
            !part.store.isEarlyFull && part.store.earlyCount == 0,
            "LandPart.prepare must drop Bern's buffered tiles after jumping to Zürich"
        )

        // Next `due` frame at Zürich (t=10.4): direct-to-target prediction resumes automatically!
        let zurichFrame2 = WorldFrame(
            MapCamera(middle: zurich, zoom: 15.5, pitch: 55, bearing: 15, size: CGSize(width: 402, height: 874)),
            anchor: LocalFrame(zurich),
            shift: 410,
            rise: 1,
            time: 10.4
        )
        _ = part.prepare(zurichFrame2, ctx)
        #expect(
            part.lastWishes.contains { $0.key.level >= 14 },
            "LandPart.prepare must resume predicting deeper tiles at Zürich"
        )

        // Immediate non-`due` frame (t=10.41, < 0.1 s later, same store.version): direct missing children are still reported so `isSettled` stays false and wake-up triggers, without descending virtually into `z14+`.
        let zurichNonDue = WorldFrame(
            MapCamera(middle: zurich, zoom: 15.5, pitch: 55, bearing: 15, size: CGSize(width: 402, height: 874)),
            anchor: LocalFrame(zurich),
            shift: 410,
            rise: 1,
            time: 10.41
        )
        _ = part.prepare(zurichNonDue, ctx)
        #expect(
            !part.lastWishes.isEmpty && part.lastWishes.allSatisfy { $0.key.level <= 10 },
            "non-due frames must report missing direct children without deep virtual prediction"
        )
        #expect(
            !part.isSettled(in: LandGrid.rect(z9Zurich), feed: feed),
            "isSettled must stay false between asks while finer land is missing"
        )
        feed.rest()
    }

    /// Direct-to-target terrain mounts z14 directly onto z9 (skipping z10..z13), disables distance morphing when `aboveLevel != level - 1`,
    /// persists & reloads a zero-copy mapped `LandSheet` (`isBaked == true, bytes == 0`) from `land-gpu`, and returns skipped descendants from `slots(in:)`.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func directToTargetTerrainMountsOnAncestorWithZeroCopyBakedSheet() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-direct-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let z6 = LandGrid.key(6, bern), z9 = LandGrid.key(9, bern), z14 = LandGrid.key(14, bern)
        let b6 = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 600) { _, _ in 540 }), z6).blob()
        let b9 = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 600) { _, _ in 542 }), z9).blob()
        let b14 = try LandMesh(
            QuantizedMesh(LandTests.tile(4, low: 500, high: 600) { x, y in 545 + 10 * x + 5 * y }),
            z14
        ).blob()

        // 1. Cold mount: z6 -> z9 (skips z7, z8) -> z14 (skips z10..z13) directly!
        let cold = LandStore()
        cold.configureCache(folder: folder)
        cold.put(z6, b6, gpu, now: { 1 }) {}
        for _ in 0 ..< 200 where cold.slots[z6]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        cold.put(z9, b9, gpu, now: { 2 }) {}
        for _ in 0 ..< 200 where cold.slots[z9]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        cold.put(z14, b14, gpu, now: { 3 }) {}
        for _ in 0 ..< 200 where cold.slots[z14]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }

        let coldSlot14 = try #require(cold.slots[z14])
        #expect(coldSlot14.aboveLevel == 9, "z14 mounted onto z9 must record aboveLevel == 9")
        #expect(cold.hasDescendant(z9) && cold.hasDescendant(LandGrid.key(12, bern)) && !cold.hasDescendant(z14))
        // `slots(in:)` must return z14 finest-first even with z10..z13 absent!
        let foundSlots = cold.slots(in: LandGrid.rect(z14))
        #expect(foundSlots.first?.key == z14, "slots(in:) must find z14 across skipped intermediate levels")

        // Wait for z14's `land-gpu` file on disk.
        cold.flushCache()
        var bakedReady = false
        for _ in 0 ..< 200 where !bakedReady {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("land-gpu-") }),
               FileManager.default.fileExists(atPath: dir.appending(path: "\(z14.level)-\(z14.x)-\(z14.y)").path)
            {
                bakedReady = true
            }
            if !bakedReady { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(bakedReady)

        // 2. Warm reload: z14 attaches zero-copy mapped `LandSheet` (`isBaked == true, bytes == 0`) immediately with no heap grid rebuild.
        let warm = LandStore()
        warm.configureCache(folder: folder)
        warm.put(z6, b6, gpu, now: { 1 }) {}
        for _ in 0 ..< 200 where warm.slots[z6]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        warm.put(z9, b9, gpu, now: { 2 }) {}
        for _ in 0 ..< 200 where warm.slots[z9]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        warm.put(z14, b14, gpu, now: { 3 }) {}
        for _ in 0 ..< 200 where warm.slots[z14]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }

        let warmSlot14 = try #require(warm.slots[z14])
        let warmSheet14 = try #require(warmSlot14.sheet)
        #expect(
            warmSheet14.isBaked && warmSheet14.bytes == 0,
            "warm land-gpu sheet must be zero-copy mapped (bytes == 0)"
        )
        #expect(warmSlot14.aboveLevel == 9)
        let hCold = try #require(cold.height(at: bern))
        let hWarm = try #require(warm.height(at: bern))
        #expect(
            abs(hCold - hWarm) < 0.01,
            "zero-copy baked LandSheet must return exact same height (\(hWarm) vs \(hCold))"
        )

        // 3. `LandTree.choose` draws z14 with distance morph disabled (`morph.x == 1e9`) and clips z9 cleanly around it.
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 0, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 545, rise: 1, time: 10)
        var tree = LandTree()
        tree.choose(frame, error: 0.5, slots: warm.slots, empty: [], under: warm.under)
        let z14Runs = tree.runs.filter { $0.place == warmSlot14.place }
        #expect(!z14Runs.isEmpty)
        for r in z14Runs {
            #expect(
                tree.places[r.uniform].morph.x >= 1e8,
                "tile with skipped parent (aboveLevel=9 != 13) must disable distance morphing"
            )
        }
    }

    /// `GroundMaker` honours `isBusy` (deferring look/ask to the next frame), shares the bridge-free coarse page shelf below `BridgePart.level` even while `decks == nil` (`awaitsDecks`), deletes corrupt LZ4 pages, and clears `cacheMissed` once repacked.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func groundMakerHonoursIsBusyCoarseDeckShelfAndCorruptLZ4() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-busy-decks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1)
        let coarseKey = TileKey(
            14,
            Int(LocalFrame.x(bern.longitude) * Double(1 << 14)),
            Int(LocalFrame.y(bern.latitude) * Double(1 << 14))
        )
        let fineKey = TileKey(
            BridgePart.level,
            Int(LocalFrame.x(bern.longitude) * Double(1 << BridgePart.level)),
            Int(LocalFrame.y(bern.latitude) * Double(1 << BridgePart.level))
        )
        let precomputed = await GroundMaker.resolvedStyleHashes()

        // 1. `isBusy: true` must defer missing-tile look and `feed.want` to the next frame and return `true`.
        let busyFeed = TileFeed(
            folder: folder,
            fetch: { _ in try await Task.sleep(for: .seconds(5)); return (Data(), 200) }
        )
        let busyCtx = WorldContext(gpu: gpu, feed: busyFeed)
        let busyMaker = GroundMaker()
        #expect(busyMaker.build(gpu))
        let wantsNext = busyMaker.prepare(
            .map(dark: false, decks: false),
            [GroundPages.Wish(key: coarseKey, rank: 10)],
            frame,
            busyCtx,
            isBusy: true
        )
        try await Task.sleep(for: .milliseconds(25))
        #expect(
            wantsNext && !busyFeed.isBusy,
            "GroundMaker.prepare must honour isBusy by deferring look/ask and requesting another frame"
        )
        // (as long as it is being looked up which pages are on the disk it asks for another frame)
        for _ in 0 ..< 400 where !busyFeed.isBusy {
            _ = busyMaker.prepare(
                .map(dark: false, decks: false),
                [GroundPages.Wish(key: coarseKey, rank: 10)],
                frame,
                busyCtx,
                isBusy: false
            )
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(busyFeed.isBusy, "GroundMaker.prepare must ask for missing tiles on the next non-busy frame")
        busyMaker.clear()
        busyFeed.rest()

        // 2. Seed a cached coarse page (level 14 < BridgePart.level) under `decks: false`.
        let minimalPbf = Data([0x1a, 0x0b, 0x0a, 0x09]) + Data("landcover".utf8)
        let seedFeed = TileFeed(folder: folder, fetch: { _ in (minimalPbf, 200) })
        let seedCtx = WorldContext(gpu: gpu, feed: seedFeed)
        let seedMaker = GroundMaker()
        seedMaker.styleHashes = precomputed
        #expect(seedMaker.build(gpu))
        let coarseWishes = [GroundPages.Wish(key: coarseKey, rank: 10)]
        var seeded: (key: TileKey, buffer: any MTLBuffer)?
        for _ in 0 ..< 200 where seeded == nil {
            seedFeed.deliver()
            _ = seedMaker.prepare(.map(dark: false, decks: false), coarseWishes, frame, seedCtx, isBusy: false)
            seeded = seedMaker.next(coarseWishes)
            if seeded == nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(seeded?.key == coarseKey)
        var pageFile: URL?
        for _ in 0 ..< 200 where pageFile == nil {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("ground-page-2-") }) {
                let f = dir.appending(path: "\(coarseKey.level)-\(coarseKey.x)-\(coarseKey.y)")
                if FileManager.default.fileExists(atPath: f.path) { pageFile = f }
            }
            if pageFile == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        let cachedFile = try #require(pageFile)
        // (and the tile it was made of: written in the background, it could come after what is deleted below)
        var hasTile = false
        for _ in 0 ..< 200 where !hasTile {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            hasTile = subs.contains {
                $0.lastPathComponent.hasPrefix("base-") &&
                    (try? FileManager.default.contentsOfDirectory(atPath: $0.path))?.isEmpty == false
            }
            if !hasTile { try await Task.sleep(for: .milliseconds(10)) }
        }
        seedMaker.clear()
        seedFeed.flushShelves()
        seedFeed.rest()

        // 3. Offline `GroundMaker` with `kind = .map(dark: false, decks: true)` and `decks == nil` (as while `world.awaitsDecks` holds):
        //    must immediately serve coarse level 14 from `ground-page-2-*` WITHOUT opening a `ground-page-4-*` shelf for level 17!
        for sub in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where sub.lastPathComponent.hasPrefix("base-") || sub.lastPathComponent.hasPrefix("relief-")
        {
            try? FileManager.default.removeItem(at: sub)
        }
        // (in a folder that holds the page and nothing else: a tile is written in the background, and could come after what was deleted above)
        let pageOnly = folder.deletingLastPathComponent().appending(path: "page-only-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pageOnly) }
        try FileManager.default.createDirectory(at: pageOnly, withIntermediateDirectories: true)
        let shelf = cachedFile.deletingLastPathComponent()
        try FileManager.default.copyItem(at: shelf, to: pageOnly.appending(path: shelf.lastPathComponent))
        let deckFeed = TileFeed(folder: pageOnly, fetch: { _ in throw URLError(.notConnectedToInternet) })
        let deckCtx = WorldContext(gpu: gpu, feed: deckFeed)
        let deckMaker = GroundMaker()
        deckMaker.styleHashes = precomputed
        #expect(deckMaker.build(gpu))
        let bothWishes = [GroundPages.Wish(key: coarseKey, rank: 10), GroundPages.Wish(key: fineKey, rank: 20)]
        var hit: (key: TileKey, buffer: any MTLBuffer)?
        for _ in 0 ..< 200 where hit == nil {
            deckFeed.deliver()
            _ = deckMaker.prepare(.map(dark: false, decks: true), bothWishes, frame, deckCtx, isBusy: false)
            hit = deckMaker.next(bothWishes)
            if hit == nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(
            hit?.key == coarseKey,
            "coarse pages (< BridgePart.level) must load from bridge-free shelf while decks == nil"
        )
        #expect(deckMaker.openPageShelfCount == 1, "fine deck shelf must not open with bridges=0 while decks == nil")
        // (the fine page's tile may have been asked for by now, in vain)
        #expect(deckFeed.counts.network == 0 && deckFeed.counts.disk == 0)
        deckMaker.clear()
        deckFeed.rest()

        // 4. Corrupt LZ4 payload inside a valid `TileBlob` header must be deleted from disk on unpack failure,
        //    re-rendered from vector tiles, and `cacheMissed` must clear once `packPage` saves the repaired page.
        //    Use a fresh folder so `ShelfJournal` cannot serve Step 2's staged entry before `journal.complete`.
        let repairFolder = FileManager.default.temporaryDirectory
            .appending(path: "ground-busy-decks-step4-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: repairFolder) }
        try FileManager.default.createDirectory(at: repairFolder, withIntermediateDirectories: true)
        let repairPageDir = repairFolder.appending(path: shelf.lastPathComponent)
        try FileManager.default.copyItem(at: shelf, to: repairPageDir)
        let repairFile = repairPageDir.appending(path: cachedFile.lastPathComponent)
        var badWriter = TileBlob.Writer()
        badWriter.add([UInt8]([0xde, 0xad, 0xbe, 0xef, 0x00, 0x01, 0x02, 0x03]))
        try badWriter.blob().data.write(to: repairFile, options: .atomic)
        let corruptSize = (try FileManager.default.attributesOfItem(atPath: repairFile.path)[.size] as? Int) ?? 0

        let repairFeed = TileFeed(folder: repairFolder, fetch: { _ in (minimalPbf, 200) })
        let repairCtx = WorldContext(gpu: gpu, feed: repairFeed)
        let repairMaker = GroundMaker()
        repairMaker.styleHashes = precomputed
        #expect(repairMaker.build(gpu))
        var repaired: (key: TileKey, buffer: any MTLBuffer)?
        for _ in 0 ..< 300 where repaired == nil {
            repairFeed.deliver()
            _ = repairMaker.prepare(.map(dark: false, decks: false), coarseWishes, frame, repairCtx, isBusy: false)
            repaired = repairMaker.next(coarseWishes)
            if repaired == nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(repaired?.key == coarseKey)
        // Wait for `packPage` to clear `cacheMissed` and flush the repaired LZ4 file to disk.
        var repairedSize = 0
        for _ in 0 ..< 200 {
            repairedSize = (try? FileManager.default.attributesOfItem(atPath: repairFile.path)[.size] as? Int) ?? 0
            if !repairMaker.isCacheMissed(coarseKey), repairedSize > corruptSize { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!repairMaker.isCacheMissed(coarseKey), "cacheMissed must clear once packPage writes the repaired page")
        #expect(repairedSize > corruptSize, "corrupt LZ4 file must be deleted and replaced by valid packed page")
        repairMaker.clear()
        repairFeed.flushShelves()
        repairFeed.rest()
    }

    /// `TileShelf.remove(_:)` immediately clears staged `ShelfJournal` entries and cancels pending `writeAsync` tasks so deleted tiles never resurrect and overlapping writes stay ordered.
    @Test func tileShelfRemoveCancelsPendingWriteAndOrdersOverlaps() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shelf-journal-\(UUID().uuidString)")
        let copied = FileManager.default.temporaryDirectory.appending(path: "shelf-journal-copy-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: copied)
        }
        let shelf = TileShelf(folder: folder, name: "order", version: 1, limit: 10_000_000)
        var wA = TileBlob.Writer(); wA.add([UInt8](repeating: 0xAA, count: 256))
        var wB = TileBlob.Writer(); wB.add([UInt8](repeating: 0xBB, count: 512))
        let blobA = try wA.blob(), blobB = try wB.blob()

        // 1. Removing a key right after `writeAsync` must clear `read`/`isOnDisk` immediately AND prevent disk resurrection.
        let k1 = TileKey(10, 1, 1)
        shelf.writeAsync(k1, blobA)
        shelf.remove(k1)
        #expect(
            shelf.read(k1) == nil && shelf.isOnDisk(k1) != true,
            "remove() must immediately clear pending journal entry"
        )
        shelf.flush()
        #expect(
            shelf.read(k1) == nil && shelf.isOnDisk(k1) != true,
            "pending writeAsync must never resurrect a removed tile"
        )

        // 2. Overlapping `writeAsync` calls on the same key must land with the latest value (`blobB`), never out of order.
        let k2 = TileKey(10, 2, 2)
        for _ in 0 ..< 8 {
            shelf.writeAsync(k2, blobA)
            shelf.writeAsync(k2, blobB)
        }
        shelf.flush()
        try FileManager.default.copyItem(at: folder, to: copied)
        let fresh = TileShelf(folder: copied, name: "order", version: 1, limit: 10_000_000)
        guard case let .tile(onDisk) = fresh.read(k2) else { Issue.record("expected tile on disk"); return }
        #expect(
            onDisk.size(0) == 512,
            "overlapping writeAsync calls must persist the latest payload (512 B), got \(onDisk.size(0))"
        )
    }

    /// Attaching an off-main `LandSheet` to a warm baked tile enforces `LandStore.limit` by evicting older unused tiles.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func warmSheetAttachEnforcesLandStoreLimit() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-drop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let parent = LandGrid.key(6, CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391))
        let c0 = LandGrid.child(parent, 0), c1 = LandGrid.child(parent, 1)
        let pBlob = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { _, _ in 540 }), parent).blob()
        let c0Blob = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { _, _ in 550 }), c0).blob()
        let c1Blob = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { _, _ in 560 }), c1).blob()

        // Seed baked files for parent, c0, and c1.
        let cold = LandStore()
        cold.configureCache(folder: folder)
        cold.put(parent, pBlob, gpu, now: { 1 }) {}
        for _ in 0 ..< 200 where cold.slots[parent]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        cold.put(c0, c0Blob, gpu, now: { 2 }) {}
        cold.put(c1, c1Blob, gpu, now: { 2 }) {}
        for _ in 0 ..< 200
            where cold.slots[c0]?.sheet == nil || cold.slots[c1]?
            .sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        cold.flushCache()
        var bakedReady = false
        for _ in 0 ..< 200 where !bakedReady {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("land-gpu-") }),
               FileManager.default.fileExists(atPath: dir.appending(path: "\(c0.level)-\(c0.x)-\(c0.y)").path),
               FileManager.default.fileExists(atPath: dir.appending(path: "\(c1.level)-\(c1.x)-\(c1.y)").path)
            {
                bakedReady = true
            }
            if !bakedReady { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(bakedReady)

        // Warm store: load parent + c0 at frame 1, advance frame past eviction window (> 8 frames), set limit tight enough
        // that c1's GPU slice fits beside c0, but adding c1's off-main LandSheet pushes `bytes > limit` and must evict c0!
        let warm = LandStore()
        warm.configureCache(folder: folder)
        warm.put(parent, pBlob, gpu, now: { 1 }) {}
        for _ in 0 ..< 200 where warm.slots[parent]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        warm.put(c0, c0Blob, gpu, now: { 2 }) {}
        for _ in 0 ..< 200 where warm.slots[c0]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        let c0Slot = try #require(warm.slots[c0])
        let c0Place = try #require(warm.places[c0Slot.place])
        let c0Sheet = try #require(c0Slot.sheet)
        // Mark c0 as used > 8 frames ago so it is eligible for eviction once c1 arrives and pushes `bytes > limit`.
        warm.used([c0Slot.place], gpu.ring.frame - 20)
        warm.limit = warm.bytes + c0Place.slice.bytes + (c0Sheet.bytes > 0 ? c0Sheet.bytes / 2 : -1)
        warm.put(c1, c1Blob, gpu, now: { 3 }) {}
        for _ in 0 ..< 200 where warm.slots[c1]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(
            warm.bytes <= warm.limit,
            "warm baked load must enforce drop(to: limit) (bytes=\(warm.bytes) limit=\(warm.limit))"
        )
        #expect(
            warm.slots[c0] == nil && warm.slots[c1]?.sheet != nil,
            "older unused child c0 must be evicted when c1 pushes over limit"
        )
    }

    /// A `.busy` pause marks the tile failed and pauses network fetches on that host, while stored/bundled local tiles on the same host still load immediately.
    @Test func busyHostPauseBacksOffFailedTileWithoutBlockingLocalLane() async throws {
        // 1. `TileQueue`: `.busy` marks the tile failed, blocks normal `start`, yet allows `ignorePause: true` (local lane).
        var q = TileQueue()
        q.host = [0: "3d.geo.admin.ch"]
        let netKey = TileKey(10, 1, 1), localKey = TileKey(10, 2, 2)
        let netJob = TileQueue.Job(source: 0, key: netKey), localJob = TileQueue.Job(source: 0, key: localKey)
        q.want(0, [TileQueue.Wish(key: netKey, rank: 1), TileQueue.Wish(key: localKey, rank: 2)])
        #expect(q.start(now: 0, upTo: 1, maxSlow: 0) { _ in true } == [netJob])
        q.finish(netJob, .busy(300), now: 0)
        // Normal network start is paused until t = 300.
        #expect(q.start(now: 1, upTo: 2, maxSlow: 0) { _ in true }.isEmpty)
        // Local lane ignores the host pause and starts `localJob` (while `netJob` stays backed off until t = 2).
        #expect(q.start(now: 1, upTo: 2, maxSlow: 0, ignorePause: true) { _ in true } == [localJob])
        q.finish(localJob, .tile, now: 1, fromNetwork: false)

        // 2. End-to-end `TileFeed`: after a 429 `Busy(seconds: 300)` on a network tile, a bundled local tile on the same host still delivers immediately.
        struct BundledBusySource: TileSource {
            let name = "busy-local", version = 1, networkHost = "3d.geo.admin.ch"
            let bundledKey: TileKey
            func url(_ k: TileKey) -> URL? {
                URL(string: "https://3d.geo.admin.ch/test/\(k.level)/\(k.x)/\(k.y)")
            }
            func hasInside(_ k: TileKey) -> Bool {
                k == bundledKey
            }
            func inside(_ k: TileKey) -> Data? {
                k == bundledKey ? Data([1, 2, 3, 4]) : nil
            }
            func decode(_ data: Data, _ k: TileKey) throws -> TileBlob? {
                var w = TileBlob.Writer(); w.add([UInt8](data)); return try w.blob()
            }
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "busy-local-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var delivered: [TileKey] = []
        let feed = TileFeed(folder: folder, fetch: { _ in throw TileFeed.Busy(seconds: 300) })
        let src = feed
            .add(BundledBusySource(bundledKey: localKey)) { k, blob in if blob != nil { delivered.append(k) } }
        feed.want(src, [TileQueue.Wish(key: netKey, rank: 1)])
        for _ in 0 ..< 80 where feed.counts.failed == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(feed.counts.failed == 1, "429 busy response must record a failure and pause the host")
        // Now ask for the bundled local tile on the exact same paused host; it must deliver without waiting 300 s!
        feed.want(src, [TileQueue.Wish(key: netKey, rank: 1), TileQueue.Wish(key: localKey, rank: 2)])
        for _ in 0 ..< 100 where !delivered.contains(localKey) {
            feed.deliver()
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(
            delivered.contains(localKey),
            "bundled/disk tile on a paused host must load immediately via the local lane"
        )
        feed.rest()
    }

    /// Streaming land tiles on consecutive frames must not starve `GroundPicture`/`GroundMaker` from asking for `base` and `relief` vector tiles.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func streamingLandNeverStarvesGroundVectorAsks() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-ground-busy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let seenURLs = OSAllocatedUnfairLock(initialState: [String]())
        let feed = TileFeed(folder: folder, fetch: { url in
            seenURLs.withLock { $0.append(url.absoluteString) }
            try await Task.sleep(for: .seconds(5))
            return (Data(), 200)
        })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let part = LandPart(pictures: 16 << 20)
        try await part.build(gpu)

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        // Seed z6..z9 overview so `LandPart` has active wishes on z10..z14, then mutate `store.version` on every frame.
        var k = LandGrid.key(9, bern)
        var chain: [TileKey] = []
        while k.level >= LandTree.first { chain.append(k); k = LandGrid.parent(k) }
        for tk in chain.reversed() {
            let b = try LandMesh(QuantizedMesh(LandTests.tile(2, low: 500, high: 600) { _, _ in 540 }), tk).blob()
            part.store.put(tk, b, gpu, now: { 0 }) {}
            for _ in 0 ..< 200 where part.store.slots[tk]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        }

        // Build a stream of valid z10..z12 child tiles under Bern's z9 so `store.put(...)` increments `store.version` (making `due == true`) on every frame.
        let z10 = LandGrid.key(10, bern)
        var streamKeys: [TileKey] = [z10]
        for q in 0 ..< 4 { streamKeys.append(LandGrid.child(z10, q)) }
        for q in 0 ..< 4 { streamKeys.append(LandGrid.child(LandGrid.child(z10, 0), q)) }
        for q in 0 ..< 4 { streamKeys.append(LandGrid.child(LandGrid.child(z10, 1), q)) }
        var streamBlobs: [TileBlob] = []
        for tk in streamKeys {
            streamBlobs
                .append(try LandMesh(QuantizedMesh(LandTests.tile(2, low: 500, high: 600) { _, _ in 540 }), tk).blob())
        }

        // Stream one real land tile on every single frame (waiting for async `put` to bump `store.version` before each `prepare` -> `due == true` every frame).
        var askedBase = false, askedRelief = false
        for (i, tk) in streamKeys.enumerated() {
            let prevVer = part.store.version
            part.store.put(tk, streamBlobs[i], gpu, now: { Double(i) + 1 }) {}
            for _ in 0 ..< 100 where part.store.version == prevVer { try await Task.sleep(for: .milliseconds(2)) }
            #expect(part.store.version > prevVer)
            let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1.0 + Double(i) * 0.016)
            _ = part.prepare(frame, ctx)
            try await Task.sleep(for: .milliseconds(15))
            let urls = seenURLs.withLock { $0 }
            askedBase = urls.contains { $0.contains("base.vt") }
            askedRelief = urls.contains { $0.contains("relief.vt") }
            if askedBase && askedRelief { break }
        }
        #expect(
            askedBase && askedRelief,
            "GroundMaker must ask for base and relief promptly even while land tiles arrive on consecutive frames"
        )
        feed.rest()
    }

    /// `GroundPicture` copies multiple ready pages in a single blit pass, releases all queued layers when a frame is skipped, and adapts its per-frame copy cap from GPU timing and strain.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func groundPictureBatchesMultiPageUploadsAndAdaptsToBudget() async throws {
        // 1. Adaptive cap controller: starts at 2, grows when saturated with GPU < 3 ms & prep < 0.25 ms, shrinks on > 4.5 ms GPU, > 0.35 ms prep, or light mode.
        #expect(GroundPicture.startBatch == 2)
        #expect(GroundPicture.nextBatchLimit(current: 2, lastCopied: 2, gpuMs: 1.5, prepMs: 0.12, isLight: false) == 3)
        #expect(
            GroundPicture.nextBatchLimit(current: 3, lastCopied: 1, gpuMs: 1.5, prepMs: 0.12, isLight: false) == 3,
            "only grow when batch was saturated"
        )
        #expect(
            GroundPicture.nextBatchLimit(current: 3, lastCopied: 3, gpuMs: 1.5, prepMs: 0.40, isLight: false) == 2,
            "shrink above 0.35 ms prepare"
        )
        #expect(
            GroundPicture.nextBatchLimit(current: 4, lastCopied: 2, gpuMs: 5.2, prepMs: 0.12, isLight: false) == 3,
            "shrink above 4.5 ms GPU"
        )
        #expect(
            GroundPicture.nextBatchLimit(current: 4, lastCopied: 2, gpuMs: 1.0, prepMs: 0.12, isLight: true) == 3,
            "shrink under light quality strain"
        )
        #expect(
            GroundPicture.nextBatchLimit(current: 1, lastCopied: 1, gpuMs: 8.0, prepMs: 0.50, isLight: true) == 1,
            "never drop below 1 page/frame"
        )
        #expect(
            GroundPicture.nextBatchLimit(current: 2, lastCopied: 2, gpuMs: nil, prepMs: 0.12, isLight: false) == 2,
            "overwritten GPU time must not grow batchLimit"
        )
        #expect(
            GroundPicture.nextBatchLimit(current: 2, lastCopied: 2, gpuMs: nil, prepMs: 0.40, isLight: false) == 1,
            "copy-loop prepMs still shrinks when GPU time was overwritten"
        )

        // 2. End-to-end Metal blit: multiple ready pages upload in ONE frame, and skipping `before()` releases all taken layers cleanly.
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-multi-blit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let minimalPbf = Data([0x1a, 0x0b, 0x0a, 0x09]) + Data("landcover".utf8)
        let feed = TileFeed(folder: folder, fetch: { _ in (minimalPbf, 200) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let store = LandStore()
        let picture = GroundPicture(memory: 48 << 20)
        try await picture.build(gpu)
        picture.configure(styleHashes: await GroundMaker.resolvedStyleHashes())
        picture.copyPrepBudget = 1.0
        picture.fixedBatchLimit = GroundPicture.startBatch

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1.0)
        // First trigger vector tile requests and wait for background workers to render >= 4 pages into `ready` before copying.
        var maxCopiedInOneFrame = 0
        for step in 0 ..< 200 {
            feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(frame, ctx, store, isBusy: false)
            if picture.took.count >= 4 || step >= 40 {
                picture.before(cmd, frame, ctx)
                maxCopiedInOneFrame = max(maxCopiedInOneFrame, picture.lastCopied)
            }
            cmd.commit()
            await cmd.completed()
            if maxCopiedInOneFrame >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(
            maxCopiedInOneFrame >= 2,
            "GroundPicture must copy >= 2 ready pages in one blit pass (got \(maxCopiedInOneFrame))"
        )

        // Verify skipped frame (`prepare` without `before`): first prove >= 2 layers were actually taken (`born == nil`), then jump away and confirm `prepare` releases every one of them without calling `before`.
        var skippedKeys: [TileKey] = []
        for _ in 0 ..< 200 where skippedKeys.count < 2 {
            feed.deliver()
            let cmd1 = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd1)
            _ = picture.prepare(frame, ctx, store, isBusy: false)
            skippedKeys = picture.pages.layers.compactMap { $0 }.filter { $0.born == nil }.map(\.key)
            // Intentionally skip `picture.before(...)` and commit empty buffer.
            cmd1.commit(); await cmd1.completed()
            if skippedKeys.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(
            skippedKeys.count >= 2,
            "must have taken >= 2 born==nil layers before skipping before() (got \(skippedKeys.count))"
        )
        let away = CLLocationCoordinate2D(latitude: 47.0, longitude: 15.0)
        let awayCam = MapCamera(middle: away, zoom: 15.5, pitch: 55, bearing: 15, size: CGSize(width: 402, height: 874))
        let awayFrame = WorldFrame(awayCam, anchor: LocalFrame(away), shift: 408, rise: 1, time: 2.0)
        let cmd2 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd2)
        _ = picture.prepare(awayFrame, ctx, store, isBusy: false)
        cmd2.commit(); await cmd2.completed()
        #expect(
            skippedKeys.allSatisfy { !picture.pages.has($0) },
            "every skipped born==nil layer must be released on the next prepare"
        )
        #expect(
            picture.pages.layers.compactMap { $0 }.allSatisfy { $0.born != nil },
            "no uncopied born==nil layer may leak after a skipped frame"
        )
        feed.rest()
    }

    /// Cold-start height lookup resolves visible pages without exploding to bogus `z19` pages or spiking `pages.strain` while land overview arrives.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func groundPictureColdHeightsResolveWithoutZ19StrainExplosion() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-cold-heights-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let store = LandStore()
        let picture = GroundPicture(memory: 64 << 20)
        try await picture.build(gpu)
        picture.configure(styleHashes: await GroundMaker.resolvedStyleHashes())

        let lauterbrunnen = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)
        let cam = MapCamera(
            middle: lauterbrunnen,
            zoom: 14.2,
            pitch: 60,
            bearing: 180,
            size: CGSize(width: 402, height: 874)
        )
        // Frame 1: before overview land has uploaded (`store.slots` empty) — must stay on the flat plane without exploding to z19 or spiking strain.
        let frame1 = WorldFrame(cam, anchor: LocalFrame(lauterbrunnen), shift: 0, rise: 1, time: 1.0)
        let cmd1 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd1)
        _ = picture.prepare(frame1, ctx, store, isBusy: false)
        cmd1.commit(); await cmd1.completed()
        #expect(picture.pages.strain == 1.0, "empty store must not spike strain (got \(picture.pages.strain))")
        #expect(
            picture.pages.wishes.allSatisfy { $0.key.level < 19 },
            "empty store must not explode into bogus z19 wishes"
        )
        #expect(picture.pages.wanted <= 50, "empty store wanted count exploded: \(picture.pages.wanted)")

        // Load bundled z6..z9 overview around Lauterbrunnen and check frames 2..4: cold height burst must resolve within a couple of frames without z19 explosion or strain spike.
        let ovPath = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map/land-overview.bin")
        let ov = try #require(LandOverview(try Data(contentsOf: ovPath)))
        let key9 = LandGrid.key(9, lauterbrunnen)
        var chain: [TileKey] = []
        var cur = key9
        while cur.level >= LandTree.first { chain.append(cur); cur = LandGrid.parent(cur) }
        for k in chain.reversed() {
            let d = try #require(ov.tile(k))
            let blob = try LandMesh(QuantizedMesh(d), k).blob()
            let prev = store.version
            store.put(k, blob, gpu, now: { 1.0 }) {}
            for _ in 0 ..< 200 where store.version == prev { try await Task.sleep(for: .milliseconds(5)) }
        }
        let hMid = store.height(at: lauterbrunnen) ?? 800
        for step in 2 ... 4 {
            let f = WorldFrame(
                cam,
                anchor: LocalFrame(lauterbrunnen),
                shift: hMid,
                rise: 1,
                time: 1.0 + Double(step) * 0.016
            )
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(f, ctx, store, isBusy: false)
            cmd.commit(); await cmd.completed()
            #expect(
                picture.pages.strain == 1.0,
                "step \(step) spiked strain to \(picture.pages.strain) (wanted=\(picture.pages.wanted))"
            )
            #expect(
                picture.pages.wishes.allSatisfy { $0.key.level < 19 },
                "step \(step) exploded into bogus z19 wishes"
            )
        }
        feed.rest()
    }

    /// Even when frame wall-clock time already exceeds `heightPrepBudget` (e.g. heavy CPU contention or debug builds), `GroundPicture` guarantees forward progress so `known` resolves and the map can rest.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func groundPictureColdHeightsAlwaysMakeProgressEvenWhenBudgetIsZero() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "ground-height-progress-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let store = LandStore()
        let picture = GroundPicture(memory: 48 << 20)
        try await picture.build(gpu)
        picture.configure(styleHashes: await GroundMaker.resolvedStyleHashes())
        picture.heightPrepBudget = 0 // Simulate every frame already past the burst time budget.

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let ovPath = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map/land-overview.bin")
        let ov = try #require(LandOverview(try Data(contentsOf: ovPath)))
        var chain: [TileKey] = [], cur = LandGrid.key(9, bern)
        while cur.level >= LandTree.first { chain.append(cur); cur = LandGrid.parent(cur) }
        for k in chain.reversed() {
            let d = try #require(ov.tile(k))
            let blob = try LandMesh(QuantizedMesh(d), k).blob()
            let prev = store.version
            store.put(k, blob, gpu, now: { 1.0 }) {}
            for _ in 0 ..< 200 where store.version == prev { try await Task.sleep(for: .milliseconds(5)) }
        }
        let hMid = store.height(at: bern) ?? 540
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        var resolved = false
        for step in 1 ... 40 {
            let f = WorldFrame(cam, anchor: LocalFrame(bern), shift: hMid, rise: 1, time: 1.0 + Double(step) * 0.016)
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(f, ctx, store, isBusy: false)
            cmd.commit(); await cmd.completed()
            if !picture.pages.moving && !picture.isAtWork { resolved = true; break }
        }
        // Verify heights settled (`late == false`) on a subsequent frame once `store.version` is unchanged.
        let fFinal = WorldFrame(cam, anchor: LocalFrame(bern), shift: hMid, rise: 1, time: 3.0)
        let cmdFinal = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmdFinal)
        let stillWorkingOnHeights = picture.prepare(fFinal, ctx, store, isBusy: false)
        cmdFinal.commit(); await cmdFinal.completed()
        #expect(
            resolved || !stillWorkingOnHeights,
            "GroundPicture must finish resolving cold heights within 40 frames even when heightPrepBudget == 0 (otherwise known stays nil and the map never rests)"
        )
        feed.rest()
    }

    /// Warm-start slots published with `sheet == nil` must NOT save stand-ins into `GroundPicture.heights`: once off-main sheets attach, visible pages burst cleanly instead of trickling at 8/frame.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func groundPictureWarmSheetAttachBurstsNonRealStandInHeights() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-warm-burst-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let ovPath = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map/land-overview.bin")
        let ov = try #require(LandOverview(try Data(contentsOf: ovPath)))
        var chain: [TileKey] = [], cur = LandGrid.key(9, bern)
        while cur.level >= LandTree.first { chain.append(cur); cur = LandGrid.parent(cur) }
        chain.reverse()
        var blobs: [(TileKey, TileBlob)] = []
        for k in chain {
            let d = try #require(ov.tile(k))
            blobs.append((k, try LandMesh(QuantizedMesh(d), k).blob()))
        }

        // 1. Seed baked `land-gpu` cache for Bern's z6..z9 overview chain.
        let cold = LandStore()
        cold.configureCache(folder: folder)
        for (k, b) in blobs {
            cold.put(k, b, gpu, now: { 1 }) {}
            for _ in 0 ..< 400 where cold.slots[k]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        cold.flushCache()
        var allBakedReady = false
        for _ in 0 ..< 200 where !allBakedReady {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("land-gpu-") }) {
                allBakedReady = chain
                    .allSatisfy {
                        FileManager.default.fileExists(atPath: dir.appending(path: "\($0.level)-\($0.x)-\($0.y)").path)
                    }
            }
            if !allBakedReady { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(allBakedReady)

        // 2. Warm store pauses right before attaching off-main sheets; load parent-to-child so every slot publishes with `sheet == nil`.
        let warm = LandStore()
        warm.configureCache(folder: folder)
        var releaseSheets = false
        warm.beforeWarmSheetAttach = {
            while !releaseSheets { try? await Task.sleep(for: .milliseconds(5)) }
        }
        for (k, b) in blobs {
            warm.put(k, b, gpu, now: { 1 }) {}
            for _ in 0 ..< 200 where warm.slots[k] == nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(warm.slots.count == chain.count && warm.slots.values.allSatisfy { $0.sheet == nil })

        // Offline feed returning 500 so GroundMaker settles without leaving `maker.isAtWork` or `pages.moving` true.
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 500) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let picture = GroundPicture(memory: 64 << 20)
        try await picture.build(gpu)
        picture.configure(styleHashes: await GroundMaker.resolvedStyleHashes())
        picture.heightPrepBudget = 1.0

        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        // Prime pageShelf scan + verify stand-ins do not poison `heights` while `sheet == nil`.
        for step in 1 ... 4 {
            let f = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: Double(step))
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(f, ctx, warm, isBusy: false)
            cmd.commit(); await cmd.completed()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(
            picture.pages.wanted > GroundPicture.looks * 2,
            "view must have > 16 pages so 8/frame trickle would take multiple frames (wanted=\(picture.pages.wanted))"
        )

        // 3. Release off-main sheets (`warm.version` advances) and run 2 `prepare` frames (up to 128 cold lookups vs only 16 at 8/frame): all pages must burst real heights without trickling.
        let verBefore = warm.version
        releaseSheets = true
        for _ in 0 ..< 200
            where warm.slots.values.contains(where: { $0.sheet == nil }) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(warm.version > verBefore)

        for step in 0 ..< 2 {
            let fAfter = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 10.0 + Double(step) * 0.2)
            let cmdAfter = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmdAfter)
            _ = picture.prepare(fAfter, ctx, warm, isBusy: false)
            cmdAfter.commit(); await cmdAfter.completed()
        }
        #expect(
            picture.knownLandVersion == warm.version,
            "warm-start stand-ins must never be saved and must burst as cold lookups once LandSheet attaches (known=\(String(describing: picture.knownLandVersion)), ver=\(warm.version), wanted=\(picture.pages.wanted))"
        )
        feed.rest()
    }

    /// When a page's middle has no land, `GroundPicture` uses a `(shift - half)…(shift + half)` stand-in so mountain walls are not frustum-culled, and never caches stale stand-ins when `frame.shift` changes.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func groundPictureMountainStandInAvoidsCullingAndRefreshesOnShiftChange() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-mtn-standin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        // Put one far-away slot (Zürich z10) into `store` so `store.slots.isEmpty == false` while Lauterbrunnen has NO loaded land (`store.height(at:) == nil`).
        let store = LandStore()
        let zurichZ10 = LandGrid.key(10, CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402))
        let zSheet = try LandTests.sheet(zurichZ10, 2, low: 400, high: 450) { _, _ in 410 }
        store.slots[zurichZ10] = LandSlot(zSheet, steps: .init(), place: 0, born: 0)

        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let picture = GroundPicture(memory: 64 << 20)
        try await picture.build(gpu)
        picture.configure(styleHashes: await GroundMaker.resolvedStyleHashes())
        picture.heightPrepBudget = 1.0

        // 1. Mountain stand-in: Lauterbrunnen z14.2, 60°, shift 800 m. Compare visible pages against an uncached reference using `shift ± half`.
        let laut = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)
        let cam = MapCamera(middle: laut, zoom: 14.2, pitch: 60, bearing: 180, size: CGSize(width: 402, height: 874))
        let frameLow = WorldFrame(cam, anchor: LocalFrame(laut), shift: 800, rise: 1, time: 1.0)
        for _ in 0 ..< 2 {
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(frameLow, ctx, store, isBusy: false)
            cmd.commit(); await cmd.completed()
        }

        var expectedLow = GroundPages(count: picture.pages.layers.count)
        expectedLow.choose(
            frameLow,
            sharp: picture.sharp,
            count: 1,
            bounds: GroundMaker.Kind.map(dark: false, decks: false).bounds,
            covers: true,
            coverFloor: 14
        ) { k in
            let half = GroundPages.rect(k).width / frameLow.anchor.metre / 2
            return half < 5000 ? GroundPicture.standInHeight(shift: 800, half: half) : (150, 4700)
        }
        #expect(
            picture.pages.wanted == expectedLow.wanted,
            "stand-in must use ±half vertical range so mountain walls above shift are not culled (got \(picture.pages.wanted), expected \(expectedLow.wanted))"
        )

        // 2. Raise `frame.shift` from 800 m to 2400 m WITHOUT changing `store.version`: stand-ins must never stay stuck at old shift 800 m.
        let frameHigh = WorldFrame(cam, anchor: LocalFrame(laut), shift: 2400, rise: 1, time: 2.0)
        for _ in 0 ..< 2 {
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(frameHigh, ctx, store, isBusy: false)
            cmd.commit(); await cmd.completed()
        }

        var expectedHigh = GroundPages(count: picture.pages.layers.count)
        expectedHigh.choose(
            frameHigh,
            sharp: picture.sharp,
            count: 2,
            bounds: GroundMaker.Kind.map(dark: false, decks: false).bounds,
            covers: true,
            coverFloor: 14
        ) { k in
            let half = GroundPages.rect(k).width / frameHigh.anchor.metre / 2
            return half < 5000 ? GroundPicture.standInHeight(shift: 2400, half: half) : (150, 4700)
        }
        #expect(
            picture.pages.wanted == expectedHigh.wanted,
            "stand-ins must refresh when frame.shift changes (got \(picture.pages.wanted), expected \(expectedHigh.wanted))"
        )
        feed.rest()
    }

    /// When another z6 root arrives before the land under the camera (`shift == 0`, `store.slots` non-empty, `store.height(at:) == nil`),
    /// stand-ins must NOT be saved in `heights`, must NOT spend `coldDone`, and must burst real heights as soon as the camera's land arrives.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func groundPictureAnotherRootFirstDoesNotPoisonHeights() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-other-root-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let z6Zurich = LandGrid.key(6, zurich)
        // Use the western Swiss z6 root (x=65, lon 2.8°..5.6°, the first root LandTree asks for) — outside Zürich's frustum (`z6Zurich.x == 67`).
        let otherRoot = TileKey(6, LandGrid.bounds(6).x.lowerBound, Int(z6Zurich.y))
        try #require(otherRoot != z6Zurich)
        let otherSheet = try LandTests.sheet(otherRoot, 2, low: 400, high: 500) { _, _ in 450 }

        let store = LandStore()
        store.slots[otherRoot] = LandSlot(otherSheet, steps: .init(), place: 0, born: 0)
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 500) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let picture = GroundPicture(memory: 64 << 20)
        try await picture.build(gpu)
        picture.configure(styleHashes: await GroundMaker.resolvedStyleHashes())
        picture.heightPrepBudget = 1.0

        let cam = MapCamera(middle: zurich, zoom: 15.5, pitch: 60, bearing: 15, size: CGSize(width: 402, height: 874))
        // 1. Prime frames while only the other z6 root is present (`shift == 0`, `store.height(at: zurich) == nil`).
        for step in 1 ... 4 {
            let f = WorldFrame(cam, anchor: LocalFrame(zurich), shift: 0, rise: 1, time: Double(step))
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(f, ctx, store, isBusy: false)
            cmd.commit(); await cmd.completed()
            try await Task.sleep(for: .milliseconds(10))
        }

        // 2. Now Zürich's real z6..z9 overview arrives and `shift` updates to Zürich's real elevation.
        let ovPath = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map/land-overview.bin")
        let ov = try #require(LandOverview(try Data(contentsOf: ovPath)))
        var chain: [TileKey] = [], cur = LandGrid.key(9, zurich)
        while cur.level >= LandTree.first { chain.append(cur); cur = LandGrid.parent(cur) }
        for k in chain.reversed() {
            let d = try #require(ov.tile(k))
            let blob = try LandMesh(QuantizedMesh(d), k).blob()
            let prev = store.version
            store.put(k, blob, gpu, now: { 5 }) {}
            for _ in 0 ..< 200 where store.version == prev { try await Task.sleep(for: .milliseconds(5)) }
        }
        let hMid = try #require(store.height(at: zurich))
        for step in 0 ..< 3 {
            let f = WorldFrame(cam, anchor: LocalFrame(zurich), shift: hMid, rise: 1, time: 10.0 + Double(step) * 0.2)
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(f, ctx, store, isBusy: false)
            cmd.commit(); await cmd.completed()
        }
        #expect(
            picture.knownLandVersion == store.version,
            "another z6 root arriving first must not save stand-in heights and force an 8/frame trickle once Zürich's overview arrives (known=\(String(describing: picture.knownLandVersion)), ver=\(store.version), wanted=\(picture.pages.wanted), strain=\(picture.pages.strain))"
        )
        feed.rest()
    }

    /// `GroundPicture.batchLimit` waits until `ring.finished` reaches the frame that actually copied a batch (ignoring earlier stale `ring.gpuTime` and later non-copy frames) and steers by copy-loop time alone.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func groundPictureWaitsForGPUCompletionBeforeAdaptingBatchLimit() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-batch-ring-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let minimalPbf = Data([0x1a, 0x0b, 0x0a, 0x09]) + Data("landcover".utf8)
        let feed = TileFeed(folder: folder, fetch: { _ in (minimalPbf, 200) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        ctx.isSeen = true
        let store = LandStore()
        let picture = GroundPicture(memory: 48 << 20)
        try await picture.build(gpu)
        picture.configure(styleHashes: await GroundMaker.resolvedStyleHashes())
        picture.copyPrepBudget = 1.0

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1.0)

        // Render >= 6 pages into `ready` without calling `before` yet.
        for _ in 0 ..< 200 where picture.took.count < 6 {
            feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(frame, ctx, store, isBusy: false)
            cmd.commit(); await cmd.completed()
            try await Task.sleep(for: .milliseconds(5))
        }
        // Seed a completed cheap real blit so `ring.gpuTime` is non-zero and < 3 ms before Frame A copies.
        let src = try #require(device.makeBuffer(length: 64, options: .storageModeShared))
        let dst = try #require(device.makeBuffer(length: 64, options: .storageModeShared))
        let seedCmd = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(seedCmd)
        if let blit = seedCmd.makeBlitCommandEncoder() {
            blit.copy(from: src, sourceOffset: 0, to: dst, destinationOffset: 0, size: 64)
            blit.endEncoding()
        }
        seedCmd.commit(); await seedCmd.completed()
        #expect(picture.batchLimit == GroundPicture.startBatch)

        // 1. Frame A copies a full batch (`startBatch = 2`), but is NOT committed yet (`ring.finished < frameA`).
        let cmdA = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmdA)
        let frameA = gpu.ring.frame
        _ = picture.prepare(frame, ctx, store, isBusy: false)
        picture.before(cmdA, frame, ctx)
        #expect(picture.lastCopied == GroundPicture.startBatch)
        #expect(gpu.ring.finished < frameA)

        // Frame B runs `prepare` under `isLight = true` while Frame A is STILL in flight on GPU: `batchLimit` MUST NOT adapt yet!
        ctx.quality.isLight = true
        let cmdB = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmdB)
        _ = picture.prepare(frame, ctx, store, isBusy: false)
        #expect(
            picture.batchLimit == GroundPicture.startBatch,
            "batchLimit must not adapt before copy frame \(frameA) finishes on GPU (finished=\(gpu.ring.finished), limit=\(picture.batchLimit))"
        )

        func finish(_ cmd: any MTLCommandBuffer, frame targetFrame: Int) async throws {
            cmd.commit()
            await cmd.completed()
            for _ in 0 ..< 200 where gpu.ring.finished < targetFrame { try await Task.sleep(for: .milliseconds(1)) }
        }
        // Complete Frame A (`ring.finished == frameA`): Frame C's `prepare` sees Frame A finished and adapts `batchLimit`.
        try await finish(cmdA, frame: frameA)
        #expect(gpu.ring.finished == frameA)
        let cmdC = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmdC)
        let frameC = gpu.ring.frame
        _ = picture.prepare(frame, ctx, store, isBusy: false)
        #expect(
            picture.batchLimit == GroundPicture.startBatch - 1,
            "batchLimit must adapt once copy frame \(frameA) finishes on GPU"
        )
        cmdB.commit(); await cmdB.completed()
        try await finish(cmdC, frame: frameC)

        // 2. Non-copy frame overwrite guard: a subsequent non-copy frame finishing past the copy frame must NOT falsely grow `batchLimit` from non-copy `gpuTime`.
        ctx.quality.isLight = false
        let limitBefore = picture.batchLimit
        let cmdD = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmdD)
        let frameD = gpu.ring.frame
        _ = picture.prepare(frame, ctx, store, isBusy: false)
        picture.before(cmdD, frame, ctx)
        #expect(picture.lastCopied == limitBefore)
        let cmdE = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmdE)
        let frameE = gpu.ring.frame
        if let blit = cmdE.makeBlitCommandEncoder() {
            blit.copy(from: src, sourceOffset: 0, to: dst, destinationOffset: 0, size: 64)
            blit.endEncoding()
        }
        // Complete BOTH Frame D (copy) and Frame E (non-copy cheap blit) before Frame F's `prepare`.
        try await finish(cmdD, frame: frameD)
        try await finish(cmdE, frame: frameE)
        #expect(gpu.ring.finished == frameE)
        let cmdF = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmdF)
        _ = picture.prepare(frame, ctx, store, isBusy: false)
        cmdF.commit(); await cmdF.completed()
        #expect(picture.batchLimit == limitBefore, "non-copy frame E's cheap gpuTime must never grow batchLimit")
        // Verify a non-copy frame resets `lastCopyPrepMs` to 0 so unrelated `prepare` work cannot shrink `batchLimit`.
        let away = CLLocationCoordinate2D(latitude: 47.0, longitude: 15.0)
        let awayFrame = WorldFrame(
            MapCamera(middle: away, zoom: 15.5, pitch: 55, bearing: 15, size: CGSize(width: 402, height: 874)),
            anchor: LocalFrame(away),
            shift: 408,
            rise: 1,
            time: 2.0
        )
        let cmdG = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmdG)
        _ = picture.prepare(awayFrame, ctx, store, isBusy: false)
        cmdG.commit(); await cmdG.completed()
        #expect(picture.lastCopyPrepMs == 0, "a frame without copies must report 0 ms copy-loop prep")
        feed.rest()
    }

    /// `TileQueue` breaks equal-rank ties by `(level, x, y, source)` so a ground page's `base` and `relief` vector tiles start paired back-to-back instead of queueing 8 `base` tiles ahead of the first `relief`.
    @Test func tileQueuePairsBaseAndReliefForSameTile() {
        var q = TileQueue()
        let baseSrc = 1, reliefSrc = 2
        let keys = (0 ..< 4).map { TileKey(14, 8530 + $0, 5755) }
        q.want(baseSrc, keys.map { TileQueue.Wish(key: $0, rank: 10) })
        q.want(reliefSrc, keys.map { TileQueue.Wish(key: $0, rank: 10) })
        let firstTwo = q.start(now: 0, upTo: 2, maxSlow: 0) { _ in true }
        #expect(firstTwo.count == 2)
        #expect(
            firstTwo[0].key == keys[0] && firstTwo[1].key == keys[0],
            "base and relief for the same tile must start paired back-to-back (got \(firstTwo))"
        )
        #expect(Set(firstTwo.map(\.source)) == [baseSrc, reliefSrc])
    }

    /// On the first frame (`LandPart.prepare`), ground work is not deferred behind `LandPart`'s initial ask and `TileShelf.onIndexReady` flushes `base` + `relief` vector asks as soon as the empty shelf scan completes, without waiting for Frame 2.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func landPartFrameOneFlushesGroundVectorAsksOnShelfReady() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-frame1-flush-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let seen = OSAllocatedUnfairLock(initialState: [String]())
        let feed = TileFeed(folder: folder, fetch: { url in
            seen.withLock { $0.append(url.absoluteString) }
            return (Data(), 404)
        })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let part = LandPart(pictures: 48 << 20)
        try await part.build(gpu)

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let frame = WorldFrame(
            MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874)),
            anchor: LocalFrame(bern),
            shift: 540,
            rise: 1,
            time: 1.0
        )
        // Call `prepare` ONCE (Frame 1 only): `LandPart` asks for terrain AND `GroundMaker` opens its shelf and flushes `base` + `relief` immediately when the scan finishes.
        let cmd = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd)
        _ = part.prepare(frame, ctx)
        cmd.commit(); await cmd.completed()

        for _ in 0 ..< 200 {
            let urls = seen.withLock { $0 }
            if urls.contains(where: { $0.contains("base.vt") }) && urls
                .contains(where: { $0.contains("relief.vt") }) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let urls = seen.withLock { $0 }
        #expect(
            urls.contains(where: { $0.contains("base.vt") }),
            "Frame 1 must flush ground base.vt asks on shelf scan completion without waiting for Frame 2"
        )
        #expect(
            urls.contains(where: { $0.contains("relief.vt") }),
            "Frame 1 must flush ground relief.vt asks on shelf scan completion without waiting for Frame 2"
        )
        feed.rest()
    }

    /// Bare-ground pipe protection: urgent `isGround` tiles briefly trim `3d.geo.admin.ch` concurrency (while non-ground `vectortiles` sources like trees/names never do),
    /// and any failed, empty, rate-limited (429), or cancelled ground tile IMMEDIATELY reopens all 16 `3d.geo.admin.ch` seats; Low Data Mode stays untouched.
    @Test @MainActor func tileFeedGroundPipePriorityTrims3DAndImmediatelyReopensOnFailEmptyPauseOrCancel() async throws {
        nonisolated struct StubSource: TileSource {
            let name: String
            let version = 1
            let networkHost: String
            let isGround: Bool
            var countsTowardUpload: Bool { false }
            func url(_ k: TileKey) -> URL? {
                URL(string: "https://\(networkHost)/\(name)/\(k.level)/\(k.x)/\(k.y)")
            }
            func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
                var w = TileBlob.Writer()
                w.add(data.isEmpty ? [UInt8(1)] : [UInt8](data))
                return try w.blob()
            }
        }

        actor Gate {
            var active3D = 0, peak3D = 0
            var groundOutcome: (Data, Int) = (Data([1]), 200)
            var hold3D = true, holdGround = true
            var wait3D: [CheckedContinuation<Void, Never>] = []
            var waitGround: [CheckedContinuation<Void, Never>] = []
            var pausedGround = false

            func resetPeak() {
                peak3D = active3D
            }
            func setGround(outcome: (Data, Int), hold: Bool, pause: Bool = false) {
                groundOutcome = outcome
                holdGround = hold
                pausedGround = pause
                if !hold { releaseGround() }
            }
            func releaseGround() {
                let list = waitGround; waitGround = []
                for c in list { c.resume() }
            }
            func release3D() {
                hold3D = false
                let list = wait3D; wait3D = []
                for c in list { c.resume() }
            }
            func fetch(_ url: URL) async throws -> (Data, Int) {
                if url.host == "3d.geo.admin.ch" {
                    active3D += 1
                    peak3D = max(peak3D, active3D)
                    defer { active3D -= 1 }
                    if hold3D {
                        await withTaskCancellationHandler {
                            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                                if !hold3D || Task.isCancelled { c.resume() } else { wait3D.append(c) }
                            }
                        } onCancel: { Task { await self.release3D() } }
                    }
                    return (Data([1]), 200)
                }
                if holdGround {
                    await withTaskCancellationHandler {
                        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                            if !holdGround || Task.isCancelled { c.resume() } else { waitGround.append(c) }
                        }
                    } onCancel: { Task { await self.releaseGround() } }
                }
                if pausedGround { throw TileFeed.Busy(seconds: 30) }
                return groundOutcome
            }
        }

        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-pipe-prio-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = Gate()
        let feed = TileFeed(folder: folder, fetch: { url in try await gate.fetch(url) })
        let src3D = feed.add(StubSource(name: "mesh", networkHost: "3d.geo.admin.ch", isGround: false)) { _, _ in }
        let srcTreeMap = feed.add(StubSource(
            name: "tmap",
            networkHost: "vectortiles.geo.admin.ch",
            isGround: false
        )) { _, _ in }
        let wishes3D = (0 ..< 20).map { TileQueue.Wish(key: TileKey(12, $0, 0), rank: Float(100 + $0)) }

        func wait3D(_ target: Int) async throws -> Int {
            for _ in 0 ..< 200 {
                let n = await gate.active3D
                if n >= target { return n }
                try await Task.sleep(for: .milliseconds(5))
            }
            return await gate.active3D
        }

        // 1. Non-ground vectortiles source (`isGround == false`, rank 10 like near trees) MUST NOT trim 3d.geo.admin.ch: all 16 seats open.
        feed.want(srcTreeMap, [TileQueue.Wish(key: TileKey(14, 1, 1), rank: 10)])
        feed.want(src3D, wishes3D)
        let withTreeMap = try await wait3D(16)
        #expect(
            withTreeMap == 16,
            "non-ground vectortiles source must never trim 3d.geo.admin.ch (active=\(withTreeMap))"
        )
        feed.rest(); await gate.release3D(); await gate.releaseGround()
        for _ in 0 ..< 100 where await gate.active3D > 0 { try await Task.sleep(for: .milliseconds(5)) }

        // Helper to test each urgent-ground termination mode (success, 500 fail, 404 empty, 429 pause with extra queued ground tiles, cancel).
        func verifyTrimAndImmediateReopen(
            label: String,
            keyStart: Int,
            groundCount: Int = 1,
            outcome: (Data, Int) = (Data([1]), 200),
            pause: Bool = false,
            cancelGround: Bool = false
        ) async throws {
            let subFolder = folder.appending(path: label)
            let subGate = Gate()
            await subGate.setGround(outcome: outcome, hold: true, pause: pause)
            let subFeed = TileFeed(folder: subFolder, clock: { 10.0 }, fetch: { url in try await subGate.fetch(url) })
            let s3D = subFeed.add(StubSource(name: "mesh", networkHost: "3d.geo.admin.ch", isGround: false)) { _, _ in }
            let sG = subFeed.add(StubSource(
                name: "gbase",
                networkHost: "vectortiles.geo.admin.ch",
                isGround: true
            )) { _, _ in }
            let gWishes = (0 ..< groundCount).map { TileQueue.Wish(
                key: TileKey(14, keyStart + $0, 2),
                rank: Float(10 + $0)
            ) }
            let mWishes = (0 ..< 20).map { TileQueue.Wish(key: TileKey(12, $0, keyStart), rank: Float(100 + $0)) }
            subFeed.want(sG, gWishes)
            subFeed.want(s3D, mWishes)
            for _ in 0 ..< 200 {
                if await subGate.active3D >= 10 { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            try await Task.sleep(for: .milliseconds(30))
            let trimmed = await subGate.peak3D
            #expect(
                trimmed == 10,
                "\(label): urgent ground must trim 3d.geo.admin.ch to 10 seats (8 fast + 2 slow) while fetching (got \(trimmed))"
            )

            if cancelGround {
                subFeed.want(sG, [])
            } else {
                await subGate.setGround(outcome: outcome, hold: false, pause: pause)
            }
            var reopened = 0
            for _ in 0 ..< 200 {
                reopened = await subGate.active3D
                if reopened >= 16 { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(
                reopened == 16,
                "\(label): 3d.geo.admin.ch must IMMEDIATELY reopen all 16 seats once ground stops (got \(reopened))"
            )
            subFeed.rest(); await subGate.release3D(); await subGate.releaseGround()
        }

        try await verifyTrimAndImmediateReopen(label: "success-200", keyStart: 10, outcome: (Data([1]), 200))
        try await verifyTrimAndImmediateReopen(label: "fail-500", keyStart: 20, outcome: (Data(), 500))
        try await verifyTrimAndImmediateReopen(label: "empty-404", keyStart: 30, outcome: (Data(), 404))
        try await verifyTrimAndImmediateReopen(label: "pause-429", keyStart: 40, groundCount: 12, pause: true)
        try await verifyTrimAndImmediateReopen(label: "cancel", keyStart: 50, cancelGround: true)

        // 2. Low Data Mode (`isConstrained = true`) stays untouched (3d capped at 4).
        let ldmGate = Gate()
        let ldmFeed = TileFeed(folder: folder.appending(path: "ldm"), fetch: { url in try await ldmGate.fetch(url) })
        ldmFeed.isConstrained = true
        let ldm3D = ldmFeed.add(StubSource(name: "mesh", networkHost: "3d.geo.admin.ch", isGround: false)) { _, _ in }
        ldmFeed.want(ldm3D, wishes3D)
        try await Task.sleep(for: .milliseconds(50))
        let ldmPeak = await ldmGate.peak3D
        #expect(ldmPeak <= 4, "Low Data Mode must stay capped at <= 4 on 3d.geo.admin.ch (got \(ldmPeak))")
        ldmFeed.rest(); await ldmGate.release3D()

        // 3. Hanging ground request: injectable clock verifies `groundPriorityTimeout` bounds the trim AND non-urgent fine ground progress (`rank >= urgentGroundRank`) does not extend it;
        //    a separate short-timeout feed verifies the self-waking timer reopens all 16 seats without any external trigger.
        var hangNow = 10.0
        let hangGate = Gate()
        let hangFeed = TileFeed(folder: folder.appending(path: "hang"), clock: { hangNow }, fetch: { url in
            if url.path.contains("/14/90/91") { return (Data([1]), 200) }
            return try await hangGate.fetch(url)
        })
        hangFeed.groundPriorityTimeout = 2.0
        let h3D = hangFeed.add(StubSource(name: "mesh", networkHost: "3d.geo.admin.ch", isGround: false)) { _, _ in }
        let hG = hangFeed.add(StubSource(
            name: "gbase",
            networkHost: "vectortiles.geo.admin.ch",
            isGround: true
        )) { _, _ in }
        hangFeed.want(hG, [TileQueue.Wish(key: TileKey(14, 90, 90), rank: 10)])
        hangFeed.want(h3D, wishes3D)
        for _ in 0 ..< 200 where await hangGate.active3D < 10 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await hangGate.peak3D == 10, "hanging urgent ground starts trimmed to 10 seats")
        // Advance clock to 11.5 s and complete a non-urgent fine ground tile (`rank: 200 >= urgentGroundRank`): must NOT renew the urgent deadline.
        hangNow = 11.5
        hangFeed.want(
            hG,
            [TileQueue.Wish(key: TileKey(14, 90, 90), rank: 10), TileQueue.Wish(key: TileKey(14, 90, 91), rank: 200)]
        )
        for _ in 0 ..< 200 where hangFeed.counts.network == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await hangGate.peak3D == 10, "still trimmed before original 2.0 s deadline")
        // Advance clock past the original 12.0 s deadline (still before 11.5 + 2.0 = 13.5 s): all 16 seats must reopen immediately on next pump.
        hangNow = 12.1
        hangFeed.want(h3D, wishes3D)
        var hangReopened = 0
        for _ in 0 ..< 200 {
            hangReopened = await hangGate.active3D
            if hangReopened >= 16 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(
            hangReopened == 16,
            "non-urgent ground progress must not extend the urgent deadline past groundPriorityTimeout (got \(hangReopened))"
        )
        hangFeed.rest(); await hangGate.release3D(); await hangGate.releaseGround()

        let timerGate = Gate()
        let timerFeed = TileFeed(
            folder: folder.appending(path: "hang-timer"),
            fetch: { url in try await timerGate.fetch(url) }
        )
        timerFeed.groundPriorityTimeout = 0.05
        let t3D = timerFeed.add(StubSource(name: "mesh", networkHost: "3d.geo.admin.ch", isGround: false)) { _, _ in }
        let tG = timerFeed.add(StubSource(
            name: "gbase",
            networkHost: "vectortiles.geo.admin.ch",
            isGround: true
        )) { _, _ in }
        timerFeed.want(tG, [TileQueue.Wish(key: TileKey(14, 92, 92), rank: 10)])
        timerFeed.want(t3D, wishes3D)
        var timerReopened = 0
        for _ in 0 ..< 400 {
            timerReopened = await timerGate.active3D
            if timerReopened >= 16 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(
            timerReopened == 16,
            "self-waking timer must reopen all 16 3d.geo.admin.ch seats without any external trigger (got \(timerReopened))"
        )
        timerFeed.rest(); await timerGate.release3D(); await timerGate.releaseGround()

        // 4. Setting `isGroundBare = false` (ground covered) immediately reopens all 16 `3d.geo.admin.ch` seats even while an urgent ground request is still in flight.
        let bareGate = Gate()
        let bareFeed = TileFeed(
            folder: folder.appending(path: "bare"),
            clock: { 10.0 },
            fetch: { url in try await bareGate.fetch(url) }
        )
        let b3D = bareFeed.add(StubSource(name: "mesh", networkHost: "3d.geo.admin.ch", isGround: false)) { _, _ in }
        let bG = bareFeed.add(StubSource(
            name: "gbase",
            networkHost: "vectortiles.geo.admin.ch",
            isGround: true
        )) { _, _ in }
        bareFeed.want(bG, [TileQueue.Wish(key: TileKey(14, 91, 91), rank: 10)])
        bareFeed.want(b3D, wishes3D)
        for _ in 0 ..< 100 where await bareGate.active3D < 10 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await bareGate.peak3D == 10)
        bareFeed.isGroundBare = false
        var bareReopened = 0
        for _ in 0 ..< 200 {
            bareReopened = await bareGate.active3D
            if bareReopened >= 16 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(
            bareReopened == 16,
            "clearing isGroundBare must immediately reopen all 16 3d.geo.admin.ch seats (got \(bareReopened))"
        )
        bareFeed.rest(); await bareGate.release3D(); await bareGate.releaseGround()

        // 5. O(1) cost with 1,000 non-ground wishes: `TileQueue.runnableUrgentGroundCount` skips non-ground wishes completely.
        var bigQ = TileQueue()
        bigQ.urgentGroundSources.insert(1)
        bigQ.want(2, (0 ..< 1000).map { TileQueue.Wish(key: TileKey(14, $0, 0), rank: Float($0)) })
        #expect(bigQ.runnableUrgentGroundCount(now: 0) { _ in true } == 0)
        bigQ.want(1, [TileQueue.Wish(key: TileKey(14, 1, 1), rank: 100)])
        #expect(bigQ.runnableUrgentGroundCount(now: 0) { _ in true } == 1)
        bigQ.want(1, [TileQueue.Wish(key: TileKey(14, 1, 1), rank: 200)])
        #expect(bigQ.runnableUrgentGroundCount(now: 0) { _ in true } == 0)

        // 6. Slow trim & fast-seat protection on overshoot:
        //    (a) While urgent ground is active, slow sources on 3d.geo.admin.ch are capped at 2 seats.
        //    (b) If 8 slow jobs are already running on 3d.geo.admin.ch when urgent ground trims hostCap to 10 (8 fast + 2 slow), fast terrain jobs STILL get all 8 fast seats immediately.
        nonisolated struct SlowStub: TileSource {
            let name = "slowmesh", version = 1, networkHost = "3d.geo.admin.ch", isSlow = true
            var countsTowardUpload: Bool { false }
            func url(_ k: TileKey) -> URL? {
                URL(string: "https://\(networkHost)/\(name)/\(k.level)/\(k.x)/\(k.y)")
            }
            func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
                var w = TileBlob.Writer(); w.add([UInt8(1)]); return try w.blob()
            }
        }
        let slowTrimGate = Gate()
        let slowTrimFeed = TileFeed(
            folder: folder.appending(path: "slowtrim"),
            clock: { 10.0 },
            fetch: { url in try await slowTrimGate.fetch(url) }
        )
        let stSlow = slowTrimFeed.add(SlowStub()) { _, _ in }
        let stGround = slowTrimFeed.add(StubSource(
            name: "gbase",
            networkHost: "vectortiles.geo.admin.ch",
            isGround: true
        )) { _, _ in }
        slowTrimFeed.want(stGround, [TileQueue.Wish(key: TileKey(14, 94, 94), rank: 10)])
        slowTrimFeed.want(stSlow, (0 ..< 10).map { TileQueue.Wish(key: TileKey(13, $0, 1), rank: Float(10 + $0)) })
        for _ in 0 ..< 100 where await slowTrimGate.active3D < 2 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(30))
        let slowTrimPeak = await slowTrimGate.peak3D
        #expect(
            slowTrimPeak == 2,
            "bare-ground priority must trim slow 3d.geo.admin.ch sources to 2 seats (got \(slowTrimPeak))"
        )
        slowTrimFeed.rest(); await slowTrimGate.release3D(); await slowTrimGate.releaseGround()

        let fastCount = OSAllocatedUnfairLock(initialState: 0)
        let overGate = Gate()
        let overFeed = TileFeed(folder: folder.appending(path: "overshoot"), clock: { 10.0 }, fetch: { url in
            if url.path.contains("/mesh/") { fastCount.withLock { $0 += 1 } }
            return try await overGate.fetch(url)
        })
        let oSlow = overFeed.add(SlowStub()) { _, _ in }
        let oFast = overFeed.add(StubSource(name: "mesh", networkHost: "3d.geo.admin.ch", isGround: false)) { _, _ in }
        let oGround = overFeed.add(StubSource(
            name: "gbase",
            networkHost: "vectortiles.geo.admin.ch",
            isGround: true
        )) { _, _ in }
        // Start 8 slow jobs first while no ground is running (hostCap = 16 -> 8 slow seats fill).
        overFeed.want(oSlow, (0 ..< 12).map { TileQueue.Wish(key: TileKey(13, $0, 0), rank: Float(10 + $0)) })
        for _ in 0 ..< 200 where await overGate.active3D < 8 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await overGate.active3D == 8)
        // Now activate urgent ground (hostCap trims to 10: 8 fast + 2 slow) AND queue fast terrain: fast terrain MUST STILL get all 8 fast seats immediately despite 8 slow jobs already running.
        overFeed.want(oGround, [TileQueue.Wish(key: TileKey(14, 95, 95), rank: 10)])
        overFeed.want(oFast, (0 ..< 10).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float(50 + $0)) })
        for _ in 0 ..< 200 where fastCount.withLock({ $0 }) < 8 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(
            fastCount.withLock { $0 } >= 8,
            "fast terrain must keep all 8 fast seats even when slow transfers overshoot a trimmed hostCap (got \(fastCount.withLock { $0 }))"
        )
        overFeed.rest(); await overGate.release3D(); await overGate.releaseGround()
    }

    /// When 16 fast land transfers are already running on `3d.geo.admin.ch` and a bare-ground trim starts:
    /// (a) the very first finished land tile immediately yields its seat to a queued slow building (not after 9 finished tiles),
    /// (b) finishing one slow building while 12 fast land + 4 slow buildings run immediately replaces that building, and
    /// (c) when no slow buildings are queued, finishing a fast land tile while overshooting does not start a 16th land tile.
    @Test @MainActor func tileFeedBareGroundOvershootReservesSlowHouseSeatsImmediately() async throws {
        nonisolated struct Stub: TileSource {
            let name: String, version = 1, networkHost: String, isSlow: Bool, isGround: Bool
            var countsTowardUpload: Bool { false }
            func url(_ k: TileKey) -> URL? {
                URL(string: "https://\(networkHost)/\(name)/\(k.level)/\(k.x)/\(k.y)")
            }
            func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
                var w = TileBlob.Writer(); w.add([UInt8(1)]); return try w.blob()
            }
        }
        actor ControlledGate {
            var activeFast = 0, activeSlow = 0, activeGround = 0, startedFast = 0, startedSlow = 0
            private var fastWaiters: [CheckedContinuation<Void, Never>] = []
            private var slowWaiters: [CheckedContinuation<Void, Never>] = []
            private var groundWaiters: [CheckedContinuation<Void, Never>] = []
            private var released = false

            func releaseFast(_ n: Int) {
                for _ in 0 ..< min(n, fastWaiters.count) { fastWaiters.removeFirst().resume() }
            }
            func releaseSlow(_ n: Int) {
                for _ in 0 ..< min(n, slowWaiters.count) { slowWaiters.removeFirst().resume() }
            }
            func releaseAll() {
                released = true
                let all = fastWaiters + slowWaiters + groundWaiters
                fastWaiters = []; slowWaiters = []; groundWaiters = []
                for c in all { c.resume() }
            }
            func fetch(_ url: URL) async throws -> (Data, Int) {
                if url.path.contains("/land/") {
                    activeFast += 1; startedFast += 1
                    defer { activeFast -= 1 }
                    if !released {
                        await withTaskCancellationHandler {
                            await withCheckedContinuation { c in
                                if released || Task.isCancelled { c.resume() } else { fastWaiters.append(c) }
                            }
                        } onCancel: { Task { await self.releaseAll() } }
                    }
                    return (Data([1]), 200)
                }
                if url.path.contains("/house/") {
                    activeSlow += 1; startedSlow += 1
                    defer { activeSlow -= 1 }
                    if !released {
                        await withTaskCancellationHandler {
                            await withCheckedContinuation { c in
                                if released || Task.isCancelled { c.resume() } else { slowWaiters.append(c) }
                            }
                        } onCancel: { Task { await self.releaseAll() } }
                    }
                    return (Data([1]), 200)
                }
                activeGround += 1
                defer { activeGround -= 1 }
                if !released {
                    await withTaskCancellationHandler {
                        await withCheckedContinuation { c in
                            if released || Task.isCancelled { c.resume() } else { groundWaiters.append(c) }
                        }
                    } onCancel: { Task { await self.releaseAll() } }
                }
                return (Data([1]), 200)
            }
        }

        let folder = FileManager.default.temporaryDirectory.appending(path: "overshoot-slow-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        // (a) & (b): 16 fast land running -> trim starts + 10 slow houses queued -> 1st house starts after 1 finished land tile;
        // after 4 land finish (12 land + 4 houses), finishing 1 house immediately starts a replacement 5th house.
        let gate = ControlledGate()
        let feed = TileFeed(
            folder: folder.appending(path: "ab"),
            clock: { 10.0 },
            fetch: { url in try await gate.fetch(url) }
        )
        let sLand = feed
            .add(Stub(name: "land", networkHost: "3d.geo.admin.ch", isSlow: false, isGround: false)) { _, _ in }
        let sHouse = feed.add(Stub(
            name: "house",
            networkHost: "3d.geo.admin.ch",
            isSlow: true,
            isGround: false
        )) { _, _ in }
        let sGround = feed.add(Stub(
            name: "gbase",
            networkHost: "vectortiles.geo.admin.ch",
            isSlow: false,
            isGround: true
        )) { _, _ in }

        let landWishes = (0 ..< 24).map { TileQueue.Wish(key: TileKey(12, $0, 0), rank: Float(100 + $0)) }
        let houseWishes = (0 ..< 10).map { TileQueue.Wish(key: TileKey(13, $0, 0), rank: Float(20 + $0)) }
        feed.want(sLand, landWishes)
        for _ in 0 ..< 200 where await gate.activeFast < 16 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await gate.activeFast == 16)

        // Start urgent ground + 10 slow houses while all 16 seats on 3d.geo.admin.ch are occupied by fast land.
        feed.want(sGround, [TileQueue.Wish(key: TileKey(14, 1, 1), rank: 10)])
        feed.want(sHouse, houseWishes)
        for _ in 0 ..< 200 where await gate.activeGround < 1 { try await Task.sleep(for: .milliseconds(2)) }
        // Release ONE fast land tile: the very first house must start immediately (not after 9 finished land tiles).
        await gate.releaseFast(1)
        for _ in 0 ..< 200 where await gate.activeSlow < 1 { try await Task.sleep(for: .milliseconds(5)) }
        let slow1 = await gate.activeSlow, fastStarted1 = await gate.startedFast
        #expect(slow1 == 1, "first house must start immediately after 1 finished land tile (got \(slow1))")
        #expect(
            fastStarted1 == 16,
            "no extra fast land tile may start while fast overshoots the trimmed cap (got \(fastStarted1))"
        )

        // Release 1 more fast land tile (14 fast land + 2 slow houses running, filling host3DBareGroundSlowCap), then finish 1 house -> must immediately start a 3rd house.
        await gate.releaseFast(1)
        for _ in 0 ..< 200 where await gate.activeSlow < 2 { try await Task.sleep(for: .milliseconds(5)) }
        let fast2 = await gate.activeFast, slow2 = await gate.activeSlow
        #expect(fast2 == 14 && slow2 == 2)
        await gate.releaseSlow(1)
        for _ in 0 ..< 200 where await gate.startedSlow < 3 { try await Task.sleep(for: .milliseconds(5)) }
        let slowStarted3 = await gate.startedSlow, slow3 = await gate.activeSlow
        #expect(
            slowStarted3 == 3 && slow3 == 2,
            "finished house must be immediately replaced while 14 land + 1 house run (started=\(slowStarted3))"
        )
        feed.rest(); await gate.releaseAll()

        // (c): With 16 fast land running, urgent ground active, and NO slow houses queued, finishing 1 fast land tile must NOT start a 17th fast land tile.
        let gateC = ControlledGate()
        let feedC = TileFeed(
            folder: folder.appending(path: "c"),
            clock: { 10.0 },
            fetch: { url in try await gateC.fetch(url) }
        )
        let cLand = feedC.add(Stub(
            name: "land",
            networkHost: "3d.geo.admin.ch",
            isSlow: false,
            isGround: false
        )) { _, _ in }
        let cGround = feedC.add(Stub(
            name: "gbase",
            networkHost: "vectortiles.geo.admin.ch",
            isSlow: false,
            isGround: true
        )) { _, _ in }
        feedC.want(cLand, landWishes)
        for _ in 0 ..< 200 where await gateC.activeFast < 16 { try await Task.sleep(for: .milliseconds(5)) }
        feedC.want(cGround, [TileQueue.Wish(key: TileKey(14, 2, 2), rank: 10)])
        for _ in 0 ..< 200 where await gateC.activeGround < 1 { try await Task.sleep(for: .milliseconds(2)) }
        await gateC.releaseFast(1)
        for _ in 0 ..< 50 where await gateC.activeFast != 15 { try await Task.sleep(for: .milliseconds(2)) }
        for _ in 0 ..< 10 { await Task.yield() }
        let cStarted = await gateC.startedFast, cActive = await gateC.activeFast
        #expect(
            cStarted == 16 && cActive == 15,
            "fast land must drain during overshoot when no slow houses are queued (started=\(cStarted), active=\(cActive))"
        )
        feedC.rest(); await gateC.releaseAll()
    }

    /// Shared loads between a non-ground source (`TreePart`'s `base`) and an urgent ground source (`GroundMaker`'s `base`):
    /// merging an urgent ground wish into an in-flight non-ground load activates `groundLoads` trimming, and cancelling the ground wish while the non-ground source stays active immediately reopens all 16 3D seats.
    @Test @MainActor func tileFeedSharedLoadUpdatesGroundLoadsOnMergeAndCancel() async throws {
        nonisolated struct SharedStub: TileSource {
            let name: String, version = 1, networkHost: String, isGround: Bool
            var countsTowardUpload: Bool { false }
            func url(_ k: TileKey) -> URL? {
                URL(string: "https://\(networkHost)/\(name)/\(k.level)/\(k.x)/\(k.y)")
            }
            func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
                var w = TileBlob.Writer(); w.add([UInt8(1)]); return try w.blob()
            }
        }
        actor HoldGate {
            var active3D = 0, peak3D = 0, activeShared = 0
            private var wait3D: [CheckedContinuation<Void, Never>] = []
            private var waitShared: [CheckedContinuation<Void, Never>] = []
            private var released = false
            func release3D() {
                let list = wait3D; wait3D = []
                for c in list { c.resume() }
            }
            func resetPeak() {
                peak3D = active3D
            }
            func releaseAll() {
                released = true
                let all = wait3D + waitShared
                wait3D = []; waitShared = []
                for c in all { c.resume() }
            }
            func fetch(_ url: URL) async throws -> (Data, Int) {
                if url.host == "3d.geo.admin.ch" {
                    active3D += 1; peak3D = max(peak3D, active3D)
                    defer { active3D -= 1 }
                    if !released {
                        await withTaskCancellationHandler {
                            await withCheckedContinuation { c in
                                if released || Task.isCancelled { c.resume() } else { wait3D.append(c) }
                            }
                        } onCancel: { Task { await self.releaseAll() } }
                    }
                    return (Data([1]), 200)
                }
                activeShared += 1
                defer { activeShared -= 1 }
                if !released {
                    await withTaskCancellationHandler {
                        await withCheckedContinuation { c in
                            if released || Task.isCancelled { c.resume() } else { waitShared.append(c) }
                        }
                    } onCancel: { Task { await self.releaseAll() } }
                }
                return (Data([1]), 200)
            }
        }

        let folder = FileManager.default.temporaryDirectory.appending(path: "shared-ground-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = HoldGate()
        let feed = TileFeed(folder: folder, clock: { 10.0 }, fetch: { url in try await gate.fetch(url) })
        let s3D = feed.add(SharedStub(name: "mesh", networkHost: "3d.geo.admin.ch", isGround: false)) { _, _ in }
        let sTreeBase = feed.add(SharedStub(
            name: "base",
            networkHost: "vectortiles.geo.admin.ch",
            isGround: false
        )) { _, _ in }
        let sGroundBase = feed.add(SharedStub(
            name: "base",
            networkHost: "vectortiles.geo.admin.ch",
            isGround: true
        )) { _, _ in }
        let sharedKey = TileKey(14, 10, 10)

        // 1. Start the shared `base` load via the non-ground source first (no trim).
        feed.want(sTreeBase, [TileQueue.Wish(key: sharedKey, rank: 10)])
        for _ in 0 ..< 200 where await gate.activeShared < 1 { try await Task.sleep(for: .milliseconds(5)) }

        // 2. Now urgent ground wishes the SAME key (merges into the existing `Load`): 3D must trim to 10 seats.
        feed.want(sGroundBase, [TileQueue.Wish(key: sharedKey, rank: 10)])
        feed.want(s3D, (0 ..< 20).map { TileQueue.Wish(key: TileKey(12, $0, 0), rank: Float(100 + $0)) })
        for _ in 0 ..< 200 where await gate.active3D < 10 { try await Task.sleep(for: .milliseconds(5)) }
        for _ in 0 ..< 10 { await Task.yield() }
        let mergedPeak = await gate.peak3D
        #expect(
            mergedPeak == 10,
            "merging urgent ground onto an in-flight non-ground load must activate bare-ground trim (peak=\(mergedPeak))"
        )

        // 3. Cancel only the urgent ground wish while `sTreeBase` still holds the shared load: all 16 3D seats must reopen immediately.
        feed.want(sGroundBase, [])
        for _ in 0 ..< 200 where await gate.active3D < 16 { try await Task.sleep(for: .milliseconds(5)) }
        let reopen3D = await gate.active3D, stillShared = await gate.activeShared
        #expect(
            reopen3D == 16 && stillShared == 1,
            "cancelling urgent ground on a shared load must immediately reopen all 16 3D seats while non-ground load continues"
        )
        feed.rest(); await gate.releaseAll()
    }

    /// Pending shelf scans (`flushPendingScan`) must not dispatch stale wishes if the look/kind switches or if the camera moves during an `isBusy` frame before the scan finishes.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func groundMakerPendingScanInvalidatesOnLookSwitchAndCameraMove() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-scan-inval-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let hashes = await GroundMaker.resolvedStyleHashes()
        let buildStr = "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")-\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "")"
        // Pre-populate shelf directories with unrelated entries so `contentsOfDirectory` stays asynchronous during `prepare` and always exercises `pendingScan`.
        func seedShelfDir(_ base: URL, look: Int, styleHash: UInt64) throws {
            let v = GroundMaker.cacheVersion(look: look, styleHash: styleHash, bridgeFingerprint: 0, build: buildStr)
            let dir = base.appending(path: "ground-page-\(look)-\(v)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for i in 0 ..< 250 { FileManager.default.createFile(
                atPath: dir.appending(path: "0-0-\(i)").path,
                contents: Data()
            ) }
        }
        try seedShelfDir(folder, look: 2, styleHash: hashes.light)
        try seedShelfDir(folder, look: 3, styleHash: hashes.dark)

        let seen = OSAllocatedUnfairLock(initialState: [String]())
        let feed = TileFeed(folder: folder, fetch: { url in
            seen.withLock { $0.append(url.absoluteString) }
            return (Data(), 404)
        })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let maker = GroundMaker()
        #expect(maker.build(gpu))
        maker.styleHashes = hashes

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let bernFrame = WorldFrame(
            MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874)),
            anchor: LocalFrame(bern),
            shift: 540,
            rise: 1,
            time: 1.0
        )
        let bernKey = TileKey(14, 8531, 5755)
        let zurichKey = TileKey(14, 8580, 5736)

        func waitForShelfScan() async throws {
            for _ in 0 ..< 400 where maker.hasScanningShelf { try await Task.sleep(for: .milliseconds(2)) }
            for _ in 0 ..< 6 { await Task.yield() }
        }

        // 1. Start a fresh scan for Bern on light map, then immediately move to Zürich during an `isBusy: true` frame before the scan flushes: Bern's tile must NEVER be requested.
        let cmd1 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd1)
        _ = maker.prepare(
            .map(dark: false, decks: false),
            [GroundPages.Wish(key: bernKey, rank: 10)],
            bernFrame,
            ctx,
            isBusy: false
        )
        _ = maker.prepare(
            .map(dark: false, decks: false),
            [GroundPages.Wish(key: zurichKey, rank: 10)],
            bernFrame,
            ctx,
            isBusy: true
        )
        cmd1.commit(); await cmd1.completed()
        try await waitForShelfScan()
        let urlsAfterMove = seen.withLock { $0 }
        #expect(
            !urlsAfterMove.contains(where: { $0.contains("/14/8531/5755") }),
            "stale Bern pendingScan must be invalidated when camera moves during isBusy frame (urls=\(urlsAfterMove))"
        )

        // 2. Start a fresh scan on dark map (new shelf), then immediately clear/switch kind before scan flushes: stale tile must NEVER be requested.
        seen.withLock { $0.removeAll() }
        let cmd2 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd2)
        _ = maker.prepare(
            .map(dark: true, decks: false),
            [GroundPages.Wish(key: bernKey, rank: 10)],
            bernFrame,
            ctx,
            isBusy: false
        )
        maker.clear(keeping: true)
        _ = maker.prepare(.photo, [], bernFrame, ctx, isBusy: false)
        cmd2.commit(); await cmd2.completed()
        try await waitForShelfScan()
        let urlsAfterSwitch = seen.withLock { $0 }
        #expect(
            !urlsAfterSwitch.contains(where: { $0.contains("/14/8531/5755") }),
            "stale dark-map pendingScan must be invalidated on look/kind switch (urls=\(urlsAfterSwitch))"
        )

        // 3. `feed.rest()` without `maker.clear()` (e.g. `WorldRenderer.end()`/`left()` or backgrounding): a pending shelf scan that finishes afterward must neither ask for tiles nor call `feed.arrived()`.
        let restFolder = folder.appending(path: "rest-inval")
        try seedShelfDir(restFolder, look: 2, styleHash: hashes.light)
        let restSeen = OSAllocatedUnfairLock(initialState: [String]())
        let restFeed = TileFeed(folder: restFolder, fetch: { url in
            restSeen.withLock { $0.append(url.absoluteString) }
            return (Data(), 404)
        })
        var arrivedCalls = 0
        restFeed.arrived = { arrivedCalls += 1 }
        let restCtx = WorldContext(gpu: gpu, feed: restFeed)
        let restMaker = GroundMaker()
        #expect(restMaker.build(gpu))
        restMaker.styleHashes = hashes
        let cmd3 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd3)
        _ = restMaker.prepare(
            .map(dark: false, decks: false),
            [GroundPages.Wish(key: bernKey, rank: 10)],
            bernFrame,
            restCtx,
            isBusy: false
        )
        restFeed.rest()
        cmd3.commit(); await cmd3.completed()
        for _ in 0 ..< 400 where restMaker.hasScanningShelf { try await Task.sleep(for: .milliseconds(2)) }
        for _ in 0 ..< 6 { await Task.yield() }
        #expect(restSeen.withLock { $0 }.isEmpty, "flushPendingScan after feed.rest() must not request tiles")
        #expect(
            arrivedCalls == 0,
            "flushPendingScan after feed.rest() must not wake frames via feed.arrived() (got \(arrivedCalls))"
        )
        feed.rest()
    }

    /// `TreePart` waits for `land.isThere` on Frame 1, and once land exists falls back to `frame.shift` when `world.height(at: frame.middle)` is nil so drawn groves never vanish.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func treePartWaitsForLandHeightBeforeQueuingTrees() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "tree-wait-land-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let treeReqs = OSAllocatedUnfairLock(initialState: 0)
        let feed = TileFeed(folder: folder, fetch: { url in
            if url.path.hasSuffix(".i3dm") { treeReqs.withLock { $0 += 1 } }
            return (Data(), 404)
        })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let land = LandPart(pictures: 24 << 20)
        let trees = TreePart()
        try await land.build(gpu)
        try await trees.build(gpu)
        ctx.ground = land

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 16.0, pitch: 60, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1.0)

        // Frame 1: before any terrain tile is loaded (`land.isThere == false`), TreePart must NOT queue any `.i3dm` requests.
        let cmd1 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd1)
        _ = trees.prepare(frame, ctx)
        cmd1.commit(); await cmd1.completed()
        for _ in 0 ..< 10 { await Task.yield() }
        #expect(
            treeReqs.withLock { $0 } == 0,
            "TreePart must not queue trees before land.isThere (got \(treeReqs.withLock { $0 }))"
        )

        // Once land exists in view while `world.height(at: bern) == nil` (e.g. warm-start `land-gpu` slot whose off-main sheet is not yet attached),
        // TreePart MUST still queue trees using `frame.shift` instead of cancelling fetches or hiding groves.
        let z6 = LandGrid.key(6, bern)
        let blob = try LandMesh(QuantizedMesh(LandTests.tile(2, low: 500, high: 600) { _, _ in 540 }), z6).blob()
        let seedStore = LandStore()
        seedStore.configureCache(folder: folder)
        seedStore.put(z6, blob, gpu, now: { 1.0 }) {}
        for _ in 0 ..< 400 where seedStore.slots[z6]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        seedStore.flushCache()
        var bakedReady = false
        for _ in 0 ..< 200 where !bakedReady {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("land-gpu-") }) {
                bakedReady = FileManager.default
                    .fileExists(atPath: dir.appending(path: "\(z6.level)-\(z6.x)-\(z6.y)").path)
            }
            if !bakedReady { try await Task.sleep(for: .milliseconds(5)) }
        }
        try #require(bakedReady)

        var releaseSheet = false
        land.store.configureCache(folder: folder)
        land.store.beforeWarmSheetAttach = { while !releaseSheet { try? await Task.sleep(for: .milliseconds(5)) } }
        defer { releaseSheet = true }
        land.store.put(z6, blob, gpu, now: { 1.0 }) {}
        for _ in 0 ..< 200 where land.store.slots[z6] == nil { try await Task.sleep(for: .milliseconds(5)) }
        let cmd2 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd2)
        _ = land.prepare(frame, ctx)
        #expect(
            land.isThere && ctx.height(at: bern) == nil,
            "precondition: land is drawn in view while middle height is nil (sheet pending)"
        )
        _ = trees.prepare(frame, ctx)
        cmd2.commit(); await cmd2.completed()
        for _ in 0 ..< 200 where treeReqs.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(
            treeReqs.withLock { $0 } > 0,
            "TreePart must fall back to frame.shift and queue trees whenever land.isThere is true even if middle height is nil"
        )
        feed.rest()
    }

    /// `LandPart` must not flag `feed.isGroundBare` while `FlatSight` (`world.sight.counts > 0`) covers the ground with the flat map's picture.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func landPartSuppressesBareGroundFlagWhileFlatSightCoversGround() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-sight-bare-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        await ctx.sight.build()
        guard ctx.sight.isPossible else { return }
        let land = LandPart(pictures: 24 << 20)
        try await land.build(gpu)

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1.0)

        // 1. Without FlatSight (`counts == 0`), bare ground sets `feed.isGroundBare = true`.
        let cmd1 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd1)
        _ = land.prepare(frame, ctx)
        cmd1.commit(); await cmd1.completed()
        #expect(
            land.isBare && ctx.sight.counts == 0 && feed.isGroundBare,
            "bare ground without FlatSight must set feed.isGroundBare = true"
        )

        // 2. Capture a whole FlatSight (`counts > 0`): `LandPart.prepare` must clear `feed.isGroundBare` even while pages are still bare.
        let td = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 4,
            height: 4,
            mipmapped: false
        )
        td.usage = [.renderTarget]
        let color = try #require(device.makeTexture(descriptor: td))
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = color
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        let cmd2 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd2)
        if let enc = cmd2.makeRenderCommandEncoder(descriptor: rpd) {
            ctx.sight.take(enc, cam, pixels: SIMD2(4, 4), ground: ctx.look.ground)
            enc.endEncoding()
        }
        ctx.sight.drawn(whole: true)
        ctx.sight.frame(cam, ground: ctx.look.ground)
        _ = land.prepare(frame, ctx)
        cmd2.commit(); await cmd2.completed()
        #expect(
            land.isBare && ctx.sight.counts > 0,
            "precondition: ground pages are still bare while FlatSight covers them"
        )
        #expect(!feed.isGroundBare, "FlatSight covering the ground must suppress feed.isGroundBare")
        feed.rest()
    }

    /// Bare-ground land byte budget (`v5`):
    /// (a) Flat town (`z9 = 4 KB`) starts non-essential `z11` land unthrottled during bare ground.
    /// (b) Steep Alps (`z9 = 140 KB` > 1 × 80 KB ground budget) holds back non-essential `z11` network land while urgent ground is fetching.
    /// (c) Coarse roots (`<= z9`), `feed.essentialLand` (`isClear` column), and warm-disk `TileShelf` hits are always exempt.
    /// (d) Clearing `isGroundBare` / finishing ground immediately releases every held Alpine land tile.
    @Test @MainActor func tileFeedBareGroundLandByteBudgetHoldsHeavyNonEssentialLandAndExemptsEssentialAndShelf(
    ) async throws {
        nonisolated struct LandStub: TileSource {
            let name: String, version = 1, networkHost = "3d.geo.admin.ch", isLand = true
            var countsTowardUpload: Bool { false }
            func url(_ k: TileKey) -> URL? {
                URL(string: "https://\(networkHost)/\(name)/\(k.level)/\(k.x)/\(k.y)")
            }
            func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
                var w = TileBlob.Writer(); w.add([UInt8(1)]); return try w.blob()
            }
        }
        nonisolated struct GroundStub: TileSource {
            let name = "gbase", version = 1, networkHost = "vectortiles.geo.admin.ch", isGround = true
            var countsTowardUpload: Bool { false }
            func url(_ k: TileKey) -> URL? {
                URL(string: "https://\(networkHost)/\(name)/\(k.level)/\(k.x)/\(k.y)")
            }
            func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
                var w = TileBlob.Writer(); w.add([UInt8(1)]); return try w.blob()
            }
        }
        actor BudgetGate {
            var requestedLand: Set<TileKey> = [], activeGround = 0
            var overviewSize: Int
            private var holdGround = true
            private var groundWaiters: [CheckedContinuation<Void, Never>] = []
            init(overviewSize: Int) {
                self.overviewSize = overviewSize
            }
            func releaseGround() {
                holdGround = false
                let list = groundWaiters; groundWaiters = []
                for c in list { c.resume() }
            }
            func fetch(_ url: URL) async throws -> (Data, Int) {
                if url.host == "3d.geo.admin.ch" {
                    let comps = url.pathComponents
                    let key = TileKey(
                        Int(comps[comps.count - 3])!,
                        Int(comps[comps.count - 2])!,
                        Int(comps[comps.count - 1])!
                    )
                    requestedLand.insert(key)
                    return (Data(count: key.level <= 9 ? overviewSize : overviewSize), 200)
                }
                activeGround += 1
                defer { activeGround -= 1 }
                if holdGround {
                    await withTaskCancellationHandler {
                        await withCheckedContinuation { c in
                            if !holdGround || Task.isCancelled { c.resume() } else { groundWaiters.append(c) }
                        }
                    } onCancel: { Task { await self.releaseGround() } }
                }
                return (Data(count: 1024), 200)
            }
        }

        let root = FileManager.default.temporaryDirectory.appending(path: "land-byte-budget-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        // Common hierarchy: z9 parent `(9, 536, 389)` -> z11 children `(11, 2144..2147, 1556)`.
        let z9 = TileKey(9, 536, 389)
        let c0 = TileKey(11, 2144, 1556), c1 = TileKey(11, 2145, 1556), c2 = TileKey(11, 2146, 1556), c3 = TileKey(
            11,
            2147,
            1556
        )

        // (a) Flat town (`z9 = 4 KB`): all 4 non-essential z11 children fit well under 80 KB budget and start while urgent ground is fetching.
        let townGate = BudgetGate(overviewSize: 4_000)
        let townFeed = TileFeed(
            folder: root.appending(path: "town"),
            clock: { 10.0 },
            fetch: { url in try await townGate.fetch(url) }
        )
        let tLand = townFeed.add(LandStub(name: "t_land")) { _, _ in }
        let tGround = townFeed.add(GroundStub()) { _, _ in }
        townFeed.want(tLand, [TileQueue.Wish(key: z9, rank: 1)])
        for _ in 0 ..< 200 where townFeed.counts.network < 1 { try await Task.sleep(for: .milliseconds(2)) }
        townFeed.want(tGround, [TileQueue.Wish(key: TileKey(14, 1, 1), rank: 10)])
        for _ in 0 ..< 200 where await townGate.activeGround < 1 { try await Task.sleep(for: .milliseconds(2)) }
        townFeed.want(
            tLand,
            [c0, c1, c2, c3].enumerated().map { TileQueue.Wish(key: $0.element, rank: Float(100 + $0.offset)) }
        )
        for _ in 0 ..< 200 where await townGate.requestedLand.count < 5 { try await Task.sleep(for: .milliseconds(2)) }
        let townReq = await townGate.requestedLand
        #expect(
            townReq.isSuperset(of: [c0, c1, c2, c3]),
            "flat-town land (4 KB/tile) must not be held back by the bare-ground byte budget"
        )
        townFeed.rest(); await townGate.releaseGround()

        // (b), (c), (d) Steep Alps (`z9 = 140 KB` > 80 KB budget for 1 urgent ground tile):
        // - Pre-seed `c3` AND `z9` on disk (`TileShelf`) so BOTH warm-disk `c3` exemption AND warm-start `overviewLandBytes` sizing (`z9` shelf hit -> 140 KB, NOT 65 KB fallback) are verified.
        let alpineFolder = root.appending(path: "alpine")
        let preShelf = TileShelf(folder: alpineFolder, name: "a_land", version: 1, limit: 10_000_000)
        var w = TileBlob.Writer(); w.add([UInt8(7)])
        preShelf.write(c3, try w.blob())
        var wz9 = TileBlob.Writer(); wz9.add([UInt8](repeating: 3, count: 140_000))
        preShelf.write(z9, try wz9.blob())

        var delivered: Set<TileKey> = []
        let alpGate = BudgetGate(overviewSize: 140_000)
        let alpFeed = TileFeed(folder: alpineFolder, clock: { 10.0 }, fetch: { url in try await alpGate.fetch(url) })
        let aLand = alpFeed.add(LandStub(name: "a_land")) { key, _ in delivered.insert(key) }
        let aGround = alpFeed.add(GroundStub()) { _, _ in }
        alpFeed
            .essentialLand = [z9,
                              c0] // `c0` is in the `isClear` essential column; `c1`, `c2` are non-essential network; `c3` is on disk.
        // Wait for `alpFeed`'s own shelf scan to finish so pre-seeded `z9` and `c3` are seen as local disk hits.
        for _ in 0 ..< 400 where alpFeed.isShelfScanning(aLand) { try await Task.sleep(for: .milliseconds(2)) }
        alpFeed.want(aLand, [TileQueue.Wish(key: z9, rank: 1)])
        for _ in 0 ..< 200 where !delivered.contains(z9) {
            alpFeed.deliver()
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(
            alpFeed.counts.disk >= 1 && alpFeed.counts.network == 0,
            "z9 must be read from warm disk shelf to verify warm overviewLandBytes sizing"
        )

        alpFeed.want(aGround, [TileQueue.Wish(key: TileKey(14, 2, 2), rank: 10)])
        for _ in 0 ..< 200 where await alpGate.activeGround < 1 { try await Task.sleep(for: .milliseconds(2)) }
        // Rank non-essential `c1`/`c2` ahead of essential `c0` so warm `z9` (140 KB > 80 KB) must reject them directly instead of relying on `c0` consuming 65 KB fallback allowance first.
        alpFeed.want(
            aLand,
            [c1, c2, c3, c0].enumerated().map { TileQueue.Wish(key: $0.element, rank: Float(100 + $0.offset)) }
        )
        for _ in 0 ..< 200 {
            alpFeed.deliver()
            if delivered.contains(c0) && delivered.contains(c3) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(30))
        let alpReq = await alpGate.requestedLand
        #expect(alpReq.contains(c0), "essential isClear column tile c0 must bypass the bare-ground land byte budget")
        #expect(
            delivered.contains(c3) && !alpReq.contains(c3),
            "warm-disk shelf tile c3 must deliver locally without being blocked by the network land byte budget"
        )
        #expect(
            !alpReq.contains(c1) && !alpReq.contains(c2),
            "heavy non-essential Alpine tiles (140 KB from warm z9 shelf > 80 KB budget) must wait behind bare ground (requested=\(alpReq))"
        )

        // Once urgent ground finishes, every held non-essential Alpine tile starts immediately.
        await alpGate.releaseGround()
        for _ in 0 ..< 200
            where !(await alpGate.requestedLand.isSuperset(of: [c1, c2]))
        { try await Task.sleep(for: .milliseconds(5))
        }
        let alpAfter = await alpGate.requestedLand
        #expect(
            alpAfter.isSuperset(of: [c1, c2]),
            "held Alpine land tiles must start immediately once urgent ground finishes"
        )
        alpFeed.rest()

        // (e) Freed-seat refill in the same pump: Alpine cold start with 2 urgent ground tiles left (160 KB allowance),
        //     8 non-essential z10 tiles of 140 KB ranked AHEAD of essential z11..z13 tiles.
        //     In ONE pump (while the 1st z10 stays held in flight!), 1 z10 starts, 7 over-budget z10s are cancelled, and ALL 3 essential z11..z13 start immediately in the freed seats!
        actor HoldLandGate {
            var started: Set<TileKey> = [], activeGround = 0
            private var holdLand = false, holdGround = true
            private var waiters: [CheckedContinuation<Void, Never>] = []
            func setHoldLand(_ v: Bool) {
                holdLand = v
            }
            func releaseAll() {
                holdLand = false; holdGround = false
                let list = waiters; waiters = []
                for c in list { c.resume() }
            }
            func fetch(_ url: URL) async throws -> (Data, Int) {
                if url.host == "3d.geo.admin.ch" {
                    let comps = url.pathComponents
                    let key = TileKey(
                        Int(comps[comps.count - 3])!,
                        Int(comps[comps.count - 2])!,
                        Int(comps[comps.count - 1])!
                    )
                    started.insert(key)
                    if holdLand {
                        await withTaskCancellationHandler {
                            await withCheckedContinuation { c in
                                if !holdLand || Task.isCancelled { c.resume() } else { waiters.append(c) }
                            }
                        } onCancel: { Task { await self.releaseAll() } }
                    }
                    return (Data(count: 140_000), 200)
                }
                activeGround += 1
                defer { activeGround -= 1 }
                if holdGround {
                    await withTaskCancellationHandler {
                        await withCheckedContinuation { c in
                            if !holdGround || Task.isCancelled { c.resume() } else { waiters.append(c) }
                        }
                    } onCancel: { Task { await self.releaseAll() } }
                }
                return (Data(count: 1024), 200)
            }
        }
        let refillGate = HoldLandGate()
        let refillFeed = TileFeed(
            folder: root.appending(path: "refill"),
            clock: { 10.0 },
            fetch: { url in try await refillGate.fetch(url) }
        )
        let rLand = refillFeed.add(LandStub(name: "r_land")) { _, _ in }
        let rGround = refillFeed.add(GroundStub()) { _, _ in }
        // Seed both z9 parents (140 KB each) so all 8 z10 children estimate 140 KB (<= 160 KB allowance for 2 ground tiles).
        let z9b = TileKey(9, 537, 389)
        refillFeed.want(rLand, [TileQueue.Wish(key: z9, rank: 1), TileQueue.Wish(key: z9b, rank: 2)])
        for _ in 0 ..< 200 where refillFeed.counts.network < 2 { try await Task.sleep(for: .milliseconds(2)) }
        await refillGate.setHoldLand(true)
        let ess11 = TileKey(11, 2144, 1556), ess12 = TileKey(12, 4288, 3112), ess13 = TileKey(13, 8576, 6224)
        refillFeed.essentialLand = [z9, ess11, ess12, ess13]
        refillFeed.want(
            rGround,
            [TileQueue.Wish(key: TileKey(14, 10, 10), rank: 10), TileQueue.Wish(key: TileKey(14, 11, 10), rank: 11)]
        )
        for _ in 0 ..< 200 where await refillGate.activeGround < 2 { try await Task.sleep(for: .milliseconds(2)) }
        // 8 higher-priority non-essential z10 children (rank 50..57) ahead of 3 lower-priority essential z11..z13 tiles (rank 200..202):
        let eightZ10s = [
            TileKey(10, 1072, 778), TileKey(10, 1073, 778), TileKey(10, 1072, 779), TileKey(10, 1073, 779),
            TileKey(10, 1074, 778), TileKey(10, 1075, 778), TileKey(10, 1074, 779), TileKey(10, 1075, 779),
        ]
        let refillWishes = eightZ10s.enumerated()
            .map { TileQueue.Wish(key: $0.element, rank: Float(50 + $0.offset)) } + [
                TileQueue.Wish(key: ess11, rank: 200),
                TileQueue.Wish(key: ess12, rank: 201),
                TileQueue.Wish(key: ess13, rank: 202),
            ]
        refillFeed.want(rLand, refillWishes)
        for _ in 0 ..< 200 {
            let s = await refillGate.started
            if s.contains(ess11) && s.contains(ess12) && s.contains(ess13) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let refillStarted = await refillGate.started
        let startedZ10Count = eightZ10s.count { refillStarted.contains($0) }
        #expect(
            startedZ10Count == 1,
            "only 1 of the 8 140 KB z10 tiles fits inside 160 KB allowance (started=\(startedZ10Count))"
        )
        #expect(
            refillStarted.isSuperset(of: [ess11, ess12, ess13]),
            "freed seats from cancelled over-budget z10 tiles must immediately start essential z11..z13 in the same pump without waiting a round trip (started=\(refillStarted))"
        )
        refillFeed.rest(); await refillGate.releaseAll()
    }

    /// Point 1 (pan/flight starvation + post-timeout latch):
    /// (a) While urgent ground tiles are continuously replaced (simulating a pan/flight so `rawUrgentGround` never goes false),
    ///     crediting `f * estWire` on arriving urgent ground tiles lets non-essential land keep arriving instead of stalling after the initial allowance.
    /// (b) After `groundPriorityTimeout` expires while urgency is still ongoing, subsequent urgent ground arrivals do NOT re-close land until urgency truly ends.
    /// (c) Uncompressed ground sources (`isCompressedOnWire == false`, e.g. satellite JPEGs) are NOT halved when computing `estWire`.
    @Test @MainActor func tileFeedBareGroundByteBudgetCreditsArrivingGroundDuringPanAndStaysOpenAfterTimeout(
    ) async throws {
        nonisolated struct LandStub: TileSource {
            let name = "pan_land", version = 1, networkHost = "3d.geo.admin.ch", isLand = true
            var countsTowardUpload: Bool { false }
            func url(_ k: TileKey) -> URL? {
                URL(string: "https://\(networkHost)/\(name)/\(k.level)/\(k.x)/\(k.y)")
            }
            func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
                var w = TileBlob.Writer(); w.add([UInt8(1)]); return try w.blob()
            }
        }
        nonisolated struct GroundStub: TileSource {
            let name: String, version = 1, networkHost = "vectortiles.geo.admin.ch", isGround = true,
                isCompressedOnWire: Bool
            var countsTowardUpload: Bool { false }
            func url(_ k: TileKey) -> URL? {
                URL(string: "https://\(networkHost)/\(name)/\(k.level)/\(k.x)/\(k.y)")
            }
            func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
                var w = TileBlob.Writer(); w.add([UInt8(1)]); return try w.blob()
            }
        }

        let root = FileManager.default.temporaryDirectory.appending(path: "pan-budget-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        // (a) Continuous pan: 2 urgent ground tiles always active/replaced (160 KB raw compressed -> 80 KB estWire each -> 160 KB budget);
        //     `z9 = 65 KB` so 12 non-essential `z11` tiles (65 KB each = 780 KB total) far exceed the initial 160 KB budget.
        //     As 24 waves of urgent ground tiles arrive continuously (never letting urgency end!), crediting `0.5 * 80 KB = 40 KB` per arrival unlocks ALL 12 land tiles.
        actor PanGate {
            var completedLand: Set<TileKey> = [], completedGround = 0
            private var groundSize: Int
            private var holdKey: TileKey?
            private var holdWaiters: [CheckedContinuation<Void, Never>] = []
            init(groundSize: Int) {
                self.groundSize = groundSize
            }
            func hold(_ key: TileKey?) {
                holdKey = key
                if key == nil {
                    let list = holdWaiters; holdWaiters = []
                    for c in list { c.resume() }
                }
            }
            func fetch(_ url: URL) async throws -> (Data, Int) {
                let comps = url.pathComponents
                let key = TileKey(
                    Int(comps[comps.count - 3])!,
                    Int(comps[comps.count - 2])!,
                    Int(comps[comps.count - 1])!
                )
                if url.host == "3d.geo.admin.ch" {
                    completedLand.insert(key)
                    return (Data(count: 65_000), 200)
                }
                if key == holdKey {
                    await withTaskCancellationHandler {
                        await withCheckedContinuation { c in
                            if holdKey != key || Task.isCancelled { c.resume() } else { holdWaiters.append(c) }
                        }
                    } onCancel: { Task { await self.hold(nil) } }
                }
                completedGround += 1
                return (Data(count: groundSize), 200)
            }
        }

        var now = 10.0
        let panGate = PanGate(groundSize: 160_000) // 160 KB gunzipped vector -> 80 KB wire
        let panFeed = TileFeed(
            folder: root.appending(path: "pan"),
            clock: { now },
            fetch: { url in try await panGate.fetch(url) }
        )
        let pLand = panFeed.add(LandStub()) { _, _ in }
        let pGround = panFeed.add(GroundStub(name: "pbase", isCompressedOnWire: true)) { _, _ in }

        let z9 = TileKey(9, 536, 389)
        panFeed.want(pLand, [TileQueue.Wish(key: z9, rank: 1)])
        for _ in 0 ..< 200 where panFeed.counts.network < 1 { try await Task.sleep(for: .milliseconds(2)) }

        // Hold one anchor urgent ground tile throughout the entire pan so `rawUrgentGround` NEVER becomes false.
        let anchorGround = TileKey(14, 1, 1)
        await panGate.hold(anchorGround)
        let landBatch = (0 ..< 12).map { TileKey(11, 2144 + ($0 % 4), 1556 + ($0 / 4)) }
        panFeed.want(pGround, [TileQueue.Wish(key: anchorGround, rank: 10)])
        panFeed.want(
            pLand,
            landBatch.enumerated().map { TileQueue.Wish(key: $0.element, rank: Float(100 + $0.offset)) }
        )

        // Continuously feed 24 arriving urgent ground tiles (advancing clock by 0.2 s each so timeout never fires).
        for step in 0 ..< 24 {
            now += 0.2
            let waveKey = TileKey(14, 10 + step, 1)
            panFeed.want(pGround, [TileQueue.Wish(key: anchorGround, rank: 10), TileQueue.Wish(key: waveKey, rank: 11)])
            let target = step + 1
            for _ in 0 ..< 200
                where await panGate.completedGround < target { try await Task.sleep(for: .milliseconds(2)) }
        }
        for _ in 0 ..< 200
            where await panGate.completedLand.count < 1 + landBatch
            .count { try await Task.sleep(for: .milliseconds(5)) }
        let panCompleted = await panGate.completedLand
        #expect(
            panCompleted.isSuperset(of: landBatch),
            "continuous pan with arriving urgent ground must credit land budget so all 12 non-essential land tiles arrive instead of stalling (got \(panCompleted.count - 1)/12)"
        )
        panFeed.rest(); await panGate.hold(nil)

        // (b) Post-timeout latch: after `groundPriorityTimeout` expires while urgent ground is still active, a new urgent ground arrival MUST NOT re-close land until urgency ends.
        var toNow = 10.0
        let toGate = PanGate(groundSize: 160_000)
        let toFeed = TileFeed(
            folder: root.appending(path: "timeout"),
            clock: { toNow },
            fetch: { url in try await toGate.fetch(url) }
        )
        let toLand = toFeed.add(LandStub()) { _, _ in }
        let toGround = toFeed.add(GroundStub(name: "tbase", isCompressedOnWire: true)) { _, _ in }
        toFeed.groundPriorityTimeout = 2.0
        toFeed.want(toLand, [TileQueue.Wish(key: z9, rank: 1)])
        for _ in 0 ..< 200 where toFeed.counts.network < 1 { try await Task.sleep(for: .milliseconds(2)) }
        await toGate.hold(anchorGround)
        toFeed.want(toGround, [TileQueue.Wish(key: anchorGround, rank: 10)])
        // Consume initial 80 KB allowance with 1 land tile (65 KB).
        let firstLand = TileKey(11, 2144, 1556), blockedLand = TileKey(11, 2145, 1556), postTimeoutLand = TileKey(
            11,
            2146,
            1556
        )
        toFeed.want(toLand, [TileQueue.Wish(key: firstLand, rank: 100), TileQueue.Wish(key: blockedLand, rank: 101)])
        for _ in 0 ..< 200
            where !(await toGate.completedLand.contains(firstLand)) { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(25))
        let wasBlocked = await toGate.completedLand.contains(blockedLand)
        #expect(
            !wasBlocked,
            "precondition: second 65 KB land tile is held back while 1 urgent ground tile gives 80 KB budget"
        )
        // Advance clock past 2.0 s timeout: blockedLand opens!
        toNow = 12.5
        toFeed.want(toLand, [TileQueue.Wish(key: blockedLand, rank: 101)])
        for _ in 0 ..< 200
            where !(await toGate.completedLand.contains(blockedLand)) { try await Task.sleep(for: .milliseconds(2)) }
        // Now deliver another urgent ground tile while `anchorGround` stays active (urgency never ended!) and queue another 65 KB land tile:
        // land MUST STAY OPEN (not re-clamp closed with the exhausted ledger).
        toNow = 12.6
        let lateGround = TileKey(14, 99, 1)
        toFeed.want(toGround, [TileQueue.Wish(key: anchorGround, rank: 10), TileQueue.Wish(key: lateGround, rank: 11)])
        for _ in 0 ..< 200 where await toGate.completedGround < 1 { try await Task.sleep(for: .milliseconds(2)) }
        toFeed.want(toLand, [TileQueue.Wish(key: postTimeoutLand, rank: 102)])
        for _ in 0 ..< 200
            where !(await toGate.completedLand.contains(postTimeoutLand))
        { try await Task.sleep(for: .milliseconds(5))
        }
        let postOpened = await toGate.completedLand.contains(postTimeoutLand)
        #expect(
            postOpened,
            "after timeout, land must stay open even if another urgent ground tile arrives while urgency has not ended"
        )
        toFeed.rest(); await toGate.hold(nil)

        // (c) Uncompressed ground source (`isCompressedOnWire == false`, like `PhotoSource` JPEG): a 100 KB JPEG counts as 100 KB wire (NOT halved to 50 KB),
        //     so with 1 remaining ground tile a 75 KB non-essential land tile fits (`75 KB <= 100 KB`), whereas if halved (`50 KB`) it would be wrongly blocked.
        let jpegGate = PanGate(groundSize: 100_000)
        let jpegFeed = TileFeed(folder: root.appending(path: "jpeg"), clock: { 10.0 }, fetch: { url in
            if url.host == "3d.geo.admin.ch" {
                _ = try await jpegGate.fetch(url)
                return (Data(count: 75_000), 200)
            }
            return try await jpegGate.fetch(url)
        })
        let jLand = jpegFeed.add(LandStub()) { _, _ in }
        let jGround = jpegFeed.add(GroundStub(name: "photo", isCompressedOnWire: false)) { _, _ in }
        jpegFeed.want(jLand, [TileQueue.Wish(key: z9, rank: 1)])
        for _ in 0 ..< 200 where jpegFeed.counts.network < 1 { try await Task.sleep(for: .milliseconds(2)) }
        // Deliver 1 uncompressed 100 KB JPEG while holding anchorGround so `meanGroundWire` becomes 100 KB (not 50 KB).
        await jpegGate.hold(anchorGround)
        jpegFeed.want(
            jGround,
            [TileQueue.Wish(key: anchorGround, rank: 10), TileQueue.Wish(key: TileKey(14, 77, 1), rank: 11)]
        )
        for _ in 0 ..< 200 where await jpegGate.completedGround < 1 { try await Task.sleep(for: .milliseconds(2)) }
        let jpegLand = TileKey(11, 2144, 1556)
        jpegFeed.want(jLand, [TileQueue.Wish(key: jpegLand, rank: 100)])
        for _ in 0 ..< 200
            where !(await jpegGate.completedLand.contains(jpegLand)) { try await Task.sleep(for: .milliseconds(5)) }
        let jpegLandStarted = await jpegGate.completedLand.contains(jpegLand)
        #expect(
            jpegLandStarted,
            "uncompressed ground (100 KB JPEG) must not be halved to 50 KB when sizing the land byte budget"
        )
        jpegFeed.rest(); await jpegGate.hold(nil)
    }

    /// Point 2: `LandPart`'s essential `isClear` column must use `MapCamera.pointsPerMetre` + `WorldRenderer.clear`,
    /// so even when `frame.eye` is raised 600 m above `frame.middle` (steep Alpine slope behind camera), the column still reaches the exact level `WorldRenderer.isClear` requires.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func landPartEssentialColumnMatchesRendererIsClearWithRaisedEye() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ess-raised-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let land = LandPart(pictures: 24 << 20)
        try await land.build(gpu)

        let laut = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)
        let cam = MapCamera(middle: laut, zoom: 16.6, pitch: 60, bearing: 180, size: CGSize(width: 402, height: 874))
        // Raise the eye 600 m above the middle plane (as when high terrain sits under the camera):
        // `WorldRenderer.isClear` uses `MapCamera.pointsPerMetre` (unraised), requiring z14; using `frame.eye` distance stops a level short at z13!
        let raisedFrame = WorldFrame(cam, anchor: LocalFrame(laut), shift: 800, raised: 600, rise: 1, time: 1.0)
        let rendererPoints = Double(cam.size.height) / 2 / tan(cam.fieldOfView * .pi / 360) / MapCamera.away(cam)
        var expectedLevel = LandTree.first
        while expectedLevel < LandTree.last,
              LandGrid.nominal(expectedLevel) * LandTree.share * rendererPoints >= WorldRenderer
                  .clear { expectedLevel += 1 }
        try #require(
            expectedLevel == 14,
            "precondition: zoom 16.6 at Lauterbrunnen requires z14 for WorldRenderer.isClear (got z\(expectedLevel))"
        )

        let cmd = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd)
        _ = land.prepare(raisedFrame, ctx)
        cmd.commit(); await cmd.completed()

        let expectedLeaf = LandGrid.key(expectedLevel, laut)
        #expect(
            feed.essentialLand.contains(expectedLeaf),
            "essential column must reach z\(expectedLevel) (\(expectedLeaf)) matching WorldRenderer.isClear even when eye is raised 600 m (got max level \(feed.essentialLand.map(\.level).max() ?? 0))"
        )
        feed.rest()
    }

    // MARK: - Cure 3: 3D Building-Cell Frustum Culling & Off-Screen Ring Gating

    /// `BuildingChoice.wishes` culls off-screen cells outside the 3D frustum (cutting >= 25% of wasted `seen(low: 150)`
    /// cells in Zürich and Bern), never falsely culls any visible building (including 205 m towers, 40 m overhangs,
    /// steep Alpine cliffs, and deep valleys), and keeps `round` off-screen cells strictly behind visible cells.
    @Test func buildingChoiceFrustumCullsOffscreenCellsAndKeepsVisibleAlpineAndTallBuildings() async throws {
        await WorldIndex.app?.warm()
        let sb3 = BuildingSets.built.sets[0]
        let index = WorldIndex.app

        // (a) Zürich & Bern: significant off-screen elimination vs old `seen(low: 150)` AND zero false culling
        //     for every cell whose 3D box (40 m horizontal overhang, 205 m Roche-height tower) intersects `f.sees`.
        let cities: [(name: String, lat: Double, lon: Double, bearing: Double, land: Double)] = [
            ("zurich", 47.3779, 8.5402, 15, 408),
            ("bern", 46.9489, 7.4391, 90, 540),
        ]
        for city in cities {
            let at = CLLocationCoordinate2D(latitude: city.lat, longitude: city.lon)
            let cam = MapCamera(
                middle: at,
                zoom: 15.5,
                pitch: 55,
                bearing: city.bearing,
                size: CGSize(width: 402, height: 874)
            )
            let f = WorldFrame(cam, anchor: LocalFrame(at), shift: city.land, rise: 1)
            let ground = BuildingChoice.Ground(sb3, f, land: city.land)

            var oldSeen: Set<TileKey> = [], oldTotal: Set<TileKey> = []
            sb3.each(in: BuildingChoice.seen(f, reach: BuildingChoice.reach, low: 150)) { x, y in
                if let index, index.hasBuilding(set: sb3.name, day: sb3.day, x: x, y: y) == false { return }
                if ground.away(x, y).eye <= BuildingChoice.reach {
                    let k = TileKey(sb3.level, x, y)
                    oldSeen.insert(k); oldTotal.insert(k)
                }
            }
            sb3.each(round: f.middle, radius: BuildingChoice.round) { x, y in
                if let index, index.hasBuilding(set: sb3.name, day: sb3.day, x: x, y: y) == false { return }
                let away = ground.away(x, y)
                if away.middle <= BuildingChoice.round, away.eye <= BuildingChoice.reach { oldTotal.insert(TileKey(
                    sb3.level,
                    x,
                    y
                )) }
            }

            let allWishes = BuildingChoice.wishes(
                f,
                [sb3],
                .init(most: .max),
                reach: BuildingChoice.reach,
                land: city.land
            ) { _ in false }
            let visibleWishes = allWishes.filter { $0.rank < TileQueue.offscreenRank }
            let offscreenWishes = allWishes.filter { $0.rank >= TileQueue.offscreenRank }
            let allKeys = Set(allWishes.map(\.key))
            let oldFar = oldSeen.filter { ground.away(Int($0.x), Int($0.y)).middle > BuildingChoice.round }
            let newFar = allKeys.filter { ground.away(Int($0.x), Int($0.y)).middle > BuildingChoice.round }

            #expect(oldTotal.count > 200)
            #expect(allKeys.count * 20 <= oldTotal.count * 17,
                    "\(city.name): expected >=15% total building-cell reduction vs old seen(low: 150)+round (\(allKeys.count) vs \(oldTotal.count))")
            #expect(newFar.count * 4 <= oldFar.count * 3,
                    "\(city.name): expected >=25% far (>round) off-screen cell elimination (\(newFar.count) vs \(oldFar.count))")
            #expect(!offscreenWishes.isEmpty, "\(city.name): expected off-screen round cells behind/beside camera")
            // Every off-screen wish must rank strictly behind every visible wish and lie within `round`.
            let maxVisibleRank = try #require(visibleWishes.map(\.rank).max())
            let minOffscreenRank = try #require(offscreenWishes.map(\.rank).min())
            #expect(maxVisibleRank < 25_000 && minOffscreenRank >= TileQueue.offscreenRank)
            for w in offscreenWishes {
                #expect(ground.away(Int(w.key.x), Int(w.key.y)).middle <= BuildingChoice.round)
            }
            // Under tight `limits.most`, off-screen `round` cells must never displace visible cells.
            let capped = BuildingChoice
                .wishes(f, [sb3], .init(most: 50), reach: BuildingChoice.reach, land: city.land) { _ in false }
            #expect(capped.count == 50 && capped.allSatisfy { $0.rank < TileQueue.offscreenRank })

            // Zero false culling: brute-force check every existing cell within `reach` of `eye` for a 205 m tower + 40 m overhang.
            let eyePlace = f.anchor.place(SIMD2(f.eye.x, f.eye.y))
            var missedVisible = 0
            sb3.each(round: eyePlace, radius: BuildingChoice.reach + 200) { x, y in
                if let index, index.hasBuilding(set: sb3.name, day: sb3.day, x: x, y: y) == false { return }
                let (lo2, hi2) = ground.bounds(x, y)
                let boxLow = SIMD3(lo2.x - 40, lo2.y - 40, f.up(city.land - BuildingMesh.below))
                let boxHigh = SIMD3(hi2.x + 40, hi2.y + 40, f.up(city.land + 205))
                guard simd_distance(simd_clamp(f.eye, boxLow, boxHigh), f.eye) <= BuildingChoice.reach else { return }
                guard f.sees(low: boxLow, high: boxHigh) else { return }
                // Confirm at least one real 3D point of the box lies inside the frustum (excluding AABB-SAT false positives).
                let sampleXs = [boxLow.x, (boxLow.x + boxHigh.x) * 0.5, boxHigh.x]
                let sampleYs = [boxLow.y, (boxLow.y + boxHigh.y) * 0.5, boxHigh.y]
                let sampleZs = [boxLow.z, boxHigh.z]
                var hasPointInView = false
                outer: for sx in sampleXs {
                    for sy in sampleYs {
                        for sz in sampleZs {
                            if let pt = f.point(SIMD3(sx, sy, sz)),
                               pt.x >= 0, pt.x <= f.size.width, pt.y >= 0, pt.y <= f.size.height
                            {
                                hasPointInView = true
                                break outer
                            }
                        }
                    }
                }
                if hasPointInView, !allKeys.contains(TileKey(sb3.level, x, y)) { missedVisible += 1 }
            }
            #expect(missedVisible == 0, "\(city.name): frustum culling falsely dropped \(missedVisible) visible cells")
        }

        // (b) Alpine cliffs & deep valleys: `heights` keeps a +1000 m cliff cell inside the frustum AND a -1100 m
        //     valley cell below shift, while culling a high side-ridge cell that narrows out of the tilted frustum.
        let laut = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)
        let lautCam = MapCamera(
            middle: laut,
            zoom: 14.2,
            pitch: 60,
            bearing: 180,
            size: CGSize(width: 402, height: 874)
        )
        // 1. High cliff (+1000 m above shift=800) near the bottom of the view (missed by flat z=800 or old seen(low: 150)).
        let cliffFrame = WorldFrame(lautCam, anchor: LocalFrame(laut), shift: 800, rise: 1)
        let cliffGround = BuildingChoice.Ground(sb3, cliffFrame, land: 800)
        // Find an existing cell directly in front of the eye whose 1800 m roof/ground is visible on screen while z=800 is below the bottom edge.
        var cliffTarget: TileKey?
        let eyePos = cliffFrame.anchor.place(SIMD2(cliffFrame.eye.x, cliffFrame.eye.y))
        sb3.each(round: eyePos, radius: 4000) { x, y in
            guard cliffTarget == nil else { return }
            if let index, index.hasBuilding(set: sb3.name, day: sb3.day, x: x, y: y) == false { return }
            let (lo2, hi2) = cliffGround.bounds(x, y)
            let flatBoxLow = SIMD3(lo2.x - 40, lo2.y - 40, cliffFrame.up(800 - BuildingMesh.below))
            let flatBoxHigh = SIMD3(hi2.x + 40, hi2.y + 40, cliffFrame.up(800 + BuildingChoice.headroom))
            guard !cliffFrame.sees(low: flatBoxLow, high: flatBoxHigh) else { return }
            let mid = SIMD3((lo2.x + hi2.x) * 0.5, (lo2.y + hi2.y) * 0.5, cliffFrame.up(1800))
            if let pt = cliffFrame.point(mid), pt.x > 40, pt.x < cliffFrame.size.width - 40, pt.y > 40,
               pt.y < cliffFrame.size.height - 40
            {
                cliffTarget = TileKey(sb3.level, x, y)
            }
        }
        let cliffCell = try #require(
            cliffTarget,
            "precondition: need an existing cell near bottom of Lauterbrunnen view visible at 1800 m but not 800 m"
        )
        let cliffWishes = BuildingChoice.wishes(
            cliffFrame,
            [sb3],
            .init(most: .max),
            reach: BuildingChoice.reach,
            land: 800,
            heights: { _, _, _, _ in (1750, 1850) },
            isKnown: { _ in false }
        )
        #expect(cliffWishes.contains { $0.key == cliffCell && $0.rank < TileQueue.offscreenRank },
                "steep Alpine cliff cell at 1800 m must be wished as visible when terrain heights report 1750..1850 m")

        // 2. Deep valley (-1200 m below shift=2000): visible valley cells at 800 m beyond the high-plane top edge must NOT be culled.
        let valleyCam = MapCamera(
            middle: laut,
            zoom: 15.5,
            pitch: 55,
            bearing: 180,
            size: CGSize(width: 402, height: 874)
        )
        let valleyFrame = WorldFrame(valleyCam, anchor: LocalFrame(laut), shift: 2000, rise: 1)
        let valleyGround = BuildingChoice.Ground(sb3, valleyFrame, land: 2000)
        var valleyTarget: TileKey?
        let valleyEyePos = valleyFrame.anchor.place(SIMD2(valleyFrame.eye.x, valleyFrame.eye.y))
        sb3.each(round: valleyEyePos, radius: BuildingChoice.reach) { x, y in
            guard valleyTarget == nil else { return }
            if let index, index.hasBuilding(set: sb3.name, day: sb3.day, x: x, y: y) == false { return }
            let (lo2, hi2) = valleyGround.bounds(x, y)
            let highBoxLow = SIMD3(lo2.x - 40, lo2.y - 40, valleyFrame.up(2000 - BuildingMesh.below))
            let highBoxHigh = SIMD3(hi2.x + 40, hi2.y + 40, valleyFrame.up(2000 + BuildingChoice.headroom))
            guard !valleyFrame.sees(low: highBoxLow, high: highBoxHigh) else { return }
            let mid = SIMD3((lo2.x + hi2.x) * 0.5, (lo2.y + hi2.y) * 0.5, valleyFrame.up(800))
            if simd_distance(mid, valleyFrame.eye) <= BuildingChoice.reach - 200,
               let pt = valleyFrame.point(mid), pt.x > 20, pt.x < valleyFrame.size.width - 20, pt.y > 20,
               pt.y < valleyFrame.size.height - 20
            {
                valleyTarget = TileKey(sb3.level, x, y)
            }
        }
        let valleyCell = try #require(
            valleyTarget,
            "precondition: need an existing cell visible at 800 m valley floor when shift=2000 m"
        )
        let valleyWishes = BuildingChoice.wishes(
            valleyFrame,
            [sb3],
            .init(most: .max),
            reach: BuildingChoice.reach,
            land: 2000,
            heights: { _, _, _, _ in (780, 820) },
            isKnown: { _ in false }
        )
        #expect(valleyWishes.contains { $0.key == valleyCell && $0.rank < TileQueue.offscreenRank },
                "deep valley cell 1200 m below shift must be wished as visible when terrain heights report 780..820 m")
    }

    /// `LandStore.heightRange` returns tight bounds on flat z14 tiles (via O(1) `parts` fast path), refines steep Alpine
    /// slopes via 5-point corner sampling, and uses baked `z14` `parts` while warm off-main `LandSheet` is still nil.
    @Test @MainActor func landStoreHeightRangeBoundsFlatSteepAndWarmBakedTerrain() throws {
        let store = LandStore()
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let d = 0.0005 // ~40–55 m half-size (~100 m building cell)
        #expect(store.heightRange(
            west: bern.longitude - d,
            south: bern.latitude - d,
            east: bern.longitude + d,
            north: bern.latitude + d
        ) == nil)

        // 1. Flat z14 tile (520..526 m): tight bounds within +/-10 m (NOT +/-150 m).
        let z14 = LandGrid.key(14, bern)
        let flatSheet = try LandTests.sheet(z14, 8, low: 520, high: 526) { x, _ in 520 + 6 * x }
        store.slots[z14] = LandSlot(flatSheet, steps: .init(), place: 0, born: 0)
        let flatRange = try #require(store.heightRange(
            west: bern.longitude - d,
            south: bern.latitude - d,
            east: bern.longitude + d,
            north: bern.latitude + d
        ))
        #expect(flatRange.low <= 520 && flatRange.high >= 526, "must bound flat terrain (\(flatRange))")
        #expect(flatRange.high - flatRange.low < 25, "flat z14 heightRange must be tight, got \(flatRange)")

        // 2. Steep Alpine z14 tile (800..1600 m ramp east-to-west): a narrow 100 m cell in the lower west side
        //    must stay strictly tighter than the whole 800 m tile range while bounding the true heights there.
        let laut = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)
        let lautZ14 = LandGrid.key(14, laut)
        let steepSheet = try LandTests.sheet(lautZ14, 16, low: 800, high: 1600) { x, _ in 800 + 800 * x }
        store.slots[lautZ14] = LandSlot(steepSheet, steps: .init(), place: 1, born: 0)
        let count14 = Double(1 << 14)
        let tileWest = Double(lautZ14.x) / count14 * 180 - 180
        let tileSouth = Double(lautZ14.y) / count14 * 180 - 90
        let deg14 = 180 / count14
        // 10%..20% from west edge -> true height is 880..960 m.
        let steepRange = try #require(store.heightRange(
            west: tileWest + deg14 * 0.10, south: tileSouth + deg14 * 0.45,
            east: tileWest + deg14 * 0.20, north: tileSouth + deg14 * 0.55
        ))
        #expect(
            steepRange.low <= 880 && steepRange.high >= 960,
            "must conservatively cover 880..960 m slope (\(steepRange))"
        )
        #expect(steepRange.high < 1200, "sampled steep cell must be much tighter than tile max 1600 m (\(steepRange))")

        // 3. Warm baked z14 slot (`sheet == nil`) over coarse z9 (`sheet != nil`): baked z14 `parts` immediately
        //    tighten the range far below z9's +/-150 m error even before the off-main z14 LandSheet attaches.
        let warmStore = LandStore()
        let z9 = LandGrid.key(9, bern)
        let coarseSheet = try LandTests.sheet(z9, 4, low: 450, high: 900) { _, _ in 523 }
        warmStore.slots[z9] = LandSlot(coarseSheet, steps: .init(), place: 0, born: 0)
        let coarseOnly = try #require(warmStore.heightRange(
            west: bern.longitude - d,
            south: bern.latitude - d,
            east: bern.longitude + d,
            north: bern.latitude + d
        ))
        #expect(
            coarseOnly.high - coarseOnly.low > 250,
            "precondition: coarse z9 alone has wide +/-150 m uncertainty (\(coarseOnly))"
        )
        warmStore.slots[z14] = LandSlot(
            key: z14,
            low: flatSheet.low,
            range: flatSheet.range,
            parts: flatSheet.parts,
            steps: .init(),
            place: 1,
            born: 0
        )
        let warmTight = try #require(warmStore.heightRange(
            west: bern.longitude - d,
            south: bern.latitude - d,
            east: bern.longitude + d,
            north: bern.latitude + d
        ))
        #expect(warmTight.low <= 520 && warmTight.high >= 526 && warmTight.high - warmTight.low < 25,
                "warm baked z14 slot with sheet==nil must immediately tighten range via parts (\(warmTight))")
    }

    /// Off-screen `round` building wishes (`rank >= TileQueue.offscreenRank`) never start while any visible job
    /// across any source is running or runnable (including never grabbing `hostMinSlow` seats during bare ground),
    /// start immediately once visible work finishes, and never deadlock if a visible job fails or is paused.
    @Test @MainActor func offscreenBuildingRingWaitsBehindVisibleWorkAcrossSources() async throws {
        // (a) TileQueue unit verification: visible jobs across fast + slow sources block off-screen jobs until done.
        var q = TileQueue()
        q.slow = [1]
        q.host = [0: "vectortiles.geo.admin.ch", 1: "3d.geo.admin.ch"]
        let visGround = TileKey(14, 1, 1)
        let visBld = TileKey(11, 10, 10)
        let offBlds = (0 ..< 6).map { TileKey(11, 20 + $0, 20) }
        q.want(0, [TileQueue.Wish(key: visGround, rank: 10)])
        q.want(1, [TileQueue.Wish(key: visBld, rank: 200)] + offBlds.enumerated().map {
            TileQueue.Wish(key: $0.element, rank: TileQueue.offscreenRank + Float(300 + $0.offset))
        })

        // Start with plenty of room (room=10, maxSlow=8, minSlow=2): ONLY the 2 visible jobs start (0 off-screen).
        let pass1 = q.start(now: 1, upTo: 10, maxSlow: 8, minSlow: 2) { _ in true }
        #expect(Set(pass1) == Set([TileQueue.Job(source: 0, key: visGround), TileQueue.Job(source: 1, key: visBld)]))

        // Finish visible building while visible ground is STILL running: off-screen buildings MUST still wait!
        q.finish(TileQueue.Job(source: 1, key: visBld), .tile, now: 1.5)
        let pass2 = q.start(now: 1.5, upTo: 10, maxSlow: 8, minSlow: 2) { _ in true }
        #expect(pass2.isEmpty, "off-screen building ring must not start while visible ground is still running")

        // Finish the last visible job: off-screen ring starts immediately!
        q.finish(TileQueue.Job(source: 0, key: visGround), .tile, now: 2.0)
        let pass3 = q.start(now: 2.0, upTo: 10, maxSlow: 8, minSlow: 2) { _ in true }
        #expect(
            pass3.count == 6 && pass3.allSatisfy { $0.source == 1 },
            "off-screen ring must start as soon as visible work ends"
        )

        // (b) No deadlock on failed or host-paused visible jobs: backoff/paused visible work must not block off-screen jobs.
        var q2 = TileQueue()
        q2.slow = [1]
        q2.host = [0: "vectortiles.geo.admin.ch", 1: "3d.geo.admin.ch"]
        let badVis = TileKey(14, 9, 9)
        let offOne = TileKey(11, 30, 30)
        q2.want(0, [TileQueue.Wish(key: badVis, rank: 10)])
        q2.want(1, [TileQueue.Wish(key: offOne, rank: TileQueue.offscreenRank + 400)])
        let s0 = q2.start(now: 10, upTo: 8, maxSlow: 4) { _ in true }
        #expect(s0 == [TileQueue.Job(source: 0, key: badVis)])
        q2.finish(TileQueue.Job(source: 0, key: badVis), .busy(15), now: 10.1)
        let s1 = q2.start(now: 10.2, upTo: 8, maxSlow: 4) { _ in true }
        #expect(
            s1 == [TileQueue.Job(source: 1, key: offOne)],
            "paused/backing-off visible job on another host must not deadlock off-screen ring"
        )

        // (c) End-to-end TileFeed: during bare ground with 1 urgent ground tile held in flight and 0 visible buildings,
        //     off-screen `round` buildings MUST NOT claim `hostMinSlow` seats until the visible ground tile finishes.
        let root = FileManager.default.temporaryDirectory.appending(path: "offscreen-ring-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        struct GroundSrc: TileSource {
            let name = "g", version = 1, isGround = true, networkHost = "vectortiles.geo.admin.ch"
            func url(_ k: TileKey)
                -> URL?
            {
                URL(string: "https://vectortiles.geo.admin.ch/g/\(k.level)/\(k.x)/\(k.y).pbf")
            }
            func decode(_ data: Data,
                        _ k: TileKey) -> TileBlob?
            {
                var w = TileBlob.Writer(); w.add([UInt8(1)]); return try? w.blob()
            }
        }
        struct BldgSrc: TileSource {
            let name = "b", version = 1, isSlow = true, networkHost = "3d.geo.admin.ch"
            func url(_ k: TileKey) -> URL? {
                URL(string: "https://3d.geo.admin.ch/b/\(k.level)/\(k.x)/\(k.y).b3dm")
            }
            func decode(_ data: Data,
                        _ k: TileKey) -> TileBlob?
            {
                var w = TileBlob.Writer(); w.add([UInt8(1)]); return try? w.blob()
            }
        }
        actor RingGate {
            var holdGround = true
            var groundStarted = false
            var offscreenStartedWhileGroundHeld = 0
            var offscreenTotal = 0
            private var waiters: [CheckedContinuation<Void, Never>] = []
            func fetch(_ url: URL) async -> (Data, Int) {
                if url.host == "vectortiles.geo.admin.ch" {
                    groundStarted = true
                    if holdGround { await withCheckedContinuation { waiters.append($0) } }
                } else {
                    offscreenTotal += 1
                    if holdGround { offscreenStartedWhileGroundHeld += 1 }
                }
                return (Data([1]), 200)
            }
            func release() {
                holdGround = false
                let ws = waiters; waiters = []
                for w in ws { w.resume() }
            }
        }
        let gate = RingGate()
        let feed = TileFeed(folder: root, fetch: { url in await gate.fetch(url) })
        let gSrc = feed.add(GroundSrc()) { _, _ in }
        let bSrc = feed.add(BldgSrc()) { _, _ in }
        feed.isGroundBare = true
        feed.want(gSrc, [TileQueue.Wish(key: TileKey(14, 1, 1), rank: 10)])
        feed.want(bSrc, offBlds.enumerated().map {
            TileQueue.Wish(key: $0.element, rank: TileQueue.offscreenRank + Float(350 + $0.offset))
        })
        for _ in 0 ..< 200 where !(await gate.groundStarted) { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(30))
        let premature = await gate.offscreenStartedWhileGroundHeld
        #expect(
            premature == 0,
            "off-screen round buildings must not grab slow seats while urgent ground is in flight (got \(premature))"
        )
        await gate.release()
        for _ in 0 ..< 200
            where await gate.offscreenTotal < offBlds.count { try await Task.sleep(for: .milliseconds(5)) }
        let finishedOffscreen = await gate.offscreenTotal
        #expect(
            finishedOffscreen == offBlds.count,
            "all \(offBlds.count) off-screen round buildings must run once visible ground completes"
        )
        feed.rest()
    }

    /// `BuildingPart` re-evaluates its 3D frustum wishes when `WorldGround.version` advances (e.g. coarse z9 -> fine z14)
    /// or `frame.rise` reaches 1.0 on a stationary camera, tightening off-screen cells and resting with zero wakeups once settled.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func buildingPartRefreshesFrustumWhenLandRefinesOrRiseCompletes() async throws {
        await WorldIndex.app?.warm()
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        let folder = FileManager.default.temporaryDirectory.appending(path: "bld-refresh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        final class StepGround: WorldGround {
            var currentHeight = 408.0
            var currentRange: (low: Double, high: Double) = (250, 560)
            var version = 1
            var isThere: Bool { true }
            func height(at p: CLLocationCoordinate2D) -> Double? {
                currentHeight
            }
            var heights: WorldHeights { WorldHeights { [h = currentHeight] _ in h } }
            func heightRange(west: Double, south: Double, east: Double,
                             north: Double) -> (low: Double, high: Double)?
            {
                currentRange
            }
            func bind(_ encoder: any MTLRenderCommandEncoder) {}
        }

        let ground = StepGround()
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        ctx.ground = ground
        let part = BuildingPart(sets: .built)
        try await part.build(gpu)

        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let cam = MapCamera(middle: zurich, zoom: 15.5, pitch: 55, bearing: 15, size: CGSize(width: 402, height: 874))
        let anchor = LocalFrame(zurich)

        func step(_ t: Double, rise: Double) async -> Bool {
            guard let cmd = queue.makeCommandBuffer() else { Issue.record("no command buffer"); return false }
            gpu.ring.begin(cmd)
            let f = WorldFrame(cam, anchor: anchor, shift: 408, rise: rise, time: t)
            let again = part.prepare(f, ctx)
            cmd.commit(); await cmd.completed()
            return again
        }

        // Frame 1 + 2 at coarse z9 uncertainty (250..560 m): `choose` then `wish`.
        _ = await step(1.0, rise: 1.0)
        _ = await step(1.02, rise: 1.0)
        let coarseVisible = part.lastWishes.filter { $0.rank < TileQueue.offscreenRank }.count
        #expect(coarseVisible > 150)

        // Refine terrain to z14 (404..414 m) on the EXACT SAME stationary camera -> BuildingPart must refresh and cull newly off-screen cells!
        ground.currentRange = (404, 414)
        ground.version = 2
        _ = await step(1.20, rise: 1.0) // choose
        _ = await step(1.22, rise: 1.0) // wish
        let fineVisible = part.lastWishes.filter { $0.rank < TileQueue.offscreenRank }.count
        #expect(
            fineVisible < coarseVisible - 15,
            "terrain refinement must trigger frustum wish refresh on stationary camera (\(fineVisible) vs \(coarseVisible))"
        )

        // Next frame at rest (same camera, same land version, rise == 1.0): zero extra wakeups!
        let atRest = await step(1.40, rise: 1.0)
        #expect(!atRest, "BuildingPart must rest with zero wakeups once terrain and plane settle")

        // Transient grow-in (`rise = 0.2` at stationary `pitch = 55°`) must NOT flatten hills into view or re-wish: wishes stay at target pitch rise (`== fineVisible`).
        let growWake = await step(1.60, rise: 0.2)
        #expect(!growWake, "transient grow-in rise must not wake BuildingPart on a stationary camera")
        let lowRiseVisible = part.lastWishes.filter { $0.rank < TileQueue.offscreenRank }.count
        #expect(
            lowRiseVisible == fineVisible,
            "grow-in rise (0.2) at pitch 55° must keep target-rise wishes (\(lowRiseVisible) vs \(fineVisible))"
        )

        // Real plane `shift` settling on the same stationary camera DOES trigger a frustum refresh.
        func stepShift(_ t: Double, shift: Double) async {
            guard let cmd = queue.makeCommandBuffer() else { Issue.record("no command buffer"); return }
            gpu.ring.begin(cmd)
            let f = WorldFrame(cam, anchor: anchor, shift: shift, rise: 1.0, time: t)
            _ = part.prepare(f, ctx)
            cmd.commit(); await cmd.completed()
        }
        await stepShift(1.80, shift: 520)
        await stepShift(1.82, shift: 520)
        let shiftedVisible = part.lastWishes.filter { $0.rank < TileQueue.offscreenRank }.count
        #expect(
            shiftedVisible != fineVisible,
            "plane shift change must refresh wishes (\(shiftedVisible) vs \(fineVisible))"
        )
        await stepShift(2.00, shift: 408)
        await stepShift(2.02, shift: 408)
        let restoredVisible = part.lastWishes.filter { $0.rank < TileQueue.offscreenRank }.count
        #expect(
            restoredVisible == fineVisible,
            "restoring shift must refresh wishes back to settled set (\(restoredVisible) vs \(fineVisible))"
        )
        feed.rest()
    }

    /// Beside the picture the land stays as coarse as the app brings it along. A cell of houses at the picture's edge lies partly there: while finer land is on its way it waits for that,
    /// but once none comes any more it is asked for, behind everything that is seen, with the camera standing still. (Montreux, zoom 17: 17 houses on the hill were never there.)
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func housesOnLandThatStaysCoarseAreAskedForInTheEnd() async throws {
        await WorldIndex.app?.warm()
        final class Ground: WorldGround {
            var isRough: Bool, isComing: Bool, version = 1
            let level: Double
            init(_ level: Double, isRough: Bool, isComing: Bool) {
                (self.level, self.isRough, self.isComing) = (
                    level,
                    isRough,
                    isComing
                )
            }
            var isThere: Bool { true }
            func height(at p: CLLocationCoordinate2D) -> Double? {
                level
            }
            var heights: WorldHeights { WorldHeights { [level] _ in level } }
            func cellHeights(west: Double, south: Double, east: Double,
                             north: Double) -> (low: Double, high: Double, isCoarse: Bool)?
            {
                let off = isRough ? LandGrid.nominal(9) : 0
                return (level - off, level + off, isRough)
            }
            func bind(_ encoder: any MTLRenderCommandEncoder) {}
        }
        let device = try #require(MTLCreateSystemDefaultDevice())
        let views: [(
            name: String,
            lat: Double,
            lon: Double,
            zoom: Double,
            pitch: Double,
            bearing: Double,
            level: Double
        )] = [
            ("Montreux", 46.4355, 6.9106, 17, 60, 150, 387), ("Genève", 46.2044, 6.1421, 17, 60, 150, 375), (
                "Zürich",
                47.3768,
                8.5403,
                17,
                45,
                30,
                408
            ), ("Bern", 46.9479, 7.4440, 16.5, 60, 270, 540),
        ]
        for v in views {
            let gpu = try #require(WorldGPU(device)), queue = try #require(device.makeCommandQueue()),
                folder = FileManager.default.temporaryDirectory.appending(path: "houses-late-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let at = CLLocationCoordinate2D(latitude: v.lat, longitude: v.lon), cam = MapCamera(
                middle: at,
                zoom: v.zoom,
                pitch: v.pitch,
                bearing: v.bearing,
                size: CGSize(width: 402, height: 874)
            ), anchor = LocalFrame(at)
            /// What is asked for in the end, and whether another picture is wanted then; `then`: what happens to the land meanwhile.
            func asked(_ ground: Ground,
                       then change: (() -> Void)? = nil) async throws
                -> (first: [TileQueue.Wish], last: [TileQueue.Wish], again: Bool)
            {
                // (nothing ever comes: what is asked for stays asked for)
                let feed = TileFeed(
                    folder: folder,
                    fetch: { _ in try await Task.sleep(for: .seconds(600)); return (Data(), 404) }
                ), world = WorldContext(gpu: gpu, feed: feed), part = BuildingPart(sets: .built)
                world.ground = ground
                try await part.build(gpu)
                func step(_ time: Double) async throws -> Bool {
                    let commands = try #require(queue.makeCommandBuffer())
                    gpu.ring.begin(commands)
                    let again = part.prepare(
                        WorldFrame(cam, anchor: anchor, shift: v.level, rise: 1, time: time),
                        world
                    )
                    commands.commit(); await commands.completed()
                    return again
                }
                for t in [1.0, 1.02, 1.2, 1.22] { _ = try await step(t) }
                let first = part.lastWishes
                change?()
                for t in [1.4, 1.42, 1.6, 1.62] { _ = try await step(t) }
                let again = try await step(1.8)
                feed.rest()
                return (first, part.lastWishes, again)
            }
            let fine = try await asked(Ground(v.level, isRough: false, isComing: false)), rough = Ground(
                v.level,
                isRough: true,
                isComing: true
            ), coarse = try await asked(rough) { rough.isComing = false }
            let seen = Set(fine.last.filter { $0.rank < TileQueue.offscreenRank }.map(\.key)),
                early = Set(coarse.first.map(\.key)), late = Set(coarse.last.map(\.key))
            #expect(
                !seen.isSubset(of: early),
                "\(v.name): the test shows nothing, all \(seen.count) are asked for at once"
            )
            #expect(
                seen.isSubset(of: late),
                "\(v.name): \(seen.subtracting(late).count) of \(seen.count) are never asked for"
            )
            // (what is sure keeps its place, and what is not comes after it)
            let sure = Set(coarse.first.filter { $0.rank < TileQueue.offscreenRank }.map(\.key))
            #expect(
                coarse.last.allSatisfy { ($0.rank < TileQueue.offscreenRank) == sure.contains($0.key) },
                "\(v.name)"
            )
            // (nor half the country: with what is loaded round the middle and all land as rough as can be, at most three times what is in view)
            #expect(late.count <= 3 * seen.count + 12, "\(v.name): \(late.count) for \(seen.count) in view")
            #expect(!coarse.again && !fine.again, "\(v.name): at rest nothing is drawn")
        }
    }

    /// Streaming byte-ceiling delegate cancels oversized responses immediately during transfer,
    /// rejects large `Content-Length` up front, and enforces per-source & list ceilings across `TileFeed`, `DatedSet`, `BuildingSets`, and `TileProofs`.
    @Test @MainActor func streamingByteCeilingCancelsOversizedAndEnforcesPerSourceLimits() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 10
        cfg.protocolClasses = [StreamingStubProtocol.self]
        let pair = TileFeed.makeSession(configuration: cfg)
        defer { pair.session.invalidateAndCancel() }

        // 1. Streaming body above ceiling throws `TooLarge`, cancels task (`stopLoading`), and never reads the full stream.
        StreamingStubProtocol.stats.withLock { $0 = .init() }
        do {
            _ = try await TileFeed.download(
                URL(string: "https://example.invalid/stream")!,
                maxBytes: 512 * 1024,
                using: pair
            )
            Issue.record("expected TileFeed.TooLarge for streaming body above 512 KB ceiling")
        } catch is TileFeed.TooLarge {
        }
        // Give URLSession a tiny window to deliver stopLoading to the protocol.
        for _ in 0 ..< 50 {
            if StreamingStubProtocol.stats.withLock({ $0.stopped }) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let stats = StreamingStubProtocol.stats.withLock { ($0.stopped, $0.sent) }
        #expect(stats.0, "URLProtocol must see stopLoading() when streaming body crosses ceiling")
        #expect(stats.1 < 4 * 1024 * 1024, "must abort immediately instead of buffering 25 MB (sent \(stats.1))")

        // 2. Oversized Content-Length header is refused before any body bytes are read.
        do {
            _ = try await TileFeed.download(
                URL(string: "https://example.invalid/huge-header")!,
                maxBytes: 1_000_000,
                using: pair
            )
            Issue.record("expected TileFeed.TooLarge on oversized Content-Length")
        } catch is TileFeed.TooLarge {
        }

        // 3. Per-source ceilings exist and are enforced even through an injected `fetch` closure (nothing written to shelf).
        #expect(LandSource().maxBytes == 6_000_000)
        #expect(BuildingSource(sets: .built).maxBytes == 16_000_000)
        #expect(VectorSource(name: "base").maxBytes == 4_000_000)
        #expect(PhotoSource().maxBytes == 2_000_000)
        #expect(TreeSource().maxBytes == 4_000_000)
        #expect(GlyphSource().maxBytes == 1_000_000)

        struct SmallCapSource: TileSource {
            let name = "smallcap", version = 1, maxBytes = 1024, networkHost = "example.invalid"
            func url(_ k: TileKey) -> URL? {
                URL(string: "https://example.invalid/\(k.level)/\(k.x)/\(k.y)")
            }
            func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
                var w = TileBlob.Writer(); w.add([UInt8](data)); return try w.blob()
            }
        }
        let tmp = FileManager.default.temporaryDirectory.appending(
            path: "bytecap-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: tmp) }
        let seenLimit = OSAllocatedUnfairLock(initialState: 0)
        let feed = TileFeed(folder: tmp, fetch: { _ in
            seenLimit.withLock { $0 = TileFeed.fetchLimit }
            return (Data(repeating: 1, count: 2048), 200)
        })
        var got = false
        let src = feed.add(SmallCapSource()) { _, _ in got = true }
        feed.want(src, [TileQueue.Wish(key: TileKey(1, 0, 0), rank: 1)])
        for _ in 0 ..< 200 where feed.counts.failed == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(
            seenLimit.withLock { $0 } == 1024,
            "TileFeed.load must propagate source.maxBytes via TileFeed.fetchLimit"
        )
        #expect(feed.counts.failed == 1 && !got)
        let shelfDir = tmp.appending(path: "smallcap-1", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: shelfDir.path)) ?? []
        #expect(files.isEmpty, "oversized response must never be written to the shelf")

        // 4. TileProofs rejects an oversized 200 response.
        let proofs = TileProofs()
        let holds = await proofs.holds(URL(string: "https://example.invalid/proof")!) { _ in
            (Data(count: TileProofs.maxBytes + 1), 200)
        }
        #expect(!holds, "TileProofs must reject responses above its byte ceiling")
        feed.rest()
    }

    /// Cache filenames with integers beyond `Int32` (e.g. `99999999999-0-0`) must not trap during shelf scan or `tidy`.
    @Test func cacheOverflowFilenameDoesNotTrap() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(
            path: "overflow-name-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: tmp) }
        let dir = tmp.appending(path: "overflow-1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let badNames = ["99999999999-0-0", "14-99999999999-0", "14-0--99999999999"]
        // (of an hour ago: what is newer may be a tile that is just being written, under the name it has until it is whole)
        let writing = "14-1-1.sb-5c0ffee5-abcdef"
        for n in badNames + [writing] {
            try Data(repeating: 0x55, count: 512).write(to: dir.appending(path: n))
            if n != writing { try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -7200)],
                ofItemAtPath: dir.appending(path: n).path
            ) }
        }
        let shelf = TileShelf(folder: tmp, name: "overflow", version: 1, limit: 1000)
        for _ in 0 ..< 200 where shelf.isScanning {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!shelf.isScanning)
        // Trigger `tidy()` by writing a valid tile; malformed overflow-named files should be removed without trapping, once they are old.
        var w = TileBlob.Writer(); w.add([UInt8](repeating: 7, count: 200))
        let blob = try w.blob()
        shelf.write(TileKey(1, 0, 0), blob)
        for _ in 0 ..< 200 {
            let remaining = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            if badNames.allSatisfy({ !remaining.contains($0) }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for n in badNames { #expect(!remaining.contains(n), "tidy must clean up unparseable overflow filename \(n)") }
        #expect(remaining.contains(writing), "a tile that is being written is lost")
    }

    /// Mapped `BuildingSource` (`isMapped == true, countsTowardUpload == false`), Frame-1 immediate `BuildingPart` wishes on empty store,
    /// and `BuildingStore.putAsync` off-main copy with generation guard on `clear()` and damaged-blob rejection.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func buildingPartFrame1WishAndOffMainPutAsync() async throws {
        let src = BuildingSource(sets: .built)
        #expect(src.isMapped && !src.countsTowardUpload)

        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        let folder = FileManager.default.temporaryDirectory.appending(
            path: "bld-async-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: folder) }

        // 1. Frame-1 `BuildingPart.prepare` on an empty store immediately runs `wish()` on Frame 1 (no 1-frame delay).
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let part = BuildingPart(sets: .built)
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let cam = MapCamera(middle: zurich, zoom: 15.5, pitch: 55, bearing: 0, size: CGSize(width: 402, height: 874))
        let cmd = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd)
        _ = part.prepare(WorldFrame(cam, anchor: LocalFrame(zurich), shift: 408, rise: 1, time: 1.0), ctx)
        cmd.commit(); await cmd.completed()
        #expect(!part.lastWishes.isEmpty, "BuildingPart must emit wishes on Frame 1 when store.cells is empty")
        feed.rest()

        // 2. `BuildingStore.putAsync` validates and copies a real building tile off-main and publishes `StandingCell`.
        let b3dm = try Data(contentsOf: RepoFiles.root
            .appendingPathComponent("shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm"))
        let cell = BuildingCell(BuildingSets.built.sets[0], 1320, 1630)
        let key = TileKey(cell.level, Int(cell.key.x), Int(cell.key.y))
        let mesh = try #require(try BuildingMesh(BuildingFile(b3dm), origin: cell.middle))
        let blob = try mesh.blob()

        let store = BuildingStore(sets: .built)
        var doneCount = 0
        store.putAsync(key, blob, gpu, now: { 1.0 }, onFull: { Issue.record("unexpected full") }) { doneCount += 1 }
        #expect(store.isBusy && store.isKnown(key))
        for _ in 0 ..< 400 where store.isBusy { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!store.isBusy && doneCount == 1 && store.cells[key] != nil && store.bytes == store.cells[key]?.slice
            .bytes && store.bytes >= blob.bytes)

        // 3. Damaged blob passed to `putAsync` marks `empty` and never leaks arena bytes.
        let badKey = TileKey(cell.level, Int(cell.key.x) + 1, Int(cell.key.y))
        var badWriter = TileBlob.Writer(); badWriter.add([UInt8](repeating: 0, count: 16))
        let badBlob = try badWriter.blob()
        let bytesBefore = store.bytes
        store.putAsync(badKey, badBlob, gpu, now: { 2.0 }, onFull: {}) { doneCount += 1 }
        for _ in 0 ..< 400 where store.isBusy { try await Task.sleep(for: .milliseconds(2)) }
        #expect(store.empty.contains(badKey) && store.cells[badKey] == nil && store.bytes == bytesBefore)

        // 4. Calling `clear(gpu)` while `putAsync` is in flight drops the stale result cleanly.
        let key2 = TileKey(cell.level, Int(cell.key.x) + 2, Int(cell.key.y))
        store.putAsync(key2, blob, gpu, now: { 3.0 }, onFull: {}) {}
        store.clear(gpu)
        for _ in 0 ..< 400 where store.isBusy { try await Task.sleep(for: .milliseconds(2)) }
        #expect(store.cells[key2] == nil && store.bytes == 0)
    }

    /// `GroundMaker.cacheVersion` invalidates when `GroundDrawing.drawVersion` bumps (e.g. cableway lines removed from 3D ground pages).
    @Test func groundMakerDrawVersionInvalidatesCache() {
        let v1 = GroundMaker.cacheVersion(drawVersion: 1, look: 2, styleHash: 42, bridgeFingerprint: 0, build: "1.0-1")
        let v2 = GroundMaker.cacheVersion(drawVersion: 2, look: 2, styleHash: 42, bridgeFingerprint: 0, build: "1.0-1")
        #expect(v1 != v2, "bumping GroundDrawing.drawVersion must invalidate ground-page cache")
    }

    /// When more pages come than there are buffers for, as while the chip is behind, they are shown and not kept on the disk: no memory is taken for them.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice().map(GroundASTC.isSupported) == true,
        "no GPU with hardware ASTC support"
    )) @MainActor func pagesBeyondTheBuffersAreShownOnly() throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device)),
            maker = GroundMaker()
        try #require(maker.build(gpu, astc: true))
        let idle = maker.idleASTCBuffers,
            own = try (0 ..< idle).map { _ in try #require(maker.takeASTCBuffer(toKeep: true)) }
        #expect(idle > 6 && own.allSatisfy { $0.isKept } && Set(own.map { ObjectIdentifier($0.buffer) })
            .count == idle && maker.idleASTCBuffers == 0)
        let more = try (0 ..< 40).map { try #require(maker.takeASTCBuffer(toKeep: $0 % 2 == 0)) }
        #expect(
            more.allSatisfy { !$0.isKept } && Set(more.map { ObjectIdentifier($0.buffer) }).count == 1,
            "\(Set(more.map { ObjectIdentifier($0.buffer) }).count) buffers"
        )
        maker.recycleASTCBuffer(.init(buffer: own[0].buffer))
        #expect(
            maker.takeASTCBuffer(toKeep: false)?.isKept == false && maker.idleASTCBuffers == 1,
            "one that is not kept takes none"
        )
        #expect(maker.takeASTCBuffer(toKeep: true)?.isKept == true)
    }

    /// A page of the ground (BGRA) as the graphics chip reads it back once it has been encoded.
    /// - Parameter tamper: may change what the encoder wrote
    @MainActor private static func astcRoundTrip(
        _ page: [UInt8],
        _ gpu: WorldGPU,
        _ encoder: GroundASTC,
        tamper: (UnsafeMutablePointer<UInt8>) -> Void = { _ in }
    ) async throws -> [UInt8] {
        let device = gpu.device, n = GroundPages.full, queue = try #require(device.makeCommandQueue())
        let from = try #require(device.makeBuffer(bytes: page, length: page.count, options: .storageModeShared))
        let encoded = try #require(device.makeBuffer(length: GroundASTC.pageBytes, options: .storageModeShared)),
            out = try #require(device.makeBuffer(
                length: page.count,
                options: .storageModeShared
            ))
        let d = MTLTextureDescriptor()
        (d.textureType, d.pixelFormat, d.usage, d.storageMode) = (.type2DArray, .astc_4x4_ldr, .shaderRead, .private)
        (d.width, d.height, d.arrayLength, d.mipmapLevelCount) = (n, n, 1, 4)
        let texture = try #require(device.makeTexture(descriptor: d))
        let library = try await device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        kernel void readPage(texture2d_array<float, access::sample> page [[texture(0)]], device uchar4* out [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
            constexpr sampler s(filter::nearest, coord::pixel);
            if (at.x < page.get_width() && at.y < page.get_height()) out[at.y * page.get_width() + at.x] = uchar4(clamp(round(page.sample(s, float2(at) + 0.5, 0, level(0)).bgra * 255.0), 0.0, 255.0));
        }
        """, options: nil)
        let reader = try await device
            .makeComputePipelineState(function: try #require(library.makeFunction(name: "readPage")))

        let first = try #require(queue.makeCommandBuffer()), up = try #require(first.makeBlitCommandEncoder())
        up.copy(
            from: from,
            sourceOffset: 0,
            sourceBytesPerRow: n * 4,
            sourceBytesPerImage: n * n * 4,
            sourceSize: MTLSize(width: n, height: n, depth: 1),
            to: encoder.scratch,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
        )
        up.generateMipmaps(for: encoder.scratch)
        up.endEncoding()
        encoder.encode(into: encoded, commands: first)
        first.commit()
        await first.completed()
        tamper(encoded.contents().bindMemory(to: UInt8.self, capacity: GroundASTC.pageBytes))

        let second = try #require(queue.makeCommandBuffer()), over = try #require(second.makeBlitCommandEncoder())
        GroundASTC.blit(encoded, to: texture, layer: 0, encoder: over)
        over.endEncoding()
        let read = try #require(second.makeComputeCommandEncoder())
        read.setComputePipelineState(reader)
        read.setTexture(texture, index: 0)
        read.setBuffer(out, offset: 0, index: 0)
        read.dispatchThreadgroups(
            MTLSize(width: (n + 7) / 8, height: (n + 7) / 8, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)
        )
        read.endEncoding()
        second.commit()
        await second.completed()
        try #require(first.status == .completed && second.status == .completed)
        return [UInt8](UnsafeBufferPointer(
            start: out.contents().bindMemory(to: UInt8.self, capacity: page.count),
            count: page.count
        ))
    }

    /// All a block can say is read back as it was meant: every one of the 7776 ways five weights are packed into 13 bits, at each of the three places it can have, two colours of any kind to the last bit,
    /// and, where the water's share goes its own way, each of the 243 ways of its five weights at each of the six places.
    /// (Pictures alone do not tell: with one wrong bit in an entry of the encoder's table 23 of 24 times the page of `groundASTCRoundTripQualityAndExpandedPool` still looks right.)
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice().map(GroundASTC.isSupported) == true,
        "no GPU with hardware ASTC support"
    )) @MainActor func everyBlockComesBackAsItWasMeant() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device)),
            encoder = try #require(await GroundASTC.build(gpu))
        let n = GroundPages.full, side = n / 4, packed = 6 * 6 * 6 * 6 * 6, two = 2 * packed, apart = two + 512,
            steps = [
                0,
                12,
                25,
                39,
                52,
                64
            ]
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func some(_ k: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+
                1_442_695_040_888_963_407; return Int((state >> 33) % UInt64(k))
        }
        func five(_ i: Int) -> [Int] {
            [i % 6, i / 6 % 6, i / 36 % 6, i / 216 % 6, i / 1296 % 6]
        }
        // Each point of a block lies on the line between two colours, exactly at one of the six steps there are; both ends are in it. (In the last blocks the share has its own three steps.)
        var page = [UInt8](repeating: 0, count: n * n * 4)
        for i in 0 ..< side * side {
            var from = SIMD4<Int>.zero, to = from, step: [Int], share: [Int]?
            for c in 0 ..< 3 { from[c] = some(97); to[c] = 159 + some(97) }
            if i < two {
                (from.w, to.w) = ([0, 0, 255, 255][i % 4], [0, 255, 0, 255][i % 4])
                let j = i % packed, own = five(j), other = five((j * 5 + 7) % packed), ends = [0, 5] + own[1 ... 3]
                step = (i < packed ? own + other + ends : ends + other + own) + [i % 6]
            } else if i >= apart {
                // (Colours that seven bits can say.)
                for c in 0 ..< 3 {
                    let a = some(48), b = 80 + some(48)
                    from[c] = (a << 1) | (a >> 6)
                    to[c] = (b << 1) | (b >> 6)
                }
                (from.w, to.w) = i % 2 == 0 ? (255, 0) : (0, 255)
                let j = i - apart
                var weights: [Int] = []
                for (g, m) in [1, 5, 7, 11, 13, 17].enumerated() {
                    let k: Int = (j * m + j / 243 * g + g * 29) % 243
                    weights += [k % 3, k / 3 % 3, k / 9 % 3, k / 27 % 3, k / 81]
                }
                weights += [j % 3, j / 3 % 3]
                let middle = [0, 3, 5]
                step = (0 ..< 16).map { middle[weights[2 * $0]] }
                share = (0 ..< 16).map { weights[2 * $0 + 1] * 32 }
            } else {
                (from.w, to.w) = (some(256), some(256))
                for c in 0 ..< 3 { from[c] = some(256); to[c] = some(256) }
                step = [0, 5] + (0 ..< 14).map { _ in 5 * some(2) }
            }
            for k in 0 ..< 16 {
                let line = share != nil && step[k] == 3 ? 32 : steps[step[k]]
                let row = i / side * 4 + k / 4, column = i % side * 4 + k % 4, at = (row * n + column) * 4
                for (c, place) in [2, 1, 0, 3].enumerated() {
                    let w: Int = c == 3 ? (share?[k] ?? line) : line
                    page[at + place] = UInt8((from[c] * (64 - w) + to[c] * w + 32) / 64)
                }
            }
        }
        /// How far off the worst point of each block is.
        func off(_ back: [UInt8]) -> [Int] {
            (0 ..< side * side).map { i in
                var most = 0
                for y in 0 ..<
                    4
                { for x in 0 ..< 16 { let at = (i / side * 4 + y) * n * 4 + i % side * 16 + x; most = max(
                    most,
                    abs(Int(back[at]) - Int(page[at]))
                ) } }
                return most
            }
        }
        let error = off(try await Self.astcRoundTrip(page, gpu, encoder)), steppy = error[..<two].max() ?? 0,
            plain = error[two ..< apart].max() ?? 0, own = error[apart...].max() ?? 0
        #expect(
            steppy <= 2,
            "a wrong weight is off by 48 at least: \(error[..<two].count { $0 > 2 }) blocks, the worst by \(steppy)"
        )
        #expect(
            plain == 0,
            "two colours are not kept as they are: \(error[two ..< apart].count { $0 > 0 }) blocks, the worst by \(plain)"
        )
        #expect(
            own <= 2,
            "a share with steps of its own is lost, or bends the colours: \(error[apart...].count { $0 > 2 }) blocks, the worst by \(own)"
        )
        // And it is seen when one bit of a block is another one, whichever: one in each of 512 blocks of the one kind and 1024 of the other.
        let bent = off(try await Self.astcRoundTrip(page, gpu, encoder) { bytes in
            for i in two ..< apart + 1024 { bytes[i * 16 + i % 128 / 8] ^= 1 << (i % 8) }
        })
        func unseen(_ blocks: Range<Int>) -> [Int] {
            (0 ..< 128).filter { bit in
                blocks.allSatisfy { $0 % 128 != bit || bent[$0] <= error[$0] }
            }
        }
        #expect(
            unseen(two ..< apart) == Array(81 ... 85),
            "these bits may be wrong and nobody sees it, and only the five between the colours and the weights say nothing: \(unseen(two ..< apart))"
        )
        #expect(
            unseen(apart ..< apart + 1024) == [73],
            "the same for the blocks with two weights a point, where only one says nothing: \(unseen(apart ..< apart + 1024))"
        )
    }

    /// Hardware Metal round-trip verification for `GroundASTC` 4×4 RGBA encoding + 4× VRAM page pool expansion.
    /// Decodes through Metal's hardware sampler; skips cleanly when no ASTC GPU is available.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice().map(GroundASTC.isSupported) == true,
        "no GPU with hardware ASTC support"
    )) @MainActor func groundASTCRoundTripQualityAndExpandedPool() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let picture = GroundPicture(memory: 48 << 20)
        try await picture.build(gpu)
        let encoder = try #require(await GroundASTC.build(gpu))
        #expect(
            picture.isASTC && picture.pages.layers.count >= 130,
            "48 MB ASTC pool must hold >= 130 pages (got \(picture.pages.layers.count))"
        )
        #expect(GroundASTC.pageBytes == GroundPages.astcBytes && GroundASTC.pageBytes == 370_528)

        // Build a 528×528 BGRA8 synthetic ground page containing:
        //  - Solid map background (#F8F8F8, alpha=0) and solid water (#B8D8F0, alpha=255) -> Void-Extent bit-exact!
        //  - Anti-aliased shoreline ramp (land -> water RGBA transition)
        //  - Explicit 16-step grayscale ramp block (0, 17, 34, ..., 255) at (260..<264, 260..<264) to verify Khronos 6-level weight encoding order
        //  - Crisp thin dark road lines + smooth color gradient across multiple 4×4 blocks
        let n = GroundPages.full
        var srcBGRA = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0 ..< n {
            for x in 0 ..< n {
                let r: UInt8, g: UInt8, b: UInt8, a: UInt8
                if x < 128 && y < 128 {
                    // Solid flat map background (must decode bit-exact!)
                    (r, g, b, a) = (0xF8, 0xF8, 0xF8, 0x00)
                } else if x >= 128 && x < 256 && y < 128 {
                    // Solid water (must decode bit-exact including alpha = 255!)
                    (r, g, b, a) = (0xB8, 0xD8, 0xF0, 0xFF)
                } else if x >= 260 && x < 264 && y >= 260 && y < 264 {
                    // Exact 16-step grayscale ramp 0, 17, 34, ..., 255 across one 4×4 ASTC block.
                    let step = UInt8(((y - 260) * 4 + (x - 260)) * 17)
                    (r, g, b, a) = (step, step, step, 0xFF)
                } else if y >= 128 && y < 256 {
                    // Anti-aliased water shoreline + crisp road stripes
                    let t = min(1.0, max(0.0, Double(x - 100) / 16.0))
                    r = UInt8((0xF8 as Double) * (1 - t) + (0xB8 as Double) * t)
                    g = UInt8((0xF8 as Double) * (1 - t) + (0xD8 as Double) * t)
                    b = UInt8((0xF8 as Double) * (1 - t) + (0xF0 as Double) * t)
                    a = UInt8((255.0 * t).rounded())
                } else {
                    // Smooth 2D gradient + thin road every 17 px
                    let road = (x % 17 == 0) || (y % 23 == 0)
                    r = road ? 80 : UInt8(min(255, 60 + x * 180 / n))
                    g = road ? 82 : UInt8(min(255, 80 + y * 150 / n))
                    b = road ? 85 : UInt8(min(255, 100 + ((x + y) * 120) / (2 * n)))
                    a = 0
                }
                let idx = (y * n + x) * 4
                srcBGRA[idx] = b; srcBGRA[idx + 1] = g; srcBGRA[idx + 2] = r; srcBGRA[idx + 3] = a
            }
        }

        let decoded = try await Self.astcRoundTrip(srcBGRA, gpu, encoder)
        // Verify solid background & solid water regions are 100% bit-exact (0/255 error across B, G, R, A).
        var maxSolidErr = 0, maxWaterAlphaErr = 0
        var sumSqErr = 0.0
        for y in 0 ..< n {
            for x in 0 ..< n {
                let idx = (y * n + x) * 4
                for c in 0 ..< 4 {
                    let err = abs(Int(decoded[idx + c]) - Int(srcBGRA[idx + c]))
                    sumSqErr += Double(err * err)
                    if (x < 124 && y < 124) || (x >= 132 && x < 252 && y < 124) {
                        if err > maxSolidErr { maxSolidErr = err }
                    }
                    if c == 3, y >= 128 && y < 256, err > maxWaterAlphaErr {
                        maxWaterAlphaErr = err
                    }
                }
            }
        }
        let mse = sumSqErr / Double(n * n * 4)
        let psnr = mse > 0 ? 10.0 * log10((255.0 * 255.0) / mse) : 99.0
        // Verify the 16-step grayscale ramp block (260..<264, 260..<264) decodes monotonically in ascending order through the hardware ASTC sampler.
        var rampDecoded: [Int] = []
        var maxRampErr = 0
        for dy in 0 ..< 4 {
            for dx in 0 ..< 4 {
                let idx = ((260 + dy) * n + (260 + dx)) * 4
                let v = Int(decoded[idx])
                let expected = (dy * 4 + dx) * 17
                rampDecoded.append(v)
                maxRampErr = max(maxRampErr, abs(v - expected))
            }
        }
        let rampMonotonic = (0 ..< 15).allSatisfy { rampDecoded[$0] <= rampDecoded[$0 + 1] }
        #expect(
            rampMonotonic,
            "ASTC 6-level ramp block must decode monotonically through hardware sampler (got \(rampDecoded))"
        )
        #expect(
            maxRampErr <= 25,
            "ASTC 6-level ramp error must stay within 6-level quantization (got maxErr=\(maxRampErr), ramp=\(rampDecoded))"
        )
        #expect(
            maxSolidErr == 0,
            "Void-Extent solid background & water blocks must decode bit-exact (maxErr=\(maxSolidErr))"
        )
        #expect(maxWaterAlphaErr <= 4, "water shoreline alpha error must stay tiny (got \(maxWaterAlphaErr)/255)")
        #expect(psnr > 42.0, "ASTC 4×4 ground page PSNR must exceed 42 dB (got \(String(format: "%.1f", psnr)) dB)")
    }

    /// Whatever the machine, decodes leave Swift's tasks a thread, and there is always one of them. With a decode on every thread nothing else goes on, not even what is to end them: `whatIsFoundBetweenTheLanesIsLoaded` stood
    /// for 40 minutes on a Mac of 3 cores, and never ended on one of 4. (A single core has no thread to leave: there it is one decode at a time.)
    @Test(arguments: 1 ... 24) func decodesNeverTakeTheLastThread(cores: Int) async throws {
        let s = DecodePool.sizing(cores: cores), pool = DecodePool(total: s.total, maxSlow: s.maxSlow)
        // (the pool itself does not make more of it)
        #expect(
            pool.total == s.total && pool.maxSlow == s.maxSlow,
            "\(cores) cores: \(s), but \(pool.total) and \(pool.maxSlow)"
        )
        #expect(pool.total >= 1 && pool.maxSlow >= 1, "\(cores) cores: nothing would ever be decoded")
        #expect(pool.total <= max(1, cores - 1), "\(cores) cores: \(pool.total) decodes leave no thread")
        #expect(pool.total == 1 || pool.maxSlow < pool.total, "\(cores) cores: no slot is left for the fast ones")

        // Both kinds get through, never more at once than that.
        let now = OSAllocatedUnfairLock(initialState: (all: 0, slow: 0, most: 0, mostSlow: 0, done: 0))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0 ..< (pool.total * 4) {
                let isSlow = n % 2 == 0
                group.addTask {
                    try await pool.run(rank: Float(n), isSlow: isSlow) {
                        now
                            .withLock {
                                $0.all += 1; $0.slow += isSlow ? 1 : 0; $0.most = max($0.most, $0.all); $0
                                    .mostSlow = max(
                                        $0.mostSlow,
                                        $0.slow
                                    )
                            }
                        try await Task.sleep(for: .milliseconds(2))
                        now.withLock { $0.all -= 1; $0.slow -= isSlow ? 1 : 0; $0.done += 1 }
                    }
                }
            }
            try await group.waitForAll()
        }
        let end = now.withLock { $0 }
        #expect(
            end.done == pool.total * 4 && end.most <= pool.total && end.mostSlow <= pool.maxSlow,
            "\(cores) cores: \(end)"
        )
    }

    /// `DecodePool` sizes cleanly across 3/4/6/8 cores, bursts fast decodes across all `total` slots, caps slow decodes at `maxSlow`, and never blocks a fast decode behind running slow decodes.
    @Test func decodePoolReservesFastSlotsAndBurstsAcrossCores() async throws {
        let s3 = DecodePool.sizing(cores: 3)
        let s6 = DecodePool.sizing(cores: 6)
        let s8 = DecodePool.sizing(cores: 8)
        #expect(s3.total == 2 && s3.maxSlow == 1)
        #expect(s6.total == 5 && s6.maxSlow == 4)
        #expect(s8.total == 6 && s8.maxSlow == 4)

        let pool = DecodePool(total: 3, maxSlow: 2)
        let activeSlow = OSAllocatedUnfairLock(initialState: 0)
        let peakSlow = OSAllocatedUnfairLock(initialState: 0)
        let release = OSAllocatedUnfairLock(initialState: false)
        let slowStarted = OSAllocatedUnfairLock(initialState: 0)

        // Start 3 slow tasks: only `maxSlow = 2` may enter concurrently, leaving 1 fast slot reserved.
        var slowTasks: [Task<Void, Error>] = []
        for i in 0 ..< 3 {
            slowTasks.append(Task {
                try await pool.run(rank: Float(i), isSlow: true) {
                    let cur = activeSlow.withLock { v -> Int in v += 1; return v }
                    peakSlow.withLock { if cur > $0 { $0 = cur } }
                    slowStarted.withLock { $0 += 1 }
                    while !release.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) }
                    activeSlow.withLock { $0 -= 1 }
                }
            })
        }
        for _ in 0 ..< 200 where slowStarted.withLock({ $0 }) < 2 { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(15))
        #expect(peakSlow.withLock { $0 } == 2, "slow tasks must never exceed maxSlow (2)")

        // While 2 slow tasks occupy `maxSlow` and a 3rd slow task waits, a fast task MUST run immediately without waiting for slow tasks to finish!
        let fastDone = OSAllocatedUnfairLock(initialState: false)
        try await pool.run(rank: 100, isSlow: false) {
            fastDone.withLock { $0 = true }
        }
        #expect(
            fastDone.withLock { $0 },
            "fast decode must enter the reserved slot immediately even while slow tasks saturate maxSlow"
        )

        release.withLock { $0 = true }
        for t in slowTasks { try await t.value }
        #expect(slowStarted.withLock { $0 } == 3)
    }

    /// Fast decodes go first, but not without end: on a long flight one of them is always waiting, and no house would ever come. After eight of them one slow decode goes in, and never two at once.
    @Test func aSlowDecodeHasItsTurnAmongFastOnes() async throws {
        // One at a time, all waiting: so the order is told.
        let one = DecodePool(total: 1, maxSlow: 1), isHeld = OSAllocatedUnfairLock(initialState: true),
            order = OSAllocatedUnfairLock(initialState: [Bool]())
        /// Until so many wait.
        func wait(_ pool: DecodePool, fast: Int, slow: Int) async throws {
            for _ in 0 ..< 2000 {
                let n = await pool.waits
                if n.fast == fast, n.slow == slow { return }
                try await Task.sleep(for: .milliseconds(2))
            }
            Issue.record("they do not wait")
        }
        let places = OSAllocatedUnfairLock(initialState: 0)
        let holder = Task {
            try await one
                .run(rank: -1) {
                    places.withLock { $0 += 1 }; while isHeld
                        .withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) }
                }
        }
        defer { isHeld.withLock { $0 = false } }
        for _ in 0 ..< 2000 where places.withLock({ $0 }) < 1 { try await Task.sleep(for: .milliseconds(2)) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0 ..< 43 {
                let isSlow = n >= 40
                group
                    .addTask {
                        try await one.run(rank: Float(n), isSlow: isSlow) { order.withLock { $0.append(isSlow) } }
                    }
            }
            try await wait(one, fast: 40, slow: 3)
            isHeld.withLock { $0 = false }
            try await group.waitForAll()
        }
        try await holder.value
        let went = order.withLock { $0 }, slow = went.indices.filter { went[$0] }
        #expect(slow == [8, 17, 26], "the slow ones had their turn as \(slow) of 43")

        // With several places: what is due takes one of them, however long it is at it, and the others are the fast ones' as long as there are any.
        let pool = DecodePool(total: 3, maxSlow: 2), holds = OSAllocatedUnfairLock(initialState: true),
            at = OSAllocatedUnfairLock(initialState: (
                fast: 0,
                slow: 0,
                most: 0
            ))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0 ..<
                3
            {
                group
                    .addTask {
                        try await pool
                            .run(rank: Float(n)) {
                                places.withLock { $0 += 1 }; while holds
                                    .withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) }
                            }
                    }
            }
            for _ in 0 ..< 2000 where places.withLock({ $0 }) < 4 { try await Task.sleep(for: .milliseconds(2)) }
            for n in 0 ..< 43 {
                let isSlow = n >= 40
                group.addTask {
                    try await pool.run(rank: Float(n), isSlow: isSlow) {
                        if isSlow {
                            at.withLock { $0.slow += 1 }
                            // (as long as any fast one is left; not without end, should the slow ones have all the places)
                            for _ in 0 ..< 1000
                                where at.withLock({ $0.fast }) < 40 { try await Task.sleep(for: .milliseconds(2)) }
                        } else { at.withLock { $0.most = max($0.most, $0.slow); $0.fast += 1 } }
                    }
                }
            }
            try await wait(pool, fast: 40, slow: 3)
            holds.withLock { $0 = false }
            try await group.waitForAll()
        }
        let end = at.withLock { $0 }
        #expect(end.fast == 40 && end.slow == 3 && end.most == 1, "\(end)")
    }

    /// `WorldPrefetch.Motion` returns nil at rest and extrapolates `0.5 s` ahead during a pan into `BuildingChoice` at `>= offscreenRank`.
    @Test func worldPrefetchMotionLookAhead() {
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let anchor = LocalFrame(zurich)
        let cam0 = MapCamera(middle: zurich, zoom: 15.5, pitch: 50, bearing: 0, size: CGSize(width: 402, height: 874))
        var motion = WorldPrefetch.Motion()

        // Stationary frames -> no look-ahead point (zero speculative requests at rest).
        let f0 = WorldFrame(cam0, anchor: anchor, shift: 408, rise: 1, time: 1.0)
        let f1 = WorldFrame(cam0, anchor: anchor, shift: 408, rise: 1, time: 1.1)
        #expect(motion.lookAhead(for: f0) == nil)
        #expect(motion.lookAhead(for: f1) == nil)

        // Panning north at ~400 m/s for 0.1 s -> look-ahead point shifts further north.
        let north = anchor.place(anchor.metres(zurich) + SIMD2(0, 40))
        let f2 = WorldFrame(
            MapCamera(middle: north, zoom: 15.5, pitch: 50, bearing: 0, size: CGSize(width: 402, height: 874)),
            anchor: anchor,
            shift: 408,
            rise: 1,
            time: 1.2
        )
        let ahead = motion.lookAhead(for: f2)
        #expect(
            ahead != nil && ahead!.latitude > north.latitude,
            "panning north must extrapolate look-ahead north of current middle"
        )

        // `BuildingChoice.wishes` with `lookAhead` adds off-screen cells strictly at `>= TileQueue.offscreenRank`.
        let sets = BuildingSets.last().sets
        let baseWishes = BuildingChoice.wishes(
            f2,
            sets,
            .init(),
            reach: 3000,
            land: 408,
            heights: { _, _, _, _ in (408, 408) },
            isKnown: { _ in false }
        )
        let farSide = anchor.place(anchor.metres(north) + SIMD2(900, 0))
        let aheadWishes = BuildingChoice.wishes(
            f2,
            sets,
            .init(),
            reach: 3000,
            land: 408,
            heights: { _, _, _, _ in (408, 408) },
            lookAhead: farSide,
            isKnown: { _ in false }
        )
        let baseKeys = Set(baseWishes.map(\.key))
        let added = aheadWishes.filter { !baseKeys.contains($0.key) }
        #expect(
            !added.isEmpty && added.allSatisfy { $0.rank >= TileQueue.offscreenRank },
            "look-ahead cells must stay strictly behind visible work"
        )
    }

    /// Bundled `ground-overview.bin` (`z6..z8` swisstopo `base.vt`) bridges cold starts offline, validates corrupt headers safely, and never replaces or overwrites a newer tile on disk.
    @Test @MainActor func groundOverviewBridgesColdStartWithoutReplacingDiskTiles() async throws {
        // 1. Bounds/corruption checks reject bad magic, truncated table, out-of-range offsets.
        #expect(GroundOverview(Data()) == nil)
        #expect(GroundOverview(Data("XXXX\u{01}\0\0\0".utf8)) == nil)
        var bad = Data("SNGO".utf8)
        func put32(_ v: UInt32) {
            var x = v.littleEndian; withUnsafeBytes(of: &x) { bad.append(contentsOf: $0) }
        }
        put32(1); put32(6); put32(33); put32(22); put32(28); put32(9999)
        #expect(GroundOverview(bad) == nil)

        // 2. Real bundled `ground-overview.bin` loads `z6 (6,33,22)` offline with 0 network calls and does not write into `TileShelf`.
        let file = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map/ground-overview.bin")
        let overview = try #require(GroundOverview(try Data(contentsOf: file, options: .alwaysMapped)))
        let z6 = TileKey(6, 33, 22)
        #expect(overview.contains(z6))
        let z6Data = try #require(overview.tile(z6))
        #expect(!z6Data.isEmpty)

        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-ov-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let netCount = OSAllocatedUnfairLock(initialState: 0)
        let feed = TileFeed(
            folder: folder,
            fetch: { _ in netCount.withLock { $0 += 1 }; throw URLError(.notConnectedToInternet) }
        )
        var got: TileBlob?
        let src = feed.add(VectorSource(name: "base", isGround: true, overview: overview)) { _, blob in got = blob }
        feed.want(src, [TileQueue.Wish(key: z6, rank: 1)])
        for _ in 0 ..< 200 where got == nil {
            feed.deliver()
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(
            got != nil && netCount.withLock { $0 } == 0,
            "bundled z6 base tile must serve offline with 0 network requests"
        )
        feed.flushShelves()
        // Bundled fallback must NOT write into the disk shelf.
        let diskShelf = TileShelf(folder: folder, name: "base", version: 3, limit: 40_000_000)
        #expect(diskShelf.read(z6) == nil, "bundled overview must never write itself into TileShelf")

        // 3. A newer tile already on disk MUST take precedence over the bundled overview!
        var w = TileBlob.Writer()
        let sentinel: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF]
        w.add(sentinel)
        diskShelf.write(z6, try w.blob())
        var gotDisk: TileBlob?
        let feed2 = TileFeed(folder: folder, fetch: { _ in throw URLError(.notConnectedToInternet) })
        let src2 = feed2
            .add(VectorSource(name: "base", isGround: true, overview: overview)) { _, blob in gotDisk = blob }
        feed2.want(src2, [TileQueue.Wish(key: z6, rank: 1)])
        for _ in 0 ..< 200 where gotDisk == nil {
            feed2.deliver()
            try await Task.sleep(for: .milliseconds(5))
        }
        let diskBytes = try #require(gotDisk).read(0, as: UInt8.self) { Array($0) }
        #expect(diskBytes == sentinel, "newer tile on disk must always win over bundled ground-overview.bin")
        feed.rest(); feed2.rest()
    }

    /// `NamePart` pre-warms the 3 core `0-255` swisstopo glyph ranges at low priority on Frame 1 (kept on disk, never bundled) and skips speculative pre-warm in Low Data Mode.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func namePartPrewarmsCoreGlyphRangesBehindBaseAndSkipsLowData() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 50, bearing: 0, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1.0)

        // 1. Normal mode: Frame 1 immediately queues the 3 core `0-255` font ranges even before any `base` tile arrives.
        let requested = OSAllocatedUnfairLock(initialState: Set<String>())
        let folder = FileManager.default.temporaryDirectory.appending(path: "glyph-warm-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(folder: folder, fetch: { url in
            if url.path.contains("/fonts/") { requested.withLock { _ = $0.insert(url.path) } }
            return (Data(), 404)
        })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let part = NamePart()
        try await part.build(gpu)
        _ = part.prepare(frame, ctx)
        for _ in 0 ..< 200 where requested.withLock({ $0.count }) < NamePart.coreGlyphs.count {
            feed.deliver()
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(
            requested.withLock { $0.count } == NamePart.coreGlyphs.count,
            "Frame 1 must pre-warm all \(NamePart.coreGlyphs.count) core 0-255 glyph ranges"
        )
        feed.rest()

        // 2. Low Data Mode (`isConstrained = true`): must NOT speculatively pre-warm fonts before labels ask.
        let leanRequested = OSAllocatedUnfairLock(initialState: Set<String>())
        let leanFolder = FileManager.default.temporaryDirectory.appending(path: "glyph-warm-lean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: leanFolder) }
        let leanFeed = TileFeed(folder: leanFolder, fetch: { url in
            if url.path.contains("/fonts/") { leanRequested.withLock { _ = $0.insert(url.path) } }
            return (Data(), 404)
        })
        leanFeed.isConstrained = true
        let leanCtx = WorldContext(gpu: gpu, feed: leanFeed)
        leanCtx.lean = true
        let leanPart = NamePart()
        try await leanPart.build(gpu)
        _ = leanPart.prepare(frame, leanCtx)
        try await Task.sleep(for: .milliseconds(40))
        #expect(leanRequested.withLock { $0.isEmpty }, "Low Data Mode must not speculatively pre-warm font ranges")
        leanFeed.rest()

        // 3. Review Point 12: switching Low Data Mode ON during warm-up immediately cancels in-flight speculative glyph loads.
        let midStarted = OSAllocatedUnfairLock(initialState: 0)
        let midCancelled = OSAllocatedUnfairLock(initialState: 0)
        let midFolder = FileManager.default.temporaryDirectory.appending(path: "glyph-warm-mid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: midFolder) }
        let midFeed = TileFeed(folder: midFolder, fetch: { url in
            if url.path.contains("/fonts/") {
                midStarted.withLock { $0 += 1 }
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    midCancelled.withLock { $0 += 1 }
                    throw error
                }
            }
            return (Data(), 404)
        })
        let midCtx = WorldContext(gpu: gpu, feed: midFeed)
        let midPart = NamePart()
        try await midPart.build(gpu)
        _ = midPart.prepare(frame, midCtx)
        for _ in 0 ..< 200 where midStarted.withLock({ $0 }) < NamePart.coreGlyphs.count {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(midStarted.withLock({ $0 }) == NamePart.coreGlyphs.count)
        midCtx.lean = true
        _ = midPart.prepare(frame, midCtx)
        for _ in 0 ..< 200 where midCancelled.withLock({ $0 }) < NamePart.coreGlyphs.count {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(
            midCancelled.withLock({ $0 }) == NamePart.coreGlyphs.count,
            "enabling Low Data Mode during warm-up must cancel all speculative glyph loads"
        )
        midFeed.rest()
    }

    /// Progressive `base`-before-`relief` drawing: ranks `relief` behind `base`, paints bare pages on a still map as soon as `base` arrives (without caching the interim page to disk), never paints twice while moving, and upgrades to the full `base + relief` page once `relief` arrives.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func groundPictureDrawsBaseBeforeReliefOnStillBarePagesAndNeverDoublesWhileMoving() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "base-before-relief-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let minimalPbf = Data([0x1a, 0x0b, 0x0a, 0x09]) + Data("landcover".utf8)
        let releaseRelief = OSAllocatedUnfairLock(initialState: false)
        let feed = TileFeed(folder: folder, fetch: { url in
            if url.path.contains("relief.vt") {
                while !releaseRelief.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            }
            return (minimalPbf, 200)
        })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let store = LandStore()
        let picture = GroundPicture(memory: 64 << 20)
        try await picture.build(gpu)
        picture.configure(styleHashes: await GroundMaker.resolvedStyleHashes())
        picture.copyPrepBudget = 1.0
        picture.fixedBatchLimit = 6

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let anchor = LocalFrame(bern)
        let cam0 = MapCamera(middle: bern, zoom: 15.5, pitch: 50, bearing: 90, size: CGSize(width: 402, height: 874))
        let f0 = WorldFrame(cam0, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 1.0)
        // Seed initial camera pose before starting motion.
        let cmd0 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd0)
        _ = picture.prepare(f0, ctx, store, isBusy: false)
        cmd0.commit(); await cmd0.completed()

        // 1. While the map is moving (different camera every frame) and `relief` is held back: NO page may be painted interim.
        var camStill = cam0
        for i in 0 ..< 15 {
            feed.deliver()
            let camMove = MapCamera(
                middle: CLLocationCoordinate2D(latitude: bern.latitude + Double(i + 1) * 0.002,
                                               longitude: bern.longitude),
                zoom: 15.5,
                pitch: 50,
                bearing: 90,
                size: CGSize(width: 402, height: 874)
            )
            camStill = camMove
            let fm = WorldFrame(
                camMove,
                anchor: anchor,
                shift: 540,
                rise: 1,
                scale: 3,
                time: 1.0 + Double(i + 1) * 0.02
            )
            ctx.begin()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(fm, ctx, store, isBusy: false)
            picture.before(cmd, fm, ctx)
            cmd.commit(); await cmd.completed()
            try await Task.sleep(for: .milliseconds(5))
        }
        let nonRootPaintedWhileMoving = picture.pages.layers.compactMap { $0 }
            .filter { $0.born != nil && $0.key.level >= 10 }
        #expect(
            nonRootPaintedWhileMoving.isEmpty,
            "moving camera must never draw interim base-only pages before relief arrives"
        )
        // Second-review fix: the final moving frame with bare ground MUST schedule a short wake-up without needing external frames.
        #expect(picture.pages.bare > 0, "bare pages must remain after moving with relief held back")
        #expect(
            ctx.pause != nil && ctx.pause! <= 0.1,
            "moving frame with bare ground must schedule a short wake-up so the next still frame paints base (pause=\(String(describing: ctx.pause)))"
        )

        // 2. Camera comes to rest at `camStill` while `relief` is still held back: bare pages paint immediately with `base` only, clearing `isBare` and reaching `isReady` while `isWhole` stays false and nothing interim is written to disk!
        for i in 0 ..< 400 {
            feed.deliver()
            let fs = WorldFrame(camStill, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 3.0 + Double(i) * 0.02)
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(fs, ctx, store, isBusy: false)
            picture.before(cmd, fs, ctx)
            cmd.commit(); await cmd.completed()
            if !picture.isBare && picture.isReady { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(
            !picture.isBare && picture.isReady,
            "still bare pages must paint immediately from base before relief arrives (bare=\(picture.pages.bare), lacking=\(picture.pages.lacking), wanted=\(picture.pages.wanted), interim=\(picture.pages.interim))"
        )
        #expect(
            !picture.isWhole && picture.pages.interim > 0,
            "isWhole must wait until relief upgrades all interim pages"
        )

        // 2b. Pan back to `cam0` while `relief` is still held back: the moving frame wakes up bare pages, and resting back at `cam0` paints them too!
        ctx.begin()
        let cmdBack = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmdBack)
        let fBackMove = WorldFrame(cam0, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 5.0)
        _ = picture.prepare(fBackMove, ctx, store, isBusy: false)
        picture.before(cmdBack, fBackMove, ctx)
        cmdBack.commit(); await cmdBack.completed()
        #expect(picture.pages.bare > 0, "panning back to cam0 must expose bare pages")
        #expect(
            ctx.pause != nil && ctx.pause! <= 0.1,
            "moving frame back to cam0 with bare ground must schedule wake-up (pause=\(String(describing: ctx.pause)))"
        )
        for i in 0 ..< 400 {
            feed.deliver()
            let fs = WorldFrame(cam0, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 5.1 + Double(i) * 0.02)
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(fs, ctx, store, isBusy: false)
            picture.before(cmd, fs, ctx)
            cmd.commit(); await cmd.completed()
            if !picture.isBare && picture.isReady { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(
            !picture.isBare && picture.isReady,
            "resting back at cam0 must paint bare pages from base before relief arrives"
        )

        // 3. Release `relief`: all interim pages upgrade to final `base + relief`, `interim` drops to 0, and `isWhole` becomes true!
        releaseRelief.withLock { $0 = true }
        for i in 0 ..< 500 {
            feed.deliver()
            let fs = WorldFrame(cam0, anchor: anchor, shift: 540, rise: 1, scale: 3, time: 6.0 + Double(i) * 0.02)
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(fs, ctx, store, isBusy: false)
            picture.before(cmd, fs, ctx)
            cmd.commit(); await cmd.completed()
            if picture.isWhole { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(
            picture.isWhole && picture.pages.interim == 0,
            "once relief arrives all interim pages must upgrade cleanly (missing=\(picture.numbers.missing), interim=\(picture.pages.interim))"
        )
        feed.rest()
    }

    /// Cold-start `BuildingChoice` applies the `crowd` draw-call ceiling (`maxVisible`) before downloading unseen far cells and ranks near (`< nearRank`) buildings strictly ahead of far silhouettes.
    @Test func buildingChoiceAppliesFirstCrowdCapAndRanksNearBeforeFar() {
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let cam = MapCamera(middle: zurich, zoom: 15.5, pitch: 55, bearing: 15, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(zurich), shift: 408, rise: 1, time: 1.0)
        let sets = BuildingSets.last().sets
        let near = TileQueue.rank(away: min(
            2500,
            simd_length(frame.eye - SIMD3(frame.anchor.metres(frame.middle), 0)) * 1.4
        ))

        let uncapped = BuildingChoice.wishes(
            frame,
            sets,
            .init(),
            reach: 7600,
            land: 408,
            heights: { _, _, _, _ in (408, 408) },
            nearRank: near,
            isKnown: { _ in false }
        )
        let uncappedVisible = uncapped.filter { $0.rank < TileQueue.offscreenRank }
        #expect(
            uncappedVisible.count > 80,
            "Zürich must have > 80 visible building cells (got \(uncappedVisible.count))"
        )

        // 1. Near-before-far ranking: every far visible cell (`>= near`) sits behind `near + farRankOffset` while staying strictly ahead of `offscreenRank`.
        let nearVisible = uncappedVisible.filter { $0.rank < near }
        let farVisible = uncappedVisible.filter { $0.rank >= near }
        #expect(!nearVisible.isEmpty && !farVisible.isEmpty)
        #expect(farVisible
            .allSatisfy { $0.rank >= near + BuildingChoice.farRankOffset && $0.rank < TileQueue.offscreenRank })

        // 2. First `crowd` cap (`maxVisible = 80`): cold open caps visible wishes to the 80 nearest cells (preserving all near cells, dropping only the farthest overshoot).
        let capped = BuildingChoice.wishes(
            frame,
            sets,
            .init(),
            reach: 7600,
            land: 408,
            heights: { _, _, _, _ in (408, 408) },
            maxVisible: 80,
            nearRank: near,
            isKnown: { _ in false }
        )
        let cappedVisible = capped.filter { $0.rank < TileQueue.offscreenRank }
        #expect(
            cappedVisible.count <= 80 && cappedVisible.count < uncappedVisible.count,
            "maxVisible=80 must prevent cold-start overshoot (got \(cappedVisible.count) vs \(uncappedVisible.count))"
        )
        // Already-loaded near cells count toward the ceiling without blocking nearer unknown cells.
        let halfLoaded = BuildingChoice.wishes(
            frame,
            sets,
            .init(),
            reach: 7600,
            land: 408,
            heights: { _, _, _, _ in (408, 408) },
            maxVisible: 80,
            knownVisibleDistances: Array(repeating: 100.0, count: 50),
            nearRank: near,
            isKnown: { _ in false }
        )
        let halfVisible = halfLoaded.filter { $0.rank < TileQueue.offscreenRank }
        #expect(
            halfVisible.count <= 30,
            "50 loaded near cells + 80 cap must leave at most 30 unknown visible wishes (got \(halfVisible.count))"
        )
    }

    /// Review Point 7 (Must): `LandPart.isSettled` stays false between asks (`!due`), while `isFull`, and while `store.isEarlyFull`;
    /// and a camera that moves and stops within 0.1 s of the last ask schedules a wake-up (`world.soon`) so fine land is still requested.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func landPartIsSettledAndWakeupBetweenAsksAndWhenFull() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-settled-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let feed = TileFeed(folder: folder, fetch: { _ in
            try await Task.sleep(for: .seconds(5))
            return (Data(), 404)
        })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let part = LandPart()
        // Load z6 + z9 at Bern and Zürich so `store.version` stays unchanged across camera move.
        for place in [bern, zurich] {
            for lvl in [6, 9] {
                let tk = LandGrid.key(lvl, place)
                if part.store.slots[tk] != nil { continue }
                let b = try LandMesh(QuantizedMesh(LandTests.tile(2, low: 400, high: 600) { _, _ in 500 }), tk).blob()
                part.store.put(tk, b, gpu, now: { 0 }) {}
                for _ in 0 ..< 200
                    where part.store.slots[tk]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
            }
        }
        func runPrepare(_ frame: WorldFrame) async throws {
            ctx.begin()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = part.prepare(frame, ctx)
            cmd.commit(); await cmd.completed()
        }

        // 1. First ask at Bern (`t = 10.0`, `due == true`).
        let bernCam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        try await runPrepare(WorldFrame(bernCam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 10.0))
        #expect(!part.isSettled(in: LandGrid.rect(LandGrid.key(9, bern)), feed: feed))

        // 2. Non-`due` frame (`t = 10.03`, < 0.1 s later) after jumping to Zürich and stopping:
        //    `isSettled` MUST be false AND `ctx.pause` MUST be scheduled so the camera wakes up to request Zürich's fine land!
        let zurichCam = MapCamera(
            middle: zurich,
            zoom: 15.5,
            pitch: 55,
            bearing: 15,
            size: CGSize(width: 402, height: 874)
        )
        try await runPrepare(WorldFrame(zurichCam, anchor: LocalFrame(zurich), shift: 410, rise: 1, time: 10.03))
        #expect(
            !part.isSettled(in: LandGrid.rect(LandGrid.key(9, zurich)), feed: feed),
            "isSettled must be false between asks while finer tiles are missing"
        )
        #expect(
            ctx.pause != nil && ctx.pause! <= 0.15,
            "camera stopping within 0.1 s of last ask must schedule a wake-up (ctx.pause=\(String(describing: ctx.pause)))"
        )

        // 2b. Pan within the SAME z10 tile < 0.1 s after a `due` ask at Zürich: must still schedule wake-up even though `wantedAncestors` contains the coarse z10 child!
        try await runPrepare(WorldFrame(zurichCam, anchor: LocalFrame(zurich), shift: 410, rise: 1, time: 10.15))
        let zurichPanned = CLLocationCoordinate2D(
            latitude: zurich.latitude + 0.001,
            longitude: zurich.longitude + 0.001
        )
        #expect(LandGrid.key(10, zurichPanned) == LandGrid.key(10, zurich))
        let zurichPannedCam = MapCamera(
            middle: zurichPanned,
            zoom: 15.5,
            pitch: 55,
            bearing: 15,
            size: CGSize(width: 402, height: 874)
        )
        try await runPrepare(WorldFrame(zurichPannedCam, anchor: LocalFrame(zurich), shift: 410, rise: 1, time: 10.18))
        #expect(
            ctx.pause != nil && ctx.pause! <= 0.15,
            "pan within the same z10 tile < 0.1 s after an ask must schedule a wake-up (ctx.pause=\(String(describing: ctx.pause)))"
        )

        // 3. While `store.isEarlyFull == true` (on a `due` frame), `isSettled` MUST still be false over loaded coarse tiles!
        let z13Base = TileKey(13, 100, 100)
        let orphanBlob = try LandMesh(QuantizedMesh(LandTests.tile(2, low: 400, high: 450) { _, _ in 420 }), z13Base)
            .blob()
        for dx in 0 ..< LandStore.maxEarly {
            part.store.put(TileKey(13, Int(z13Base.x) + dx, Int(z13Base.y)), orphanBlob, gpu, now: { 10.2 }) {}
        }
        #expect(part.store.isEarlyFull)
        try await runPrepare(WorldFrame(zurichCam, anchor: LocalFrame(zurich), shift: 410, rise: 1, time: 10.35))
        #expect(
            !part.isSettled(in: LandGrid.rect(LandGrid.key(9, zurich)), feed: feed),
            "isSettled must stay false while store.isEarlyFull"
        )

        // 4. While `isFull == true` (GPU arena refused a recent terrain tile), `isSettled` MUST still be false!
        part.store.pruneEarly(keeping: [])
        let savedLimit = gpu.arena.limit
        gpu.arena.limit = gpu.arena.held
        var heldSlices: [WorldArena.Slice] = []
        for chunk in [65536, 4096, 256] {
            while let s = gpu.arena.take(chunk) { heldSlices.append(s) }
        }
        let z10Zurich = LandGrid.key(10, zurich)
        let b10 = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 400, high: 500) { _, _ in 410 }), z10Zurich).blob()
        let fullDone = OSAllocatedUnfairLock(initialState: false)
        part.store.put(z10Zurich, b10, gpu, now: { 10.6 }) { fullDone.withLock { $0 = true } }
        for _ in 0 ..< 200 where !fullDone.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        gpu.arena.limit = savedLimit
        for s in heldSlices { gpu.arena.give(s, after: gpu.ring.frame) }
        #expect(part.store.full >= 10.6, "arena exhaustion must set store.full")
        try await runPrepare(WorldFrame(zurichCam, anchor: LocalFrame(zurich), shift: 410, rise: 1, time: 10.8))
        #expect(
            !part.isSettled(in: LandGrid.rect(LandGrid.key(9, zurich)), feed: feed),
            "isSettled must stay false while arena isFull"
        )
        feed.rest()
    }

    /// Review Point 8 (Must): `BuildingStore.putAsync` must invoke `done()` when superseded by `clear()` or `move(to:)` (so a still camera re-wishes the cell `busy` hid)
    /// and must return the arena slice when `BuildingStore` is deallocated mid-copy.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func buildingStorePutAsyncWakesAfterClearOrMoveAndReturnsSliceOnDeinit() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let b3dm = try Data(contentsOf: RepoFiles.root
            .appendingPathComponent("shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm"))
        let cell = BuildingCell(BuildingSets.built.sets[0], 1320, 1630)
        let key = TileKey(cell.level, Int(cell.key.x), Int(cell.key.y))
        let mesh = try #require(try BuildingMesh(BuildingFile(b3dm), origin: cell.middle))
        let blob = try mesh.blob()

        // 1. `clear(gpu)` during in-flight `putAsync`: `isKnown` is true while busy, and completion MUST call `done()` so callers re-wish!
        let store = BuildingStore(sets: .built)
        var clearDone = 0
        store.putAsync(key, blob, gpu, now: { 1.0 }, onFull: { Issue.record("unexpected full") }) { clearDone += 1 }
        #expect(store.isBusy && store.isKnown(key))
        store.clear(gpu)
        #expect(store.isKnown(key), "in-flight cell stays hidden via busy until copy ends")
        for _ in 0 ..< 400 where store.isBusy { try await Task.sleep(for: .milliseconds(2)) }
        #expect(
            clearDone == 1,
            "putAsync cancelled by clear() must still invoke done() so a still camera re-wishes the cell"
        )
        #expect(!store.isKnown(key) && store.cells[key] == nil)

        // 2. `move(to:)` during in-flight `putAsync`: completion MUST also call `done()`!
        var moveDone = 0
        store.putAsync(key, blob, gpu, now: { 2.0 }, onFull: { Issue.record("unexpected full") }) { moveDone += 1 }
        #expect(store.isBusy)
        store.move(to: .built, gpu)
        for _ in 0 ..< 400 where store.isBusy { try await Task.sleep(for: .milliseconds(2)) }
        #expect(
            moveDone == 1,
            "putAsync cancelled by move(to:) must still invoke done() so a still camera re-wishes the cell"
        )

        // 3. Deallocating `BuildingStore` while `putAsync` is in flight MUST give the `WorldArena.Slice` back!
        gpu.arena.sweep(finished: Int.max)
        #expect(gpu.arena.used == 0 && gpu.arena.going == 0)
        var ephemeral: BuildingStore? = BuildingStore(sets: .built)
        ephemeral?.putAsync(key, blob, gpu, now: { 3.0 }, onFull: { Issue.record("unexpected full") }) {}
        #expect(gpu.arena.used > 0)
        ephemeral = nil
        for _ in 0 ..< 400 {
            gpu.arena.sweep(finished: Int.max)
            if gpu.arena.used == 0 && gpu.arena.going == 0 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(
            gpu.arena.used == 0 && gpu.arena.going == 0,
            "deallocating BuildingStore mid-putAsync must return its arena slice (used=\(gpu.arena.used), going=\(gpu.arena.going))"
        )
    }

    /// Review Point 9 (Must): `BuildingChoice.frustumHull` must cover every frustum-visible building cell on landscape phones (874×402) and iPads (1194×834, 1366×1024), not just portrait phones.
    @Test func buildingChoiceFrustumHullCoversLandscapeAndIPadViewports() {
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let sets = BuildingSets.last().sets
        let limits = BuildingChoice.Limits(reach: BuildingChoice.reach, most: 20_000)
        let viewports: [(String, CGSize)] = [
            ("portrait-phone", CGSize(width: 402, height: 874)),
            ("landscape-phone", CGSize(width: 874, height: 402)),
            ("ipad-portrait", CGSize(width: 834, height: 1194)),
            ("ipad-landscape-11", CGSize(width: 1194, height: 834)),
            ("ipad-landscape-13", CGSize(width: 1366, height: 1024)),
        ]
        let land = 408.0
        let pad = BuildingChoice.overhang
        let index = WorldIndex.app
        for (name, size) in viewports {
            for pitch in [45.0, 55.0, 60.0] {
                for bearing in [0.0, 37.0, 125.0] {
                    let cam = MapCamera(middle: zurich, zoom: 15.5, pitch: pitch, bearing: bearing, size: size)
                    let frame = WorldFrame(cam, anchor: LocalFrame(zurich), shift: land, rise: 1, time: 1.0)
                    let wishes = BuildingChoice.wishes(
                        frame,
                        sets,
                        limits,
                        reach: BuildingChoice.reach,
                        land: land,
                        heights: { _, _, _, _ in (land, land) },
                        isKnown: { _ in false }
                    )
                    let got = Set(wishes.filter { $0.rank < TileQueue.offscreenRank }.map(\.key))

                    // Brute-force every building cell within `reach` around `frame.middle` and verify zero visible cells are cut off by `frustumHull`.
                    var missed = 0
                    for s in sets {
                        let day = s.day
                        let ground = BuildingChoice.Ground(s, frame, land: land)
                        let lowZ = frame.up(land - BuildingMesh.below)
                        let highZ = frame.up(land + BuildingChoice.headroom)
                        s.each(round: zurich, radius: BuildingChoice.reach + 400) { x, y in
                            if let index, index.hasBuilding(set: s.name, day: day, x: x, y: y) == false { return }
                            let (lo2, hi2) = ground.bounds(x, y)
                            let boxLow = SIMD3(lo2.x - pad, lo2.y - pad, lowZ)
                            let boxHigh = SIMD3(hi2.x + pad, hi2.y + pad, highZ)
                            guard frame.sees(low: boxLow, high: boxHigh),
                                  simd_distance(simd_clamp(frame.eye, boxLow, boxHigh), frame.eye) <= BuildingChoice
                                      .reach else { return }
                            let key = TileKey(s.level, x, y)
                            if !got.contains(key) { missed += 1 }
                        }
                    }
                    #expect(
                        missed == 0,
                        "\(name) pitch=\(pitch) bearing=\(bearing): frustumHull cut off \(missed) visible building cells"
                    )
                }
            }
        }
    }

    /// Review Point 10 (Should): `LandStore.put` must re-bake a cached `land-gpu` tile when its stored `aboveLevel` differs from the ancestor currently loaded,
    /// and `LandTree.choose` must disable distance morphing (`noDistanceMorph`) whenever the immediate parent slot is absent from `slots`.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func landStoreRebakesWhenAboveLevelDiffersAndDisablesMorphWithoutParent() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-above-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let z6 = LandGrid.key(6, bern), z9 = LandGrid.key(9, bern), z13 = LandGrid.key(13, bern), z14 = LandGrid.key(
            14,
            bern
        )
        let b6 = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 650) { _, _ in 530 }), z6).blob()
        let b9 = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 650) { _, _ in 540 }), z9).blob()
        let b13 = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 650) { _, _ in 600 }), z13).blob()
        let b14 = try LandMesh(
            QuantizedMesh(LandTests.tile(4, low: 500, high: 650) { x, y in 610 + 5 * x + 3 * y }),
            z14
        ).blob()

        func loadSync(_ store: LandStore, _ key: TileKey, _ blob: TileBlob, at t: Double) async throws {
            store.put(key, blob, gpu, now: { t }) {}
            for _ in 0 ..< 200 where store.slots[key]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
            #expect(store.slots[key]?.sheet != nil)
        }

        // 1. Cold store bakes z14 onto z9 (`aboveLevel == 9`) and writes `land-gpu`.
        let cold = LandStore()
        cold.configureCache(folder: folder)
        try await loadSync(cold, z6, b6, at: 1)
        try await loadSync(cold, z9, b9, at: 2)
        try await loadSync(cold, z14, b14, at: 3)
        #expect(cold.slots[z14]?.aboveLevel == 9)
        cold.flushCache()
        var bakedReady = false
        for _ in 0 ..< 200 where !bakedReady {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("land-gpu-") }),
               FileManager.default.fileExists(atPath: dir.appending(path: "\(z14.level)-\(z14.x)-\(z14.y)").path)
            {
                bakedReady = true
            }
            if !bakedReady { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(bakedReady)

        // 2. Warm store has z13 loaded BEFORE z14 arrives: MUST re-bake z14 against z13 (`aboveLevel == 13`, NOT stale `aboveLevel == 9`)!
        let warm = LandStore()
        warm.configureCache(folder: folder)
        try await loadSync(warm, z6, b6, at: 1)
        try await loadSync(warm, z9, b9, at: 2)
        try await loadSync(warm, z13, b13, at: 3)
        try await loadSync(warm, z14, b14, at: 4)
        #expect(
            warm.slots[z14]?.aboveLevel == 13,
            "baked z14 (aboveLevel=9) must be re-baked against loaded z13 (got \(String(describing: warm.slots[z14]?.aboveLevel)))"
        )

        // Wait until the re-baked `aboveLevel == 13` file lands on disk, then test the reverse:
        // 3. Warm store 2 has ONLY z6 + z9 (no z13): MUST re-bake z14 against z9 (`aboveLevel == 9`, NOT stale `aboveLevel == 13`)!
        warm.flushCache()
        var rebaked13 = false
        for _ in 0 ..< 200 where !rebaked13 {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("land-gpu-") }),
               let data = try? Data(contentsOf: dir.appending(path: "\(z14.level)-\(z14.x)-\(z14.y)")),
               let blob = try? TileBlob(data), blob.array(0, as: Float.self).count >= 9,
               Int(blob.array(0, as: Float.self)[8]) == 13
            {
                rebaked13 = true
            }
            if !rebaked13 { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(rebaked13, "re-baked z14 with aboveLevel=13 must persist to land-gpu")
        let warm2 = LandStore()
        warm2.configureCache(folder: folder)
        try await loadSync(warm2, z6, b6, at: 1)
        try await loadSync(warm2, z9, b9, at: 2)
        try await loadSync(warm2, z14, b14, at: 3)
        #expect(
            warm2.slots[z14]?.aboveLevel == 9,
            "baked z14 (aboveLevel=13) must be re-baked against loaded z9 when z13 is absent (got \(String(describing: warm2.slots[z14]?.aboveLevel)))"
        )

        // 4. `LandTree.choose`: even if a `LandSlot` claims `aboveLevel == level - 1`, if its direct parent is absent from `slots`, `noDistanceMorph` MUST be true (`morph.x >= 1e8`).
        let s6 = try #require(warm2.slots[z6])
        let s9 = try #require(warm2.slots[z9])
        let s14Raw = try #require(warm2.slots[z14])
        let s14Claiming13 = LandSlot(
            key: z14,
            low: s14Raw.low,
            range: s14Raw.range,
            parts: s14Raw.parts,
            steps: s14Raw.steps,
            place: s14Raw.place,
            born: 0,
            serial: s14Raw.serial,
            aboveLevel: 13
        )
        var tree = LandTree()
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 50, bearing: 0, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 600, rise: 1, time: 10.0)
        tree.choose(frame, error: 0.5, slots: [z6: s6, z9: s9, z14: s14Claiming13], empty: [])
        let z14Runs = tree.runs.filter { $0.place == s14Claiming13.place }
        #expect(!z14Runs.isEmpty, "z14 must be drawn")
        for r in z14Runs {
            #expect(
                tree.places[r.uniform].morph.x >= 1e8,
                "noDistanceMorph must be active when direct parent z13 is absent from slots (got morph.x=\(tree.places[r.uniform].morph.x))"
            )
        }
    }

    /// Review Points 3 & 6: `BoundedSessionDelegate` streams multi-chunk bodies in place with zero post-completion cancellation leaks,
    /// and `TileQueue.hasVisibleWork` does not count a running job that is no longer in `wishes`.
    @Test func boundedSessionDelegateZeroLeakAndTileQueueHasVisibleWork() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 10
        cfg.protocolClasses = [StreamingStubProtocol.self]
        let pair = TileFeed.makeSession(configuration: cfg)
        defer { pair.session.invalidateAndCancel() }

        let url = URL(string: "https://example.invalid/small-chunks")!
        let task = Task { try await TileFeed.download(url, maxBytes: 1_000_000, using: pair) }
        let (body, status) = try await task.value
        #expect(status == 200 && body.count == 16 * 16 * 1024)
        // Cancelling the task after completion must never leak entries in the delegate.
        task.cancel()
        #expect(
            pair.delegate.activeEntryCount == 0,
            "post-completion cancel must not leak entries in BoundedSessionDelegate"
        )

        // Already-cancelled task must reject cleanly with zero leftover entries.
        let preCancelled = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await TileFeed.download(url, maxBytes: 1_000_000, using: pair)
        }
        preCancelled.cancel()
        _ = try? await preCancelled.value
        #expect(
            pair.delegate.activeEntryCount == 0,
            "early cancellation must not leak entries in BoundedSessionDelegate"
        )

        // Concurrent cancel-vs-complete storm must leave zero leaked entries.
        for i in 0 ..< 12 {
            let t = Task { try await TileFeed.download(url, maxBytes: 1_000_000, using: pair) }
            if i % 2 == 0 { t.cancel() } else { try? await Task.sleep(for: .milliseconds(1)); t.cancel() }
            _ = try? await t.value
        }
        #expect(pair.delegate.activeEntryCount == 0, "concurrent cancellation storm must leave zero leaked entries")

        var q = TileQueue()
        let kVis = TileKey(14, 1, 1), kOff = TileKey(14, 2, 2)
        q.want(0, [TileQueue.Wish(key: kVis, rank: 10), TileQueue.Wish(key: kOff, rank: TileQueue.offscreenRank + 10)])
        let started = q.start(now: 1, upTo: 1, maxSlow: 0) { _ in true }
        #expect(started == [TileQueue.Job(source: 0, key: kVis)] && q.hasVisibleWork(now: 1))
        // Remove the running job from wishes: it must no longer block off-screen work as "visible".
        q.want(0, [TileQueue.Wish(key: kOff, rank: TileQueue.offscreenRank + 10)])
        #expect(!q.hasVisibleWork(now: 1), "running job dropped from wishes must not count as visible work")
    }

    /// Review Point 11: when every layer of a `GroundPages` pool is in use, a wish that already owns its layer
    /// (an interim `base`-only page upgrading with `relief`) must NOT be turned away.
    @Test func groundPagesAllowsInPlaceInterimUpgradeWhenAllLayersInUse() {
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 50, bearing: 20, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 10.0)
        let bounds = MercatorRect(
            west: LocalFrame.x(5.8),
            north: LocalFrame.y(47.9),
            east: LocalFrame.x(10.6),
            south: LocalFrame.y(45.7)
        )

        var probe = GroundPages(count: 100)
        probe.choose(frame, sharp: 2, count: 1, bounds: bounds, covers: false) { _ in (540, 540) }
        let wantedCount = probe.wanted
        #expect(wantedCount > 0)

        // Exact-fit pool: every layer will be occupied by a visible `isInterim` page (0 free layers!).
        var p = GroundPages(count: wantedCount)
        var step = 0
        for _ in 0 ..< wantedCount {
            step += 1
            p.choose(frame, sharp: 2, count: step, bounds: bounds, covers: false) { _ in (540, 540) }
            guard let w = p.wishes.first(where: { !p.has($0.key) }), p.take(w.key, count: step) != nil else { break }
            p.made(w.key, at: 0, count: step, immediate: true, isInterim: true)
        }
        // Next frame: all `wantedCount` layers are in use (`used == count`), and every one is an interim page awaiting `relief`.
        step += 1
        p.choose(frame, sharp: 2, count: step, bounds: bounds, covers: false) { _ in (540, 540) }
        #expect(p.interim == wantedCount)
        #expect(
            p.wishes.count == wantedCount,
            "interim pages owning their own layer must stay in wishes even when 100% of layers are in use (got \(p.wishes.count)/\(wantedCount))"
        )
        for w in p.wishes {
            #expect(p.take(w.key, count: step) != nil, "in-place upgrade must reuse its own layer")
            p.made(w.key, at: 1, count: step, immediate: true, isInterim: false)
        }
        step += 1
        p.choose(frame, sharp: 2, count: step, bounds: bounds, covers: false) { _ in (540, 540) }
        #expect(p.interim == 0 && p.wishes.isEmpty, "every interim page must finish upgrading cleanly")
    }

    /// Second-review MUST: `LandStore.put` must never evict the incoming tile's own parent during pre-`drop`,
    /// and must always invoke `done()` when superseded by `clear(gpu)` mid-flight (both standard and warm baked paths).
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func landStorePutProtectsParentOnDropAndCallsDoneOnStaleGeneration() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-put-safety-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let z6 = LandGrid.key(6, bern), z9 = LandGrid.key(9, bern)
        let z9Other = TileKey(9, Int(z9.x) + 1, Int(z9.y))
        let z14 = LandGrid.key(14, bern)
        let b6 = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 650) { _, _ in 530 }), z6).blob()
        let b9 = try LandMesh(QuantizedMesh(LandTests.tile(6, low: 500, high: 650) { _, _ in 540 }), z9).blob()
        let b9Other = try LandMesh(QuantizedMesh(LandTests.tile(6, low: 500, high: 650) { _, _ in 545 }), z9Other)
            .blob()
        let b14 = try LandMesh(
            QuantizedMesh(LandTests.tile(6, low: 500, high: 650) { x, y in 550 + 5 * x + 3 * y }),
            z14
        ).blob()

        func advanceFrames(_ n: Int) async throws {
            for _ in 0 ..< n {
                let cmd = try #require(queue.makeCommandBuffer())
                gpu.ring.begin(cmd)
                cmd.commit(); await cmd.completed()
            }
        }
        func loadSync(_ store: LandStore, _ key: TileKey, _ blob: TileBlob, at t: Double) async throws {
            store.put(key, blob, gpu, now: { t }) {}
            for _ in 0 ..< 200 where store.slots[key]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
            #expect(store.slots[key]?.sheet != nil)
        }

        // 1. Pre-drop parent protection: load `z9` earlier than `z9Other` so `z9` is strictly older in `uses`, advance 12 frames so both are evictable,
        //    tighten `limit` so `put(z14)` must evict something before inserting `z14`. `z9Other` must be evicted while `z9` (ancestor of `z14`) survives!
        let store = LandStore()
        store.configureCache(folder: folder)
        try await loadSync(store, z6, b6, at: 1)
        try await loadSync(store, z9, b9, at: 2)
        try await advanceFrames(2)
        try await loadSync(store, z9Other, b9Other, at: 3)
        try await advanceFrames(12)
        let bytesBefore = store.bytes
        store.limit = bytesBefore // Adding z14 forces pre-`drop(to: limit - size - own, keeping: z14)`.
        try await loadSync(store, z14, b14, at: 4)
        #expect(
            store.slots[z14] != nil && store.slots[z14]?.aboveLevel == 9,
            "z14 must mount onto its preserved z9 ancestor"
        )
        #expect(store.slots[z9] != nil, "z9 ancestor of incoming z14 must NEVER be evicted during pre-drop")
        #expect(store.slots[z9Other] == nil, "older unrelated z9Other must be evicted to make room")

        // Wait until `z14` baked `land-gpu` file lands on disk for the warm-path tests below.
        store.flushCache()
        var bakedReady = false
        for _ in 0 ..< 200 where !bakedReady {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("land-gpu-") }),
               FileManager.default.fileExists(atPath: dir.appending(path: "\(z14.level)-\(z14.x)-\(z14.y)").path)
            {
                bakedReady = true
            }
            if !bakedReady { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(bakedReady)

        // 2. Warm baked path parent protection: repeat under tight `limit` with `z14` loaded from `land-gpu`!
        let warm = LandStore()
        warm.configureCache(folder: folder)
        try await loadSync(warm, z6, b6, at: 1)
        try await loadSync(warm, z9, b9, at: 2)
        try await advanceFrames(2)
        try await loadSync(warm, z9Other, b9Other, at: 3)
        try await advanceFrames(12)
        warm.limit = warm.bytes
        try await loadSync(warm, z14, b14, at: 4)
        #expect(
            warm.slots[z14] != nil && warm.slots[z9] != nil && warm.slots[z9Other] == nil,
            "warm baked path must also protect z9 while evicting z9Other"
        )

        // 3. Stale-generation `done()` on standard cold path: `clear(gpu)` mid-flight must still call `done()` and clear `isBusy`.
        let coldCancel = LandStore()
        try await loadSync(coldCancel, z6, b6, at: 1)
        try await loadSync(coldCancel, z9, b9, at: 2)
        var coldDone = 0
        coldCancel.put(z14, b14, gpu, now: { 5 }) { coldDone += 1 }
        #expect(coldCancel.isBusy)
        coldCancel.clear(gpu)
        for _ in 0 ..< 400 where coldCancel.isBusy || coldDone == 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(
            coldDone == 1 && !coldCancel.isBusy,
            "standard LandStore.put cancelled by clear() must still invoke done() (done=\(coldDone))"
        )

        // 4. Stale-generation `done()` on warm baked path: `clear(gpu)` mid-flight must still call `done()` and clear `isBusy`.
        let warmCancel = LandStore()
        warmCancel.configureCache(folder: folder)
        try await loadSync(warmCancel, z6, b6, at: 1)
        try await loadSync(warmCancel, z9, b9, at: 2)
        var warmDone = 0
        warmCancel.put(z14, b14, gpu, now: { 6 }) { warmDone += 1 }
        #expect(warmCancel.isBusy)
        warmCancel.clear(gpu)
        for _ in 0 ..< 400 where warmCancel.isBusy || warmDone == 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(
            warmDone == 1 && !warmCancel.isBusy,
            "warm baked LandStore.put cancelled by clear() must still invoke done() (done=\(warmDone))"
        )
    }

    /// Cure 1 (source check): no synchronous Metal library or pipeline compilation (`makeLibrary`, `makeComputePipelineState`,
    /// `makeRenderPipelineState`) may exist anywhere in `apps/ios/Santiago/` — every call must be `await`ed off the main actor.
    @Test func noSynchronousMetalCompilationInAppSources() throws {
        let appRoot = RepoFiles.root.appending(path: "apps/ios/Santiago")
        let fm = FileManager.default
        let enumerator = try #require(fm.enumerator(at: appRoot, includingPropertiesForKeys: [.isRegularFileKey]))
        let patterns = ["makeLibrary(", "makeComputePipelineState(", "makeRenderPipelineState("]
        var violations: [String] = []
        var asyncCallCount = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for (idx, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let code = rawLine.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first
                    .map(String.init) ?? ""
                // (a library that is ready is opened, not made)
                for pat in patterns where code.contains(pat) && !code.contains("makeLibrary(URL:") {
                    if code.contains("await ") {
                        asyncCallCount += 1
                    } else {
                        let rel = url.path.replacingOccurrences(of: RepoFiles.root.path + "/", with: "")
                        violations.append("\(rel):\(idx + 1): \(code.trimmingCharacters(in: .whitespaces))")
                    }
                }
            }
        }
        #expect(
            asyncCallCount >= 3,
            "expected to find the app's async Metal compilation sites (found \(asyncCallCount))"
        )
        #expect(
            violations.isEmpty,
            "synchronous Metal compilation found in app sources:\n\(violations.joined(separator: "\n"))"
        )
    }

    /// Cure 2: from coarse ancestors (`< z15`), `LandTree.visitVirtual` caps virtual descent at `z16` so real `z15+` local heights
    /// decide `z17..z18` without bogus overshoot, `z16+` fine polish ranks behind near houses, cold descent asks for settled leaves
    /// plus at most a handful of extra tiles, and warm reloads in any shuffled arrival order never wish tiles outside the cold set
    /// and leave zero holes while descending.
    @Test @MainActor func landTreeCoarseCapPreventsOvershootRanksFineBehindNearHousesAndWarmMatchesColdShuffled(
    ) async throws {
        await WorldIndex.app?.warm()
        let overview = try LandTests.overview()

        let places: [(String, CLLocationCoordinate2D, Double, Double, Double, Double)] = [
            ("Bern", CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391), 15.5, 55, 90, 540),
            ("Zürich", CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402), 15.5, 55, 15, 408),
            ("Lauterbrunnen", CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091), 14.2, 60, 180, 800),
        ]

        func makeOverviewSlots() throws -> [TileKey: LandSlot] {
            var slots: [TileKey: LandSlot] = [:]
            for k in overview.keys.sorted(by: { ($0.level, $0.x, $0.y) < ($1.level, $1.x, $1.y) })
                where k.level == LandTree.first || k.level == LandSource.inside
            {
                guard let raw = overview.tile(k),
                      let blob = try? LandMesh(QuantizedMesh(raw), k).blob(),
                      let sheet = LandSheet(k, blob) else { continue }
                slots[k] = LandSlot(
                    sheet,
                    steps: .init(),
                    place: slots.count,
                    born: 0,
                    aboveLevel: k.level == LandTree.first ? Int(k.level) - 1 : LandTree.first
                )
            }
            return slots
        }
        let baseOverview = try makeOverviewSlots()

        // Synthesizes a local tile whose elevation comes from the real z9 overview mesh at that tile's footprint.
        func synthSlot(_ key: TileKey, place: Int, aboveLevel: Int) throws -> LandSlot {
            let r = LandGrid.rect(key)
            let z9 = LandGrid.parent(key, up: max(0, Int(key.level) - 9))
            let z9Sheet = baseOverview[z9]?.sheet
            var minH = Double.infinity, maxH = -Double.infinity
            var samples: [Double] = []
            for iy in 0 ... 4 {
                for ix in 0 ... 4 {
                    let mx = r.west + Double(ix) / 4.0 * r.width
                    let my = r.north + Double(iy) / 4.0 * r.height
                    let h = z9Sheet?.spot(mercator: mx, my).map { Double($0.height) } ?? 550.0
                    samples.append(h)
                    if h < minH { minH = h }
                    if h > maxH { maxH = h }
                }
            }
            let lo = Float(minH - 5), hi = Float(max(minH + 5, maxH + 5))
            let sheet = try LandTests.sheet(key, 4, low: lo, high: hi) { u, v in
                let ix = min(4, max(0, Int((u * 4).rounded())))
                let iy = min(4, max(0, Int((v * 4).rounded())))
                return samples[iy * 5 + ix]
            }
            return LandSlot(sheet, steps: .init(), place: place, born: 0, aboveLevel: aboveLevel)
        }

        let landError = 0.5 * Budget.Quality().error / 2
        for (name, coord, zoom, pitch, bearing, shift) in places {
            let cam = MapCamera(
                middle: coord,
                zoom: zoom,
                pitch: pitch,
                bearing: bearing,
                size: CGSize(width: 402, height: 874)
            )
            let frame = WorldFrame(cam, anchor: LocalFrame(coord), shift: shift, rise: 1, time: 100)
            let nearCutoff = min(2500.0, simd_length(frame.eye - SIMD3(frame.anchor.metres(frame.middle), 0)) * 1.4)
            let nearHouseMaxRank = TileQueue.rank(away: nearCutoff)

            // 1. Cold start from bundled z6 + z9 overview: Round 1 MUST NOT wish any z17/z18 tile directly from coarse z9!
            var coldSlots = baseOverview
            var coldTree = LandTree()
            var coldRequested: Set<TileKey> = []
            var round1Checked = false
            var sawFineRank = false
            for _ in 0 ..< 8 {
                coldTree.choose(frame, error: landError, slots: coldSlots, empty: [], allowPredict: true)
                #expect(!coldTree.runs.isEmpty, "\(name): runs must stay non-empty while descending (no holes)")
                let netWishes = coldTree.wishes.filter { $0.key.level >= 10 && coldSlots[$0.key] == nil }
                if !round1Checked {
                    round1Checked = true
                    #expect(!netWishes.isEmpty, "\(name): expected round-1 wishes")
                    #expect(
                        netWishes.allSatisfy { $0.key.level <= 16 },
                        "\(name): coarse z9 must cap virtual descent at z16 (got max z\(netWishes.map(\.key.level).max() ?? 0))"
                    )
                }
                // Any z16+ wish must rank strictly behind near houses!
                for w in netWishes where w.key.level >= 16 {
                    sawFineRank = true
                    #expect(
                        w.rank > nearHouseMaxRank,
                        "\(name): fine land \(w.key) rank \(w.rank) must sit behind near houses (\(nearHouseMaxRank))"
                    )
                }
                if netWishes.isEmpty { break }
                for w in netWishes {
                    coldRequested.insert(w.key)
                    var p = LandGrid.parent(w.key)
                    while p.level > LandTree.first, coldSlots[p] == nil { p = LandGrid.parent(p) }
                    coldSlots[w.key] = try synthSlot(w.key, place: coldSlots.count, aboveLevel: Int(p.level))
                }
            }
            #expect(coldTree.wishes.filter { $0.key.level >= 10 }.isEmpty, "\(name): cold descent must settle")
            if name != "Lauterbrunnen" {
                #expect(sawFineRank, "\(name): expected z16+ wishes once z15 local heights load")
            }

            // Compute exact settled drawn leaf set (`level >= 10` tiles actually emitted in `coldTree.runs` at rest).
            let drawnPlaces = Set(coldTree.runs.map(\.place))
            let settledLeaves = Set(coldSlots.values.filter { $0.key.level >= 10 && drawnPlaces.contains($0.place) }
                .map(\.key))
            let extraTiles = coldRequested.subtracting(settledLeaves)
            #expect(settledLeaves.isSubset(of: coldRequested), "\(name): cold requests must cover every settled leaf")
            #expect(
                extraTiles.allSatisfy { $0.level <= 16 },
                "\(name): any extra cold tile beyond settled leaves must only be a <= z16 parent (got \(extraTiles.sorted { $0.level > $1.level }))"
            )
            let extraParents = extraTiles
                .filter { k in settledLeaves.contains { s in s.level > k.level && LandGrid.parent(
                    s,
                    up: Int(s.level - k.level)
                ) == k } }
            let extraOffscreen = extraTiles.subtracting(extraParents)
            let extraByLevel = Dictionary(grouping: extraTiles, by: \.level).mapValues(\.count)
                .sorted { $0.key < $1.key }
            // (each tile that goes over to the one above it by distance needs that one)
            #expect(
                extraTiles.count <= 14,
                "\(name): cold overhead too large: \(extraTiles.count) extra (\(extraParents.count) parents, \(extraOffscreen.count) offscreen, levels \(extraByLevel)) over \(settledLeaves.count) settled leaves"
            )

            // 2. Shuffled warm arrivals (3 deterministic orders: coarsest-first, deepest-first, deterministic hash shuffle):
            //    Every tile wished during warm load must already be inside `coldRequested`, zero holes on every step, and final drawn leaves == `settledLeaves`.
            let orderedCold = Array(coldRequested).sorted { ($0.level, $0.x, $0.y) < ($1.level, $1.x, $1.y) }
            let orders: [(String, [TileKey])] = [
                ("coarsest-first", orderedCold),
                ("deepest-first", orderedCold.reversed()),
                ("shuffled", orderedCold.sorted {
                    let ha = UInt64($0.level) &* 0x9e3779b97f4a7c15 ^ UInt64($0.x) &* 0xbf58476d1ce4e5b9 ^ UInt64(
                        $0.y
                    ) &*
                        0x94d049bb133111eb
                    let hb = UInt64($1.level) &* 0x9e3779b97f4a7c15 ^ UInt64($1.x) &* 0xbf58476d1ce4e5b9 ^ UInt64(
                        $1.y
                    ) &*
                        0x94d049bb133111eb
                    return ha < hb
                }),
            ]
            for (orderName, arrivalOrder) in orders {
                var warmSlots = baseOverview
                var warmTree = LandTree()
                // Pre-deliver tiles in chunks of 5 in `arrivalOrder`, verifying no holes and zero uncached wishes at every step!
                var delivered = 0
                while delivered < arrivalOrder.count {
                    warmTree.choose(frame, error: landError, slots: warmSlots, empty: [], allowPredict: true)
                    #expect(!warmTree.runs.isEmpty, "\(name)/\(orderName): empty runs (hole) at step \(delivered)")
                    for r in warmTree.runs {
                        let cut = warmTree.places[r.uniform].cut
                        #expect(cut.x < cut.z && cut.y < cut.w, "\(name)/\(orderName): inverted clip rect \(cut)")
                    }
                    let uncached = warmTree.wishes.filter { $0.key.level >= 10 && !coldRequested.contains($0.key) }
                    #expect(
                        uncached.isEmpty,
                        "\(name)/\(orderName) step \(delivered): warm load wished uncached tile(s) not in cold set: \(uncached.map(\.key))"
                    )
                    let end = min(arrivalOrder.count, delivered + 5)
                    for k in arrivalOrder[delivered ..< end] {
                        var p = LandGrid.parent(k)
                        while p.level > LandTree.first, warmSlots[p] == nil { p = LandGrid.parent(p) }
                        warmSlots[k] = try synthSlot(k, place: warmSlots.count, aboveLevel: Int(p.level))
                    }
                    delivered = end
                }
                warmTree.choose(frame, error: landError, slots: warmSlots, empty: [], allowPredict: true)
                let warmMissing = warmTree.wishes.filter { $0.key.level >= 10 }
                #expect(
                    warmMissing.isEmpty,
                    "\(name)/\(orderName): warm load must settle with zero remaining wishes (left: \(warmMissing.map(\.key)))"
                )
                let warmDrawnPlaces = Set(warmTree.runs.map(\.place))
                let warmLeaves = Set(warmSlots.values
                    .filter { $0.key.level >= 10 && warmDrawnPlaces.contains($0.place) }.map(\.key))
                #expect(
                    warmLeaves == settledLeaves,
                    "\(name)/\(orderName): warm resting leaves must exactly match cold resting leaves"
                )
            }
        }
    }

    /// Cure 3 property test: O(1) `LandStore.heightRange` encloses every triangle overlapping the query rectangle
    /// across flat, steep Alpine slopes, ridges, gorges, and 2-tile / 4-tile boundary-straddling cells.
    @Test @MainActor func landStoreHeightRangePropertyEnclosesEveryMeshTriangle() throws {
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let baseKey = LandGrid.key(14, bern)
        // Build a 2×2 block of z14 tiles with varied topography (ridge, cliff, gorge, flat) plus a coarse z9 ancestor.
        var slots: [TileKey: LandSlot] = [:]
        var sheets: [(
            key: TileKey,
            sheet: LandSheet,
            points: [LandMesh.Point],
            tris: [UInt32],
            low: Float,
            range: Float
        )] = []
        let z9 = LandGrid.parent(baseKey, up: 5)
        let z9Sheet = try LandTests.sheet(z9, 4, low: 400, high: 2200) { u, v in 500 + 1200 * u + 400 * v }
        slots[z9] = LandSlot(z9Sheet, steps: .init(), place: 0, born: 0)

        for dy in 0 ... 1 {
            for dx in 0 ... 1 {
                let k = TileKey(14, Int(baseKey.x) + dx, Int(baseKey.y) + dy)
                let raw = LandTests.tile(16, low: 500, high: 1900) { u, v in
                    // Combine steep slope, sharp ridge peak at (0.37, 0.61), and deep gorge at (0.72, 0.28).
                    let slope = 600 + 700 * u + 300 * v
                    let ridge = 450 * exp(-((u - 0.37) * (u - 0.37) + (v - 0.61) * (v - 0.61)) * 40)
                    let gorge = -320 * exp(-((u - 0.72) * (u - 0.72) + (v - 0.28) * (v - 0.28)) * 50)
                    return max(500, min(1900, slope + ridge + gorge))
                }
                let mesh = try LandMesh(QuantizedMesh(raw), k)
                let blob = try mesh.blob()
                let sheet = try #require(LandSheet(k, blob))
                slots[k] = LandSlot(sheet, steps: .init(), place: slots.count, born: 0)
                let surfCount = Int(mesh.parts[16].first)
                sheets.append((k, sheet, mesh.points, Array(mesh.triangles[0 ..< surfCount]), mesh.low, mesh.range))
            }
        }

        // Compute bounds of the 2×2 z14 block in degrees.
        let count14 = Double(1 << 14), deg14 = 180.0 / count14
        let blockWest = Double(baseKey.x) / count14 * 180.0 - 180.0
        let blockSouth = Double(baseKey.y) / count14 * 180.0 - 90.0

        // Test 80 cells: interior cells, tiny 30 m cells, 350 m building-sized cells, 2-tile vertical/horizontal straddlers, and 4-tile corner straddlers!
        var state: UInt64 = 0x1234_5678_9abc_def0
        func nextUnit() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double((state >> 11) & ((1 << 53) - 1)) / Double(1 << 53)
        }
        var checkedCells = 0
        for i in 0 ..< 80 {
            let w: Double, s: Double, e: Double, n: Double
            if i < 10 {
                // Straddle the 4-tile center corner!
                let half = deg14 * (0.05 + 0.25 * Double(i) / 10.0)
                w = blockWest + deg14 - half; e = blockWest + deg14 + half
                s = blockSouth + deg14 - half; n = blockSouth + deg14 + half
            } else {
                let u0 = nextUnit() * 1.7, v0 = nextUnit() * 1.7
                let spanU = 0.04 + nextUnit() * 0.45, spanV = 0.04 + nextUnit() * 0.45
                w = blockWest + u0 * deg14; e = min(blockWest + 1.99 * deg14, w + spanU * deg14)
                s = blockSouth + v0 * deg14; n = min(blockSouth + 1.99 * deg14, s + spanV * deg14)
            }
            let got = try #require(LandStore.heightRange(west: w, south: s, east: e, north: n, slots))
            let mW = LocalFrame.x(w), mE = LocalFrame.x(e), mN = LocalFrame.y(n), mS = LocalFrame.y(s)

            // Exact ground-truth walk over EVERY surface triangle of all 4 tiles whose 2D AABB overlaps the cell!
            var exactLo = Double.infinity, exactHi = -Double.infinity
            for item in sheets {
                let r = item.sheet.rect
                guard r.west <= mE && r.east >= mW && r.north <= mS && r.south >= mN else { continue }
                let x0 = Float(max(0, min(Double(LandMesh.full), (mW - r.west) / r.width * Double(LandMesh.full))))
                let x1 = Float(max(0, min(Double(LandMesh.full), (mE - r.west) / r.width * Double(LandMesh.full))))
                let y0 = Float(max(0, min(Double(LandMesh.full), (mN - r.north) / r.height * Double(LandMesh.full))))
                let y1 = Float(max(0, min(Double(LandMesh.full), (mS - r.north) / r.height * Double(LandMesh.full))))
                let toMetres = Double(item.range) / 65535.0
                var ti = 0
                while ti + 2 < item.tris.count {
                    let a = item.points[Int(item.tris[ti])], b = item.points[Int(item.tris[ti + 1])],
                        c = item.points[Int(item.tris[ti + 2])]
                    ti += 3
                    let tMinX = Float(min(a.x, min(b.x, c.x))), tMaxX = Float(max(a.x, max(b.x, c.x)))
                    let tMinY = Float(min(a.y, min(b.y, c.y))), tMaxY = Float(max(a.y, max(b.y, c.y)))
                    guard tMaxX >= x0 && tMinX <= x1 && tMaxY >= y0 && tMinY <= y1 else { continue }
                    for pt in [a, b, c] {
                        let h = Double(item.low) + Double(pt.h) * toMetres
                        if h < exactLo { exactLo = h }
                        if h > exactHi { exactHi = h }
                    }
                }
            }
            if exactLo <= exactHi {
                checkedCells += 1
                #expect(got.low <= exactLo + 1e-4 && got.high >= exactHi - 1e-4,
                        "cell #\(i): heightRange \(got) failed to enclose exact triangle range (\(exactLo)...\(exactHi))")
            }
        }
        #expect(checkedCells == 80, "every property-test cell must overlap mesh triangles (checked \(checkedCells))")
    }

    /// Item 1: `BuildingChoice.wishes` gates coarse `<= z9` cells by the box's lower bound, `BuildingPart` waits for bundled terrain
    /// instead of wishing at sea level (`shift = 0`) and converts draw-call budget to a cell budget, cold requests stay within settled cells
    /// plus at most a few, and warm reloads under any shuffled terrain arrival order wish ZERO uncached building cells.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func buildingChoiceCoarseLowerBoundGateCellBudgetAndWarmMatchesColdShuffled() async throws {
        await WorldIndex.app?.warm()
        let overview = try LandTests.overview()
        let sets = BuildingSets.built.sets
        let limits = BuildingChoice.Limits()
        let landError = 0.5 * Budget.Quality().error / 2

        let places: [(String, CLLocationCoordinate2D, Double, Double, Double, Double)] = [
            ("Bern", CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391), 15.5, 55, 90, 540),
            ("Zürich", CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402), 15.5, 55, 15, 408),
            ("Lauterbrunnen", CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091), 14.2, 60, 180, 800),
        ]

        var baseOverview: [TileKey: LandSlot] = [:]
        for k in overview.keys.sorted(by: { ($0.level, $0.x, $0.y) < ($1.level, $1.x, $1.y) })
            where k.level == LandTree.first || k.level == LandSource.inside
        {
            guard let raw = overview.tile(k),
                  let blob = try? LandMesh(QuantizedMesh(raw), k).blob(),
                  let sheet = LandSheet(k, blob) else { continue }
            baseOverview[k] = LandSlot(
                sheet,
                steps: .init(),
                place: baseOverview.count,
                born: 0,
                aboveLevel: k.level == LandTree.first ? Int(k.level) - 1 : LandTree.first
            )
        }

        func synthSlot(_ key: TileKey, place: Int, aboveLevel: Int) throws -> LandSlot {
            let r = LandGrid.rect(key)
            let z9 = LandGrid.parent(key, up: max(0, Int(key.level) - 9))
            let z9Sheet = baseOverview[z9]?.sheet
            var minH = Double.infinity, maxH = -Double.infinity
            var samples: [Double] = []
            for iy in 0 ... 4 {
                for ix in 0 ... 4 {
                    let mx = r.west + Double(ix) / 4.0 * r.width
                    let my = r.north + Double(iy) / 4.0 * r.height
                    let h = z9Sheet?.spot(mercator: mx, my).map { Double($0.height) } ?? 550.0
                    samples.append(h)
                    if h < minH { minH = h }
                    if h > maxH { maxH = h }
                }
            }
            let lo = Float(minH - 5), hi = Float(max(minH + 5, maxH + 5))
            let sheet = try LandTests.sheet(key, 4, low: lo, high: hi) { u, v in
                let ix = min(4, max(0, Int((u * 4).rounded())))
                let iy = min(4, max(0, Int((v * 4).rounded())))
                return samples[iy * 5 + ix]
            }
            return LandSlot(sheet, steps: .init(), place: place, born: 0, aboveLevel: aboveLevel)
        }

        for (name, coord, zoom, pitch, bearing, shift) in places {
            let cam = MapCamera(
                middle: coord,
                zoom: zoom,
                pitch: pitch,
                bearing: bearing,
                size: CGSize(width: 402, height: 874)
            )
            let frame = WorldFrame(cam, anchor: LocalFrame(coord), shift: shift, rise: 1, time: 100)
            let near = TileQueue.rank(away: min(
                2500,
                simd_length(frame.eye - SIMD3(frame.anchor.metres(frame.middle), 0)) * 1.4
            ))

            // 1. Cold start: start with z6+z9 overview (coarse), then refine terrain round by round to settled leaves,
            //    accumulating every building wish just as `BuildingPart` does when `landVersion` advances.
            var coldLand = baseOverview
            var landTree = LandTree()
            var coldBuildings: Set<TileKey> = []
            var landTilesAdded: [TileKey] = []

            let coarseWishes = BuildingChoice.wishes(
                frame, sets, limits, reach: BuildingChoice.reach, land: shift,
                cellHeights: { LandStore.cellHeights(west: $0, south: $1, east: $2, north: $3, coldLand) },
                nearRank: near, isKnown: coldBuildings.contains
            )
            let coarseVisible = coarseWishes.filter { $0.rank < TileQueue.offscreenRank }
            #expect(
                !coarseVisible.isEmpty,
                "\(name): coarse z9 convexity gate must still admit visible cells immediately (got \(coarseVisible.count) visible, \(coarseWishes.count) total)"
            )
            for w in coarseWishes { coldBuildings.insert(w.key) }

            for _ in 0 ..< 8 {
                landTree.choose(frame, error: landError, slots: coldLand, empty: [], allowPredict: true)
                let netLand = landTree.wishes.filter { $0.key.level >= 10 && coldLand[$0.key] == nil }
                if netLand.isEmpty { break }
                for w in netLand {
                    var p = LandGrid.parent(w.key)
                    while p.level > LandTree.first, coldLand[p] == nil { p = LandGrid.parent(p) }
                    coldLand[w.key] = try synthSlot(w.key, place: coldLand.count, aboveLevel: Int(p.level))
                    landTilesAdded.append(w.key)
                }
                let stepWishes = BuildingChoice.wishes(
                    frame, sets, limits, reach: BuildingChoice.reach, land: shift,
                    cellHeights: { LandStore.cellHeights(west: $0, south: $1, east: $2, north: $3, coldLand) },
                    nearRank: near, isKnown: coldBuildings.contains
                )
                for w in stepWishes { coldBuildings.insert(w.key) }
            }

            // Exact settled building set with final real terrain heights.
            let settledSet = Set(BuildingChoice.wishes(
                frame, sets, limits, reach: BuildingChoice.reach, land: shift,
                cellHeights: { LandStore.cellHeights(west: $0, south: $1, east: $2, north: $3, coldLand) },
                nearRank: near, isKnown: { _ in false }
            ).map(\.key))
            let extraCold = coldBuildings.subtracting(settledSet)
            #expect(
                settledSet.isSubset(of: coldBuildings),
                "\(name): cold wishes must cover every settled building cell"
            )
            #expect(
                extraCold.count <= 8,
                "\(name): cold building overshoot too large: \(extraCold.count) extra over \(settledSet.count) settled"
            )

            // 2. Shuffled warm terrain arrivals: assuming `coldBuildings` is cached on disk, ZERO uncached building cells may be wished at any step!
            let ordered = landTilesAdded.sorted { ($0.level, $0.x, $0.y) < ($1.level, $1.x, $1.y) }
            let orders: [(String, [TileKey])] = [
                ("coarsest-first", ordered),
                ("deepest-first", ordered.reversed()),
                ("shuffled", ordered.sorted {
                    let ha = UInt64($0.level) &* 0x9e3779b97f4a7c15 ^ UInt64($0.x) &* 0xbf58476d1ce4e5b9 ^ UInt64(
                        $0.y
                    ) &*
                        0x94d049bb133111eb
                    let hb = UInt64($1.level) &* 0x9e3779b97f4a7c15 ^ UInt64($1.x) &* 0xbf58476d1ce4e5b9 ^ UInt64(
                        $1.y
                    ) &*
                        0x94d049bb133111eb
                    return ha < hb
                }),
            ]
            for (orderName, order) in orders {
                var warmLand = baseOverview
                var delivered = 0
                while delivered <= order.count {
                    let uncached = BuildingChoice.wishes(
                        frame, sets, limits, reach: BuildingChoice.reach, land: shift,
                        cellHeights: { LandStore.cellHeights(west: $0, south: $1, east: $2, north: $3, warmLand) },
                        nearRank: near, isKnown: coldBuildings.contains
                    )
                    #expect(
                        uncached.isEmpty,
                        "\(name)/\(orderName) step \(delivered): warm reload wished \(uncached.count) uncached building cell(s)"
                    )
                    if delivered == order.count { break }
                    let end = min(order.count, delivered + 4)
                    for k in order[delivered ..< end] {
                        var p = LandGrid.parent(k)
                        while p.level > LandTree.first, warmLand[p] == nil { p = LandGrid.parent(p) }
                        warmLand[k] = try synthSlot(k, place: warmLand.count, aboveLevel: Int(p.level))
                    }
                    delivered = end
                }
            }

            // 2b. Transient 0.7 s grow-in animation (`anchor.grown` -> `rise` 0.0012..1.0): must NEVER flatten distant hill cells into view or wish uncached cells.
            for growRise in [0.0012, 0.08, 0.30, 0.70, 1.0] {
                let growFrame = WorldFrame(cam, anchor: LocalFrame(coord), shift: shift, rise: growRise, time: 100)
                let growUncached = BuildingChoice.wishes(
                    growFrame, sets, limits, reach: BuildingChoice.reach, land: shift,
                    cellHeights: { LandStore.cellHeights(west: $0, south: $1, east: $2, north: $3, coldLand) },
                    nearRank: near, isKnown: coldBuildings.contains
                )
                #expect(
                    growUncached.isEmpty,
                    "\(name) grow-in rise=\(growRise): wished \(growUncached.count) flattened off-screen building cell(s)"
                )
            }
        }

        // 3. `BuildingPart` waits for bundled terrain when `world.ground != nil` and `height == nil` (never wishes at sea level shift = 0),
        //    and converts the draw-call budget into a cell budget (never passing raw draw calls as a cell count).
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        let folder = FileManager.default.temporaryDirectory.appending(path: "bld-wait-ground-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        final class EmptyGround: WorldGround {
            var heightValue: Double? = nil
            var version = 0
            var isAtWork = true
            var isThere: Bool { heightValue != nil }
            func height(at p: CLLocationCoordinate2D) -> Double? {
                heightValue
            }
            var heights: WorldHeights { WorldHeights { [h = heightValue] _ in h } }
            func heightRange(west: Double, south: Double, east: Double, north: Double) -> (low: Double, high: Double)? {
                heightValue.map { ($0 - 5, $0 + 5) }
            }
            func bind(_ encoder: any MTLRenderCommandEncoder) {}
        }
        let ground = EmptyGround()
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        ctx.ground = ground
        let part = BuildingPart(sets: .built)
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let anchor = LocalFrame(bern)

        let cmd1 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd1)
        let again1 = part.prepare(WorldFrame(cam, anchor: anchor, shift: 0, rise: 1, time: 1.0), ctx)
        cmd1.commit(); await cmd1.completed()
        #expect(
            again1 && part.lastWishes.isEmpty && !part.isReady,
            "BuildingPart must not emit sea-level wishes while terrain is still loading"
        )

        ground.heightValue = 540
        ground.version = 1
        let cmd2 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd2)
        _ = part.prepare(WorldFrame(cam, anchor: anchor, shift: 540, rise: 1, time: 1.02), ctx)
        cmd2.commit(); await cmd2.completed()
        #expect(
            !part.lastWishes.isEmpty,
            "BuildingPart must immediately emit wishes on the first frame terrain arrives (no 0.1 s delay)"
        )
        let rawCallBudget = ctx.quality.calls - 60
        #expect(
            part.visibleCellBudget < rawCallBudget && part
                .visibleCellBudget <= Int((Double(rawCallBudget) / 1.5).rounded(.down)),
            "BuildingPart must convert draw-call budget (\(rawCallBudget)) into cell budget, got \(part.visibleCellBudget)"
        )

        // Offline / outside terrain (`isAtWork == false` and `feed.isBusy == false`): must not spin awake forever waiting for nil height.
        let offlineFeed = TileFeed(folder: folder.appending(path: "offline"), fetch: { _ in (Data(), 404) })
        let offlineCtx = WorldContext(gpu: gpu, feed: offlineFeed)
        let deadGround = EmptyGround()
        deadGround.isAtWork = false
        offlineCtx.ground = deadGround
        let offlinePart = BuildingPart(sets: .built)
        let cmd3 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd3)
        _ = offlinePart.prepare(WorldFrame(cam, anchor: anchor, shift: 0, rise: 1, time: 2.0), offlineCtx)
        cmd3.commit(); await cmd3.completed()
        #expect(!offlinePart.lastWishes.isEmpty, "BuildingPart must not deadlock when ground is idle with nil height")
        offlineFeed.rest()
        feed.rest()
    }

    /// Item 2: `GroundPicture.before` enforces `encodeBudget` after at least 1 page, deferring remaining ready pages cleanly
    /// without dropping or leaking buffers so subsequent frames upload every page without spiking `prepare()`.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func groundPictureBeforeRespectsEncodeBudgetAndDefersRemainingReadyPages() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-enc-budget-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let minimalPbf = Data([0x1a, 0x0b, 0x0a, 0x09]) + Data("landcover".utf8)
        let feed = TileFeed(folder: folder, fetch: { _ in (minimalPbf, 200) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        ctx.isSeen = true
        let store = LandStore()
        let picture = GroundPicture(memory: 64 << 20)
        try await picture.build(gpu)
        picture.configure(styleHashes: await GroundMaker.resolvedStyleHashes())
        picture.fixedBatchLimit = 4
        picture.copyPrepBudget = 0.04 // below the 0.05 test-lift threshold so `encodeBudget` stays active
        picture.encodeBudget = 0.0

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 30, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, scale: 3, time: 1.0)
        for _ in 0 ..< 250 where picture.took.count < 4 {
            feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(frame, ctx, store, isBusy: false)
            cmd.commit(); await cmd.completed()
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(picture.took.count >= 4)

        // Frame 1 with encodeBudget = 0: must encode exactly 1 page and leave the other 3 intact in `maker.ready` for subsequent frames.
        var totalCopied = 0
        for step in 0 ..< 4 {
            let f = WorldFrame(
                cam,
                anchor: LocalFrame(bern),
                shift: 540,
                rise: 1,
                scale: 3,
                time: 10.0 + Double(step) * 0.02
            )
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            let again = picture.prepare(f, ctx, store, isBusy: false)
            picture.before(cmd, f, ctx)
            cmd.commit(); await cmd.completed()
            #expect(again, "frame \(step) must request follow-up while ready pages remain")
            #expect(
                picture.lastCopied == 1,
                "encodeBudget = 0 must copy exactly 1 page on frame \(step), got \(picture.lastCopied)"
            )
            totalCopied += picture.lastCopied
        }
        #expect(totalCopied == 4, "all 4 queued pages must complete across 4 frames with zero drops or leaked buffers")
        feed.rest()
    }

    /// What compresses the ground's pages takes longest to make on a first start: the land is there without it, with no page yet, and pages come once it is there. Can it not be made at all,
    /// they come as they are drawn.
    @Test(
        .enabled(if: MTLCreateSystemDefaultDevice().map(GroundASTC.isSupported) == true,
                 "no GPU with hardware ASTC support"),
        arguments: [true, false]
    )
    @MainActor func theLandDoesNotWaitForWhatCompressesItsPages(canBeMade: Bool) async throws {
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-encoder-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let tile = LandTests.tile(2, low: 400, high: 600) { _, _ in 500 },
            map = Data([0x1a, 0x0b, 0x0a, 0x09]) + Data("landcover".utf8)
        let feed = TileFeed(folder: folder, fetch: { url in (url.path.hasSuffix(".terrain") ? tile : map, 200) })
        let land = LandPart(pictures: 24 << 20), gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        land.picture.makeEncoder = { gpu in
            for await _ in gate.stream { break }
            return canBeMade ? await GroundASTC.build(gpu) : nil
        }
        let made = await WorldPicture(feed: feed) { $0.add(land) }, p = try #require(made)
        try #require(p.renderer.isBuilt, "the land waits for it")
        let c = p.camera(46.9489, 7.4391, 15.5, 45)
        #expect(
            await p.rest(c, within: 20) { land.isThere && land.picture.took.count >= 4 },
            "the land is there, and pages are drawn"
        )
        for _ in 0 ..< 5 { await p.draw(c) }
        let n = land.picture.numbers
        #expect(land.picture.awaitsEncoder && n.wanted > 0 && n.missing == n.wanted && land.pictures == .few, "\(n)")
        gate.continuation.yield()
        #expect(await p.rest(c, within: 30) { land.pictures == .all }, "\(land.picture.numbers)")
        #expect(land.picture.isASTC == canBeMade && !land.picture.awaitsEncoder)
        p.renderer.end()
        feed.rest()
    }

    /// Neither what compresses the pages nor room for them as they are drawn can be had: the land is there in its plain colour, nothing is asked for or copied, and nothing is at work.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice().map(GroundASTC.isSupported) == true,
        "no GPU with hardware ASTC support"
    ))
    @MainActor func theLandIsThereWithoutRoomForItsPages() async throws {
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-roomless-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let tile = LandTests.tile(2, low: 400, high: 600) { _, _ in 500 },
            map = Data([0x1a, 0x0b, 0x0a, 0x09]) + Data("landcover".utf8)
        let feed = TileFeed(folder: folder, fetch: { url in (url.path.hasSuffix(".terrain") ? tile : map, 200) })
        let land = LandPart(pictures: 24 << 20), gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        land.picture.makeEncoder = { _ in for await _ in gate.stream { break }; return nil }
        // (what was there is gone by the time the other one is asked for)
        var hadRoom: Bool?
        land.picture.makeTexture = { [unowned picture = land.picture] device, d in
            if d.pixelFormat == .bgra8Unorm { hadRoom = picture.hasRoom; return nil }
            return device.makeTexture(descriptor: d)
        }
        let made = await WorldPicture(feed: feed) { $0.add(land) }, p = try #require(made)
        try #require(p.renderer.isBuilt)
        let c = p.camera(46.9489, 7.4391, 15.5, 45)
        // Pages are drawn, and wait to be copied.
        #expect(await p.rest(c, within: 20) { land.isThere && land.picture.took.count >= 4 })
        gate.continuation.yield()
        for _ in 0 ..< 2000 where land.picture.hasRoom { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!land.picture.hasRoom && !land.picture.isASTC && !land.picture.awaitsEncoder)
        #expect(hadRoom == false, "both were held at once")
        for i in 0 ..< 40 {
            let e = await p.draw(p.camera(46.9489, 7.4391 + Double(i) * 0.0002, 15.5, 45)).error
            #expect(e == nil)
        }
        #expect(await p.rest(c, within: 20) { land.isThere && !land.isAtWork })
        #expect(land.pictures == .few && !land.isBare && !land.picture.isAtWork && land.picture.numbers
            .wanted == 0 && land.picture.lastCopied == 0)
        // (what was there before a frame is a glaring pink)
        let ground = p.colour(CGPoint(x: 201, y: 700))
        #expect(ground.y > 0.3, "\(ground)")
        p.renderer.end()
        feed.rest()
    }

    /// Items 2 & 3: the encoder is tried out off-main without the pages' staging buffers; while the 3D world is hidden (`!isSeen`),
    /// fresh pages burst up to 6 per frame within `hiddenEncodeBudget` (4 ms default), and once shown (`isSeen`), ASTC reverts to `astcFreshMaxBatch = 1` / `encodeBudget`.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func groundPictureWarmsASTCOffMainAndBurstsWhileHidden() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let queue = try #require(device.makeCommandQueue())
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-hidden-burst-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let minimalPbf = Data([0x1a, 0x0b, 0x0a, 0x09]) + Data("landcover".utf8)
        let feed = TileFeed(folder: folder, fetch: { _ in (minimalPbf, 200) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        ctx.isSeen = false
        let store = LandStore()
        let picture = GroundPicture(memory: 64 << 20)
        try await picture.build(gpu)
        picture.configure(styleHashes: await GroundMaker.resolvedStyleHashes())
        picture.copyPrepBudget = 0.04 // below the 0.05 test-lift threshold so hidden vs shown budgets apply
        picture.hiddenEncodeBudget = 0.04 // generous so busy-Mac CPU never truncates the hidden burst test

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 45, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, scale: 3, time: 1.0)
        for _ in 0 ..< 300 where picture.took.count < 6 {
            feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(frame, ctx, store, isBusy: false)
            cmd.commit(); await cmd.completed()
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(picture.took.count >= 6, "at least 6 pages should be ready for hidden burst")

        // 1. While hidden (`!isSeen`): must upload > 1 page (up to 6) in a single frame even on ASTC.
        let cmd1 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd1)
        _ = picture.prepare(
            WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, scale: 3, time: 10.0),
            ctx,
            store,
            isBusy: false
        )
        picture.before(cmd1, WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, scale: 3, time: 10.0), ctx)
        cmd1.commit(); await cmd1.completed()
        #expect(picture.lastCopied >= 2 && picture.lastCopied <= GroundPicture.maxBatch,
                "hidden frame (`!isSeen`) must burst multiple fresh pages (2..6), got \(picture.lastCopied)")

        // 2. While hidden with tight `hiddenEncodeBudget = 0`: must cap at 1 page and leave remaining pages intact.
        let cam2 = MapCamera(
            middle: CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402),
            zoom: 15.5,
            pitch: 45,
            bearing: 15,
            size: CGSize(width: 402, height: 874)
        )
        let f2 = WorldFrame(cam2, anchor: LocalFrame(cam2.middle), shift: 408, rise: 1, scale: 3, time: 20.0)
        let before2 = picture.took.count
        for _ in 0 ..< 300 where picture.took.count - before2 < 4 {
            feed.deliver()
            let cmd = try #require(queue.makeCommandBuffer())
            gpu.ring.begin(cmd)
            _ = picture.prepare(f2, ctx, store, isBusy: false)
            cmd.commit(); await cmd.completed()
            try await Task.sleep(for: .milliseconds(5))
        }
        picture.hiddenEncodeBudget = 0.0
        let cmd2 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd2)
        _ = picture.prepare(f2, ctx, store, isBusy: false)
        picture.before(cmd2, f2, ctx)
        cmd2.commit(); await cmd2.completed()
        #expect(
            picture.lastCopied == 1,
            "tight hiddenEncodeBudget = 0 must upload exactly 1 page, got \(picture.lastCopied)"
        )

        // 3. Once shown (`isSeen = true`): ASTC reverts to `astcFreshMaxBatch = 1` per frame.
        ctx.isSeen = true
        picture.encodeBudget = 0.04
        let cmd3 = try #require(queue.makeCommandBuffer())
        gpu.ring.begin(cmd3)
        _ = picture.prepare(
            WorldFrame(cam2, anchor: LocalFrame(cam2.middle), shift: 408, rise: 1, scale: 3, time: 20.1),
            ctx,
            store,
            isBusy: false
        )
        picture.before(
            cmd3,
            WorldFrame(cam2, anchor: LocalFrame(cam2.middle), shift: 408, rise: 1, scale: 3, time: 20.1),
            ctx
        )
        cmd3.commit(); await cmd3.completed()
        if picture.isASTC {
            #expect(picture.lastCopied == GroundPicture.astcFreshMaxBatch,
                    "once shown (`isSeen`), fresh ASTC uploads must cap at astcFreshMaxBatch (\(GroundPicture.astcFreshMaxBatch)), got \(picture.lastCopied)")
        } else {
            #expect(picture.lastCopied >= 1)
        }
        feed.rest()
    }

    /// Item 4a: A concurrent `TileShelf.read` cache miss while `writeAsync` is in flight must never bump `latest[k]` or drop
    /// the disk write (reproduces the Bern `glyphs-2/2-0-0` loss), and `NamePart.coreGlyphs` covers only the 3 regularly used fonts `[1, 2, 3]`.
    @Test func tileShelfConcurrentReadMissNeverDropsInFlightWriteAsync() async throws {
        #expect(NamePart.coreGlyphs == [TileKey(1, 0, 0), TileKey(2, 0, 0), TileKey(3, 0, 0)])
        let root = FileManager.default.temporaryDirectory.appending(path: "shelf-read-race-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        var w = TileBlob.Writer()
        w.add([UInt8](repeating: 0x5A, count: 128))
        let blob = try w.blob()

        let count = 120
        let reader = TileShelf(folder: root, name: "glyphs", version: 2, limit: 20_000_000)
        let writer = TileShelf(folder: root, name: "glyphs", version: 2, limit: 20_000_000)
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for i in 0 ..< count {
                    let k = TileKey(2, i, 0)
                    writer.writeAsync(k, blob)
                    if i % 8 == 0 { await Task.yield() }
                }
            }
            group.addTask {
                for _ in 0 ..< 3 {
                    for i in 0 ..< count {
                        _ = reader.read(TileKey(2, i, 0))
                    }
                }
            }
        }
        writer.flush()

        // Verify on a fresh shelf reading purely from disk that 100% of written keys survived on disk.
        let fresh = TileShelf(folder: root, name: "glyphs", version: 2, limit: 20_000_000)
        var present = 0
        for i in 0 ..< count {
            if case .tile = fresh.read(TileKey(2, i, 0)) { present += 1 }
        }
        #expect(
            present == count,
            "concurrent read misses must never cancel writeAsync (survived \(present)/\(count) on disk)"
        )
    }

    /// What could not be written is not said to be on the disk, where it would be looked for in vain: it is fetched again. Once there is room it is kept like any other.
    @Test func whatCouldNotBeWrittenIsNotThere() async throws {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "shelf-full-\(UUID().uuidString)",
            directoryHint: .notDirectory
        )
        defer { try? FileManager.default.removeItem(at: root) }
        // (a file lies where the folder is to be)
        try Data([1]).write(to: root)
        var w = TileBlob.Writer()
        w.add([UInt8](repeating: 7, count: 64))
        let blob = try w.blob(), a = TileKey(12, 1, 1), b = TileKey(12, 2, 1), shelf = TileShelf(
            folder: root,
            name: "full",
            version: 1,
            limit: 20_000_000
        )
        for _ in 0 ..< 2000 where shelf.isOnDisk(a) == nil { try await Task.sleep(for: .milliseconds(5)) }
        try #require(shelf.isOnDisk(a) == false)
        shelf.writeAsync(a, blob)
        shelf.write(b, blob)
        shelf.flush()
        shelf.looksAnew()
        #expect(shelf.isOnDisk(a) == false && shelf.isOnDisk(b) == false && !shelf.hadFineOrScanning)
        if shelf.read(a) != nil || shelf.read(b) != nil { Issue.record("it is read from nowhere") }

        try FileManager.default.removeItem(at: root)
        shelf.writeAsync(a, blob)
        shelf.write(b, blob)
        shelf.flush()
        shelf.looksAnew()
        #expect(shelf.isOnDisk(a) == true && shelf.isOnDisk(b) == true && shelf.hadFineOrScanning)
        for k in [a, b] {
            guard case let .tile(t) = shelf.read(k)
            else { Issue.record("\(k) is not there"); continue }; #expect(t.bytes == blob.bytes)
        }
    }

    /// The first write in a folder has it tidied. A tile that is being written just then lies there under another name until it is whole: that is no rubbish.
    @Test func tidyingLeavesWhatIsBeingWritten() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "shelf-tidy-\(UUID().uuidString)"),
            folder = root.appending(path: "glyphs-2")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let writing = folder.appending(path: "2-9-0.sb-289b8a9c-NV1CAQ"),
            rubbish = folder.appending(path: "2-8-0.sb-289b8a9c-CoPvjL")
        for f in [writing, rubbish] { try Data([1, 2, 3]).write(to: f) }
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -7200)],
            ofItemAtPath: rubbish.path
        )
        var w = TileBlob.Writer()
        w.add([UInt8](repeating: 1, count: 64))
        let shelf = TileShelf(folder: root, name: "glyphs", version: 2, limit: 20_000_000)
        shelf.write(TileKey(2, 0, 0), try w.blob())
        for _ in 0 ..< 2000
            where FileManager.default.fileExists(atPath: rubbish.path) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!FileManager.default.fileExists(atPath: rubbish.path) && FileManager.default
            .fileExists(atPath: writing.path))
    }

    /// Item 4b: Warm-start local-settle gates hold transient non-land network requests while on-disk fine terrain finishes mounting
    /// (Gate A) and hold farther remote slow/building requests while closer on-disk cells finish mounting (Gate B) so warm starts
    /// make 0 network requests once parts settle, while cold starts and nearer uncached cells suffer 0 ms delay.
    @Test @MainActor func tileFeedWarmLocalGatesPreventTransientNetworkRequestsWithZeroColdDelay() async throws {
        struct MockSource: TileSource {
            let name: String, version = 1, networkHost = "3d.geo.admin.ch"
            let isLand: Bool, isSlow: Bool
            func url(_ key: TileKey) async throws
                -> URL?
            {
                URL(string: "https://3d.geo.admin.ch/\(name)/\(key.level)/\(key.x)/\(key.y)")
            }
            func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
                var w = TileBlob.Writer(); w.add([UInt8](data)); return try w.blob()
            }
        }
        var w = TileBlob.Writer(); w.add([UInt8](repeating: 0x33, count: 64))
        let blob = try w.blob()
        let payload = Data(repeating: 0x33, count: 64)

        // 1. Cold start (empty cache): non-land requests start immediately with 0 ms hold.
        let coldDir = FileManager.default.temporaryDirectory.appending(path: "warm-gate-cold-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: coldDir) }
        let coldNet = OSAllocatedUnfairLock(initialState: Set<String>())
        let coldFeed = TileFeed(folder: coldDir, fetch: { url in
            coldNet.withLock { _ = $0.insert(url.path) }
            return (payload, 200)
        })
        let coldLand = coldFeed.add(MockSource(name: "land", isLand: true, isSlow: false)) { _, _ in }
        let coldBase = coldFeed.add(MockSource(name: "base", isLand: false, isSlow: false)) { _, _ in }
        for _ in 0 ..< 100 where coldFeed.isShelfScanning(coldLand) { try await Task.sleep(for: .milliseconds(2)) }
        coldFeed.want(coldLand, [TileQueue.Wish(key: TileKey(15, 1, 1), rank: 100)])
        coldFeed.want(coldBase, [TileQueue.Wish(key: TileKey(14, 2, 2), rank: 120)])
        for _ in 0 ..< 100 where coldNet.withLock({ $0.count }) < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(
            coldNet.withLock { $0.contains("/base/14/2/2") },
            "cold start must never hold non-land network requests"
        )
        coldFeed.rest()

        // 2. Gate A (warm fine land on disk): holds transient uncached `base` until warm fine land finishes mounting + 1 settle frame.
        let warmDir = FileManager.default.temporaryDirectory.appending(path: "warm-gate-a-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: warmDir) }
        let landKey = TileKey(15, 10, 20)
        let preLand = TileShelf(folder: warmDir, name: "land", version: 1, limit: 20_000_000)
        preLand.write(landKey, blob)
        preLand.flush()

        let warmNet = OSAllocatedUnfairLock(initialState: [String]())
        var deliveredLand = false
        // (the feed's own clock stands still: how long the gates may be shut does not hang on how busy the Mac is)
        let time = OSAllocatedUnfairLock(initialState: 100.0)
        let warmFeed = TileFeed(folder: warmDir, clock: { time.withLock { $0 } }, fetch: { url in
            warmNet.withLock { $0.append(url.path) }
            return (payload, 200)
        })
        let wLand = warmFeed
            .add(MockSource(name: "land", isLand: true, isSlow: false)) { k, _ in
                if k == landKey { deliveredLand = true }
            }
        let wBase = warmFeed.add(MockSource(name: "base", isLand: false, isSlow: false)) { _, _ in }
        for _ in 0 ..< 100 where warmFeed.isShelfScanning(wLand) { try await Task.sleep(for: .milliseconds(2)) }

        warmFeed.want(wLand, [TileQueue.Wish(key: landKey, rank: 100)])
        warmFeed.want(wBase, [TileQueue.Wish(key: TileKey(14, 99, 99), rank: 150)])
        warmFeed.updateLocalLandState(storeBusy: true, frame: 1)
        for _ in 0 ..< 100 where !deliveredLand {
            warmFeed.deliver()
            try await Task.sleep(for: .milliseconds(3))
        }
        try await Task.sleep(for: .milliseconds(25))
        #expect(deliveredLand, "warm cached fine land must load immediately on local lane")
        let warmNetMid = warmNet.withLock { $0 }
        #expect(
            warmNetMid.isEmpty,
            "transient uncached base wish must be held while warm fine land mounts, got \(warmNetMid)"
        )

        // Settled frame: `updateLocalLandState(storeBusy: false)` fires `isLocalLandJustSettled`, part cancels transient wish -> 0 network requests!
        warmFeed.updateLocalLandState(storeBusy: false, frame: 2)
        #expect(
            warmFeed.isLocalLandJustSettled,
            "must signal 1-frame settle hook when warm fine land finishes mounting"
        )
        warmFeed.want(wBase, [])
        try await Task.sleep(for: .milliseconds(25))
        let warmNetAfter = warmNet.withLock { $0 }
        #expect(
            warmNetAfter.isEmpty,
            "cancelling transient wish on settle frame must yield 0 network requests, got \(warmNetAfter)"
        )
        warmFeed.rest()

        // 3. Gate B (warm cached buildings on disk): holds farther uncached cell until closer cached cells mount, while letting a nearer uncached cell start immediately.
        let bldDir = FileManager.default.temporaryDirectory.appending(path: "warm-gate-b-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: bldDir) }
        let cachedCell = TileKey(11, 1328, 1619)
        let farUncached = TileKey(11, 1328, 1620)
        let nearUncached = TileKey(11, 1328, 1618)
        let preBld = TileShelf(folder: bldDir, name: "buildings", version: 1, limit: 20_000_000)
        preBld.write(cachedCell, blob)
        preBld.flush()

        let bldNet = OSAllocatedUnfairLock(initialState: [String]())
        var deliveredCached = false
        let bldFeed = TileFeed(folder: bldDir, clock: { time.withLock { $0 } }, fetch: { url in
            bldNet.withLock { $0.append(url.path) }
            return (payload, 200)
        })
        let wBld = bldFeed
            .add(MockSource(name: "buildings", isLand: false, isSlow: true)) { k, _ in
                if k == cachedCell { deliveredCached = true }
            }
        for _ in 0 ..< 100 where bldFeed.isShelfScanning(wBld) { try await Task.sleep(for: .milliseconds(2)) }

        bldFeed.want(wBld, [
            TileQueue.Wish(key: cachedCell, rank: 200),
            TileQueue.Wish(key: farUncached, rank: 5000),
        ])
        bldFeed.updateLocalSlowState(source: wBld, storeBusy: true, frame: 1)
        for _ in 0 ..< 100 where !deliveredCached {
            bldFeed.deliver()
            try await Task.sleep(for: .milliseconds(3))
        }
        try await Task.sleep(for: .milliseconds(25))
        #expect(deliveredCached, "cached building cell must load immediately on local lane")
        let bldNetMid = bldNet.withLock { $0 }
        #expect(
            bldNetMid.isEmpty,
            "farther uncached cell must wait until closer cached cells mount and update crowd, got \(bldNetMid)"
        )

        // Settled frame drops the out-of-crowd far cell -> 0 network requests!
        bldFeed.updateLocalSlowState(source: wBld, storeBusy: false, frame: 2)
        #expect(
            bldFeed.isLocalSlowJustSettled(source: wBld),
            "must signal 1-frame settle hook when warm buildings finish mounting"
        )
        bldFeed.want(wBld, [])
        try await Task.sleep(for: .milliseconds(25))
        let bldNetAfter = bldNet.withLock { $0 }
        #expect(
            bldNetAfter.isEmpty,
            "dropping far cell on settle frame must yield 0 network requests, got \(bldNetAfter)"
        )

        // Verify a NEARER uncached cell (`rank 100 < 200`) is NOT held behind a farther cached cell (`rank 200`).
        bldFeed.want(wBld, [
            TileQueue.Wish(key: nearUncached, rank: 100),
            TileQueue.Wish(key: cachedCell, rank: 200),
        ])
        bldFeed.updateLocalSlowState(source: wBld, storeBusy: true, frame: 3)
        for _ in 0 ..< 100 where bldNet.withLock(\.isEmpty) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(
            bldNet.withLock { $0.contains("/buildings/11/1328/1618") },
            "nearer uncached building cell must start immediately without waiting on farther cached cells"
        )
        bldFeed.rest()

        // 4. The gates end by the clock and stay away: land from the disk that comes later (a pan) holds nothing back, though its store is still busy.
        let lateNet = OSAllocatedUnfairLock(initialState: Set<String>())
        let lateFeed = TileFeed(folder: warmDir, clock: { time.withLock { $0 } }, fetch: { url in
            lateNet.withLock { _ = $0.insert(url.path) }
            return (payload, 200)
        })
        let lLand = lateFeed.add(MockSource(name: "land", isLand: true, isSlow: false)) { _, _ in }
        let lBase = lateFeed.add(MockSource(name: "base", isLand: false, isSlow: false)) { _, _ in }
        for _ in 0 ..< 1000 where lateFeed.isShelfScanning(lLand) { try await Task.sleep(for: .milliseconds(2)) }
        lateFeed.want(lLand, [TileQueue.Wish(key: landKey, rank: 100)])
        lateFeed.want(lBase, [TileQueue.Wish(key: TileKey(14, 50, 50), rank: 150)])
        lateFeed.updateLocalLandState(storeBusy: true, frame: 1)
        #expect(lateFeed.isWarmLandLoading, "land kept from before shuts the gate")
        let later = TileFeed.landGateLimit + 0.01
        time.withLock { $0 += later }
        #expect(!lateFeed.isWarmLandLoading)
        lateFeed.updateLocalLandState(storeBusy: true, frame: 2)
        for _ in 0 ..< 1000 where lateNet.withLock(\.isEmpty) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(
            lateNet.withLock { $0.contains("/base/14/50/50") },
            "after its time the gate lets everything out, busy store or not"
        )
        lateFeed.want(lLand, [TileQueue.Wish(key: landKey, rank: 100)])
        lateFeed.want(lBase, [TileQueue.Wish(key: TileKey(14, 51, 50), rank: 150)])
        lateFeed.updateLocalLandState(storeBusy: true, frame: 3)
        #expect(!lateFeed.isWarmLandLoading, "and does not shut again")
        for _ in 0 ..< 1000
            where !lateNet.withLock({ $0.contains("/base/14/51/50") }) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(lateNet.withLock { $0.contains("/base/14/51/50") })
        lateFeed.rest()

        // 5. What the network brings on a first start does not count as kept: the first building there holds back no other.
        let firstDir = FileManager.default.temporaryDirectory.appending(path: "warm-gate-first-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: firstDir) }
        let firstNet = OSAllocatedUnfairLock(initialState: Set<String>())
        let firstFeed = TileFeed(folder: firstDir, clock: { time.withLock { $0 } }, fetch: { url in
            firstNet.withLock { _ = $0.insert(url.path) }
            return (payload, 200)
        })
        let fBld = firstFeed.add(MockSource(name: "buildings", isLand: false, isSlow: true)) { _, _ in }
        for _ in 0 ..< 1000 where firstFeed.isShelfScanning(fBld) { try await Task.sleep(for: .milliseconds(2)) }
        var hasCome = false
        firstFeed.arrived = { hasCome = true }
        firstFeed.want(fBld, [TileQueue.Wish(key: cachedCell, rank: 200)])
        for _ in 0 ..< 1000 where !hasCome { try await Task.sleep(for: .milliseconds(2)) }
        #expect(hasCome)
        // (it lies ready and is not handed over yet: on the disk by now, but not kept from before)
        firstFeed.updateLocalSlowState(source: fBld, storeBusy: true, frame: 1)
        firstFeed.want(fBld, [TileQueue.Wish(key: cachedCell, rank: 200), TileQueue.Wish(key: farUncached, rank: 5000)])
        for _ in 0 ..< 1000
            where !firstNet
            .withLock({ $0.contains("/buildings/11/1328/1620") }) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(firstNet.withLock { $0.contains("/buildings/11/1328/1620") }, "a first start waits for no gate")
        firstFeed.rest()
    }

    /// While the flat map and the houses nearby come first, its servers are not asked for the world's own ground, and the houses keep all their seats though the ground is bare. What is
    /// on the disk comes all the same, and the rest as soon as it is its turn.
    @Test @MainActor func mapTilesWaitForTheirTurn() async throws {
        nonisolated struct MockSource: TileSource {
            let name: String, networkHost: String, isGround: Bool, isSlow: Bool, version = 1
            func url(_ k: TileKey) -> URL? {
                URL(string: "https://\(networkHost)/\(name)/\(k.level)/\(k.x)/\(k.y)")
            }
            func decode(_ data: Data,
                        _ key: TileKey) throws -> TileBlob?
            {
                var w = TileBlob.Writer(); w.add(
                    [UInt8](data)
                ); return try w
                    .blob()
            }
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "turns-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = TileKey(14, 1, 1), shelf = TileShelf(folder: folder, name: "base", version: 1, limit: 20_000_000)
        var w = TileBlob.Writer()
        w.add([UInt8](repeating: 7, count: 64))
        shelf.write(kept, try w.blob())
        shelf.flush()

        // (nothing ever comes from the network: so many are on their way as there are seats)
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        let feed = TileFeed(folder: folder, fetch: { url in
            asked.withLock { $0.append(url.path) }
            try await Task.sleep(for: .seconds(600))
            return (Data([1]), 200)
        })
        func count(_ name: String) -> Int {
            asked.withLock { $0.count { $0.hasPrefix("/\(name)/") } }
        }
        var came: [TileKey] = []
        let base = feed.add(MockSource(
            name: "base",
            networkHost: "vectortiles.geo.admin.ch",
            isGround: true,
            isSlow: false
        )) { k, _ in came.append(k) }
        let houses = feed.add(MockSource(
            name: "buildings",
            networkHost: "3d.geo.admin.ch",
            isGround: false,
            isSlow: true
        )) { _, _ in }
        for _ in 0 ..< 1000 where feed.isShelfScanning(base) { try await Task.sleep(for: .milliseconds(2)) }

        feed.holdsMapTiles = true
        #expect(!feed.isHolding, "nothing is wanted yet")
        feed.want(
            base,
            [TileQueue.Wish(key: kept, rank: 90)] + (0 ..< 4).map { TileQueue.Wish(
                key: TileKey(14, 10 + $0, 1),
                rank: 100
            ) }
        )
        feed.want(houses, (0 ..< 20).map { TileQueue.Wish(key: TileKey(11, 1300 + $0, 1600), rank: 200 + Float($0)) })
        #expect(feed.isHolding)
        for _ in 0 ..< 1000
            where count("buildings") < 8 || came.isEmpty { feed.deliver(); try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(came == [kept] && count("base") == 0 && count("buildings") == 8, "\(asked.withLock { $0 })")

        feed.holdsMapTiles = false
        for _ in 0 ..< 1000 where count("base") < 4 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(count("base") == 4 && !feed.isHolding)
        feed.rest()
    }

    /// A map that is hardly tilted may be tilted as far as ever: the eye would then stand over land outside the picture, of which only what the app brings along is there at first, here 90 m too high.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func coarseLandBesideThePictureDoesNotHoldTheTiltBack() async throws {
        let coarse = LandTests.tile(2, low: 400, high: 600) { _, _ in 537 }, fine = LandTests.tile(
            2,
            low: 400,
            high: 600
        ) { _, _ in 447 }
        // (each direction on a new map: what one has brought would do for the next)
        for bearing in stride(from: 0.0, to: 360, by: 45) {
            let folder = FileManager.default.temporaryDirectory.appending(path: "eye-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let feed = TileFeed(folder: folder, fetch: { url in
                guard url.path.hasSuffix(".terrain") else { return (Data(), 404) }
                return (Int(url.path.split(separator: "/").suffix(3).first ?? "") ?? 0 > 9 ? fine : coarse, 200)
            })
            let land = LandPart(), p = try #require(await WorldPicture(
                size: CGSize(width: 402, height: 874),
                feed: feed
            ) { $0.add(land) })
            p.renderer.context.isSeen = true
            let camera = p.camera(46.5167, 6.6291, 18.5, 20, bearing)
            var still = 0
            let until = ContinuousClock.now + .seconds(60)
            while still < 50, ContinuousClock.now < until {
                p.prepare(camera)
                try await Task.sleep(for: .milliseconds(10))
                still = feed.isBusy || land.store.isBusy ? 0 : still + 1
            }
            #expect(still == 50, "it comes to rest")
            #expect(
                p.renderer.highest(camera) == 60,
                "towards \(bearing) it may tilt to \(p.renderer.highest(camera)) only"
            )
            feed.rest()
        }
    }
}

private nonisolated final class StreamingStubProtocol: URLProtocol, @unchecked Sendable {
    struct State { var stopped = false, sent = 0 }
    static let stats = OSAllocatedUnfairLock(initialState: State())
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else { return }
        if url.path == "/huge-header" {
            // Include Content-Type so CFNetwork delivers `didReceive response:` immediately without waiting to MIME-sniff body bytes.
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/octet-stream", "Content-Length": "50000000"]
            )!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(200)) {
                if !self.cancelled.withLock({ $0 }) { self.client?.urlProtocolDidFinishLoading(self) }
            }
            return
        }
        if url.path == "/small-chunks" {
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/octet-stream"]
            )!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            let chunk = Data(repeating: 0x42, count: 16 * 1024)
            DispatchQueue.global(qos: .userInitiated).async {
                for _ in 0 ..< 16 {
                    if self.cancelled.withLock({ $0 }) { return }
                    self.client?.urlProtocol(self, didLoad: chunk)
                }
                self.client?.urlProtocolDidFinishLoading(self)
            }
            return
        }
        let resp = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/octet-stream"]
        )!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        let chunk = Data(repeating: 0x41, count: 128 * 1024)
        DispatchQueue.global(qos: .userInitiated).async {
            for _ in 0 ..< 200 {
                if self.cancelled.withLock({ $0 }) { return }
                Self.stats.withLock { $0.sent += chunk.count }
                self.client?.urlProtocol(self, didLoad: chunk)
                Thread.sleep(forTimeInterval: 0.002)
            }
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        cancelled.withLock { $0 = true }
        Self.stats.withLock { $0.stopped = true }
    }
}
