// LOGIC_TEST
import Compression
import CoreGraphics
import CoreLocation
import CryptoKit
import Darwin
import Foundation
import ImageIO
import Metal
import os
import QuartzCore
import simd
import Testing
@testable import Santiago

/// Alternating A/B scenario runner and timeline profiler for 3D world loading performance.
/// Inert during normal unit test runs (requires `WORLD_LOAD_BENCH=ab`).
///
/// Usage:
///   WORLD_LOAD_BENCH=ab WORLD_BENCH_ROUNDS=5 WORLD_BENCH_SUMMARY=summary.md \
///     ios/scripts/test-logic.sh -c release --filter WorldLoadBenchTests
@Suite(.serialized) struct WorldLoadBenchTests {

    // MARK: - Scenarios

    struct CameraSpec: Sendable {
        let name: String
        let lat: Double, lon: Double, zoom: Double, pitch: Double, bearing: Double
        func make(size: CGSize) -> MapCamera {
            MapCamera(middle: CLLocationCoordinate2D(latitude: lat, longitude: lon), zoom: zoom, pitch: pitch, bearing: bearing, size: size)
        }
    }

    static let viewSize = CGSize(width: 402, height: 874)
    static let viewScale = 3

    static let bern = CameraSpec(name: "bern", lat: 46.9489, lon: 7.4391, zoom: 15.5, pitch: 55, bearing: 90)
    static let zurich = CameraSpec(name: "zurich", lat: 47.3779, lon: 8.5402, zoom: 15.5, pitch: 55, bearing: 15)
    static let lauterbrunnen = CameraSpec(name: "lauterbrunnen", lat: 46.5935, lon: 7.9091, zoom: 14.2, pitch: 60, bearing: 180)
    static let panStart = CameraSpec(name: "pan_start", lat: 47.3810, lon: 8.5320, zoom: 15.5, pitch: 55, bearing: 115)
    static let panEnd = CameraSpec(name: "pan_end", lat: 47.3745, lon: 8.5470, zoom: 15.5, pitch: 55, bearing: 115)

    // MARK: - Recorded 4G Network

    /// Records swisstopo responses once to disk and replays them with fixed normal-4G latency and bandwidth.
    actor Recorded4G {
        struct Entry: Sendable {
            let status: Int
            let wireBytes: Int
            let body: Data
        }

        struct Stats: Sendable {
            var requests = 0
            var ok = 0
            var empty = 0
            var failed = 0
            var cancelled = 0
            var wireBytes = 0
            var bodyBytes = 0
            var connects = 0
        }

        /// Normal 4G connection parameters:
        /// - 80 ms cold TCP+TLS+H2 connect per host (0 ms when pre-warmed)
        /// - 40 ms per-request RTT (multiplexed over HTTP/2)
        /// - 20 Mbit/s (2.5 MB/s) shared downlink pipe
        let connectSeconds: Double
        let rttSeconds: Double
        let bandwidthBytesPerSec: Double
        let storeDir: URL
        private var allowLiveRecord: Bool
        private var simulateDelay: Bool = true

        private var memory: [String: Entry] = [:]
        private var hostReadyAt: [String: Double] = [:]
        private var pipeFreeAt: Double = 0
        private(set) var stats = Stats()

        private static let liveSession: URLSession = {
            let c = URLSessionConfiguration.default
            c.urlCache = nil
            c.timeoutIntervalForRequest = 30
            c.httpMaximumConnectionsPerHost = 12
            c.httpAdditionalHeaders = ["User-Agent": "MapClient/1.0"]
            return URLSession(configuration: c)
        }()

        init(storeDir: URL, allowLiveRecord: Bool, connectSeconds: Double = 0.080, rttSeconds: Double = 0.040, bandwidthMbps: Double = 20.0) {
            self.storeDir = storeDir
            self.allowLiveRecord = allowLiveRecord
            self.connectSeconds = connectSeconds
            self.rttSeconds = rttSeconds
            self.bandwidthBytesPerSec = bandwidthMbps * 1_000_000 / 8.0
            try? FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        }

        func setLiveRecord(_ enabled: Bool) { allowLiveRecord = enabled }
        func setSimulateDelay(_ enabled: Bool) { simulateDelay = enabled }

        func resetRun() {
            hostReadyAt = [:]
            pipeFreeAt = 0
            stats = Stats()
        }

        func prewarm(hosts: [String]) {
            let now = CACurrentMediaTime()
            for h in hosts { hostReadyAt[h] = now }
        }

        private func fileURL(for url: URL) -> URL {
            let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
            let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
            return storeDir.appending(path: "\(hex).rec")
        }

        private func loadFromDisk(_ url: URL) -> Entry? {
            let key = url.absoluteString
            if let m = memory[key] { return m }
            let file = fileURL(for: url)
            guard let data = try? Data(contentsOf: file), data.count >= 12 else { return nil }
            func i32(_ o: Int) -> Int { data.withUnsafeBytes { Int(Int32(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: Int32.self))) } }
            let status = i32(0), wire = i32(4), urlLen = i32(8)
            guard urlLen >= 0, 12 + urlLen <= data.count else { return nil }
            let body = Data(data[(12 + urlLen)...])
            let e = Entry(status: status, wireBytes: wire, body: body)
            memory[key] = e
            return e
        }

        private func saveToDisk(_ url: URL, _ e: Entry) {
            memory[url.absoluteString] = e
            let u = Data(url.absoluteString.utf8)
            var out = Data(capacity: 12 + u.count + e.body.count)
            func put(_ v: Int) { var x = Int32(v).littleEndian; withUnsafeBytes(of: &x) { out.append(contentsOf: $0) } }
            put(e.status); put(e.wireBytes); put(u.count)
            out.append(u); out.append(e.body)
            try? out.write(to: fileURL(for: url), options: .atomic)
        }

