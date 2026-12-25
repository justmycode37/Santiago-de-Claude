// LOGIC_TEST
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
import UniformTypeIdentifiers
@testable import Santiago

/// Standalone benchmark harness (kept in scratch, never committed to neon/load-2).
/// Compiles identically against base `4321f4d63` and every incremental piece of `neon/load-2`.
/// Measures "place never seen" (cold 4G: 40 ms RTT, 20 Mbit/s, 80 ms cold connect) and "place on the disk" (warm disk)
/// for Zürich HB, Bern, and Lauterbrunnen across N rounds (medians + spread + stage-by-stage breakdown).
@Suite(.serialized) struct WorldLoadBenchTests {

    struct CameraSpec: Sendable {
        let name: String
        let lat: Double, lon: Double, zoom: Double, pitch: Double, bearing: Double
        func make(size: CGSize) -> MapCamera {
            MapCamera(middle: CLLocationCoordinate2D(latitude: lat, longitude: lon), zoom: zoom, pitch: pitch, bearing: bearing, size: size)
        }
    }

    static let viewSize = CGSize(width: 402, height: 874)
    static let viewScale = 3

    static let zurich = CameraSpec(name: "zurich", lat: 47.3779, lon: 8.5402, zoom: 15.5, pitch: 55, bearing: 15)
    static let bern = CameraSpec(name: "bern", lat: 46.9489, lon: 7.4391, zoom: 15.5, pitch: 55, bearing: 90)
    static let lauterbrunnen = CameraSpec(name: "lauterbrunnen", lat: 46.5935, lon: 7.9091, zoom: 14.2, pitch: 60, bearing: 180)
    static let zermatt = CameraSpec(name: "zermatt", lat: 46.0207, lon: 7.7491, zoom: 14.2, pitch: 60, bearing: 220)
    static let geneva = CameraSpec(name: "geneva", lat: 46.2102, lon: 6.1424, zoom: 15.5, pitch: 55, bearing: 135)

    // MARK: - Recorded 4G Network + Stage Profiler

    actor Recorded4G {
        struct Entry: Sendable {
            let status: Int
            let wireBytes: Int
            let body: Data
        }

        struct RequestTrace: Sendable {
            let kind: String
            let level: Int
            let startOffset: Double
            let endOffset: Double
            let status: Int
            let wireBytes: Int
        }

        struct Stats: Sendable {
            var requests = 0, ok = 0, empty = 0, failed = 0, cancelled = 0
            var wireBytes = 0, bodyBytes = 0, connects = 0
            var traces: [RequestTrace] = []
        }

        let connectSeconds: Double
        let rttSeconds: Double
        let bandwidthBytesPerSec: Double
        let storeDir: URL
        private let overview: LandOverview?
        private var allowLiveRecord: Bool
        private var simulateDelay: Bool = true
        private var origin: Double = 0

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

        init(storeDir: URL, overview: LandOverview?, allowLiveRecord: Bool, connectSeconds: Double = 0.080, rttSeconds: Double = 0.040, bandwidthMbps: Double = 20.0) {
            self.storeDir = storeDir
            self.overview = overview
            self.allowLiveRecord = allowLiveRecord
            self.connectSeconds = connectSeconds
            self.rttSeconds = rttSeconds
            self.bandwidthBytesPerSec = bandwidthMbps * 1_000_000 / 8.0
            try? FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        }

        func setLiveRecord(_ enabled: Bool) { allowLiveRecord = enabled }
        func setSimulateDelay(_ enabled: Bool) { simulateDelay = enabled }

        func resetRun(prewarmHosts: [String] = []) {
            origin = CACurrentMediaTime()
            hostReadyAt = [:]
            for h in prewarmHosts { hostReadyAt[h] = origin }
            pipeFreeAt = 0
            stats = Stats()
        }

        private static func classify(_ url: URL) -> (kind: String, level: Int) {
            let p = url.path
            if p.hasSuffix("layer.json") || p.hasSuffix("tiles.json") || p.hasSuffix("tileset.json") || p.contains("/10/220/816.i3dm") {
                return ("proof", 0)
            }
            if p.hasSuffix(".terrain") {
                let comps = url.pathComponents
                let lvl = comps.count >= 3 ? (Int(comps[comps.count - 3]) ?? 0) : 0
                return ("land", lvl)
            }
            if p.hasSuffix(".b3dm") {
                let comps = url.pathComponents
                let lvl = comps.count >= 3 ? (Int(comps[comps.count - 3]) ?? 0) : 0
                return ("buildings", lvl)
            }
            if p.hasSuffix(".i3dm") { return ("trees", 10) }
            if p.contains("base.vt") {
                let comps = url.pathComponents
                let lvl = comps.count >= 3 ? (Int(comps[comps.count - 3]) ?? 0) : 0
                return ("base", lvl)
            }
            if p.contains("relief.vt") {
                let comps = url.pathComponents
                let lvl = comps.count >= 3 ? (Int(comps[comps.count - 3]) ?? 0) : 0
                return ("relief", lvl)
            }
            if p.contains("/fonts/") { return ("fonts", 0) }
            return ("other", 0)
        }

        private func bundledOverview(_ url: URL) -> Data? {
            guard let overview, url.path.hasSuffix(".terrain") else { return nil }
            let comps = url.pathComponents
            guard comps.count >= 3,
                  let lvl = Int(comps[comps.count - 3]), lvl <= 9,
                  let x = Int(comps[comps.count - 2]),
                  let y = Int(comps[comps.count - 1].replacingOccurrences(of: ".terrain", with: ""))
            else { return nil }
            return overview.tile(TileKey(lvl, x, y))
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
            let e = Entry(status: status, wireBytes: wire, body: Data(data[(12 + urlLen)...]))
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
            // Bundled z6..9 terrain overview is on-device in the iOS app (0 ms network cost on both base and new).
            if let data = bundledOverview(url) { return (data, 200) }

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
                stats.failed += 1
                if stats.failed <= 5 { print("  [OFFLINE_MISS] \(url.absoluteString)") }
                throw URLError(.cannotFindHost)
            }

            let tStart = CACurrentMediaTime()
            if simulateDelay {
                let host = url.host ?? "unknown"
                let connectDone: Double
                if let ready = hostReadyAt[host] {
                    connectDone = max(tStart, ready)
                } else {
                    connectDone = tStart + connectSeconds
                    hostReadyAt[host] = connectDone
                    stats.connects += 1
                }
                let firstByte = connectDone + rttSeconds
                let transferStart = max(pipeFreeAt, firstByte)
                let transferTime = Double(max(256, entry.wireBytes)) / bandwidthBytesPerSec
                let finish = transferStart + transferTime
                pipeFreeAt = finish

                let wait = finish - tStart
                if wait > 0.0005 {
                    do { try await Task.sleep(for: .seconds(wait)) } catch { stats.cancelled += 1; throw error }
                }
                if Task.isCancelled { stats.cancelled += 1; throw CancellationError() }
            }
            let tEnd = CACurrentMediaTime()

            let cls = Self.classify(url)
            stats.requests += 1
            stats.wireBytes += entry.wireBytes
            stats.bodyBytes += entry.body.count
            if entry.status == 200 { stats.ok += 1 }
            else if entry.status == 403 || entry.status == 404 || entry.status == 204 { stats.empty += 1 }
            else { stats.failed += 1 }
            stats.traces.append(RequestTrace(kind: cls.kind, level: cls.level, startOffset: tStart - origin, endOffset: tEnd - origin, status: entry.status, wireBytes: entry.wireBytes))
            return (entry.body, entry.status)
        }

