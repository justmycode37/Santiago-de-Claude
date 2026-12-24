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
        func url(_ k: TileKey) -> URL? { URL(string: "https://\(host)/\(name)/\(k.x)") }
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
        feed.want(netSrc, (0..<30).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        try await Task.sleep(for: .milliseconds(20))
        feed.want(localSrc, [TileQueue.Wish(key: TileKey(6, 1, 1), rank: 500)])

        for _ in 0..<200 where !gotLocal {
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
        feed.want(src, (0..<16).map { TileQueue.Wish(key: TileKey(12, $0, 0), rank: Float($0)) })
        for _ in 0..<400 where done < 16 {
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
        let land = feed.add(NetSource(name: "land-fast", isSlow: false, host: "3d.geo.admin.ch")) { _, _ in gotLand += 1 }
        feed.want(houses, (0..<30).map { TileQueue.Wish(key: TileKey(11, $0, 0), rank: Float($0)) })
        try await Task.sleep(for: .milliseconds(30))
        feed.want(land, (0..<8).map { TileQueue.Wish(key: TileKey(12, $0, 0), rank: 1000 + Float($0)) })

        for _ in 0..<250 where gotLand < 8 {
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
        feed.want(src, (0..<12).map { TileQueue.Wish(key: TileKey(11, $0, 0), rank: Float($0)) })
        for _ in 0..<400 where empties < 12 {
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
        feed.want(src, (0..<14).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        for _ in 0..<400 where done < 14 {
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
        let houses = feed.add(NetSource(name: "near-houses", isSlow: true, host: "3d.geo.admin.ch")) { _, _ in gotHouses += 1 }
        let ground = feed.add(NetSource(name: "ground-vec", isSlow: false, host: "vectortiles.geo.admin.ch")) { _, _ in gotGround += 1 }

        feed.want(land, (0..<30).map { TileQueue.Wish(key: TileKey(12, $0, 0), rank: Float($0)) })
        feed.want(houses, (0..<8).map { TileQueue.Wish(key: TileKey(11, $0, 0), rank: 500 + Float($0)) })
        feed.want(ground, (0..<8).map { TileQueue.Wish(key: TileKey(14, $0, 0), rank: 600 + Float($0)) })

        for _ in 0..<250 where gotHouses < 8 || gotGround < 8 {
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
            #expect(url.host == source.networkHost, "\(source.name) networkHost (\(source.networkHost)) must match URL host (\(url.host ?? "nil"))")
        }
    }

    /// Low Data Mode applies before LandPart's first request; 429/Retry-After pauses the whole host at once; bare 503 backs off the failing tile and pauses the host only after 3 in a row (2 s, then longer).
    @Test @MainActor func lowDataModeCapsFirstFrameAndBusyPausesWholeHost() async throws {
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
        let vec = feed.add(NetSource(name: "vec-ok", isSlow: false, host: "vectortiles.geo.admin.ch")) { _, _ in gotVec += 1 }

        feed.want(land, [TileQueue.Wish(key: TileKey(12, 1, 1), rank: 1)])
        for _ in 0..<100 where feed.counts.failed == 0 { try await Task.sleep(for: .milliseconds(5)) }
        feed.want(houses, [TileQueue.Wish(key: TileKey(11, 1, 1), rank: 10)])
        feed.want(vec, [TileQueue.Wish(key: TileKey(14, 1, 1), rank: 20)])
        for _ in 0..<100 where gotVec == 0 { try await Task.sleep(for: .milliseconds(5)); feed.deliver() }
        try await Task.sleep(for: .milliseconds(40))
        feed.rest()
        let h = hits.withLock { $0 }
        #expect(h.houses == 0, "429 on 3d.geo.admin.ch must pause sibling sources on the same host")
        #expect(gotVec == 1 && h.vectortiles == 1, "other hosts must keep running when 3d.geo.admin.ch is paused")

        // 2. Bare 503 (without Retry-After) backs off that tile as `.failed` without pausing the host until 3 occur in a row (2 s, then 4 s).
        var q = TileQueue()
        q.host = [0: "3d.geo.admin.ch", 1: "3d.geo.admin.ch", 2: "vectortiles.geo.admin.ch"]
        q.want(0, (0..<5).map { TileQueue.Wish(key: TileKey(12, $0, 0), rank: Float($0)) })
        q.want(1, [TileQueue.Wish(key: TileKey(11, 9, 0), rank: 50)])
        q.want(2, [TileQueue.Wish(key: TileKey(14, 9, 0), rank: 60)])
        let j0 = q.start(now: 10, upTo: 1, maxSlow: 0, matching: { $0.source == 0 })
        #expect(j0.count == 1)
        // 1st bare 503: tile 0 backed off until 12, sibling source 1 on same host still starts at t=10!
        q.finish(j0[0], .unavailable, now: 10)
        let sib1 = q.start(now: 10, upTo: 1, maxSlow: 0, matching: { $0.source == 1 })
        #expect(sib1.count == 1, "a single bare 503 must not pause the whole host")
        // 2nd bare 503 on tile 1: still no host pause.
        let j1 = q.start(now: 10, upTo: 1, maxSlow: 0, matching: { $0.source == 0 })
        #expect(j1.first?.key.x == 1, "failed tile 0 must be backed off and not asked first again")
        q.finish(j1[0], .unavailable, now: 10)
        // 3rd bare 503 in a row -> pauses 3d.geo.admin.ch for 2 s (until t=12), vectortiles keeps running!
        let j2 = q.start(now: 10, upTo: 1, maxSlow: 0, matching: { $0.source == 0 })
        #expect(j2.first?.key.x == 2)
        q.finish(j2[0], .unavailable, now: 10)
        q.finish(sib1[0], .failed, now: 10)
        #expect(q.start(now: 11, upTo: 4, maxSlow: 0, matching: { $0.source == 0 || $0.source == 1 }).isEmpty, "3rd bare 503 must pause host for 2 s")
        #expect(q.start(now: 11, upTo: 1, maxSlow: 0, matching: { $0.source == 2 }).count == 1, "other host must stay unpaused")
        // At t=12, host unpauses; a 4th consecutive bare 503 extends the host pause to 4 s (until t=16).
        let j3 = q.start(now: 12, upTo: 1, maxSlow: 0, matching: { $0.source == 0 })
        #expect(j3.count == 1)
        q.finish(j3[0], .unavailable, now: 12)
        #expect(q.start(now: 15, upTo: 4, maxSlow: 0, matching: { $0.source == 0 }).isEmpty, "4th bare 503 must lengthen host pause to 4 s")
        let j4 = q.start(now: 16, upTo: 1, maxSlow: 0, matching: { $0.source == 0 })
        #expect(j4.count == 1)
        // A successful response resets the bare-503 streak.
        q.finish(j4[0], .tile, now: 16)
        let j5 = q.start(now: 16, upTo: 1, maxSlow: 0, matching: { $0.source == 0 })
        let first = try #require(j5.first)
        q.finish(first, .unavailable, now: 16)
        #expect(!q.start(now: 16, upTo: 1, maxSlow: 0, matching: { $0.source == 0 }).isEmpty, "streak must reset after a tile succeeds")

        // 2b. Burst of 16 simultaneous bare 503s counts as one pause (2 s), NOT 30 s; the next failure after that pause extends to 4 s.
        var burst = TileQueue()
        burst.host = [0: "3d.geo.admin.ch", 1: "3d.geo.admin.ch"]
        burst.want(0, (0..<20).map { TileQueue.Wish(key: TileKey(12, $0, 0), rank: Float($0)) })
        burst.want(1, [TileQueue.Wish(key: TileKey(11, 99, 0), rank: 50)])
        let wave = burst.start(now: 100, upTo: 16, maxSlow: 0, matching: { $0.source == 0 })
        #expect(wave.count == 16)
        // All 16 in-flight requests return bare 503 together at t=100 (and even a straggler returning at t=102.1 must not escalate).
        for job in wave.prefix(15) { burst.finish(job, .unavailable, now: 100) }
        #expect(burst.start(now: 101, upTo: 4, maxSlow: 0, matching: { $0.source == 0 || $0.source == 1 }).isEmpty, "burst of 503s must pause host for 2 s")
        // Straggler from the same pre-pause wave returning after t=102 must NOT escalate to 4 s.
        burst.finish(wave[15], .unavailable, now: 102.1)
        let afterTwoSec = burst.start(now: 102.2, upTo: 1, maxSlow: 0, matching: { $0.source == 1 })
        #expect(afterTwoSec.count == 1, "16 simultaneous bare 503s must pause only 2 s, not escalate to 30 s")
        // A NEW request started after the 2 s pause failing with bare 503 escalates to 4 s (until t=106.2).
        if let afterTwo = afterTwoSec.first {
            burst.finish(afterTwo, .unavailable, now: 102.2)
            #expect(burst.start(now: 105.5, upTo: 4, maxSlow: 0, matching: { $0.source == 0 || $0.source == 1 }).isEmpty, "next failure after 2 s pause must escalate to 4 s")
            #expect(burst.start(now: 106.3, upTo: 1, maxSlow: 0, matching: { $0.source == 0 }).count == 1)
        }

        // 3. WorldContext.lean updates feed.isConstrained immediately (even before the first LandPart.prepare frame).
        guard let device = MTLCreateSystemDefaultDevice(), let gpu = WorldGPU(device) else { return }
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
        let bigSrc = feed.add(NetSource(name: "big-gpu", countsTowardUpload: true)) { _, b in if b != nil { gotBig += 1 } }
        let vecSrc = feed.add(NetSource(name: "vec-bg", countsTowardUpload: false)) { _, b in if b != nil { gotVec += 1 } }
        feed.want(bigSrc, [TileQueue.Wish(key: TileKey(11, 1, 1), rank: 10)])
        feed.want(vecSrc, [TileQueue.Wish(key: TileKey(14, 1, 1), rank: 20)])

        // Wait until both tiles finished loading into `ready` before calling a single `deliver`.
        for _ in 0..<200 where feed.counts.decoded < 2 { try await Task.sleep(for: .milliseconds(5)) }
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
        feed1.want(s1, (0..<6).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        for _ in 0..<200 where got1 < 6 { try await Task.sleep(for: .milliseconds(5)); feed1.deliver() }
        #expect(got1 == 6)

        // Immediately open a second offline feed on the same folder (even if async disk writes are still flushing).
        let feed2 = TileFeed(folder: folder, fetch: { _ in throw URLError(.notConnectedToInternet) })
        var got2 = 0
        let s2 = feed2.add(NetSource(name: "journal-test")) { _, b in if b != nil { got2 += 1 } }
        feed2.want(s2, (0..<6).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        for _ in 0..<200 where got2 < 6 { try await Task.sleep(for: .milliseconds(5)); feed2.deliver() }
        #expect(got2 == 6 && feed2.counts.disk == 6 && feed2.counts.failed == 0)

        // Wait until all 6 files actually exist on disk, copy the folder to a new URL (empty ShelfJournal), and verify offline reads from real disk files.
        let sub = folder.appending(path: "journal-test-1")
        for _ in 0..<200 {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: sub.path)) ?? []
            if files.count >= 6 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let diskFiles = (try? FileManager.default.contentsOfDirectory(atPath: sub.path)) ?? []
        #expect(diskFiles.count == 6)
        try FileManager.default.copyItem(at: folder, to: copied)
        let feed3 = TileFeed(folder: copied, fetch: { _ in throw URLError(.notConnectedToInternet) })
        var got3 = 0
        let s3 = feed3.add(NetSource(name: "journal-test")) { _, b in if b != nil { got3 += 1 } }
        feed3.want(s3, (0..<6).map { TileQueue.Wish(key: TileKey(10, $0, 0), rank: Float($0)) })
        for _ in 0..<200 where got3 < 6 { try await Task.sleep(for: .milliseconds(5)); feed3.deliver() }
        #expect(got3 == 6 && feed3.counts.disk == 6 && feed3.counts.failed == 0)
    }

    /// `TileShelf` enforces its disk byte limit on the very first write of a session, trimming oversized folders from earlier runs even after a single tiny write.
    @Test func tileShelfEnforcesLimitOnFirstWrite() throws {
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
        for i in 0..<10 {
            let file = sub.appending(path: "10-\(i)-0")
            try existing.data.write(to: file)
            try FileManager.default.setAttributes([.modificationDate: baseDate.addingTimeInterval(Double(i) * 10)], ofItemAtPath: file.path)
        }

        // Open a fresh shelf with limit = 10 KB and write one tiny tile (< 10% of limit).
        let shelf = TileShelf(folder: folder, name: "trim", version: 1, limit: 10_000)
        var tinyW = TileBlob.Writer()
        tinyW.add([UInt8](repeating: 1, count: 64))
        shelf.write(TileKey(10, 99, 0), try tinyW.blob())

        let urls = try FileManager.default.contentsOfDirectory(at: sub, includingPropertiesForKeys: [.fileSizeKey])
        let totalBytes = urls.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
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
        let filtered = BuildingChoice.wishes(f, BuildingSets.built.sets, .init(most: .max), reach: BuildingChoice.reach, land: 800) { _ in false }
        #expect(rawCount > 500)
        #expect(filtered.count < rawCount / 2, "expected index to eliminate >50% of absent cells (\(filtered.count) vs \(rawCount))")

        // Verify screen-center cell beats edge cell at similar distance in Bern.
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let bCam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let bf = WorldFrame(bCam, anchor: LocalFrame(bern), shift: 540, rise: 1)
        let wishes = BuildingChoice.wishes(bf, [BuildingSets.built.sets[0]], .init(most: .max), reach: BuildingChoice.reach, land: 540) { _ in false }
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
        #expect(c.rank / Float(c.away) < e.rank / Float(e.away) * 0.85, "center cell should have strictly lower rank/distance ratio than edge cell")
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
        let builtWishes = Set(BuildingChoice.wishes(f, BuildingSets.built.sets, .init(most: .max), reach: BuildingChoice.reach, land: 800) { _ in false }.map(\.key))
        let newerWishes = Set(BuildingChoice.wishes(f, newerSets.sets, .init(most: .max), reach: BuildingChoice.reach, land: 800) { _ in false }.map(\.key))
        #expect(newerWishes.count > builtWishes.count * 2, "new building release must bypass bundled bitmap and ask for all seen cells")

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
        func appendU32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { bad.append(contentsOf: $0) } }
        let garbage = Data([0xde, 0xad, 0xbe, 0xef, 0x00, 0x01, 0x02, 0x03])
        appendU32(1); appendU32(1); appendU32(0) // version=1, count=1, reserved=0
        appendU32(4); appendU32(20250101); appendU32(10); appendU32(64); appendU32(40); appendU32(UInt32(garbage.count))
        bad.append(garbage)
        let damaged = try #require(WorldIndex(bad))
        #expect(damaged.hasLand(missingLand, day: 20250101) == nil)
        #expect(damaged.hasLand(missingLand, day: 20250101) == nil)

        // 5. Concurrent `warm()` calls share a single Task so bundled tables are never unpacked twice in parallel.
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<6 { group.addTask { await damaged.warm() } }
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
        // With empty slots, virtual descent immediately requests z6..z10 in one pass.
        var tree = LandTree()
        tree.choose(f, error: 0.5, slots: [:], empty: [])
        let emptyLevels = Set(tree.wishes.map { Int($0.key.level) })
        #expect(emptyLevels.contains(6) && emptyLevels.contains(9) && emptyLevels.contains(10))

        // Once z6..z9 overview tiles are loaded, one single choose() immediately requests z10..z15+ in parallel, coarse-first.
        var slots: [TileKey: LandSlot] = [:]
        var k = LandGrid.key(9, bern)
        var chain: [TileKey] = []
        while k.level >= LandTree.first { chain.append(k); k = LandGrid.parent(k) }
        for tileKey in chain.reversed() {
            let s = try LandTests.sheet(tileKey, 2, low: 500, high: 600) { _, _ in 540 }
            slots[tileKey] = LandSlot(s, steps: .init(), place: slots.count, born: 0)
        }
        for y in LandGrid.bounds(LandTree.first).y { for x in LandGrid.bounds(LandTree.first).x {
            let rk = TileKey(LandTree.first, x, y)
            if slots[rk] == nil {
                let s = try LandTests.sheet(rk, 2, low: 500, high: 600) { _, _ in 540 }
                slots[rk] = LandSlot(s, steps: .init(), place: slots.count, born: 0)
            }
        } }
        tree.choose(f, error: 0.5, slots: slots, empty: [])
        let deepLevels = Set(tree.wishes.map { Int($0.key.level) })
        #expect(deepLevels.contains(10) && deepLevels.contains(12) && deepLevels.contains(14) && deepLevels.contains(15))
        let z10Min = tree.wishes.filter { $0.key.level == 10 }.map(\.rank).min() ?? .infinity
        let z15Min = tree.wishes.filter { $0.key.level == 15 }.map(\.rank).min() ?? 0
        #expect(z10Min < z15Min, "coarse levels must rank ahead of finer levels")

        // BFS invariant: predicted tiles (level >= 11) must be emitted level-by-level (non-decreasing) so coarse z11..z14 tiles across the whole view precede deep z15..z18 tiles.
        let predictedLevels = tree.wishes.filter { $0.key.level >= 11 }.map { Int($0.key.level) }
        #expect(!predictedLevels.isEmpty && predictedLevels == predictedLevels.sorted(), "BFS must emit predicted levels in non-decreasing order")
    }

    /// Predicted deeper terrain (z11+) ranks strictly behind near buildings in Lauterbrunnen so Alpine terrain prediction never starves first houses.
    @Test @MainActor func predictedTerrainRanksBehindNearBuildings() async throws {
        await WorldIndex.app?.warm()
        let lauter = CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091)
        let cam = MapCamera(middle: lauter, zoom: 14.2, pitch: 60, bearing: 180, size: CGSize(width: 402, height: 874))
        let f = WorldFrame(cam, anchor: LocalFrame(lauter), shift: 800, rise: 1, time: 10)
        var slots: [TileKey: LandSlot] = [:]
        var k = LandGrid.key(9, lauter)
        var chain: [TileKey] = []
        while k.level >= LandTree.first { chain.append(k); k = LandGrid.parent(k) }
        for tileKey in chain.reversed() {
            let s = try LandTests.sheet(tileKey, 2, low: 700, high: 900) { _, _ in 800 }
            slots[tileKey] = LandSlot(s, steps: .init(), place: slots.count, born: 0)
        }
        for y in LandGrid.bounds(LandTree.first).y { for x in LandGrid.bounds(LandTree.first).x {
            let rk = TileKey(LandTree.first, x, y)
            if slots[rk] == nil {
                let s = try LandTests.sheet(rk, 2, low: 700, high: 900) { _, _ in 800 }
                slots[rk] = LandSlot(s, steps: .init(), place: slots.count, born: 0)
            }
        } }
        var tree = LandTree()
        tree.choose(f, error: 0.5, slots: slots, empty: [])
        let nearBuildingRank = try #require(BuildingChoice.wishes(f, BuildingSets.built.sets, .init(most: 300), reach: BuildingChoice.reach, land: 800) { _ in false }.map(\.rank).min())
        let directZ10Max = try #require(tree.wishes.filter { $0.key.level == 10 }.map(\.rank).max())
        let predictedMin = try #require(tree.wishes.filter { $0.key.level >= 11 }.map(\.rank).min())
        #expect(directZ10Max < nearBuildingRank, "direct next terrain level (\(directZ10Max)) should precede near buildings (\(nearBuildingRank))")
        #expect(predictedMin > nearBuildingRank, "predicted deeper terrain (\(predictedMin)) must rank behind first near buildings (\(nearBuildingRank))")
    }

    /// `LandStore` persists pre-baked GPU-layout meshes on disk so a warm store uploads child geometry immediately, opens `LandSheet` off the main thread (accounting for its memory), and renders through `LandTree.choose`.
    @Test @MainActor func landStoreCachesGPULayoutMeshesForWarmStart() async throws {
        guard let device = MTLCreateSystemDefaultDevice(), let gpu = WorldGPU(device) else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-gpu-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let parent = LandGrid.key(6, bern)
        let child = LandGrid.child(parent, 0)
        let parentBlob = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { x, y in 520 + 80 * x + 40 * y }), parent).blob()
        let childBlob = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { x, y in 540 + 60 * x + 20 * y }), child).blob()

        // Cold store writes both tiles and persists baked GPU-layout files on disk.
        let cold = LandStore()
        cold.configureCache(folder: folder)
        var coldDone = 0
        cold.put(parent, parentBlob, gpu, now: { 1 }) { coldDone += 1 }
        for _ in 0..<200 where cold.slots[parent] == nil { try await Task.sleep(for: .milliseconds(5)) }
        cold.put(child, childBlob, gpu, now: { 2 }) { coldDone += 1 }
        for _ in 0..<200 where cold.slots[child] == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(cold.slots[child] != nil && coldDone == 2)

        // Wait until the baked file physically exists on disk.
        var bakedFile: URL?
        for _ in 0..<200 where bakedFile == nil {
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
        let mid = CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - (childRect.north + childRect.south)))) * 180 / .pi,
                                         longitude: (childRect.west + childRect.east) * 180 - 180)
        let warm = LandStore()
        warm.configureCache(folder: folder)
        warm.put(child, childBlob, gpu, now: { 3 }) {}
        try await Task.sleep(for: .milliseconds(40))
        #expect(warm.slots[child] == nil, "baked child without parent in slots must not publish as fine land")
        #expect(warm.height(at: mid) == nil && warm.off(at: mid) == nil, "height/off must not report an undrawn orphan child")
        #expect(warm.isComing(child), "baked child awaiting parent must wait in early")

        // Loading parent cascades the pre-baked child straight from disk (reusing its pre-opened sheet) and renders through `LandTree.choose`.
        warm.put(parent, parentBlob, gpu, now: { 3 }) {}
        for _ in 0..<200 where warm.slots[child]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        let warmSlot = try #require(warm.slots[child])
        let sheet = try #require(warmSlot.sheet)
        let warmPlace = try #require(warm.places[warmSlot.place])
        #expect(warmSlot.key == child && warmSlot.steps.most > 0)
        #expect(warmPlace.bytes >= warmPlace.slice.bytes + sheet.bytes, "off-main LandSheet memory must be counted in LandStore place bytes")
        #expect(warm.bytes >= warmPlace.slice.bytes + sheet.bytes, "off-main LandSheet memory must be counted in LandStore.bytes")

        let cam = MapCamera(middle: mid, zoom: 10, pitch: 55, bearing: 0, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(mid), shift: 560, rise: 1, time: 10)
        var tree = LandTree()
        tree.choose(frame, error: 0.5, slots: warm.slots, empty: warm.empty)
        #expect(tree.tiles >= 1 && !tree.runs.isEmpty && tree.visited.contains(warmSlot.place))
        let h = try #require(warm.height(at: mid))
        #expect(h > 530 && h < 640)
    }

    /// Corrupt baked `land-gpu` files (NaN header, out-of-range index, out-of-range part) and damaged source tiles alongside a valid baked file never trap and fall back cleanly.
    @Test @MainActor func damagedBakedLandAndSourceFallBackWithoutCrash() async throws {
        guard let device = MTLCreateSystemDefaultDevice(), let gpu = WorldGPU(device) else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-bad-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let parent = LandGrid.key(6, CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391))
        let child = LandGrid.child(parent, 0)
        let parentBlob = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { x, y in 520 + 80 * x + 40 * y }), parent).blob()
        let childBlob = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { x, y in 540 + 60 * x + 20 * y }), child).blob()

        // Seed a valid baked file first.
        let cold = LandStore()
        cold.configureCache(folder: folder)
        cold.put(parent, parentBlob, gpu, now: { 1 }) {}
        for _ in 0..<200 where cold.slots[parent] == nil { try await Task.sleep(for: .milliseconds(5)) }
        cold.put(child, childBlob, gpu, now: { 2 }) {}
        for _ in 0..<200 where cold.slots[child] == nil { try await Task.sleep(for: .milliseconds(5)) }

        var bakedFile: URL?
        for _ in 0..<200 where bakedFile == nil {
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
            let target = copyFolder.appending(path: file.deletingLastPathComponent().lastPathComponent).appending(path: file.lastPathComponent)
            var bad = validBaked
            mutate(&bad)
            try bad.write(to: target, options: .atomic)

            let store = LandStore()
            store.configureCache(folder: copyFolder)
            store.put(parent, parentBlob, gpu, now: { 1 }) {}
            for _ in 0..<200 where store.slots[parent]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
            store.put(child, childBlob, gpu, now: { 2 }) {}
            for _ in 0..<200 where store.slots[child]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
            let slot = try #require(store.slots[child])
            let sheet = try #require(slot.sheet)
            let place = try #require(store.places[slot.place])
            #expect(slot.parts.allSatisfy { Int($0.first) + Int($0.count) <= sheet.corners }, "corrupt baked parts must be rejected before publish")
            let idxPtr = (place.slice.contents + place.triangles).bindMemory(to: UInt16.self, capacity: sheet.corners)
            let allIndicesValid = (0..<sheet.corners).allSatisfy { Int(idxPtr[$0]) < sheet.points }
            #expect(allIndicesValid, "corrupt baked vertex index 0xFFFF must never be uploaded to GPU")
        }

        // 1. NaN in head[2] (points) must not trap `Int(head[2])`.
        try await verifyCorruptBakedFallsBack { data in
            let nan = Float.nan
            let off = validBlob.offset(0) + 2 * MemoryLayout<Float>.stride
            withUnsafeBytes(of: nan) { data.replaceSubrange(off..<off + 4, with: $0) }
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
            withUnsafeBytes(of: huge) { data.replaceSubrange(off..<off + 4, with: $0) }
        }

        // 4. Valid baked file + damaged sourceBlob must never trap on `sheet!` and must cleanly evict & mark empty.
        let badSourceFolder = FileManager.default.temporaryDirectory.appending(path: "land-badsrc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: badSourceFolder) }
        try FileManager.default.copyItem(at: folder, to: badSourceFolder)
        var brokenSrc = childBlob.data
        let idxOff = childBlob.offset(3)
        brokenSrc[idxOff + 2] = 0xff; brokenSrc[idxOff + 3] = 0xff
        let damagedSourceBlob = try TileBlob(brokenSrc)

        let badSrcStore = LandStore()
        badSrcStore.configureCache(folder: badSourceFolder)
        badSrcStore.put(parent, parentBlob, gpu, now: { 1 }) {}
        for _ in 0..<200 where badSrcStore.slots[parent]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        let parentBytes = badSrcStore.bytes
        badSrcStore.put(child, damagedSourceBlob, gpu, now: { 3 }) {}
        for _ in 0..<200 where !badSrcStore.empty.contains(child) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(badSrcStore.empty.contains(child) && badSrcStore.slots[child] == nil && badSrcStore.bytes == parentBytes)
        // Height and sheets queries must stay safe without trapping (falling back to parent cleanly).
        #expect(badSrcStore.height(at: CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)) != nil)
        #expect(badSrcStore.sheets(in: LandGrid.rect(child)).count == 1)
    }

    /// A two-triangle lake tile has empty sixteenths with `low = +∞, high = -∞` (`LandMesh.init`); `parseBaked` must accept it instead of rejecting and deleting it on every warm visit.
    @Test @MainActor func bakedLandCacheAcceptsTwoTriangleLakeTileWithEmptyParts() async throws {
        guard let device = MTLCreateSystemDefaultDevice(), let gpu = WorldGPU(device) else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-lake-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let parent = LandGrid.key(6, CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391))
        let child = LandGrid.child(parent, 0)
        let parentBlob = try LandMesh(QuantizedMesh(LandTests.tile(1, low: 400, high: 401) { _, _ in 400 }), parent).blob()
        let lakeBlob = try LandMesh(QuantizedMesh(LandTests.tile(1, low: 400, high: 401) { _, _ in 400 }), child).blob()
        let lakeSheet = try #require(LandSheet(child, lakeBlob))
        #expect(lakeSheet.parts.prefix(16).contains { $0.count == 0 && !$0.low.isFinite && !$0.high.isFinite })

        let cold = LandStore()
        cold.configureCache(folder: folder)
        cold.put(parent, parentBlob, gpu, now: { 1 }) {}
        for _ in 0..<200 where cold.slots[parent]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        cold.put(child, lakeBlob, gpu, now: { 2 }) {}
        for _ in 0..<200 where cold.slots[child]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }

        var bakedFile: URL?
        for _ in 0..<200 where bakedFile == nil {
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
        warm.slots[parent] = LandSlot(key: parent, low: 400, range: 1, parts: lakeSheet.parts, steps: .init(), place: 0, born: 0)
        warm.put(child, lakeBlob, gpu, now: { 3 }) {}
        for _ in 0..<200 where warm.slots[child]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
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
        store.slots[child] = LandSlot(key: child, low: childSheet.low, range: childSheet.range, parts: childSheet.parts, steps: .init(), place: 1, born: 0)

        let offBefore = try #require(store.off(at: bern))
        let expectedParentOff = LandGrid.nominal(Int(parent.level)) * LandTree.share
        let expectedChildOff = LandGrid.nominal(Int(child.level)) * LandTree.share
        #expect(abs(offBefore - expectedParentOff) < 0.01, "off(at:) must report parent error (\(expectedParentOff)) while child sheet is still nil, got \(offBefore)")

        // Once the off-main LandSheet attaches, off(at:) reflects the child's finer accuracy.
        store.slots[child]?.sheet = childSheet
        let offAfter = try #require(store.off(at: bern))
        #expect(abs(offAfter - expectedChildOff) < 0.01)
    }

    /// Calling `LandStore.clear(_:)` keeps overview tiles (z6–z9), so an in-flight off-main `LandSheet` for a retained overview tile must still attach (guarded by slot `serial`, not `generation`).
    @Test @MainActor func clearKeepsPendingSheetForRetainedOverviewTile() async throws {
        guard let device = MTLCreateSystemDefaultDevice(), let gpu = WorldGPU(device) else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "land-serial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let overview = LandGrid.key(6, bern)
        let overviewBlob = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { _, _ in 540 }), overview).blob()

        // Seed baked cache for overview z6.
        let cold = LandStore()
        cold.configureCache(folder: folder)
        cold.put(overview, overviewBlob, gpu, now: { 1 }) {}
        for _ in 0..<200 where cold.slots[overview]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        var bakedExists = false
        for _ in 0..<200 where !bakedExists {
            let subs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let dir = subs.first(where: { $0.lastPathComponent.hasPrefix("land-gpu-") }) {
                bakedExists = FileManager.default.fileExists(atPath: dir.appending(path: "\(overview.level)-\(overview.x)-\(overview.y)").path)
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
        for _ in 0..<200 where warm.slots[overview] == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(warm.slots[overview]?.sheet == nil)

        // Clear keeps overview z6–z9; releasing the pending off-main sheet must still attach it so heights & children work.
        warm.clear(gpu)
        #expect(warm.slots[overview] != nil)
        releaseSheet = true
        for _ in 0..<200 where warm.slots[overview]?.sheet == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(warm.slots[overview]?.sheet != nil)
        let h = try #require(warm.height(at: bern))
        #expect(abs(h - 540) < 1)
    }

    // MARK: Piece 4 — Kept rendered ground pages (LZ4) + background prefetch

    /// `GroundMaker` caches rendered map pages on disk (LZ4) and unpacks them on a subsequent offline visit without fetching or decoding vector tiles.
    @Test @MainActor func groundMakerUnpacksCachedPagesWithoutVectorTiles() async throws {
        guard let device = MTLCreateSystemDefaultDevice(), let gpu = WorldGPU(device) else { return }
        GroundDrawing.folder = RepoFiles.root.appending(path: "ios/Santiago/Resources/Data/Map")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1)
        let pageKey = TileKey(14, Int(LocalFrame.x(bern.longitude) * Double(1 << 14)), Int(LocalFrame.y(bern.latitude) * Double(1 << 14)))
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
        for _ in 0..<200 where coldReady == nil {
            coldFeed.deliver()
            _ = coldMaker.prepare(kind, wishes, frame, coldCtx, isBusy: false)
            coldReady = coldMaker.next(wishes)
            if coldReady == nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(coldReady?.key == pageKey)
        // Wait for the detached LZ4 packPage task to persist the rendered page file on disk under the hashed ground-page-2-* folder.
        var pageFile: URL?
        for _ in 0..<200 where pageFile == nil {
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
            where sub.lastPathComponent.hasPrefix("base-") || sub.lastPathComponent.hasPrefix("relief-") {
            try? FileManager.default.removeItem(at: sub)
        }
        let warmFeed = TileFeed(folder: folder, fetch: { _ in throw URLError(.notConnectedToInternet) })
        let warmCtx = WorldContext(gpu: gpu, feed: warmFeed)
        let warmMaker = GroundMaker()
        warmMaker.styleHashes = precomputedHashes
        #expect(warmMaker.build(gpu))
        var warmReady: (key: TileKey, buffer: any MTLBuffer)?
        for _ in 0..<200 where warmReady == nil {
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
        for _ in 0..<100 where woke == 0 { try await Task.sleep(for: .milliseconds(5)) }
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
        let lBase = LandStore.cacheVersion(day: 20250101, version: "1.43646.0", meshVersion: 7, build: "1.0-100", cuts: [cutA])
        let lMovedCut = LandStore.cacheVersion(day: 20250101, version: "1.43646.0", meshVersion: 7, build: "1.0-100", cuts: [cutB])
        let lBuild = LandStore.cacheVersion(day: 20250101, version: "1.43646.0", meshVersion: 7, build: "1.0-101", cuts: [cutA])
        let lVer = LandStore.cacheVersion(day: 20250101, version: "1.44000.0", meshVersion: 7, build: "1.0-100", cuts: [cutA])
        #expect(lBase != lMovedCut, "moving a landmark cut with the same cut count must invalidate land-gpu")
        #expect(lBase != lBuild && lBase != lVer)
    }

    /// `prepare()` never reads style JSON files or computes bridge/cut fingerprints on the main thread: versions are precomputed off-main in `LandPart.build()` and `BridgeFile.init()`.
    @Test @MainActor func prepareUsesPrecomputedCacheVersionsWithoutReadingFiles() async throws {
        guard let device = MTLCreateSystemDefaultDevice(), let gpu = WorldGPU(device) else { return }
        GroundDrawing.folder = RepoFiles.root.appending(path: "ios/Santiago/Resources/Data/Map")

        // 1. Precompute hashes off-main via `resolvedStyleHashes()`.
        let precomputed = await GroundMaker.resolvedStyleHashes()
        #expect(precomputed.light != 0 && precomputed.dark != 0 && precomputed.light != precomputed.dark)
        let folder = FileManager.default.temporaryDirectory.appending(path: "ground-precomp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let cam = MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874))
        let frame = WorldFrame(cam, anchor: LocalFrame(bern), shift: 540, rise: 1, time: 1)
        let pageKey = TileKey(14, Int(LocalFrame.x(bern.longitude) * Double(1 << 14)), Int(LocalFrame.y(bern.latitude) * Double(1 << 14)))

        // With `styleHashes == nil`, `prepare()` must NOT synchronously read style files or open a page cache shelf.
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let maker = GroundMaker()
        #expect(maker.build(gpu))
        _ = maker.prepare(.map(dark: false, decks: false), [GroundPages.Wish(key: pageKey, rank: 10)], frame, ctx, isBusy: false)
        let subsBefore = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        #expect(maker.openPageShelfCount == 0 && !subsBefore.contains { $0.hasPrefix("ground-page-") }, "prepare() must not synchronously hash or open page shelves before off-main styleHashes are ready")
        maker.clear()

        // 2. `BridgeFile.fingerprint` is computed once on `BridgeFile.init` from raw file bytes and changes when bridge bytes change.
        let b1 = try #require(BridgeFile(try BridgeTests.file([BridgeTests.across])))
        let b2 = try #require(BridgeFile(try BridgeTests.file([BridgeTests.across, BridgeTests.Piece(way: 3, id: 2, line: BridgeTests.across.line.map { $0 + SIMD3(100, 0, 0) })])))
        #expect(b1.fingerprint != 0 && b1.fingerprint != b2.fingerprint)

        // 3. `LandPart.build()` precomputes both `LandStore.resolvedGPUVersion()` and `GroundMaker.resolvedStyleHashes()` off-main.
        let part = LandPart(pictures: 8 << 20)
        try await part.build(gpu)
        let landVer = await LandStore.resolvedGPUVersion()
        #expect(landVer != 0)
    }

    /// Orphaned `early` / `earlySheets` land children are purged when their parent reports `nothing(at:)` or when wishes change (`pruneEarly`).
    @Test @MainActor func earlyLandClearsOnMissingParentAndPrune() async throws {
        guard let device = MTLCreateSystemDefaultDevice(), let gpu = WorldGPU(device) else { return }
        let parent = LandGrid.key(6, CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391))
        let child = LandGrid.child(parent, 0)
        let grand = LandGrid.child(child, 1)
        let childBlob = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { _, _ in 540 }), child).blob()
        let grandBlob = try LandMesh(QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { _, _ in 540 }), grand).blob()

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

        // Filling `early` at Bern stops deeper prediction there without churning, and jumping to Zürich prunes Bern's buffered tiles so prediction resumes within one ask.
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let bernZ10 = LandGrid.key(10, bern)
        let dummyBlob = try LandMesh(QuantizedMesh(LandTests.tile(2, low: 500, high: 600) { _, _ in 540 }), bernZ10).blob()
        // 32 z13 descendants strictly under `bernZ10` (which is missing from `slots`).
        for i in 0..<LandStore.maxEarly {
            let k = TileKey(13, Int(bernZ10.x) * 8 + (i % 8), Int(bernZ10.y) * 8 + (i / 8))
            store.put(k, dummyBlob, gpu, now: { 3 }) {}
        }
        #expect(store.isEarlyFull)
        // A deeper z14 tile arriving while `early` is full of z13 tiles must NOT evict any z13 tile.
        let deepExtra = TileKey(14, Int(bernZ10.x) * 16, Int(bernZ10.y) * 16)
        store.put(deepExtra, dummyBlob, gpu, now: { 3 }) {}
        #expect(!store.isComing(deepExtra) && store.isComing(TileKey(13, Int(bernZ10.x) * 8, Int(bernZ10.y) * 8)))

        var slots: [TileKey: LandSlot] = [:]
        for place in [bern, zurich] {
            var k = LandGrid.key(9, place)
            var chain: [TileKey] = []
            while k.level >= LandTree.first { chain.append(k); k = LandGrid.parent(k) }
            for tileKey in chain.reversed() where slots[tileKey] == nil {
                let s = try LandTests.sheet(tileKey, 2, low: 500, high: 600) { _, _ in 540 }
                slots[tileKey] = LandSlot(s, steps: .init(), place: slots.count, born: 0)
            }
        }
        let bernFrame = WorldFrame(MapCamera(middle: bern, zoom: 15.5, pitch: 55, bearing: 90, size: CGSize(width: 402, height: 874)), anchor: LocalFrame(bern), shift: 540, rise: 1, time: 10)
        var tree = LandTree()
        tree.choose(bernFrame, error: 0.5, slots: slots, empty: [], allowPredict: !store.isEarlyFull)
        #expect(tree.wishes.contains { $0.key == bernZ10 })
        #expect(tree.wishes.allSatisfy { $0.key.level <= 10 }, "must not predict deeper levels whose parents are missing while early is full")
        // Pruning at Bern keeps all 32 buffered tiles because their missing ancestor `bernZ10` is still wished -> zero churn!
        store.pruneEarly(keeping: Set(tree.wishes.map(\.key)))
        #expect(store.isEarlyFull, "buffered tiles whose missing parent is still wished must stay so Bern does not churn")

        // Jump to Zürich (looking north-east away from Bern): one prune immediately drops Bern's 32 tiles and re-enables prediction!
        let zurichFrame = WorldFrame(MapCamera(middle: zurich, zoom: 15.5, pitch: 55, bearing: 15, size: CGSize(width: 402, height: 874)), anchor: LocalFrame(zurich), shift: 410, rise: 1, time: 11)
        tree.choose(zurichFrame, error: 0.5, slots: slots, empty: [], allowPredict: !store.isEarlyFull)
        store.pruneEarly(keeping: Set(tree.wishes.map(\.key)))
        #expect(!store.isEarlyFull && store.earlyCount == 0, "jumping to another city must immediately drop old buffered tiles")
        tree.choose(zurichFrame, error: 0.5, slots: slots, empty: [], allowPredict: !store.isEarlyFull)
        #expect(tree.wishes.contains { $0.key.level >= 14 }, "prediction must resume at the new city within one ask")
    }

    /// `WorldPrefetch` deduplicates nearby places, skips non-Swiss locations, keeps ranks strictly behind visible tiles (>= 50_000), and disables completely in Low Data Mode.
    @Test @MainActor func prefetchPlansSwissPlacesAndStopsInLowDataMode() async throws {
        await WorldIndex.app?.warm()
        let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
        let bernNearby = CLLocationCoordinate2D(latitude: 46.9495, longitude: 7.4395) // ~75 m away -> deduplicated
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let tokyo = CLLocationCoordinate2D(latitude: 35.6762, longitude: 139.6503) // outside Switzerland -> skipped

        let plan = WorldPrefetch.plan(places: [bern, bernNearby, tokyo, zurich], sets: .built, index: WorldIndex.app)
        #expect(!plan.isEmpty)
        #expect(plan.base.count == 2 && plan.relief.count == 2)
        #expect(plan.land.allSatisfy { $0.rank >= 50_000 })
        #expect(plan.base.allSatisfy { $0.rank >= 50_000 })
        #expect(plan.buildings.allSatisfy { $0.rank >= 50_000 })
        // Higher-priority place (Bern) ranks strictly before lower-priority place (Zürich).
        let bernBase = plan.base.first { $0.key == TileKey(14, Int(LocalFrame.x(bern.longitude) * Double(1 << 14)), Int(LocalFrame.y(bern.latitude) * Double(1 << 14))) }
        let zurichBase = plan.base.first { $0.key == TileKey(14, Int(LocalFrame.x(zurich.longitude) * Double(1 << 14)), Int(LocalFrame.y(zurich.latitude) * Double(1 << 14))) }
        #expect((bernBase?.rank ?? .infinity) < (zurichBase?.rank ?? 0))

        // Low Data Mode must make zero network requests.
        let folder = FileManager.default.temporaryDirectory.appending(path: "prefetch-lean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetched = OSAllocatedUnfairLock(initialState: 0)
        let feed = TileFeed(folder: folder, fetch: { _ in
            fetched.withLock { $0 += 1 }
            return (Data(), 404)
        })
        let prefetch = WorldPrefetch(feed: feed, sets: .built)
        prefetch.setNetwork(offline: false, lean: true)
        prefetch.setDestination(bern)
        try await Task.sleep(for: .milliseconds(120))
        #expect(fetched.withLock { $0 } == 0 && !feed.isBusy)
        prefetch.stop()
    }
}