        private static func estimateWireSize(_ url: URL, body: Data, headerLength: Int64) -> Int {
            if headerLength > 0 { return Int(headerLength) }
            if body.isEmpty { return 256 }
            let ext = url.pathExtension.lowercased()
            if ext == "pbf" || ext == "terrain" || ext == "json" {
                if let compressed = try? (body as NSData).compressed(using: .zlib) as Data { return compressed.count + 18 }
            }
            return body.count
        }

        func fetch(_ url: URL) async throws -> (Data, Int) {
            try Task.checkCancellation()
            let entry: Entry
            if let cached = loadFromDisk(url) {
                entry = cached
            } else if allowLiveRecord {
                let (data, response) = try await Self.liveSession.data(from: url)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 0
                let contentLen = http?.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init) ?? response.expectedContentLength
                let wire = Self.estimateWireSize(url, body: data, headerLength: contentLen)
                let e = Entry(status: status, wireBytes: wire, body: data)
                saveToDisk(url, e)
                entry = e
            } else {
                throw URLError(.cannotFindHost)
            }

            if simulateDelay {
                let host = url.host ?? "unknown"
                let now = CACurrentMediaTime()

                // 1. Cold connect per host (coalesced across concurrent streams)
                let connectDone: Double
                if let ready = hostReadyAt[host] {
                    connectDone = max(now, ready)
                } else {
                    connectDone = now + connectSeconds
                    hostReadyAt[host] = connectDone
                    stats.connects += 1
                }

                // 2. Request -> first byte (RTT)
                let firstByte = connectDone + rttSeconds

                // 3. Transfer on shared 20 Mbit/s downlink pipe
                let transferStart = max(pipeFreeAt, firstByte)
                let transferTime = Double(max(256, entry.wireBytes)) / bandwidthBytesPerSec
                let finish = transferStart + transferTime
                pipeFreeAt = finish

                let wait = finish - now
                if wait > 0.0005 {
                    do {
                        try await Task.sleep(for: .seconds(wait))
                    } catch {
                        stats.cancelled += 1
                        throw error
                    }
                }
                if Task.isCancelled {
                    stats.cancelled += 1
                    throw CancellationError()
                }
            }