        func breakdown() -> String {
            var lines: [String] = []
            let byKind = Dictionary(grouping: stats.traces, by: \.kind)
            for k in byKind.keys.sorted() {
                let list = byKind[k]!
                let ok = list.count { $0.status == 200 }
                let empty = list.count { $0.status == 403 || $0.status == 404 || $0.status == 204 }
                let mb = Double(list.reduce(0) { $0 + $1.wireBytes }) / 1e6
                let t0 = list.map(\.startOffset).min() ?? 0
                let t1 = list.map(\.endOffset).max() ?? 0
                lines.append(String(format: "    %-10@ n=%-4d (200=%-3d 403=%-3d) wire=%5.2fMB  window=%5.2fs..%5.2fs",
                                    k as NSString, list.count, ok, empty, mb, t0, t1))
            }
            for kindName in ["land", "base", "relief"] {
                let items = byKind[kindName] ?? []
                if !items.isEmpty {
                    let byLvl = Dictionary(grouping: items, by: \.level)
                    let lvlStr = byLvl.keys.sorted().map { z -> String in
                        let g = byLvl[z]!
                        let s = g.map(\.startOffset).min() ?? 0, e = g.map(\.endOffset).max() ?? 0
                        let kb = g.reduce(0) { $0 + $1.wireBytes } / 1000
                        return String(format: "z%d(%d:%dKB:%.2f..%.2fs)", z, g.count, kb, s, e)
                    }.joined(separator: " ")
                    lines.append("    \(kindName) waterfall: \(lvlStr)")
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    // MARK: - Process Metrics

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

    private static func loadAvg() -> String {
        var avg = [Double](repeating: 0, count: 3)
        getloadavg(&avg, 3)
        return String(format: "%.2f %.2f %.2f", avg[0], avg[1], avg[2])
    }

    // MARK: - Rig

    @MainActor final class Rig {
        let renderer: WorldRenderer
        let queue: any MTLCommandQueue
        let picture: any MTLTexture
        let depth: any MTLTexture
        let feed: TileFeed
        let land: LandPart
        let landmarks: LandmarkPart
        let bridges: BridgePart
        let stations: StationPart
        let stops: StationPart
        let buildings: BuildingPart
        let trees: TreePart
        let names: NamePart
        let tBuild: Double
        var needsDraw = true

        init?(cacheFolder: URL, fetch: @escaping TileFeed.Fetch) async {
            let buildStart = CACurrentMediaTime()
            let root = RepoFiles.root
            GroundDrawing.folder = root.appending(path: "ios/Santiago/Resources/Data/Map")
            let lmDir = root.appending(path: "ios/Santiago/Resources/Landmarks")
            let lmFiles: LandmarkPart.Files = { name in
                try? Data(contentsOf: lmDir.appending(path: name), options: .alwaysMapped)
            }
            let brPath = root.appending(path: "ios/Santiago/Resources/Data/Map/bridges.bin")
            let stPath = root.appending(path: "ios/Santiago/Resources/Stations/stations.bin")
            let spPath = root.appending(path: "ios/Santiago/Resources/Stations/stops.bin")
            let sbPath = root.appending(path: "ios/Santiago/Resources/Data/Map/station-buildings.bin")

            guard let device = MTLCreateSystemDefaultDevice(),
                  let queue = device.makeCommandQueue() else { return nil }
            let f = TileFeed(folder: cacheFolder, fetch: fetch)
            if let raw = ProcessInfo.processInfo.environment["WORLD_BENCH_LAND_CREDIT"], let credit = Double(raw) {
                f.landGroundCredit = credit
            }
            guard let r = WorldRenderer(device: device, feed: f) else { return nil }
            func texture(_ format: MTLPixelFormat, _ mode: MTLStorageMode) -> (any MTLTexture)? {
                let d = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: format,
                    width: Int(viewSize.width) * viewScale,
                    height: Int(viewSize.height) * viewScale,
                    mipmapped: false
                )
                (d.usage, d.storageMode) = (.renderTarget, mode)
                return device.makeTexture(descriptor: d)
            }
            guard let pic = texture(.bgra8Unorm, .shared),
                  let dep = texture(.depth32Float_stencil8, .private) else { return nil }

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
            let stops = StationPart(
                file: { (try? Data(contentsOf: spPath, options: .mappedIfSafe)).flatMap { try? StationFile($0) } },
                apart: { [] },
                onLand: true
            )
            let buildings = BuildingPart(sets: .built, stations: { (try? Data(contentsOf: sbPath)).map(StationBuildings.init) })
            let trees = TreePart()
            let names = NamePart()

            r.fades = false
            r.keepsUp = false
            r.add(land)
            r.add(landmarks)
            r.add(bridges)
            r.add(stations)
            r.add(stops)
            r.add(buildings)
            r.add(trees)
            r.add(names)
            for _ in 0..<2000 where !r.isBuilt { try? await Task.sleep(for: .milliseconds(5)) }
            let buildElapsed = CACurrentMediaTime() - buildStart

            (self.renderer, self.queue, self.picture, self.depth, self.feed, self.land, self.landmarks, self.bridges, self.stations, self.stops, self.buildings, self.trees, self.names, self.tBuild) =
                (r, queue, pic, dep, f, land, landmarks, bridges, stations, stops, buildings, trees, names, buildElapsed)
            r.wantsFrame = { [weak self] in self?.needsDraw = true }
            r.context.feed.arrived = { [weak self] in self?.needsDraw = true }
        }

        /// Draws one frame and returns the exact main-thread `prepare`+`compose` duration (ms) on EVERY frame (including `blend == 0`).
        @discardableResult func draw(_ camera: MapCamera) async -> (prepMs: Double, gpu: Double, error: (any Error)?) {
            guard let c = queue.makeCommandBuffer() else { return (0, 0, nil) }
            let t0 = CACurrentMediaTime()
            renderer.prepare(camera, c, pixels: SIMD2(picture.width, picture.height))
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = picture
            d.colorAttachments[0].loadAction = .clear
            d.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 0, blue: 1, alpha: 1)
            (d.depthAttachment.texture, d.stencilAttachment.texture) = (depth, depth)
            if let e = c.makeRenderCommandEncoder(descriptor: d) {
                renderer.compose(e)
                e.endEncoding()
            }
            let prepMs = (CACurrentMediaTime() - t0) * 1000.0
            await withCheckedContinuation { done in
                c.addCompletedHandler { _ in done.resume() }
                c.commit()
            }
            return (prepMs, c.gpuEndTime - c.gpuStartTime, c.error)
        }

        func shutdown() {
            feed.rest()
            renderer.sleep()
        }

        func savePNG(to path: String) {
            let row = picture.width * 4
            var v = [UInt8](repeating: 0, count: row * picture.height)
            picture.getBytes(&v, bytesPerRow: row, from: MTLRegionMake2D(0, 0, picture.width, picture.height), mipmapLevel: 0)
            let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
            guard let g = CGContext(data: &v, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info),
                  let image = g.makeImage(),
                  let to = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(to, image, nil)
            CGImageDestinationFinalize(to)
        }

        func isSettled() -> Bool {
            !feed.isBusy
                && renderer.blend > 0
                && land.isThere
                && !land.isBare
                && land.picture.numbers.missing == 0
                && buildings.isReady
                && stations.numbers.coming == 0
                && stops.numbers.coming == 0
                && trees.numbers.placed >= trees.numbers.seen
                && names.isSettled
        }
    }

    // MARK: - Single View Measurement

    struct Metric: Sendable {
        let tBuild: Double
        let tLand: Double
        let tShown: Double
        let tGroundCovered: Double
        let tGroundReady: Double
        let tFirstHouse: Double
        let tNearHouses: Double
        let tFull: Double
        let cpu: Double
        let requests: Int
        let req200: Int
        let reqEmpty: Int
        let wireBytes: Int
        let diskReads: Int
        let gpuMB: Double
        let rssMB: Double
        let groundPageMs: Double
        let prepP50Ms: Double
        let prepP99Ms: Double
        let prepMaxMs: Double
        let landBytesBeforeGroundWhole: Int
        let landBytesTotal: Int
        let bldgReqs: Int
        let bldgWireBytes: Int
        let breakdown: String
        var tSeen: Double { max(tShown, tGroundCovered) }
    }

    struct MotionMetric: Sendable {
        let ringAtStart: Int
        let drawnAtStart: Int
        let minDrawn: Int
        let meanDrawn: Double
        let drawnAtEnd: Int
        let emptyFrames: Int
        let bareFrames: Int
        let tFirstNew: Double
        let tNearStand: Double
        let tSettle: Double
        let reqs: Int
        let wireBytes: Int
        let prepP99Ms: Double
    }

    @MainActor
    private func measureView(_ rig: Rig, spec: CameraSpec, net: Recorded4G?, maxSeconds: Double = 60) async throws -> Metric {
        let cam = spec.make(size: Self.viewSize)
        let t0 = CACurrentMediaTime()
        let cpu0 = Self.cpuTimeSeconds()
        let disk0 = rig.feed.counts.disk

        var tLand: Double?, tShown: Double?, tGroundCovered: Double?, tGroundReady: Double?, tGroundWhole: Double?, tFirstHouse: Double?, tNearHouses: Double?, tFull: Double?
        var peakGPU = 0.0, peakRSS = 0.0
        var prepMs: [Double] = []
        prepMs.reserveCapacity(1024)
        var quietSince: Double?
        let frameStep = 1.0 / 60.0
        var nextFrame = t0
        var frames = 0
        let envDiag = ProcessInfo.processInfo.environment["WORLD_BENCH_DIAG"] != nil
        let envGroundTrace = ProcessInfo.processInfo.environment["WORLD_BENCH_GROUND_TRACE"] != nil
        rig.needsDraw = true

        while true {
            let now = CACurrentMediaTime()
            if now - t0 > maxSeconds { break }

            if rig.needsDraw || frames == 0 {
                rig.needsDraw = false
                let out = await rig.draw(cam)
                #expect(out.error == nil)
                frames += 1
                prepMs.append(out.prepMs)
                let dt = CACurrentMediaTime() - t0
                if tLand == nil, rig.land.isThere { tLand = dt }
                if tShown == nil, rig.renderer.blend > 0 { tShown = dt }
                if !rig.land.isThere || rig.land.isBare {
                    tGroundCovered = nil
                } else if tGroundCovered == nil {
                    tGroundCovered = dt
                    if envGroundTrace, net != nil {
                        let p = rig.land.picture.pages
                        let bornLvls = Dictionary(grouping: p.layers.compactMap { $0?.born != nil ? Int($0!.key.level) : nil }, by: { $0 }).mapValues(\.count).sorted { $0.key < $1.key }.map { "z\($0.key):\($0.value)" }.joined(separator: " ")
                        print(String(format: "  GTRACE %@ COVERED t=%.2fs f=%d w=%d bare=%d lack=%d born=[%@]", spec.name as NSString, dt, frames, p.wanted, p.bare, p.lacking, bornLvls as NSString))
                    }
                }
                if envGroundTrace, net != nil, tGroundCovered == nil, (frames <= 4 || frames % 12 == 0) {
                    let p = rig.land.picture.pages
                    let wLvls = Dictionary(grouping: p.wishes.map { Int($0.key.level) }, by: { $0 }).mapValues(\.count).sorted { $0.key < $1.key }.map { "z\($0.key):\($0.value)" }.joined(separator: " ")
                    let bLvls = Dictionary(grouping: p.layers.compactMap { $0?.born != nil ? Int($0!.key.level) : nil }, by: { $0 }).mapValues(\.count).sorted { $0.key < $1.key }.map { "z\($0.key):\($0.value)" }.joined(separator: " ")
                    print(String(format: "  GTRACE %@ t=%.2fs f=%d w=%d bare=%d lack=%d s=%.2f wishes=[%@] born=[%@]", spec.name as NSString, dt, frames, p.wanted, p.bare, p.lacking, p.strain, wLvls as NSString, bLvls as NSString))
                }
                if tGroundReady == nil, rig.land.isThere, rig.land.isReady { tGroundReady = dt }
                if !rig.land.isThere || rig.land.isBare || rig.land.picture.numbers.missing > 0 {
                    tGroundWhole = nil
                } else if tGroundWhole == nil {
                    tGroundWhole = dt
                }
                if tFirstHouse == nil, rig.buildings.numbers.drawn > 0 { tFirstHouse = dt }
                if tNearHouses == nil, rig.buildings.isReady, rig.buildings.numbers.drawn > 0 { tNearHouses = dt }
                peakGPU = max(peakGPU, Double(rig.renderer.gpu.arena.used) / Double(1 << 20))
                peakRSS = max(peakRSS, Self.physFootprintMB())

                if rig.isSettled() {
                    if tFull == nil { tFull = dt }
                    if quietSince == nil { quietSince = CACurrentMediaTime() }
                    if CACurrentMediaTime() - quietSince! >= 0.15 { break }
                } else {
                    tFull = nil
                    quietSince = nil
                }
                if envDiag, dt > 8, frames % 60 == 0 {
                    print(String(format: "  DIAG %@ t=%.1f busy=%d blend=%.1f bare=%d pic=(w=%d,m=%d,s=%.2f) land=(t=%d,tri=%d,s=%.2f) bld=(r=%d,d=%d) tr=(p=%d/%d) nm=%d",
                                 spec.name as NSString, dt, rig.feed.isBusy ? 1 : 0, rig.renderer.blend, rig.land.isBare ? 1 : 0,
                                 rig.land.picture.numbers.wanted, rig.land.picture.numbers.missing, rig.land.picture.numbers.strain,
                                 rig.land.numbers.tiles, rig.land.numbers.triangles, rig.land.numbers.strain,
                                 rig.buildings.isReady ? 1 : 0, rig.buildings.numbers.drawn,
                                 rig.trees.numbers.placed, rig.trees.numbers.seen, rig.names.isSettled ? 1 : 0))
                }
            } else if let q = quietSince, CACurrentMediaTime() - q >= 0.15, rig.isSettled() {
                break
            }

            nextFrame = max(nextFrame + frameStep, CACurrentMediaTime() + 0.002)
            let wait = nextFrame - CACurrentMediaTime()
            if wait > 0.001 { try? await Task.sleep(for: .seconds(wait)) }
        }

        let end = CACurrentMediaTime() - t0
        let cpu = Self.cpuTimeSeconds() - cpu0
        let ns = net == nil ? Recorded4G.Stats() : await net!.stats
        let bd = net == nil ? "" : await net!.breakdown()
        let pageMs = rig.land.picture.took.reduce(0, +) * 1000.0
        let sortedPrep = prepMs.sorted()
        let prepP50 = sortedPrep.isEmpty ? 0 : sortedPrep[sortedPrep.count / 2]
        let prepP99 = sortedPrep.isEmpty ? 0 : sortedPrep[min(sortedPrep.count - 1, Int(Double(sortedPrep.count) * 0.99))]
        let prepMax = sortedPrep.last ?? 0
        let gwTime = tGroundWhole ?? end
        let landTraces = ns.traces.filter { $0.kind == "land" }
        let landBeforeGW = landTraces.filter { $0.startOffset <= gwTime }.reduce(0) { $0 + $1.wireBytes }
        let landTotal = landTraces.reduce(0) { $0 + $1.wireBytes }
        let bldgTraces = ns.traces.filter { $0.kind == "buildings" }
        let bldgReqs = bldgTraces.count
        let bldgWire = bldgTraces.reduce(0) { $0 + $1.wireBytes }
        return Metric(
            tBuild: rig.tBuild,
            tLand: tLand ?? end,
            tShown: tShown ?? end,
            tGroundCovered: tGroundCovered ?? end,
            tGroundReady: tGroundReady ?? end,
            tFirstHouse: tFirstHouse ?? tFull ?? end,
            tNearHouses: tNearHouses ?? tFull ?? end,
            tFull: tFull ?? end,
            cpu: cpu,
            requests: ns.requests, req200: ns.ok, reqEmpty: ns.empty,
            wireBytes: ns.wireBytes, diskReads: rig.feed.counts.disk - disk0,
            gpuMB: peakGPU, rssMB: peakRSS, groundPageMs: pageMs,
            prepP50Ms: prepP50, prepP99Ms: prepP99, prepMaxMs: prepMax,
            landBytesBeforeGroundWhole: landBeforeGW, landBytesTotal: landTotal,
            bldgReqs: bldgReqs, bldgWireBytes: bldgWire,
            breakdown: bd
        )
    }

    /// Counts loaded building cells within `BuildingChoice.round` of `startSpec` that are currently OUTSIDE the initial frustum.
    @MainActor private static func countLoadedOffscreenRing(_ rig: Rig, spec: CameraSpec) -> Int {
        let cam = spec.make(size: viewSize)
        let anchor = LocalFrame(cam.middle)
        let landH = rig.land.height(at: cam.middle) ?? 450
        let f = WorldFrame(cam, anchor: anchor, shift: landH, rise: 1)
        var n = 0
        for c in rig.buildings.store.cells.values {
            let box = c.box(f)
            if !f.sees(low: box.low, high: box.high), c.cell.distance(to: cam.middle) <= BuildingChoice.round {
                n += 1
            }
        }
        return n
    }

    /// Measures a smooth 60 Hz camera rotation (`deltaBearing` degrees) or tilt-up (`targetPitch` degrees) over `duration` seconds,
    /// starting either right after `startSpec` settles (`waitBeforeTurn == nil`) or at fixed `waitBeforeTurn` seconds from load start.
    @MainActor
    private func measureMotion(
        _ rig: Rig,
        startSpec: CameraSpec,
        deltaBearing: Double,
        targetPitch: Double,
        duration: Double,
        waitBeforeTurn: Double?,
        net: Recorded4G?,
        maxSettleSeconds: Double = 30
    ) async throws -> MotionMetric {
        let startCam = startSpec.make(size: Self.viewSize)
        let frameStep = 1.0 / 60.0

        // Phase 1: load initial view until settled (for "right after whole") or until fixed `waitBeforeTurn` (for "2 s before whole").
        if let waitFor = waitBeforeTurn {
            let tInit0 = CACurrentMediaTime()
            var nextFrame = tInit0
            rig.needsDraw = true
            while CACurrentMediaTime() - tInit0 < waitFor {
                let out = await rig.draw(startCam)
                #expect(out.error == nil)
                nextFrame = max(nextFrame + frameStep, CACurrentMediaTime() + 0.002)
                let w = nextFrame - CACurrentMediaTime()
                if w > 0.001 { try? await Task.sleep(for: .seconds(w)) }
            }
        } else {
            _ = try await measureView(rig, spec: startSpec, net: net, maxSeconds: 60)
        }

        let ringAtStart = Self.countLoadedOffscreenRing(rig, spec: startSpec)
        let drawnAtStart = rig.buildings.numbers.drawn
        let statsBefore = net == nil ? Recorded4G.Stats() : await net!.stats

        // Phase 2: smooth motion over `duration` seconds at 60 Hz.
        let steps = max(1, Int((duration / frameStep).rounded()))
        let tMotion0 = CACurrentMediaTime()
        var nextFrame = tMotion0
        var minDrawn = Int.max, sumDrawn = 0, emptyFrames = 0, bareFrames = 0
        var prepSamples: [Double] = []
        prepSamples.reserveCapacity(512)
        for i in 1...steps {
            let u = Double(i) / Double(steps)
            let b = (startSpec.bearing + deltaBearing * u).truncatingRemainder(dividingBy: 360)
            let p = startSpec.pitch + (targetPitch - startSpec.pitch) * u
            let cam = MapCamera(
                middle: CLLocationCoordinate2D(latitude: startSpec.lat, longitude: startSpec.lon),
                zoom: startSpec.zoom,
                pitch: p,
                bearing: b < 0 ? b + 360 : b,
                size: Self.viewSize
            )
            let out = await rig.draw(cam)
            #expect(out.error == nil)
            prepSamples.append(out.prepMs)
            let d = rig.buildings.numbers.drawn
            if d < minDrawn { minDrawn = d }
            sumDrawn += d
            if d == 0 { emptyFrames += 1 }
            if rig.land.isBare { bareFrames += 1 }
            nextFrame = max(nextFrame + frameStep, CACurrentMediaTime() + 0.002)
            let w = nextFrame - CACurrentMediaTime()
            if w > 0.001 { try? await Task.sleep(for: .seconds(w)) }
        }
        let tMotionEnd = CACurrentMediaTime()
        let drawnAtEnd = rig.buildings.numbers.drawn

        // Phase 3: hold at final camera until settled.
        let finalBearing = (startSpec.bearing + deltaBearing).truncatingRemainder(dividingBy: 360)
        let finalCam = MapCamera(
            middle: CLLocationCoordinate2D(latitude: startSpec.lat, longitude: startSpec.lon),
            zoom: startSpec.zoom,
            pitch: targetPitch,
            bearing: finalBearing < 0 ? finalBearing + 360 : finalBearing,
            size: Self.viewSize
        )
        var tFirstNew: Double? = drawnAtEnd > 0 ? 0 : nil
        var tNearStand: Double? = (rig.buildings.isReady && drawnAtEnd > 0) ? 0 : nil
        var tSettle: Double?
        var quietSince: Double?
        rig.needsDraw = true
        while true {
            let now = CACurrentMediaTime()
            if now - tMotionEnd > maxSettleSeconds { break }
            if rig.needsDraw {
                rig.needsDraw = false
                let out = await rig.draw(finalCam)
                #expect(out.error == nil)
                prepSamples.append(out.prepMs)
                if rig.land.isBare { bareFrames += 1 }
                let afterEnd = CACurrentMediaTime() - tMotionEnd
                if tFirstNew == nil, rig.buildings.numbers.drawn > 0 { tFirstNew = afterEnd }
                if tNearStand == nil, rig.buildings.isReady, rig.buildings.numbers.drawn > 0 { tNearStand = afterEnd }
                if rig.isSettled() {
                    if tSettle == nil { tSettle = CACurrentMediaTime() - tMotion0 }
                    if quietSince == nil { quietSince = CACurrentMediaTime() }
                    if CACurrentMediaTime() - quietSince! >= 0.15 { break }
                } else {
                    tSettle = nil
                    quietSince = nil
                }
            } else if let q = quietSince, CACurrentMediaTime() - q >= 0.15, rig.isSettled() {
                break
            }
            nextFrame = max(nextFrame + frameStep, CACurrentMediaTime() + 0.002)
            let w = nextFrame - CACurrentMediaTime()
            if w > 0.001 { try? await Task.sleep(for: .seconds(w)) }
        }
        let endSinceStart = CACurrentMediaTime() - tMotion0
        let endSinceEnd = CACurrentMediaTime() - tMotionEnd
        let statsAfter = net == nil ? Recorded4G.Stats() : await net!.stats
        let sortedPrep = prepSamples.sorted()
        let p99 = sortedPrep.isEmpty ? 0 : sortedPrep[min(sortedPrep.count - 1, Int(Double(sortedPrep.count) * 0.99))]
        return MotionMetric(
            ringAtStart: ringAtStart,
            drawnAtStart: drawnAtStart,
            minDrawn: minDrawn == Int.max ? 0 : minDrawn,
            meanDrawn: Double(sumDrawn) / Double(steps),
            drawnAtEnd: drawnAtEnd,
            emptyFrames: emptyFrames,
            bareFrames: bareFrames,
            tFirstNew: tFirstNew ?? endSinceEnd,
            tNearStand: tNearStand ?? endSinceEnd,
            tSettle: tSettle ?? endSinceStart,
            reqs: statsAfter.requests - statsBefore.requests,
            wireBytes: statsAfter.wireBytes - statsBefore.wireBytes,
            prepP99Ms: p99
        )
    }

    /// Brings 3D on screen (`blend > 0`), then flies 120 frames (2 s at 60 Hz) panning & turning across loading land,
    /// returning p50/p95/p99/max of main-thread `prepare`+`compose` (ms) with 3D actively rendering on all 120 frames.
    @MainActor private static func measureFlight(_ rig: Rig, from spec: CameraSpec) async throws -> (p50: Double, p95: Double, p99: Double, max: Double) {
        let startCam = spec.make(size: viewSize)
        let frameStep = 1.0 / 60.0
        // Wait until 3D stands on screen (`blend > 0`) so both builds render full 3D frames during the flight (apples-to-apples).
        let enterDeadline = CACurrentMediaTime() + 15.0
        var nextFrame = CACurrentMediaTime()
        while rig.renderer.blend == 0 && CACurrentMediaTime() < enterDeadline {
            let out = await rig.draw(startCam)
            #expect(out.error == nil)
            nextFrame = max(nextFrame + frameStep, CACurrentMediaTime() + 0.002)
            let wait = nextFrame - CACurrentMediaTime()
            if wait > 0.001 { try? await Task.sleep(for: .seconds(wait)) }
        }
        var samples: [Double] = []
        samples.reserveCapacity(120)
        nextFrame = CACurrentMediaTime()
        for i in 0..<120 {
            let lat = spec.lat + Double(i) * 0.00003
            let lon = spec.lon + Double(i) * 0.00005
            let bearing = (spec.bearing + Double(i) * 0.5).truncatingRemainder(dividingBy: 360)
            let cam = MapCamera(middle: CLLocationCoordinate2D(latitude: lat, longitude: lon), zoom: spec.zoom, pitch: spec.pitch, bearing: bearing, size: viewSize)
            let out = await rig.draw(cam)
            #expect(out.error == nil)
            samples.append(out.prepMs)
            nextFrame = max(nextFrame + frameStep, CACurrentMediaTime() + 0.002)
            let wait = nextFrame - CACurrentMediaTime()
            if wait > 0.001 { try? await Task.sleep(for: .seconds(wait)) }
        }
        let s = samples.sorted()
        guard !s.isEmpty else { return (0, 0, 0, 0) }
        func pct(_ p: Double) -> Double { s[min(s.count - 1, Int(Double(s.count) * p))] }
        return (pct(0.50), pct(0.95), pct(0.99), s.last!)
    }

    private static func med(_ xs: [Double]) -> (m: Double, lo: Double, hi: Double) {
        let s = xs.sorted()
        guard !s.isEmpty else { return (0, 0, 0) }
        let mid = s.count / 2
        let m = s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) * 0.5
        return (m, s.first!, s.last!)
    }

