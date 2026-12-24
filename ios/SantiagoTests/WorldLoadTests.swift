// LOGIC_TEST
import Foundation
import os
import Testing
@testable import Santiago

/// Unit tests for Piece 1 of fast 3D world loading: separated local/network lanes, HTTP/2 host concurrency,
/// `isSlow` reservation across lanes/host/decoders, coalesced proofs, Low Data Mode cap, priority upload delivery,
/// and non-blocking async disk writes.
@Suite struct WorldLoadTests {
    private struct NetSource: TileSource {
        let name: String, version = 1, isSlow: Bool, host: String, countsTowardUpload: Bool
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

    /// Async disk writes are immediately visible to a subsequent offline `TileFeed` on the same cache folder.
    @Test @MainActor func asyncDiskWritesAreImmediatelyVisibleAcrossFeeds() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "load-journal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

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
    }
}