            stats.requests += 1
            stats.wireBytes += entry.wireBytes
            stats.bodyBytes += entry.body.count
            if entry.status == 200 { stats.ok += 1 }
            else if entry.status == 403 || entry.status == 404 || entry.status == 204 { stats.empty += 1 }
            else { stats.failed += 1 }
            return (entry.body, entry.status)
        }
    }

    // MARK: - Completeness Target & Visual Diff

    struct TargetSet: Codable, Sendable {
        struct Key: Codable, Hashable, Sendable {
            var l: Int32, x: Int32, y: Int32
            init(_ k: TileKey) { (l, x, y) = (k.level, k.x, k.y) }
            var tile: TileKey { TileKey(Int(l), Int(x), Int(y)) }
        }
        var land: [Key]
        var pages: [Key]
        var buildings: [Key]
        var trees: [Key]
        var stations: [Int]
        var landmarks: [String]

        var landSet: Set<TileKey> { Set(land.map(\.tile)) }
        var pageSet: Set<TileKey> { Set(pages.map(\.tile)) }
        var buildingSet: Set<TileKey> { Set(buildings.map(\.tile)) }
        var treeSet: Set<TileKey> { Set(trees.map(\.tile)) }
        var stationSet: Set<Int> { Set(stations) }
        var landmarkSet: Set<String> { Set(landmarks) }
        var total: Int { land.count + pages.count + buildings.count + trees.count + stations.count + landmarks.count }

        init(from s: Snapshot) {
            land = s.land.map(Key.init)
            pages = s.pages.map(Key.init)
            buildings = s.buildings.map(Key.init)
            trees = s.trees.map(Key.init)
            stations = Array(s.stations)
            landmarks = Array(s.landmarks)
        }
    }

    struct Snapshot: Sendable {
        let t: Double
        let land: Set<TileKey>
        let pages: Set<TileKey>
        let buildings: Set<TileKey>
        let trees: Set<TileKey>
        let stations: Set<Int>
        let landmarks: Set<String>

        func progress(against target: TargetSet) -> (done: Int, total: Int, parts: (land: Double, pages: Double, bldg: Double, trees: Double, stat: Double, lm: Double)) {
            let l = land.intersection(target.landSet).count
            let p = pages.intersection(target.pageSet).count
            let b = buildings.intersection(target.buildingSet).count
            let tr = trees.intersection(target.treeSet).count
            let st = stations.intersection(target.stationSet).count
            let lm = landmarks.intersection(target.landmarkSet).count
            func ratio(_ a: Int, _ tot: Int) -> Double { tot == 0 ? 1 : Double(a) / Double(tot) }
            return (l + p + b + tr + st + lm, target.total, (ratio(l, target.land.count), ratio(p, target.pages.count), ratio(b, target.buildings.count), ratio(tr, target.trees.count), ratio(st, target.stations.count), ratio(lm, target.landmarks.count)))
        }
    }

    private static func comparePNGs(_ aURL: URL, _ bURL: URL) -> (meanAbs: Double, diffPct: Double)? {
        func loadRGBA(_ url: URL) -> (w: Int, h: Int, px: [UInt8])? {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
            let w = img.width, h = img.height
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info) else { return nil }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return (w, h, buf)
        }
        guard let a = loadRGBA(aURL), let b = loadRGBA(bURL), a.w == b.w, a.h == b.h else { return nil }
        let pixels = a.w * a.h
        var sumAbs: UInt64 = 0
        var diffPixels = 0
        for i in 0..<pixels {
            let o = i * 4
            let dr = abs(Int(a.px[o]) - Int(b.px[o]))
            let dg = abs(Int(a.px[o + 1]) - Int(b.px[o + 1]))
            let db = abs(Int(a.px[o + 2]) - Int(b.px[o + 2]))
            sumAbs += UInt64(dr + dg + db)
            if max(dr, max(dg, db)) > 4 { diffPixels += 1 }
        }
        return (Double(sumAbs) / Double(pixels * 3), Double(diffPixels) * 100.0 / Double(pixels))
    }

    // MARK: - Timeline Collector

    final class Timeline: Sendable {
        private let origin: Double
        private let events = OSAllocatedUnfairLock(initialState: [TileFeed.TraceEvent]())

        init(origin: Double) { self.origin = origin }
        func record(_ e: TileFeed.TraceEvent) { events.withLock { $0.append(e) } }

        func summary() -> String {
            let all = events.withLock { $0 }
            struct Life {
                let source: String, key: TileKey
                var started: Double?, diskHit: Double?, diskEmpty: Double?, bundled: Double?
                var netQueued: Double?, netBegin: Double?, netEnd: Double?, netStatus: Int?, netBytes: Int?
                var decodeQueued: Double?, decodeBegin: Double?, decodeEnd: Double?, diskWritten: Double?
                var ready: Double?, delivered: Double?, cancelled: Double?, failed: Double?
            }
            struct ID: Hashable { var source: String, key: TileKey }
            var lives: [ID: Life] = [:]
            for e in all {
                let id = ID(source: e.source, key: e.key)
                var l = lives[id] ?? Life(source: e.source, key: e.key)
                let t = e.time - origin
                switch e.kind {
                case .started: l.started = l.started ?? t
                case .diskHit: l.diskHit = t
                case .diskEmpty: l.diskEmpty = t
                case .bundled: l.bundled = t
                case .netQueued: l.netQueued = t
                case .netBegin: l.netBegin = t
                case let .netEnd(st, b): l.netEnd = t; l.netStatus = st; l.netBytes = b
                case .decodeQueued: l.decodeQueued = t
                case .decodeBegin: l.decodeBegin = t
                case .decodeEnd: l.decodeEnd = t
                case .diskWritten: l.diskWritten = t
                case .ready: l.ready = t
                case .delivered: l.delivered = t
                case .cancelled: l.cancelled = t
                case .failed: l.failed = t
                }
                lives[id] = l
            }

            var lines = ["--- TIMELINE BY SOURCE ---"]
            let bySource = Dictionary(grouping: lives.values) { $0.source }
            for name in bySource.keys.sorted() {
                let items = bySource[name]!
                let firstStart = items.compactMap(\.started).min() ?? 0
                let lastDeliv = items.compactMap(\.delivered).max() ?? 0
                let diskHits = items.count { $0.diskHit != nil }
                let bundled = items.count { $0.bundled != nil }
                let netOk = items.count { $0.netStatus == 200 }
                let netEmpty = items.count { let s = $0.netStatus ?? 0; return s == 403 || s == 404 || s == 204 }
                let cancelled = items.count { $0.cancelled != nil }
                let netWait = items.compactMap { l -> Double? in guard let a = l.netQueued, let b = l.netBegin else { return nil }; return b - a }
                let netDur = items.compactMap { l -> Double? in guard let a = l.netBegin, let b = l.netEnd else { return nil }; return b - a }
                let decWait = items.compactMap { l -> Double? in guard let a = l.decodeQueued, let b = l.decodeBegin else { return nil }; return b - a }
                let decDur = items.compactMap { l -> Double? in guard let a = l.decodeBegin, let b = l.decodeEnd else { return nil }; return b - a }
                let writeDur = items.compactMap { l -> Double? in guard let a = l.decodeEnd, let b = l.diskWritten else { return nil }; return b - a }
                let delivWait = items.compactMap { l -> Double? in guard let a = l.ready, let b = l.delivered else { return nil }; return b - a }
                func ms(_ v: [Double]) -> String {
                    guard !v.isEmpty else { return "-" }
                    let s = v.sorted(), sum = s.reduce(0, +), p50 = s[s.count / 2], p95 = s[min(s.count - 1, s.count * 95 / 100)]
                    return String(format: "sum=%.0fms p50=%.0f p95=%.0f", sum * 1000, p50 * 1000, p95 * 1000)
                }
                lines.append(String(format: "  %-10s n=%-4d start=%5.0fms..deliv=%6.0fms | disk=%d bnd=%d net200=%d net403=%d cxl=%d",
                                    (name as NSString).utf8String!, items.count, firstStart * 1000, lastDeliv * 1000, diskHits, bundled, netOk, netEmpty, cancelled))
                lines.append("    netWait(\(ms(netWait))) netFetch(\(ms(netDur)))")
                lines.append("    decWait(\(ms(decWait))) decCPU(\(ms(decDur))) diskWr(\(ms(writeDur))) delivWait(\(ms(delivWait)))")
            }

            let landItems = (bySource["land"] ?? []).sorted { ($0.key.level, $0.started ?? 0) < ($1.key.level, $1.started ?? 0) }
            if !landItems.isEmpty {
                lines.append("--- LAND LEVEL WATERFALL ---")
                let byLevel = Dictionary(grouping: landItems) { Int($0.key.level) }
                for lvl in byLevel.keys.sorted() {
                    let grp = byLevel[lvl]!
                    let s0 = grp.compactMap(\.started).min().map { Int($0 * 1000) } ?? -1
                    let d0 = grp.compactMap(\.delivered).min().map { Int($0 * 1000) } ?? -1
                    let d1 = grp.compactMap(\.delivered).max().map { Int($0 * 1000) } ?? -1
                    lines.append("  z=\(lvl) n=\(grp.count) firstStart=\(s0)ms firstDeliv=\(d0)ms lastDeliv=\(d1)ms")
                }
            }

            let tail = lives.values.filter { $0.delivered != nil }.sorted { ($0.delivered ?? 0) > ($1.delivered ?? 0) }.prefix(8)
            lines.append("--- SLOWEST 8 TILES DELIVERED ---")
            for l in tail {
                let s = l.started.map { Int($0 * 1000) } ?? -1
                let nb = l.netBegin.map { Int($0 * 1000) } ?? -1
                let ne = l.netEnd.map { Int($0 * 1000) } ?? -1
                let de = l.decodeEnd.map { Int($0 * 1000) } ?? -1
                let r = l.ready.map { Int($0 * 1000) } ?? -1
                let d = l.delivered.map { Int($0 * 1000) } ?? -1
                lines.append("  \(l.source) z\(l.key.level)/\(l.key.x)/\(l.key.y) start=\(s) net=\(nb)..\(ne) decEnd=\(de) ready=\(r) deliv=\(d)ms st=\(l.netStatus ?? 0)")
            }
            return lines.joined(separator: "\n")
        }
    }

    // MARK: - CPU & Memory Helpers

    private static func cpuTimeSeconds() -> Double {
        var r = rusage()
        getrusage(RUSAGE_SELF, &r)
        return Double(r.ru_utime.tv_sec) + Double(r.ru_utime.tv_usec) / 1e6 + Double(r.ru_stime.tv_sec) + Double(r.ru_stime.tv_usec) / 1e6
    }

    private static func physFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / Double(1 << 20) : 0
    }

    // MARK: - World Rig

    @MainActor final class Rig {
        let picture: WorldPicture
        let feed: TileFeed
        let land: LandPart
        let landmarks: LandmarkPart
        let bridges: BridgePart
        let stations: StationPart
        let buildings: BuildingPart
        let trees: TreePart
        var needsDraw = true

        init?(cacheFolder: URL, fetch: @escaping TileFeed.Fetch) async {
            let root = RepoFiles.root
            GroundDrawing.folder = root.appending(path: "ios/Santiago/Resources/Data/Map")
            let lmDir = root.appending(path: "ios/Santiago/Resources/Landmarks")
            let lmFiles: LandmarkPart.Files = { name in
                try? Data(contentsOf: lmDir.appending(path: name), options: .alwaysMapped)
            }
            let brPath = root.appending(path: "ios/Santiago/Resources/Data/Map/bridges.bin")
            let stPath = root.appending(path: "ios/Santiago/Resources/Stations/stations.bin")
            let sbPath = root.appending(path: "ios/Santiago/Resources/Data/Map/station-buildings.bin")

            let f = TileFeed(folder: cacheFolder, fetch: fetch)
            let land = LandPart()
            let landmarks = LandmarkPart(files: lmFiles)
            let bridges = BridgePart(file: { (try? Data(contentsOf: brPath, options: .alwaysMapped)).flatMap(BridgeFile.init) })
            let stations = StationPart(
                file: { (try? Data(contentsOf: stPath, options: .mappedIfSafe)).flatMap { try? StationFile($0) } },
                apart: {
                    guard let d = lmFiles("landmarks.json"), let idx = try? LandmarkIndex(d) else { return [] }
                    return Set(idx.landmarks.flatMap(\.replaces).map { BuildingMesh.key($0) }).subtracting([0])
                }
            )
            let buildings = BuildingPart(sets: .built, stations: { (try? Data(contentsOf: sbPath)).map(StationBuildings.init) })
            let trees = TreePart()

            guard let p = await WorldPicture(size: viewSize, scale: viewScale, feed: f, { r in
                r.add(land)
                r.add(landmarks)
                r.add(bridges)
                r.add(stations)
                r.add(buildings)
                r.add(trees)
            }) else { return nil }

            (self.picture, self.feed, self.land, self.landmarks, self.bridges, self.stations, self.buildings, self.trees) = (p, f, land, landmarks, bridges, stations, buildings, trees)
            p.renderer.wantsFrame = { [weak self] in self?.needsDraw = true }
            p.renderer.context.feed.arrived = { [weak self] in self?.needsDraw = true }
        }

        func snapshot(t: Double) -> Snapshot {
            let frame = picture.renderer.gpu.ring.frame
            return Snapshot(
                t: t,
                land: land.loadState.drawn,
                pages: land.picture.activeKeys(at: frame),
                buildings: buildings.loadState.drawn,
                trees: trees.loadState.drawn,
                stations: stations.drawnRows,
                landmarks: landmarks.loadState.drawn
            )
        }

        func isSettled() -> Bool {
            let ls = land.loadState
            let bs = buildings.loadState
            let ts = trees.loadState
            let ss = stations.numbers
            let lms = landmarks.loadState
            return !feed.isBusy
                && land.isThere
                && ls.wishes == 0 && !ls.pending
                && land.picture.isSettled
                && !bs.stale && bs.waitingGround == 0
                && ts.wishes == 0 && ts.mapWishes == 0 && ts.placing == 0 && ts.pendingSeen == 0
                && ss.coming == 0
                && lms.loading == 0
        }

        func gpuMemoryMB() -> (used: Double, held: Double) {
            let a = picture.renderer.gpu.arena
            return (Double(a.used) / Double(1 << 20), Double(a.held) / Double(1 << 20))
        }
    }

    // MARK: - Scenario Runner

    struct RunResult: Sendable {
        let scenario: String
        let tFirst: Double
        let t90: Double
        let t100: Double
        let cpu: Double
        let requests: Int
        let req200: Int
        let reqEmpty: Int
        let wireBytes: Int
        let diskReads: Int
        let gpuUsedMB: Double
        let rssMB: Double
        let partT100: (land: Double, pages: Double, bldg: Double, trees: Double, stat: Double, lm: Double)
        let missingCount: Int
        let snapshot: Snapshot
        let timeline: String
    }

    @MainActor
    private func runView(_ rig: Rig, spec: CameraSpec, net: Recorded4G?, target: TargetSet?, traceTimeline: Bool, maxSeconds: Double = 60) async throws -> RunResult {
        let cam = spec.make(size: Self.viewSize)
        let t0 = CACurrentMediaTime()
        let cpu0 = Self.cpuTimeSeconds()
        let disk0 = rig.feed.counts.disk
        let tl = traceTimeline ? Timeline(origin: ProcessInfo.processInfo.systemUptime) : nil
        rig.feed.onTrace = tl.map { t in { e in t.record(e) } }

        var peakUsed = 0.0, peakRSS = 0.0
        var snapshots: [Snapshot] = []
        var quietSince: Double?
        let frameStep = 1.0 / 60.0
        var nextFrame = t0
        var frames = 0
        rig.needsDraw = true

        while true {
            let now = CACurrentMediaTime()
            if now - t0 > maxSeconds { break }

            if rig.needsDraw || frames == 0 {
                rig.needsDraw = false
                let out = await rig.picture.draw(cam)
                #expect(out.error == nil)
                frames += 1
                let snap = rig.snapshot(t: CACurrentMediaTime() - t0)
                snapshots.append(snap)
                peakUsed = max(peakUsed, rig.gpuMemoryMB().used)
                peakRSS = max(peakRSS, Self.physFootprintMB())

                if rig.isSettled() {
                    if let target {
                        let p = snap.progress(against: target)
                        if p.done >= p.total {
                            if quietSince == nil { quietSince = CACurrentMediaTime() }
                            if CACurrentMediaTime() - quietSince! >= 0.05 { break }
                        } else {
                            if quietSince == nil { quietSince = CACurrentMediaTime() }
                            if CACurrentMediaTime() - quietSince! >= 0.30 { break }
                        }
                    } else {
                        if quietSince == nil { quietSince = CACurrentMediaTime() }
                        if CACurrentMediaTime() - quietSince! >= 0.20 { break }
                    }
                } else {
                    quietSince = nil
                }
            } else if let q = quietSince, CACurrentMediaTime() - q >= 0.08, rig.isSettled() {
                break
            }

            nextFrame = max(nextFrame + frameStep, CACurrentMediaTime() + 0.002)
            let sleepFor = nextFrame - CACurrentMediaTime()
            if sleepFor > 0.001 { try? await Task.sleep(for: .seconds(sleepFor)) }
        }

        rig.feed.onTrace = nil
        let cpu = Self.cpuTimeSeconds() - cpu0
        let finalSnap = snapshots.last ?? rig.snapshot(t: CACurrentMediaTime() - t0)
        let effectiveTarget = target ?? TargetSet(from: finalSnap)

        var tFirst = finalSnap.t, t90 = finalSnap.t, t100 = finalSnap.t
        var gotFirst = false, got90 = false, got100 = false
        var pLand = finalSnap.t, pPages = finalSnap.t, pBldg = finalSnap.t, pTrees = finalSnap.t, pStat = finalSnap.t, pLm = finalSnap.t
        var gotL = false, gotP = false, gotB = false, gotT = false, gotS = false, gotLm = false

        for s in snapshots {
            let p = s.progress(against: effectiveTarget)
            let frac = p.total == 0 ? 1.0 : Double(p.done) / Double(p.total)
            if !gotFirst, !s.land.isEmpty, !s.pages.isEmpty { tFirst = s.t; gotFirst = true }
            if !got90, frac >= 0.90 { t90 = s.t; got90 = true }
            if !got100, p.done >= p.total { t100 = s.t; got100 = true }
            if !gotL, p.parts.land >= 1.0 { pLand = s.t; gotL = true }
            if !gotP, p.parts.pages >= 1.0 { pPages = s.t; gotP = true }
            if !gotB, p.parts.bldg >= 1.0 { pBldg = s.t; gotB = true }
            if !gotT, p.parts.trees >= 1.0 { pTrees = s.t; gotT = true }
            if !gotS, p.parts.stat >= 1.0 { pStat = s.t; gotS = true }
            if !gotLm, p.parts.lm >= 1.0 { pLm = s.t; gotLm = true }
        }
        let finalProg = finalSnap.progress(against: effectiveTarget)
        let missing = max(0, finalProg.total - finalProg.done)
        let ns = net == nil ? Recorded4G.Stats() : await net!.stats

        return RunResult(
            scenario: spec.name,
            tFirst: tFirst, t90: t90, t100: t100, cpu: cpu,
            requests: ns.requests, req200: ns.ok, reqEmpty: ns.empty,
            wireBytes: ns.wireBytes, diskReads: rig.feed.counts.disk - disk0,
            gpuUsedMB: peakUsed, rssMB: peakRSS,
            partT100: (pLand, pPages, pBldg, pTrees, pStat, pLm),
            missingCount: missing, snapshot: finalSnap, timeline: tl?.summary() ?? ""
        )
    }

    @MainActor
    private func runPan(_ rig: Rig, net: Recorded4G?, targetEnd: TargetSet?, maxSettleSeconds: Double = 60) async throws -> RunResult {
        _ = try await runView(rig, spec: Self.panStart, net: net, target: nil, traceTimeline: false, maxSeconds: 60)
        if let net {
            await net.resetRun()
            await net.prewarm(hosts: ["3d.geo.admin.ch", "vectortiles.geo.admin.ch"])
        }
        let disk0 = rig.feed.counts.disk
        let cpu0 = Self.cpuTimeSeconds()
        let panDuration = 3.5
        let panSteps = Int(panDuration * 60)
        let panBegin = CACurrentMediaTime()

        for i in 1...panSteps {
            let f = Double(i) / Double(panSteps)
            let lat = Self.panStart.lat + (Self.panEnd.lat - Self.panStart.lat) * f
            let lon = Self.panStart.lon + (Self.panEnd.lon - Self.panStart.lon) * f
            let cam = MapCamera(middle: CLLocationCoordinate2D(latitude: lat, longitude: lon), zoom: Self.panStart.zoom, pitch: Self.panStart.pitch, bearing: Self.panStart.bearing, size: Self.viewSize)
            _ = await rig.picture.draw(cam)
            let due = panBegin + Double(i) / 60.0
            let wait = due - CACurrentMediaTime()
            if wait > 0.001 { try? await Task.sleep(for: .seconds(wait)) }
        }

        let settle = try await runView(rig, spec: Self.panEnd, net: net, target: targetEnd, traceTimeline: false, maxSeconds: maxSettleSeconds)
        return RunResult(
            scenario: "pan_zurich",
            tFirst: settle.tFirst, t90: settle.t90, t100: settle.t100, cpu: Self.cpuTimeSeconds() - cpu0,
            requests: settle.requests, req200: settle.req200, reqEmpty: settle.reqEmpty,
            wireBytes: settle.wireBytes, diskReads: rig.feed.counts.disk - disk0,
            gpuUsedMB: settle.gpuUsedMB, rssMB: settle.rssMB,
            partT100: settle.partT100, missingCount: settle.missingCount, snapshot: settle.snapshot, timeline: ""
        )
    }

    @MainActor
    private func runSuite(
        legacy: Bool,
        net: Recorded4G,
        targets: [String: TargetSet],
        captureShotsDir: URL?,
        traceBern: Bool,
        maxSeconds: Double = 60
    ) async throws -> [String: RunResult] {
        WorldLoadMode.legacy = legacy
        let offlineFetch: TileFeed.Fetch = { _ in throw URLError(.notConnectedToInternet) }
        let netFetch: TileFeed.Fetch = { url in try await net.fetch(url) }
        var out: [String: RunResult] = [:]

        // 1. Bern station: cold 4G + warm disk
        do {
            let cache = FileManager.default.temporaryDirectory.appending(path: "wb-bern-\(legacy ? "old" : "new")-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: cache) }
            await net.resetRun()
            if !legacy { await net.prewarm(hosts: ["3d.geo.admin.ch", "vectortiles.geo.admin.ch"]) }
            let rig = try #require(await Rig(cacheFolder: cache, fetch: netFetch))
            let cold = try await runView(rig, spec: Self.bern, net: net, target: targets["bern"], traceTimeline: traceBern, maxSeconds: maxSeconds)
            if let dir = captureShotsDir { rig.picture.write(dir.appending(path: "bern-\(legacy ? "old" : "new").png").path) }
            out["bern_cold"] = cold

            // Let background disk writers (land-gpu, LZ4 ground pages, TileShelf async) flush to disk so warm reads are genuine disk I/O.
            try? await Task.sleep(for: .milliseconds(600))
            let warmRig = try #require(await Rig(cacheFolder: cache, fetch: offlineFetch))
            out["bern_warm"] = try await runView(warmRig, spec: Self.bern, net: nil, target: targets["bern"], traceTimeline: traceBern, maxSeconds: maxSeconds)
        }

        // 2. Jump: Bern -> Zürich HB -> Lauterbrunnen (cold 4G + warm disk)
        do {
            let cache = FileManager.default.temporaryDirectory.appending(path: "wb-jump-\(legacy ? "old" : "new")-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: cache) }
            await net.resetRun()
            if !legacy { await net.prewarm(hosts: ["3d.geo.admin.ch", "vectortiles.geo.admin.ch"]) }
            let rig = try #require(await Rig(cacheFolder: cache, fetch: netFetch))
            _ = try await runView(rig, spec: Self.bern, net: net, target: targets["bern"], traceTimeline: false, maxSeconds: maxSeconds)
            await net.resetRun()
            await net.prewarm(hosts: ["3d.geo.admin.ch", "vectortiles.geo.admin.ch"])
            let zh = try await runView(rig, spec: Self.zurich, net: net, target: targets["zurich"], traceTimeline: false, maxSeconds: maxSeconds)
            if let dir = captureShotsDir { rig.picture.write(dir.appending(path: "zurich-\(legacy ? "old" : "new").png").path) }
            out["jump_zurich_cold"] = zh

            await net.resetRun()
            await net.prewarm(hosts: ["3d.geo.admin.ch", "vectortiles.geo.admin.ch"])
            let lb = try await runView(rig, spec: Self.lauterbrunnen, net: net, target: targets["lauterbrunnen"], traceTimeline: false, maxSeconds: maxSeconds)
            if let dir = captureShotsDir { rig.picture.write(dir.appending(path: "lauterbrunnen-\(legacy ? "old" : "new").png").path) }
            out["jump_lauterbrunnen_cold"] = lb

            try? await Task.sleep(for: .milliseconds(600))
            let warmRig = try #require(await Rig(cacheFolder: cache, fetch: offlineFetch))
            _ = try await runView(warmRig, spec: Self.bern, net: nil, target: targets["bern"], traceTimeline: false, maxSeconds: maxSeconds)
            out["jump_zurich_warm"] = try await runView(warmRig, spec: Self.zurich, net: nil, target: targets["zurich"], traceTimeline: false, maxSeconds: maxSeconds)
            out["jump_lauterbrunnen_warm"] = try await runView(warmRig, spec: Self.lauterbrunnen, net: nil, target: targets["lauterbrunnen"], traceTimeline: false, maxSeconds: maxSeconds)
        }

        // 3. Slow pan across Zürich (cold 4G + warm disk)
        do {
            let cache = FileManager.default.temporaryDirectory.appending(path: "wb-pan-\(legacy ? "old" : "new")-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: cache) }
            await net.resetRun()
            if !legacy { await net.prewarm(hosts: ["3d.geo.admin.ch", "vectortiles.geo.admin.ch"]) }
            let rig = try #require(await Rig(cacheFolder: cache, fetch: netFetch))
            let cold = try await runPan(rig, net: net, targetEnd: targets["pan_end"], maxSettleSeconds: maxSeconds)
            if let dir = captureShotsDir { rig.picture.write(dir.appending(path: "pan-\(legacy ? "old" : "new").png").path) }
            out["pan_zurich_cold"] = cold

            try? await Task.sleep(for: .milliseconds(600))
            let warmRig = try #require(await Rig(cacheFolder: cache, fetch: offlineFetch))
            out["pan_zurich_warm"] = try await runPan(warmRig, net: nil, targetEnd: targets["pan_end"], maxSettleSeconds: maxSeconds)
        }

        return out
    }

    // MARK: - Stats Helpers

    private static func stats(_ xs: [Double]) -> (med: Double, lo: Double, hi: Double) {
        let s = xs.sorted()
        guard !s.isEmpty else { return (0, 0, 0) }
        let mid = s.count / 2
        let med = s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) * 0.5
        return (med, s.first!, s.last!)
    }

    // MARK: - Alternating A/B Benchmark Entrypoint

    @Test @MainActor func benchmark() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let mode = env["WORLD_LOAD_BENCH"], !mode.isEmpty else { return }
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        defer { WorldLoadMode.legacy = false }

        let benchRoot = env["WORLD_BENCH_DIR"].map { URL(filePath: $0) }
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "santiago-world-bench", directoryHint: .isDirectory)
        let netDir = benchRoot.appending(path: "recorded-net", directoryHint: .isDirectory)
        let shotsDir = FileManager.default.temporaryDirectory.appending(path: "world-bench-shots-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shotsDir) }

        let rounds = max(1, Int(env["WORLD_BENCH_ROUNDS"] ?? "") ?? 5)
        let net = Recorded4G(storeDir: netDir, allowLiveRecord: true, connectSeconds: 0.080, rttSeconds: 0.040, bandwidthMbps: 20.0)

        // Warm-up / one-time recording pass (no artificial delay): populates recorded-net/ and captures OLD reference targets.
        print("=== WARM-UP / RECORD PASS (OLD + NEW) ===")
        await net.setSimulateDelay(false)
        let warmOld = try await runSuite(legacy: true, net: net, targets: [:], captureShotsDir: nil, traceBern: false, maxSeconds: 180)
        let targets: [String: TargetSet] = [
            "bern": TargetSet(from: warmOld["bern_cold"]!.snapshot),
            "zurich": TargetSet(from: warmOld["jump_zurich_cold"]!.snapshot),
            "lauterbrunnen": TargetSet(from: warmOld["jump_lauterbrunnen_cold"]!.snapshot),
            "pan_end": TargetSet(from: warmOld["pan_zurich_cold"]!.snapshot),
        ]
        _ = try await runSuite(legacy: false, net: net, targets: targets, captureShotsDir: nil, traceBern: false, maxSeconds: 180)

        // Lock network to strict offline 4G replay (40 ms RTT, 20 Mbit/s, 80 ms cold connect) for all measured alternating rounds.
        await net.setLiveRecord(false)
        await net.setSimulateDelay(true)

        let scenarios: [(key: String, label: String)] = [
            ("bern_cold", "Bern station (cold 4G)"),
            ("bern_warm", "Bern station (warm disk)"),
            ("jump_zurich_cold", "Jump -> Zürich HB (cold 4G)"),
            ("jump_zurich_warm", "Jump -> Zürich HB (warm disk)"),
            ("jump_lauterbrunnen_cold", "Jump -> Lauterbrunnen (cold 4G)"),
            ("jump_lauterbrunnen_warm", "Jump -> Lauterbrunnen (warm disk)"),
            ("pan_zurich_cold", "Pan Zürich (cold 4G)"),
            ("pan_zurich_warm", "Pan Zürich (warm disk)"),
        ]

        var oldRuns: [String: [RunResult]] = [:]
        var newRuns: [String: [RunResult]] = [:]
        var oldColdTimeline = "", newColdTimeline = "", oldWarmTimeline = "", newWarmTimeline = ""

        for round in 0..<rounds {
            let order: [Bool] = round % 2 == 0 ? [true, false] : [false, true]
            for isLegacy in order {
                let tag = isLegacy ? "OLD" : "NEW"
                print("=== ROUND \(round + 1)/\(rounds): \(tag) ===")
                let capture = round == 0
                let res = try await runSuite(legacy: isLegacy, net: net, targets: targets, captureShotsDir: capture ? shotsDir : nil, traceBern: capture)
                if capture {
                    if isLegacy {
                        oldColdTimeline = res["bern_cold"]?.timeline ?? ""
                        oldWarmTimeline = res["bern_warm"]?.timeline ?? ""
                    } else {
                        newColdTimeline = res["bern_cold"]?.timeline ?? ""
                        newWarmTimeline = res["bern_warm"]?.timeline ?? ""
                    }
                }
                for sc in scenarios {
                    if let r = res[sc.key] {
                        if isLegacy { oldRuns[sc.key, default: []].append(r) }
                        else { newRuns[sc.key, default: []].append(r) }
                        print(String(format: "  [%@] %@: t1st=%.2fs t90=%.2fs t100=%.2fs cpu=%.2fs req=%d (%d ok, %d empty) wire=%.2fMB gpu=%.1fMB rss=%.0fMB miss=%d",
                                     tag, sc.label, r.tFirst, r.t90, r.t100, r.cpu, r.requests, r.req200, r.reqEmpty, Double(r.wireBytes) / 1e6, r.gpuUsedMB, r.rssMB, r.missingCount))
                    }
                }
            }
        }

        // Visual & target completeness equivalence report
        var visualLines: [String] = []
        for view in ["bern", "zurich", "lauterbrunnen", "pan"] {
            let a = shotsDir.appending(path: "\(view)-old.png")
            let b = shotsDir.appending(path: "\(view)-new.png")
            if let diff = Self.comparePNGs(a, b) {
                visualLines.append(String(format: "- **%@**: mean pixel diff = %.2f/255, pixels >4/255 = %.2f%%", view, diff.meanAbs, diff.diffPct))
            }
        }

        // Build Markdown summary table (medians + min..max spread across alternating rounds)
        var md: [String] = []
        md.append("## 3D World Loading A/B Benchmark (OLD vs NEW, \(rounds) alternating rounds)")
        md.append("")
        md.append("Artificial 4G network: **40 ms RTT**, **20 Mbit/s**, **80 ms cold connect** (0 ms when pre-warmed). Release build (`-c release`), same binary, alternating order each round.")
        md.append("")
        md.append("| Scenario | tFirst OLD→NEW | t90 OLD (spread) | t90 NEW (spread) | t90 × | t100 OLD (spread) | t100 NEW (spread) | t100 × | CPU OLD→NEW | Reqs OLD→NEW | Wire MB OLD→NEW | GPU / RSS MB | Miss |")
        md.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")

        for sc in scenarios {
            let o = oldRuns[sc.key] ?? [], n = newRuns[sc.key] ?? []
            guard !o.isEmpty, !n.isEmpty else { continue }
            let o1st = Self.stats(o.map(\.tFirst)), n1st = Self.stats(n.map(\.tFirst))
            let o90 = Self.stats(o.map(\.t90)), n90 = Self.stats(n.map(\.t90))
            let o100 = Self.stats(o.map(\.t100)), n100 = Self.stats(n.map(\.t100))
            let oCPU = Self.stats(o.map(\.cpu)), nCPU = Self.stats(n.map(\.cpu))
            let oReq = Self.stats(o.map { Double($0.requests) }), nReq = Self.stats(n.map { Double($0.requests) })
            let oWire = Self.stats(o.map { Double($0.wireBytes) / 1e6 }), nWire = Self.stats(n.map { Double($0.wireBytes) / 1e6 })
            let oGPU = Self.stats(o.map(\.gpuUsedMB)), nGPU = Self.stats(n.map(\.gpuUsedMB))
            let nRSS = Self.stats(n.map(\.rssMB))
            let miss = n.map(\.missingCount).max() ?? 0
            let sp90 = n90.med > 0.001 ? o90.med / n90.med : 0
            let sp100 = n100.med > 0.001 ? o100.med / n100.med : 0
            md.append(String(format: "| %@ | %.2f→**%.2fs** | %.2fs (%.2f–%.2f) | **%.2fs** (%.2f–%.2f) | **%.1f×** | %.2fs (%.2f–%.2f) | **%.2fs** (%.2f–%.2f) | **%.1f×** | %.2f→%.2fs | %.0f→%.0f | %.2f→%.2f | %.1f→%.1f / %.0f | %d |",
                             sc.label,
                             o1st.med, n1st.med,
                             o90.med, o90.lo, o90.hi, n90.med, n90.lo, n90.hi, sp90,
                             o100.med, o100.lo, o100.hi, n100.med, n100.lo, n100.hi, sp100,
                             oCPU.med, nCPU.med, oReq.med, nReq.med, oWire.med, nWire.med, oGPU.med, nGPU.med, nRSS.med, miss))
        }

        md.append("")
        md.append("### Per-part completion (median t100: Land / Ground / Buildings / Trees / Stations / Landmarks)")
        md.append("| Scenario | OLD (L / G / B / T / S / M) | NEW (L / G / B / T / S / M) |")
        md.append("|---|---|---|")
        for sc in scenarios {
            let o = oldRuns[sc.key] ?? [], n = newRuns[sc.key] ?? []
            guard !o.isEmpty, !n.isEmpty else { continue }
            func fmtParts(_ list: [RunResult]) -> String {
                let l = Self.stats(list.map(\.partT100.land)).med
                let p = Self.stats(list.map(\.partT100.pages)).med
                let b = Self.stats(list.map(\.partT100.bldg)).med
                let t = Self.stats(list.map(\.partT100.trees)).med
                let s = Self.stats(list.map(\.partT100.stat)).med
                let m = Self.stats(list.map(\.partT100.lm)).med
                return String(format: "%.2f / %.2f / %.2f / %.2f / %.2f / %.2f", l, p, b, t, s, m)
            }
            md.append("| \(sc.label) | \(fmtParts(o)) | \(fmtParts(n)) |")
        }

        if !visualLines.isEmpty {
            md.append("")
            md.append("### Visual equivalence (NEW vs OLD settled render)")
            md.append(contentsOf: visualLines)
        }

        let summaryText = md.joined(separator: "\n") + "\n"
        print("\n" + summaryText)

        var timelineText = "=== OLD BERN COLD 4G TIMELINE ===\n" + oldColdTimeline + "\n\n"
        timelineText += "=== NEW BERN COLD 4G TIMELINE ===\n" + newColdTimeline + "\n\n"
        timelineText += "=== OLD BERN WARM DISK TIMELINE ===\n" + oldWarmTimeline + "\n\n"
        timelineText += "=== NEW BERN WARM DISK TIMELINE ===\n" + newWarmTimeline + "\n"
        print(timelineText)

        if let path = env["WORLD_BENCH_SUMMARY"], !path.isEmpty {
            try? summaryText.write(toFile: path, atomically: true, encoding: .utf8)
        }
        if let path = env["WORLD_BENCH_TIMELINE"], !path.isEmpty {
            try? timelineText.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