    @Test @MainActor func runBench() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["WORLD_LOAD_BENCH"] != nil else { return }
        guard MTLCreateSystemDefaultDevice() != nil else { return }

        let label = env["WORLD_BENCH_LABEL"] ?? "run"
        let rounds = max(1, Int(env["WORLD_BENCH_ROUNDS"] ?? "") ?? 5)
        let benchDir = env["WORLD_BENCH_DIR"].map { URL(filePath: $0) }
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "santiago-world-bench/recorded-net", directoryHint: .isDirectory)
        let ovPath = RepoFiles.root.appending(path: "ios/Santiago/Resources/Data/Map/land-overview.bin")
        let overview = (try? Data(contentsOf: ovPath, options: .alwaysMapped)).flatMap(LandOverview.init)

        let net = Recorded4G(storeDir: benchDir, overview: overview, allowLiveRecord: true, connectSeconds: 0.080, rttSeconds: 0.040, bandwidthMbps: 20.0)
        let wifi = Recorded4G(storeDir: benchDir, overview: overview, allowLiveRecord: false, connectSeconds: 0.030, rttSeconds: 0.015, bandwidthMbps: 100.0)
        let measureWifi = env["WORLD_BENCH_WIFI"] == "1"
        let allCities = [Self.zurich, Self.bern, Self.lauterbrunnen, Self.zermatt, Self.geneva]
        let cities = env["WORLD_BENCH_CITY"].flatMap { raw -> [CameraSpec]? in
            let names = Set(raw.split(separator: ",").map(String.init))
            return names.isEmpty ? nil : allCities.filter { names.contains($0.name) }
        } ?? allCities
        let netFetch: TileFeed.Fetch = { url in try await net.fetch(url) }
        let wifiFetch: TileFeed.Fetch = { url in try await wifi.fetch(url) }
        let offlineFetch: TileFeed.Fetch = { _ in throw URLError(.notConnectedToInternet) }

        // One-time warm-up / live-record pass (no artificial delay) unless skipped in multi-round A/B runner.
        let bernZ12 = CameraSpec(name: "bern-z12", lat: Self.bern.lat, lon: Self.bern.lon, zoom: 12.0, pitch: 55, bearing: 90)
        if env["WORLD_BENCH_SKIP_WARMUP"] == nil {
            await net.setSimulateDelay(false)
            let recordList = env["WORLD_BENCH_RECORD_ONLY"] == "1" ? cities : (cities + [bernZ12])
            for city in recordList {
                let tmp = FileManager.default.temporaryDirectory.appending(path: "wb-rec-\(city.name)-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: tmp) }
                await net.resetRun()
                let rig = try #require(await Rig(cacheFolder: tmp, fetch: netFetch))
                _ = try await measureView(rig, spec: city, net: net, maxSeconds: 120)
                rig.shutdown()
            }
            if env["WORLD_BENCH_TURN"] == "1" {
                let turnCities = [Self.zurich, Self.bern]
                for city in turnCities {
                    for delta in [30.0, 60.0, 90.0, 120.0, 150.0, 180.0] {
                        let rotated = CameraSpec(name: "\(city.name)-r\(Int(delta))", lat: city.lat, lon: city.lon, zoom: city.zoom, pitch: city.pitch, bearing: (city.bearing + delta).truncatingRemainder(dividingBy: 360))
                        let tmp = FileManager.default.temporaryDirectory.appending(path: "wb-rec-\(rotated.name)-\(UUID().uuidString)")
                        defer { try? FileManager.default.removeItem(at: tmp) }
                        await net.resetRun()
                        let rig = try #require(await Rig(cacheFolder: tmp, fetch: netFetch))
                        _ = try await measureView(rig, spec: rotated, net: net, maxSeconds: 120)
                        rig.shutdown()
                    }
                }
                let tiltSpecs = [
                    CameraSpec(name: "zurich-p20", lat: Self.zurich.lat, lon: Self.zurich.lon, zoom: Self.zurich.zoom, pitch: 20, bearing: Self.zurich.bearing),
                    CameraSpec(name: "zurich-p40", lat: Self.zurich.lat, lon: Self.zurich.lon, zoom: Self.zurich.zoom, pitch: 40, bearing: Self.zurich.bearing),
                    CameraSpec(name: "zurich-p60", lat: Self.zurich.lat, lon: Self.zurich.lon, zoom: Self.zurich.zoom, pitch: 60, bearing: Self.zurich.bearing),
                    CameraSpec(name: "lauterbrunnen-p25", lat: Self.lauterbrunnen.lat, lon: Self.lauterbrunnen.lon, zoom: Self.lauterbrunnen.zoom, pitch: 25, bearing: Self.lauterbrunnen.bearing),
                    CameraSpec(name: "lauterbrunnen-p42", lat: Self.lauterbrunnen.lat, lon: Self.lauterbrunnen.lon, zoom: Self.lauterbrunnen.zoom, pitch: 42, bearing: Self.lauterbrunnen.bearing),
                ]
                for sp in tiltSpecs {
                    let tmp = FileManager.default.temporaryDirectory.appending(path: "wb-rec-\(sp.name)-\(UUID().uuidString)")
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    await net.resetRun()
                    let rig = try #require(await Rig(cacheFolder: tmp, fetch: netFetch))
                    _ = try await measureView(rig, spec: sp, net: net, maxSeconds: 120)
                    rig.shutdown()
                }
            }
            let tmpFlight = FileManager.default.temporaryDirectory.appending(path: "wb-rec-flight-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tmpFlight) }
            await net.resetRun()
            let fRig = try #require(await Rig(cacheFolder: tmpFlight, fetch: netFetch))
            _ = try await Self.measureFlight(fRig, from: Self.zurich)
            fRig.shutdown()
            if env["WORLD_BENCH_RECORD_ONLY"] == "1" { return }
        }

        // Strict offline deterministic replay for all measured rounds.
        await net.setLiveRecord(false)
        await net.setSimulateDelay(true)
        await wifi.setLiveRecord(false)
        await wifi.setSimulateDelay(true)

        // Fast settled light + dark PNG dump mode (used for old-vs-old noise floor and new-vs-old visual diff).
        if env["WORLD_BENCH_PICTURES_ONLY"] == "1", let picDir = env["WORLD_BENCH_PICTURES_DIR"], !picDir.isEmpty {
            try? FileManager.default.createDirectory(atPath: picDir, withIntermediateDirectories: true)
            await net.setSimulateDelay(false)
            for city in cities {
                let cache = FileManager.default.temporaryDirectory.appending(path: "wb-pic-\(label)-\(city.name)-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: cache) }
                await net.resetRun()
                let rig = try #require(await Rig(cacheFolder: cache, fetch: netFetch))
                _ = try await measureView(rig, spec: city, net: net, maxSeconds: 30)
                let picCam = city.make(size: Self.viewSize)
                try? await Task.sleep(for: .milliseconds(350))
                _ = await rig.draw(picCam)
                _ = await rig.draw(picCam)
                rig.savePNG(to: "\(picDir)/\(label)-\(city.name)-light.png")
                rig.renderer.context.look = .dark
                _ = try await measureView(rig, spec: city, net: net, maxSeconds: 30)
                try? await Task.sleep(for: .milliseconds(350))
                _ = await rig.draw(picCam)
                _ = await rig.draw(picCam)
                rig.savePNG(to: "\(picDir)/\(label)-\(city.name)-dark.png")
                rig.shutdown()
            }
            return
        }

        let measureCold = env["WORLD_BENCH_COLD"] != "0"
        let measureWarm = env["WORLD_BENCH_WARM"] != "0"
        let measureFlightFlag = env["WORLD_BENCH_FLIGHT"] != "0"

        var coldByCity: [String: [Metric]] = [:]
        var wifiByCity: [String: [Metric]] = [:]
        var warmByCity: [String: [Metric]] = [:]

        if env["WORLD_BENCH_SKIP_VIEWS"] != "1" {
        for r in 0..<rounds {
            for city in cities {
                let cache = FileManager.default.temporaryDirectory.appending(path: "wb-\(label)-\(city.name)-r\(r)-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: cache) }
                do {
                    await net.setSimulateDelay(measureCold)
                    await net.resetRun()
                    let coldRig = try #require(await Rig(cacheFolder: cache, fetch: netFetch))
                    let cold = try await measureView(coldRig, spec: city, net: net)
                    coldRig.shutdown()
                    if measureCold { coldByCity[city.name, default: []].append(cold) }
                }

                if measureWarm {
                    // Wait for background disk writes (including GPU ASTC readback + LZ4 pack) to flush before measuring warm disk reads.
                    try? await Task.sleep(for: .milliseconds(800))
                    let warmRig = try #require(await Rig(cacheFolder: cache, fetch: offlineFetch))
                    let warm = try await measureView(warmRig, spec: city, net: nil)
                    warmRig.shutdown()
                    warmByCity[city.name, default: []].append(warm)
                }

                if measureWifi {
                    let wifiCache = FileManager.default.temporaryDirectory.appending(path: "wb-wifi-\(label)-\(city.name)-r\(r)-\(UUID().uuidString)")
                    defer { try? FileManager.default.removeItem(at: wifiCache) }
                    await wifi.resetRun()
                    let wifiRig = try #require(await Rig(cacheFolder: wifiCache, fetch: wifiFetch))
                    let wm = try await measureView(wifiRig, spec: city, net: wifi)
                    wifiRig.shutdown()
                    wifiByCity[city.name, default: []].append(wm)
                }
            }
        }
        await net.setSimulateDelay(true)

        print("\n=== BENCH [\(label)] rounds=\(rounds) loadavg=\(Self.loadAvg()) ===")
        print("| Place | Mode | Build | Land | 3D shown | Ground cov | Ground rdy | First house | Near houses | Full (spread) | CPU | Reqs (200/403) | Wire MB | GPU/RSS MB | Pages CPU | Prep p50/p99/max |")
        print("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        for city in cities {
            var modes: [(String, [Metric])] = []
            if measureCold { modes.append(("cold 4G", coldByCity[city.name] ?? [])) }
            if measureWifi { modes.append(("cold Wi-Fi", wifiByCity[city.name] ?? [])) }
            if measureWarm { modes.append(("warm disk", warmByCity[city.name] ?? [])) }
            for (mode, list) in modes where !list.isEmpty {
                let bld = Self.med(list.map(\.tBuild)).m
                let l = Self.med(list.map(\.tLand)).m
                let sh = Self.med(list.map(\.tShown)).m
                let gc = Self.med(list.map(\.tGroundCovered)).m
                let gr = Self.med(list.map(\.tGroundReady)).m
                let fh = Self.med(list.map(\.tFirstHouse)).m
                let nh = Self.med(list.map(\.tNearHouses)).m
                let f = Self.med(list.map(\.tFull))
                let cpu = Self.med(list.map(\.cpu)).m
                let req = Int(Self.med(list.map { Double($0.requests) }).m)
                let ok = Int(Self.med(list.map { Double($0.req200) }).m)
                let emp = Int(Self.med(list.map { Double($0.reqEmpty) }).m)
                let mb = Self.med(list.map { Double($0.wireBytes) / 1e6 }).m
                let gpu = Self.med(list.map(\.gpuMB)).m
                let rss = Self.med(list.map(\.rssMB)).m
                let pg = Self.med(list.map(\.groundPageMs)).m
                let p50 = Self.med(list.map(\.prepP50Ms)).m
                let p99 = Self.med(list.map(\.prepP99Ms)).m
                let pmax = Self.med(list.map(\.prepMaxMs)).m
                print(String(format: "| %@ | %@ | %.2fs | %.2fs | %.2fs | %.2fs | %.2fs | %.2fs | %.2fs | %.2fs (%.2f–%.2f) | %.2fs | %d (%d/%d) | %.2f | %.1f/%.0f | %.0fms | %.2f/%.2f/%.2fms |",
                             city.name as NSString, mode as NSString, bld, l, sh, gc, gr, fh, nh, f.m, f.lo, f.hi, cpu, req, ok, emp, mb, gpu, rss, pg, p50, p99, pmax))
                for m in list {
                    print(String(format: "BENCH_ROW\t%@\t%@\t%@\t%.4f\t%.4f\t%.4f\t%.4f\t%.4f\t%.4f\t%.4f\t%.4f\t%.4f\t%d\t%d\t%d\t%.4f\t%.2f\t%.1f\t%.1f\t%.3f\t%.3f\t%.3f\t%.4f\t%.4f\t%d\t%.4f",
                                 label as NSString, city.name as NSString, mode as NSString,
                                 m.tBuild, m.tLand, m.tShown, m.tGroundCovered, m.tGroundReady, m.tFirstHouse, m.tNearHouses, m.tFull, m.cpu,
                                 m.requests, m.req200, m.reqEmpty, Double(m.wireBytes) / 1e6, m.gpuMB, m.rssMB, m.groundPageMs, m.prepP50Ms, m.prepP99Ms, m.prepMaxMs,
                                 Double(m.landBytesBeforeGroundWhole) / 1e6, Double(m.landBytesTotal) / 1e6,
                                 m.bldgReqs, Double(m.bldgWireBytes) / 1e6))
                }
            }
        }
        print("\n--- STAGE BREAKDOWN (ROUND 1 COLD 4G) ---")
        for city in cities {
            if let m = coldByCity[city.name]?.first {
                print("  [\(city.name)]")
                print(m.breakdown)
            }
        }

        if env["WORLD_BENCH_JUMP"] == "1" {
            let jumpCache = FileManager.default.temporaryDirectory.appending(path: "wb-jump-\(label)-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: jumpCache) }
            await net.setSimulateDelay(false)
            for seedCity in [Self.bern, Self.zurich] {
                await net.resetRun()
                let seedRig = try #require(await Rig(cacheFolder: jumpCache, fetch: netFetch))
                _ = try await measureView(seedRig, spec: seedCity, net: net, maxSeconds: 30)
                seedRig.shutdown()
            }
            try? await Task.sleep(for: .milliseconds(800))
            await net.setSimulateDelay(true)
            let jumpRig = try #require(await Rig(cacheFolder: jumpCache, fetch: offlineFetch))
            _ = try await measureView(jumpRig, spec: Self.bern, net: nil, maxSeconds: 20)
            let diskJump = try await measureView(jumpRig, spec: Self.zurich, net: nil, maxSeconds: 20)
            let returnJump = try await measureView(jumpRig, spec: Self.bern, net: nil, maxSeconds: 20)
            jumpRig.shutdown()
            for (kind, m) in [("disk-jump", diskJump), ("return-jump", returnJump)] {
                print(String(format: "JUMP_ROW\t%@\t%@\t%.4f\t%.4f\t%.4f\t%.4f\t%.4f\t%.4f\t%.3f\t%.2f",
                             label as NSString, kind as NSString,
                             m.tLand, m.tGroundCovered, m.tGroundReady, m.tFirstHouse, m.tNearHouses, m.tFull, m.prepP99Ms, m.gpuMB))
            }
        }

        // Measure `prepare` p50/p95/p99/max while flying over land that is still cold-loading.
        if measureFlightFlag {
            let flightCache = FileManager.default.temporaryDirectory.appending(path: "wb-flight-\(label)-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: flightCache) }
            await net.resetRun()
            let flightRig = try #require(await Rig(cacheFolder: flightCache, fetch: netFetch))
            let fl = try await Self.measureFlight(flightRig, from: Self.zurich)
            flightRig.shutdown()
            print(String(format: "FLIGHT_ROW\t%@\t%.3f\t%.3f\t%.3f\t%.3f", label as NSString, fl.p50, fl.p95, fl.p99, fl.max))
        }
        } // end if WORLD_BENCH_SKIP_VIEWS != 1

        // Measure 180° turns (right after whole & ~2 s before whole) and tilt-up, cold 4G + warm disk (`WORLD_BENCH_TURN=1`).
        if env["WORLD_BENCH_TURN"] == "1" {
            let turnSpecs: [(city: CameraSpec, scenario: String, deltaBearing: Double, targetPitch: Double, duration: Double, earlyCold: Double?, earlyWarm: Double?)] = [
                (Self.zurich, "turn-whole", 180, Self.zurich.pitch, 1.0, nil, nil),
                (Self.zurich, "turn-early", 180, Self.zurich.pitch, 1.0, 4.2, 0.25),
                (Self.bern, "turn-whole", 180, Self.bern.pitch, 1.0, nil, nil),
                (Self.bern, "turn-early", 180, Self.bern.pitch, 1.0, 3.0, 0.25),
                (CameraSpec(name: "zurich", lat: Self.zurich.lat, lon: Self.zurich.lon, zoom: Self.zurich.zoom, pitch: 20, bearing: Self.zurich.bearing), "tilt-up", 0, 60, 0.8, nil, nil),
                (CameraSpec(name: "lauterbrunnen", lat: Self.lauterbrunnen.lat, lon: Self.lauterbrunnen.lon, zoom: Self.lauterbrunnen.zoom, pitch: 25, bearing: Self.lauterbrunnen.bearing), "tilt-up", 0, 60, 0.8, nil, nil),
            ]
            for ts in turnSpecs {
                // Cold 4G turn/tilt (empty disk cache, 40 ms RTT / 20 Mbit/s).
                let coldCache = FileManager.default.temporaryDirectory.appending(path: "wb-turn-cold-\(label)-\(ts.city.name)-\(ts.scenario)-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: coldCache) }
                await net.setSimulateDelay(true)
                await net.resetRun()
                let cRig = try #require(await Rig(cacheFolder: coldCache, fetch: netFetch))
                let cm = try await measureMotion(cRig, startSpec: ts.city, deltaBearing: ts.deltaBearing, targetPitch: ts.targetPitch, duration: ts.duration, waitBeforeTurn: ts.earlyCold, net: net)
                cRig.shutdown()
                print(String(format: "TURN_ROW\t%@\t%@\t%@\tcold 4G\t%d\t%d\t%d\t%.1f\t%d\t%d\t%d\t%.4f\t%.4f\t%.4f\t%d\t%.4f\t%.3f",
                             label as NSString, ts.city.name as NSString, ts.scenario as NSString,
                             cm.ringAtStart, cm.drawnAtStart, cm.minDrawn, cm.meanDrawn, cm.drawnAtEnd, cm.emptyFrames, cm.bareFrames,
                             cm.tFirstNew, cm.tNearStand, cm.tSettle, cm.reqs, Double(cm.wireBytes) / 1e6, cm.prepP99Ms))

                // Warm disk turn/tilt: populate disk with the entire initial + intermediate + final views, flush, then reopen offline from scratch.
                let warmCache = FileManager.default.temporaryDirectory.appending(path: "wb-turn-warm-\(label)-\(ts.city.name)-\(ts.scenario)-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: warmCache) }
                await net.setSimulateDelay(false)
                await net.resetRun()
                let prepRig = try #require(await Rig(cacheFolder: warmCache, fetch: netFetch))
                for u in [0.0, 0.25, 0.5, 0.75, 1.0] {
                    let b = (ts.city.bearing + ts.deltaBearing * u).truncatingRemainder(dividingBy: 360)
                    let p = ts.city.pitch + (ts.targetPitch - ts.city.pitch) * u
                    let stepSpec = CameraSpec(name: ts.city.name, lat: ts.city.lat, lon: ts.city.lon, zoom: ts.city.zoom, pitch: p, bearing: b < 0 ? b + 360 : b)
                    _ = try await measureView(prepRig, spec: stepSpec, net: net, maxSeconds: 30)
                }
                prepRig.shutdown()
                await net.setSimulateDelay(true)
                try? await Task.sleep(for: .milliseconds(500))
                let wRig = try #require(await Rig(cacheFolder: warmCache, fetch: offlineFetch))
                let wm = try await measureMotion(wRig, startSpec: ts.city, deltaBearing: ts.deltaBearing, targetPitch: ts.targetPitch, duration: ts.duration, waitBeforeTurn: ts.earlyWarm, net: nil)
                wRig.shutdown()
                print(String(format: "TURN_ROW\t%@\t%@\t%@\twarm disk\t%d\t%d\t%d\t%.1f\t%d\t%d\t%d\t%.4f\t%.4f\t%.4f\t%d\t%.4f\t%.3f",
                             label as NSString, ts.city.name as NSString, ts.scenario as NSString,
                             wm.ringAtStart, wm.drawnAtStart, wm.minDrawn, wm.meanDrawn, wm.drawnAtEnd, wm.emptyFrames, wm.bareFrames,
                             wm.tFirstNew, wm.tNearStand, wm.tSettle, wm.reqs, Double(wm.wireBytes) / 1e6, wm.prepP99Ms))
            }
        }

        // Measure a leap (settled Bern -> cold 4G Zürich) when requested (`WORLD_BENCH_LEAP=1`).
        if env["WORLD_BENCH_LEAP"] == "1" {
            let leapCache = FileManager.default.temporaryDirectory.appending(path: "wb-leap-\(label)-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: leapCache) }
            await net.setSimulateDelay(false)
            await net.resetRun()
            let leapRig = try #require(await Rig(cacheFolder: leapCache, fetch: netFetch))
            _ = try await measureView(leapRig, spec: Self.bern, net: net, maxSeconds: 30)
            await net.setSimulateDelay(true)
            await net.resetRun()
            let leap = try await measureView(leapRig, spec: Self.zurich, net: net, maxSeconds: 60)
            leapRig.shutdown()
            print(String(format: "LEAP_ROW\t%@\t%.4f\t%.4f\t%.4f\t%.4f\t%.3f\t%.3f\t%d",
                         label as NSString, leap.tShown, leap.tGroundCovered, leap.tFirstHouse, leap.tFull, leap.prepP99Ms, leap.prepMaxMs, leap.requests))

            // Measure zoom-out (`z15.5 -> z12.0`) and zoom-back-in (`z12.0 -> z15.5`) at Bern on 4G.
            let zoomCache = FileManager.default.temporaryDirectory.appending(path: "wb-zoom-\(label)-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: zoomCache) }
            await net.setSimulateDelay(false)
            await net.resetRun()
            let zoomRig = try #require(await Rig(cacheFolder: zoomCache, fetch: netFetch))
            _ = try await measureView(zoomRig, spec: Self.bern, net: net, maxSeconds: 30)
            await net.setSimulateDelay(true)
            await net.resetRun()
            let zOut = try await measureView(zoomRig, spec: bernZ12, net: net, maxSeconds: 60)
            let outNums = zoomRig.land.picture.numbers
            await net.resetRun()
            let zBack = try await measureView(zoomRig, spec: Self.bern, net: net, maxSeconds: 60)
            let backNums = zoomRig.land.picture.numbers
            zoomRig.shutdown()
            print(String(format: "ZOOM_ROW\t%@\t%.4f\t%.4f\t%d\t%d\t%.3f\t%.4f\t%.4f\t%d\t%d\t%.3f",
                         label as NSString,
                         zOut.tGroundCovered, zOut.tFull, zOut.requests, outNums.wanted, outNums.strain,
                         zBack.tGroundCovered, zBack.tFull, zBack.requests, backNums.wanted, backNums.strain))

            // Count satellite photo downloads (`lean = false` vs `lean = true`) using synthetic 1x1 JPEG (no network).
            let tinyJPEG: Data = {
                let b: [UInt8] = [
                    0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
                    0xff, 0xdb, 0x00, 0x43, 0x00, 0x08, 0x06, 0x06, 0x07, 0x06, 0x05, 0x08, 0x07, 0x07, 0x07, 0x09, 0x09, 0x08, 0x0a, 0x0c,
                    0x14, 0x0d, 0x0c, 0x0b, 0x0b, 0x0c, 0x19, 0x12, 0x13, 0x0f, 0x14, 0x1d, 0x1a, 0x1f, 0x1e, 0x1d, 0x1a, 0x1c, 0x1c, 0x20,
                    0x24, 0x2e, 0x27, 0x20, 0x22, 0x2c, 0x23, 0x1c, 0x1c, 0x28, 0x37, 0x29, 0x2c, 0x30, 0x31, 0x34, 0x34, 0x34, 0x1f, 0x27,
                    0x39, 0x3d, 0x38, 0x32, 0x3c, 0x2e, 0x33, 0x34, 0x32, 0xff, 0xc0, 0x00, 0x0b, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x01,
                    0x11, 0x00, 0xff, 0xc4, 0x00, 0x14, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                    0x00, 0x00, 0x00, 0x09, 0xff, 0xc4, 0x00, 0x14, 0x10, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff, 0xda, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3f, 0x00, 0xd2, 0xcf, 0x20, 0xff, 0xd9
                ]
                return Data(b)
            }()
            func countPhotos(lean: Bool) async throws -> Int {
                let dir = FileManager.default.temporaryDirectory.appending(path: "wb-photo-\(lean)-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: dir) }
                let photoURLs = OSAllocatedUnfairLock(initialState: Set<String>())
                let pFetch: TileFeed.Fetch = { url in
                    if url.path.contains("swissimage") {
                        _ = photoURLs.withLock { $0.insert(url.absoluteString) }
                        return (tinyJPEG, 200)
                    }
                    if let ov = overview, url.path.hasSuffix(".terrain") {
                        let comps = url.pathComponents
                        if comps.count >= 3, let lvl = Int(comps[comps.count - 3]), lvl <= 9,
                           let x = Int(comps[comps.count - 2]),
                           let y = Int(comps[comps.count - 1].replacingOccurrences(of: ".terrain", with: "")),
                           let d = ov.tile(TileKey(lvl, x, y)) { return (d, 200) }
                    }
                    return (Data(), 404)
                }
                let pRig = try #require(await Rig(cacheFolder: dir, fetch: pFetch))
                pRig.renderer.context.look.satellite = true
                pRig.renderer.context.lean = lean
                let cam = Self.zurich.make(size: Self.viewSize)
                for _ in 0..<250 {
                    _ = await pRig.draw(cam)
                    if pRig.land.isThere && !pRig.land.isBare && pRig.land.picture.numbers.missing == 0 && !pRig.feed.isBusy { break }
                    try? await Task.sleep(for: .milliseconds(5))
                }
                pRig.shutdown()
                return photoURLs.withLock { $0.count }
            }
            let normalPhotos = try await countPhotos(lean: false)
            let leanPhotos = try await countPhotos(lean: true)
            print("PHOTO_ROW\t\(label)\t\(normalPhotos)\t\(leanPhotos)")
        }
    }
}
