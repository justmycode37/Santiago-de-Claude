import AllocHook
import CoreGraphics
import CoreLocation
import CryptoKit
import Darwin
import Foundation
import ImageIO
import Metal
import QuartzCore
import UniformTypeIdentifiers
import simd

/// Deterministic disk-backed network corpus so OLD and NEW render identical real swisstopo tiles.
nonisolated struct RecordedNet: Sendable {
    struct Meta: Sendable { let path: String, status: Int, wireLen: Int, bodyOffset: Int }
    let folder: URL
    let index: [String: Meta]

    init(folder: URL) {
        self.folder = folder
        var map: [String: Meta] = [:]
        if let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) {
            map.reserveCapacity(names.count)
            for name in names where name.hasSuffix(".rec") {
                let path = folder.appending(path: name).path
                guard let fh = FileHandle(forReadingAtPath: path) else { continue }
                defer { try? fh.close() }
                guard let hdr = try? fh.read(upToCount: 12), hdr.count == 12 else { continue }
                let status = hdr.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 0, as: UInt32.self)) }
                let wireLen = hdr.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
                let ulen = hdr.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)) }
                guard ulen > 0, ulen < 4096, let udata = try? fh.read(upToCount: ulen), udata.count == ulen,
                      let url = String(data: udata, encoding: .utf8) else { continue }
                map[url] = Meta(path: path, status: status, wireLen: wireLen, bodyOffset: 12 + ulen)
            }
        }
        self.index = map
    }

    func lookup(_ url: URL) -> (data: Data, status: Int, wireLen: Int)? {
        if let m = index[url.absoluteString], let full = try? Data(contentsOf: URL(fileURLWithPath: m.path)), m.bodyOffset <= full.count {
            return (Data(full[m.bodyOffset...]), m.status, m.wireLen)
        }
        return nil
    }

    func lookupOrFallback(_ url: URL) -> (data: Data, status: Int, wireLen: Int) {
        if let hit = lookup(url) { return hit }
        if url.path.hasSuffix("tiles.json") || url.path.hasSuffix("layer.json") || url.path.hasSuffix("tileset.json") {
            return (Data(), 200, 512)
        }
        return (Data(), 404, 256)
    }

    static func writeRecord(folder: URL, url: URL, status: Int, wireLen: Int, data: Data) {
        let ustr = url.absoluteString
        let hash = SHA256.hash(data: Data(ustr.utf8)).map { String(format: "%02x", $0) }.joined()
        let dst = folder.appending(path: "\(hash).rec")
        let tmp = folder.appending(path: ".\(hash).tmp.\(UUID().uuidString)")
        let udata = Data(ustr.utf8)
        var out = Data(capacity: 12 + udata.count + data.count)
        var s = UInt32(clamping: status).littleEndian
        var w = UInt32(clamping: wireLen).littleEndian
        var l = UInt32(clamping: udata.count).littleEndian
        withUnsafeBytes(of: &s) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &w) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &l) { out.append(contentsOf: $0) }
        out.append(udata)
        out.append(data)
        try? out.write(to: tmp)
        _ = try? FileManager.default.replaceItemAt(dst, withItemAt: tmp)
    }
}

actor LiveRecorder {
    let rec: RecordedNet
    private let session: URLSession
    private var fetched = 0, hits = 0

    init(folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.rec = RecordedNet(folder: folder)
        let c = URLSessionConfiguration.default
        c.urlCache = nil
        c.timeoutIntervalForRequest = 25
        c.httpMaximumConnectionsPerHost = 8
        c.httpAdditionalHeaders = ["User-Agent": "MapClient/1.0"]
        self.session = URLSession(configuration: c)
    }

    func counts() -> (hits: Int, fetched: Int) { (hits, fetched) }

    func fetch(_ url: URL) async throws -> (Data, Int) {
        if let hit = rec.lookup(url) { hits += 1; return (hit.data, hit.status) }
        let hash = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        let existing = rec.folder.appending(path: "\(hash).rec")
        if let full = try? Data(contentsOf: existing), full.count >= 12 {
            let status = full.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 0, as: UInt32.self)) }
            let ulen = full.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)) }
            if 12 + ulen <= full.count { hits += 1; return (Data(full[(12 + ulen)...]), status) }
        }
        var lastErr: Error?
        for attempt in 0..<3 {
            do {
                let (data, resp) = try await session.data(from: url)
                let http = resp as? HTTPURLResponse
                let status = http?.statusCode ?? 0
                if status == 429 || status == 503 {
                    try? await Task.sleep(for: .milliseconds(400 * (attempt + 1)))
                    continue
                }
                let cl = http?.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init) ?? 0
                let wireLen = cl > 0 ? cl : (url.path.hasSuffix(".pbf") && data.count >= 4096 ? data.count / 2 : data.count)
                RecordedNet.writeRecord(folder: rec.folder, url: url, status: status, wireLen: wireLen, data: data)
                fetched += 1
                return (data, status)
            } catch {
                lastErr = error
                try? await Task.sleep(for: .milliseconds(300 * (attempt + 1)))
            }
        }
        throw lastErr ?? URLError(.timedOut)
    }
}

struct ViewSpec {
    let name: String
    let lat: Double, lon: Double, zoom: Double, pitch: Double, bearing: Double
    var camera: MapCamera {
        MapCamera(middle: CLLocationCoordinate2D(latitude: lat, longitude: lon), zoom: zoom, pitch: pitch, bearing: bearing, size: CGSize(width: 402, height: 874))
    }
}

struct PathSpec {
    let name: String
    let frames: Int
    let seedKeys: [Int]
    let cameraAt: (Int) -> MapCamera
}

func makeDenseViews() -> [ViewSpec] {
    [
        ViewSpec(name: "zurich-hb", lat: 47.3779, lon: 8.5402, zoom: 15.2, pitch: 60, bearing: 20),
        ViewSpec(name: "zurich-z14", lat: 47.3769, lon: 8.5417, zoom: 14.0, pitch: 60, bearing: 15),
        ViewSpec(name: "bern", lat: 46.9489, lon: 7.4391, zoom: 15.2, pitch: 60, bearing: 90),
        ViewSpec(name: "zermatt", lat: 46.0207, lon: 7.7491, zoom: 14.5, pitch: 60, bearing: 205),
        ViewSpec(name: "lauterbrunnen", lat: 46.5935, lon: 7.9091, zoom: 14.2, pitch: 60, bearing: 180),
    ]
}

func makeEightPixelPlaces() -> [ViewSpec] {
    [
        ViewSpec(name: "zurich-hb", lat: 47.3779, lon: 8.5402, zoom: 15.2, pitch: 60, bearing: 20),
        ViewSpec(name: "zurich-z14", lat: 47.3769, lon: 8.5417, zoom: 14.0, pitch: 60, bearing: 15),
        ViewSpec(name: "bern", lat: 46.9489, lon: 7.4391, zoom: 15.2, pitch: 60, bearing: 90),
        ViewSpec(name: "zermatt", lat: 46.0207, lon: 7.7491, zoom: 14.5, pitch: 60, bearing: 205),
        ViewSpec(name: "lauterbrunnen", lat: 46.5935, lon: 7.9091, zoom: 14.2, pitch: 60, bearing: 180),
        ViewSpec(name: "jungfraujoch", lat: 46.5475, lon: 7.9850, zoom: 15.6, pitch: 58, bearing: 155),
        ViewSpec(name: "landwasser", lat: 46.6808, lon: 9.6757, zoom: 16.0, pitch: 60, bearing: 200),
        ViewSpec(name: "basel", lat: 47.5584, lon: 7.5886, zoom: 15.0, pitch: 58, bearing: 45),
    ]
}

func makePaths() -> [PathSpec] {
    let sz = CGSize(width: 402, height: 874)
    return [
        // 1. Pan across Zürich HB -> Bellevue -> ETH at 60° tilt
        PathSpec(name: "pan", frames: 120, seedKeys: [0, 60, 119]) { i in
            let t = Double(i) / 119.0
            return MapCamera(middle: CLLocationCoordinate2D(latitude: 47.3779 + 0.008 * t, longitude: 8.5402 + 0.014 * t), zoom: 15.3, pitch: 60, bearing: 20, size: sz)
        },
        // 2. Tilt from 0° to 60° over Bern Bundesplatz
        PathSpec(name: "tilt", frames: 120, seedKeys: [60, 119]) { i in
            let t = Double(i) / 119.0
            return MapCamera(middle: CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391), zoom: 15.2, pitch: 60.0 * t, bearing: 90, size: sz)
        },
        // 3. Full 360° bearing turn over Zürich at zoom 14.0, 60° tilt (draw-call peak)
        PathSpec(name: "turn", frames: 120, seedKeys: [0, 30, 60, 90]) { i in
            let t = Double(i) / 119.0
            return MapCamera(middle: CLLocationCoordinate2D(latitude: 47.3769, longitude: 8.5417), zoom: 14.0, pitch: 60, bearing: 360.0 * t, size: sz)
        },
        // 4. Zoom smoothly z13.2 -> z16.2 into Lauterbrunnen at 60° tilt
        PathSpec(name: "zoom", frames: 120, seedKeys: [0, 60, 119]) { i in
            let t = Double(i) / 119.0
            return MapCamera(middle: CLLocationCoordinate2D(latitude: 46.5935, longitude: 7.9091), zoom: 13.2 + 3.0 * t, pitch: 60, bearing: 180, size: sz)
        },
        // 5. Alpine flight Bern -> Thun -> Interlaken -> Lauterbrunnen -> Jungfrau
        PathSpec(name: "flight", frames: 180, seedKeys: [0, 45, 90, 135, 179]) { i in
            let t = Double(i) / 179.0
            let lat = 46.9489 + (46.5475 - 46.9489) * t
            let lon = 7.4391 + (7.9850 - 7.4391) * t
            let z = 13.8 + 0.7 * sin(t * .pi)
            return MapCamera(middle: CLLocationCoordinate2D(latitude: lat, longitude: lon), zoom: z, pitch: 58, bearing: 138, size: sz)
        },
        // 6. Follow a train through Zürich: HB -> Hardbrücke -> Oerlikon at 60 Hz
        PathSpec(name: "follow", frames: 120, seedKeys: [0, 60, 119]) { i in
            let t = Double(i) / 119.0
            let lat: Double, lon: Double, brg: Double
            if t < 0.45 {
                let u = t / 0.45
                lat = 47.3779 + (47.3852 - 47.3779) * u
                lon = 8.5402 + (8.5177 - 8.5402) * u
                brg = 295
            } else {
                let u = (t - 0.45) / 0.55
                lat = 47.3852 + (47.4115 - 47.3852) * u
                lon = 8.5177 + (8.5441 - 8.5177) * u
                brg = 295 + 100 * min(1, u * 3)
            }
            return MapCamera(middle: CLLocationCoordinate2D(latitude: lat, longitude: lon), zoom: 15.8, pitch: 55, bearing: brg.truncatingRemainder(dividingBy: 360), size: sz)
        },
    ]
}

func threadCpuMs() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
    return Double(ts.tv_sec) * 1000.0 + Double(ts.tv_nsec) / 1_000_000.0
}

func pct(_ arr: [Double], _ p: Double) -> Double {
    guard !arr.isEmpty else { return 0 }
    let s = arr.sorted()
    let idx = min(s.count - 1, max(0, Int((Double(s.count - 1) * p).rounded())))
    return s[idx]
}

func pctInt(_ arr: [Int], _ p: Double) -> Int {
    guard !arr.isEmpty else { return 0 }
    let s = arr.sorted()
    let idx = min(s.count - 1, max(0, Int((Double(s.count - 1) * p).rounded())))
    return s[idx]
}

struct PartSummary: Encodable {
    let name: String
    let prepCpuP50: Double
    let prepCpuP90: Double
    let prepCpuMax: Double
    let encCpuP50: Double
    let encCpuP90: Double
    let drawsP50: Int
    let drawsMax: Int
    let trisP50: Int
    let trisMax: Int
}

struct PathMetrics: Encodable {
    let tag: String
    let mode: String
    let round: Int
    let name: String
    let mtlDevice: String
    let frames: Int
    let cpuP50: Double, cpuP90: Double, cpuP95: Double, cpuP99: Double, cpuMax: Double
    let wallP50: Double, wallP90: Double, wallP95: Double, wallMax: Double
    let gpuP50: Double, gpuP90: Double, gpuP95: Double, gpuMax: Double
    let drawsP50: Int, drawsP90: Int, drawsMax: Int
    let trisP50: Int, trisP90: Int, trisMax: Int
    let ringBytesP50: Int, ringBytesMax: Int
    let uploadBytesP90: Int, uploadBytesMax: Int
    let allocCountP50: Int, allocCountP90: Int, allocCountMax: Int
    let allocBytesP50: Int, allocBytesMax: Int
    let lateCpu0_8: Int, lateCpu1_5: Int
    let lateGpu3_5: Int, lateGpu5_0: Int
    let lateTotal8_33: Int, lateTotal16_67: Int
    let parts: [PartSummary]
}

/// Deterministic lines (including a rail tunnel and a dashed transit line) so `LinePart`'s `.solid` (`gpu.behind`) and `.decal` passes are exercised in every scene.
func benchLines(around center: CLLocationCoordinate2D) -> [LinePart.Line] {
    let railCoords = (-6...6).map { i in LiveGeo.offset(center, east: Double(i) * 120, north: Double(i) * 18) }
    let roadCoords = (-5...5).map { i in LiveGeo.offset(center, east: Double(i) * 25 - 60, north: Double(i) * 110) }
    let rail = WorldLine(ways: [railCoords], trim: nil, tunnels: [0.35...0.60], on: .rail)
    let road = WorldLine(ways: [roadCoords], trim: nil, tunnels: [], on: .road)
    return [
        LinePart.Line(way: rail) { _ in LinePart.Look(colour: SIMD4(0.18, 0.25, 0.55, 1), width: 6, dash: nil, isRound: true) },
        LinePart.Line(way: road) { _ in LinePart.Look(colour: SIMD4(0.0, 0.45, 0.72, 1), width: 4, dash: [2, 1.5], isRound: true) },
    ]
}

/// Builds one vehicle formation along the east axis at `(east, north, sea)` metres around `Traffic.zero`.
@MainActor func makeCoaches(_ make: VehicleMake, east: Double, north: Double, sea: Double, colour: UInt32 = 0x2D327D) -> [Traffic.Coach] {
    var x = east, out: [Traffic.Coach] = []
    if make.looks.isEmpty {
        for (i, len) in make.parts.enumerated() {
            var c = Traffic.Coach(rear: SIMD3(Float(x), Float(north), Float(sea)), width: Float(make.width), front: SIMD3(Float(x + len), Float(north), Float(sea)), height: 3.6,
                                  colour: Traffic.colour(colour, 1), flags: 0, before: 0.7)
            if i == make.parts.count - 1 { c.flags |= Traffic.Coach.cabFront } else { c.link = Float(make.gap) }
            if i == 0 { c.flags |= make.cabs == 2 ? Traffic.Coach.cabRear | Traffic.Coach.tail : Traffic.Coach.tail }
            out.append(c)
            x += len + make.gap
        }
        return out
    }
    for (i, l) in make.looks.enumerated() {
        var c = Traffic.Coach(rear: SIMD3(Float(x), Float(north), Float(sea)), width: Float(l.width), front: SIMD3(Float(x + make.parts[i]), Float(north), Float(sea)), height: Float(l.height),
                              colour: Traffic.colour(colour, 1), flags: Traffic.Coach.model(l), before: 0.7)
        if i == make.looks.count - 1 { c.flags |= Traffic.Coach.cabFront } else if l.isJoined { c.link = Float(make.gap) }
        if i == 0 { c.flags |= make.cabs == 2 ? Traffic.Coach.cabRear | Traffic.Coach.tail : Traffic.Coach.tail }
        out.append(c)
        x += make.parts[i] + make.gap
    }
    return out
}

nonisolated struct VehicleResources: Sendable {
    let roster: VehicleRoster?
    let files: TrafficModels.Files
    let makes: [VehicleMake]

    init(repoRoot: URL) {
        let dir = repoRoot.appending(path: "ios/Santiago/Resources/Vehicles")
        let loadedRoster: VehicleRoster? = {
            guard let v = try? Data(contentsOf: dir.appending(path: "vehicles.json")),
                  let f = try? Data(contentsOf: dir.appending(path: "fleet.json")) else { return nil }
            return try? VehicleRoster(vehicles: v, fleet: f)
        }()
        self.roster = loadedRoster
        self.files = { name in try? Data(contentsOf: dir.appending(path: "\(name).svm"), options: .alwaysMapped) }
        if let r = loadedRoster {
            let picked = r.formations.filter { (r.make($0)?.length ?? 999) < 160 }.enumerated().filter { $0.offset % 13 == 0 }.prefix(8).compactMap { r.make($0.element) }
            self.makes = picked.isEmpty ? [VehicleMake(parts: [22, 22, 22], width: 2.9, cabs: 2, gap: 0.8)] : picked
        } else {
            self.makes = [VehicleMake(parts: [22, 22, 22], width: 2.9, cabs: 2, gap: 0.8)]
        }
    }
}

@MainActor final class FrameHarness {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let picture: any MTLTexture
    let depth: any MTLTexture
    let renderer: WorldRenderer
    let land: LandPart
    let landmarks: LandmarkPart
    let bridges: BridgePart
    let cableways: CablewayPart
    let stations: StationPart
    let stops: StationPart
    let buildings: BuildingPart
    let trees: TreePart
    let lines: LinePart
    let traffic: TrafficPart
    let names: NamePart
    let vehicles: VehicleResources
    private let trafficState = Traffic()

    init(feed: TileFeed, vehicles: VehicleResources, isDark: Bool = false) async throws {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue(),
              let r = WorldRenderer(device: dev, feed: feed) else {
            fatalError("Metal init failed")
        }
        func makeTex(_ fmt: MTLPixelFormat, _ mode: MTLStorageMode) -> any MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: 804, height: 1748, mipmapped: false)
            d.usage = .renderTarget
            d.storageMode = mode
            return dev.makeTexture(descriptor: d)!
        }
        self.device = dev
        self.queue = q
        self.picture = makeTex(.bgra8Unorm, .shared)
        self.depth = makeTex(.depth32Float_stencil8, .private)
        self.renderer = r
        self.vehicles = vehicles
        self.land = LandPart(pictures: 64 << 20)
        self.landmarks = LandmarkPart()
        self.bridges = BridgePart()
        self.cableways = CablewayPart()
        let alpha = StationAlphabet()
        self.stations = StationPart(alphabet: alpha)
        self.stops = StationPart.stops(alpha)
        self.buildings = BuildingPart(stations: { BuildingPart.bundled() })
        self.trees = TreePart()
        self.lines = LinePart()
        let roster = vehicles.roster
        self.traffic = TrafficPart(roster: { roster }, files: vehicles.files)
        self.names = NamePart()

        r.fades = true
        r.keepsUp = false
        r.context.isCalm = false
        r.context.look = isDark ? .dark : .light
        r.covering = { [weak r] all in
            if !all { DispatchQueue.main.async { r?.drawn(whole: true) } }
        }
        r.start(room: Budget.calls)

        // Exact app part order from `WorldParts.add` + `WorldLayer`.
        r.add(land)
        r.add(landmarks)
        r.add(bridges)
        r.add(cableways)
        r.add(stations)
        r.add(stops)
        r.add(buildings)
        r.add(trees)
        r.add(lines)
        r.add(traffic)
        traffic.blend = { [weak r] in r?.blend ?? 0 }
        r.add(names)

        for _ in 0..<2000 where !r.isBuilt { try await Task.sleep(for: .milliseconds(5)) }
        precondition(r.isBuilt && r.troubles.isEmpty, "World build failed: \(r.troubles)")
    }

    func setLines(around center: CLLocationCoordinate2D) {
        lines.lines = benchLines(around: center)
    }

    func updateTraffic(around center: CLLocationCoordinate2D, phase: Double) {
        let baseSea = land.height(at: center) ?? 500
        trafficState.begin(round: center)
        let makes = vehicles.makes
        let palette: [UInt32] = [0x2D327D, 0xEB0000, 0x0066B3, 0xF5B800]
        for i in 0..<12 {
            let make = makes[i % makes.count]
            let row = Double(i / 3) - 1.5, col = Double(i % 3) - 1.0
            let drift = ((phase * 4.5 + Double(i) * 23).truncatingRemainder(dividingBy: 360)) - 180
            let east = col * 140 + drift * 0.5
            let north = row * 85 + 20
            let pt = LiveGeo.offset(center, east: east, north: north)
            let sea = land.height(at: pt) ?? baseSea
            trafficState.add(makeCoaches(make, east: east, north: north, sea: sea, colour: palette[i % palette.count]))
        }
        traffic.drive(trafficState)
    }

    struct Sample {
        var wallMs: Double, cpuMs: Double, gpuMs: Double
        var draws: Int, tris: Int, ringBytes: Int, uploadBytes: Int
        var allocCount: Int, allocBytes: Int
    }

    @discardableResult
    func drawOnce(_ camera: MapCamera, measureAllocs: Bool = false) async -> Sample {
        guard let c = queue.makeCommandBuffer() else { return Sample(wallMs: 0, cpuMs: 0, gpuMs: 0, draws: 0, tris: 0, ringBytes: 0, uploadBytes: 0, allocCount: 0, allocBytes: 0) }
        var ac: UInt64 = 0, ab: UInt64 = 0
        let w0 = CACurrentMediaTime()
        let c0 = threadCpuMs()
        if measureAllocs { bench_alloc_begin() }
        renderer.prepare(camera, c, pixels: SIMD2(picture.width, picture.height))
        let d = MTLRenderPassDescriptor()
        d.colorAttachments[0].texture = picture
        d.colorAttachments[0].loadAction = .clear
        let sky = renderer.context.look.sky
        d.colorAttachments[0].clearColor = MTLClearColor(red: Double(sky.x), green: Double(sky.y), blue: Double(sky.z), alpha: 1)
        (d.depthAttachment.texture, d.stencilAttachment.texture) = (depth, depth)
        if let e = c.makeRenderCommandEncoder(descriptor: d) {
            renderer.compose(e)
            e.endEncoding()
        }
        if measureAllocs { bench_alloc_end(&ac, &ab) }
        let wallMs = (CACurrentMediaTime() - w0) * 1000.0
        let cpuMs = threadCpuMs() - c0
        let gpuMs: Double = await withCheckedContinuation { done in
            c.addCompletedHandler { cb in
                let g = cb.gpuEndTime > cb.gpuStartTime ? (cb.gpuEndTime - cb.gpuStartTime) * 1000.0 : 0
                done.resume(returning: g)
            }
            c.commit()
        }
        return Sample(
            wallMs: wallMs, cpuMs: cpuMs, gpuMs: gpuMs,
            draws: renderer.context.calls, tris: renderer.context.triangles,
            ringBytes: renderer.gpu.ring.benchUsed,
            uploadBytes: renderer.context.feed.benchLastUploadBytes,
            allocCount: Int(ac), allocBytes: Int(ab)
        )
    }

    func allSettled() -> Bool {
        !renderer.context.feed.isBusy
            && land.pictures == .all && !land.isAtWork
            && buildings.isReady
            && bridges.numbers.making == 0
            && stations.numbers.coming == 0 && stops.numbers.coming == 0
            && trees.numbers.placed == trees.numbers.seen
            && lines.isSettled
            && !traffic.models.isMoving
            && traffic.models.kinds.allSatisfy { $0.state != .loading && $0.state != .copying }
            && names.isSettled
    }

    func settle(at camera: MapCamera, maxSeconds: Double = 20.0, allowPartial: Bool = false) async throws {
        let t0 = CACurrentMediaTime()
        var q = 0
        while CACurrentMediaTime() - t0 < maxSeconds {
            _ = await drawOnce(camera)
            let blendReady = camera.pitch <= WorldFrame.flat ? renderer.blend == 0 : renderer.blend == 1
            let quiet = allowPartial
                ? (blendReady && !renderer.context.feed.isBusy && !land.isAtWork && bridges.numbers.making == 0 && stations.numbers.coming == 0 && stops.numbers.coming == 0 && lines.isSettled && !traffic.models.isMoving && names.isSettled)
                : (blendReady && renderer.isWhole && allSettled() && renderer.context.pause == nil)
            if quiet {
                q += 1
                if q >= 4 { break }
            } else {
                q = 0
            }
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    func pixelBytes() -> Data {
        let w = picture.width, h = picture.height, row = w * 4
        var data = Data(count: row * h)
        data.withUnsafeMutableBytes { buf in
            picture.getBytes(buf.baseAddress!, bytesPerRow: row, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        return data
    }

    func writePNG(_ data: Data, to url: URL) {
        let w = picture.width, h = picture.height, row = w * 4
        var bytes = [UInt8](data)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info),
              let img = ctx.makeImage(),
              let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dst, img, nil)
        CGImageDestinationFinalize(dst)
    }
}

func waitForDiskFlush(folder: URL) async throws {
    let fm = FileManager.default
    var lastSig = "", stable = 0
    for _ in 0..<80 {
        var count = 0, totalSize = 0
        if let subs = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            for sub in subs {
                if let files = try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: [.fileSizeKey]) {
                    for f in files where !f.lastPathComponent.hasPrefix(".") {
                        count += 1
                        totalSize += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    }
                }
            }
        }
        let sig = "\(count):\(totalSize)"
        if sig == lastSig && count >= 5 { stable += 1; if stable >= 5 { return } } else { lastSig = sig; stable = 0 }
        try await Task.sleep(for: .milliseconds(60))
    }
}

@MainActor func measureSequence(
    tag: String, mode: String, round: Int, name: String,
    cameras: [MapCamera], warmup: [MapCamera], cacheFolder: URL, vehicles: VehicleResources, fetch: @escaping TileFeed.Fetch
) async throws -> PathMetrics {
    let feed = TileFeed(folder: cacheFolder, fetch: fetch)
    let h = try await FrameHarness(feed: feed, vehicles: vehicles)
    let anchor = warmup.first?.middle ?? cameras[0].middle
    h.setLines(around: anchor)
    // Pre-warm all keyframes into GPU memory so we measure steady-state rendering + dynamic camera movement.
    for cam in warmup { try await h.settle(at: cam, maxSeconds: 5.0, allowPartial: true) }
    h.updateTraffic(around: anchor, phase: 0)
    // Position cleanly at frame 0 (including waiting for vehicle models & fades) before measuring.
    if let first = cameras.first {
        try await h.settle(at: first, maxSeconds: 4.0, allowPartial: true)
        if first.pitch > WorldFrame.flat {
            try await Task.sleep(for: .milliseconds(300))
            for _ in 0..<3 { _ = await h.drawOnce(first) }
        }
    }
    h.renderer.benchResetParts()

    var cpus: [Double] = [], walls: [Double] = [], gpus: [Double] = []
    var draws: [Int] = [], tris: [Int] = [], rings: [Int] = [], ups: [Int] = [], acs: [Int] = [], abs_: [Int] = []
    cpus.reserveCapacity(cameras.count); walls.reserveCapacity(cameras.count); gpus.reserveCapacity(cameras.count)

    for (idx, cam) in cameras.enumerated() {
        if mode == "path" { h.updateTraffic(around: cam.middle, phase: Double(idx)) }
        let s = await h.drawOnce(cam, measureAllocs: true)
        cpus.append(s.cpuMs); walls.append(s.wallMs); gpus.append(s.gpuMs)
        draws.append(s.draws); tris.append(s.tris); rings.append(s.ringBytes); ups.append(s.uploadBytes)
        acs.append(s.allocCount); abs_.append(s.allocBytes)
    }

    var partSummaries: [PartSummary] = []
    for (pname, stat) in h.renderer.benchPartStats.sorted(by: { $0.key < $1.key }) {
        partSummaries.append(PartSummary(
            name: pname,
            prepCpuP50: pct(stat.prepMs, 0.50), prepCpuP90: pct(stat.prepMs, 0.90), prepCpuMax: stat.prepMs.max() ?? 0,
            encCpuP50: pct(stat.encMs, 0.50), encCpuP90: pct(stat.encMs, 0.90),
            drawsP50: pctInt(stat.draws, 0.50), drawsMax: stat.draws.max() ?? 0,
            trisP50: pctInt(stat.tris, 0.50), trisMax: stat.tris.max() ?? 0
        ))
    }

    let totals = zip(walls, gpus).map { max($0, $1) }
    let m = PathMetrics(
        tag: tag, mode: mode, round: round, name: name, mtlDevice: h.device.name, frames: cameras.count,
        cpuP50: pct(cpus, 0.50), cpuP90: pct(cpus, 0.90), cpuP95: pct(cpus, 0.95), cpuP99: pct(cpus, 0.99), cpuMax: cpus.max() ?? 0,
        wallP50: pct(walls, 0.50), wallP90: pct(walls, 0.90), wallP95: pct(walls, 0.95), wallMax: walls.max() ?? 0,
        gpuP50: pct(gpus, 0.50), gpuP90: pct(gpus, 0.90), gpuP95: pct(gpus, 0.95), gpuMax: gpus.max() ?? 0,
        drawsP50: pctInt(draws, 0.50), drawsP90: pctInt(draws, 0.90), drawsMax: draws.max() ?? 0,
        trisP50: pctInt(tris, 0.50), trisP90: pctInt(tris, 0.90), trisMax: tris.max() ?? 0,
        ringBytesP50: pctInt(rings, 0.50), ringBytesMax: rings.max() ?? 0,
        uploadBytesP90: pctInt(ups, 0.90), uploadBytesMax: ups.max() ?? 0,
        allocCountP50: pctInt(acs, 0.50), allocCountP90: pctInt(acs, 0.90), allocCountMax: acs.max() ?? 0,
        allocBytesP50: pctInt(abs_, 0.50), allocBytesMax: abs_.max() ?? 0,
        lateCpu0_8: cpus.count { $0 > 0.8 }, lateCpu1_5: cpus.count { $0 > 1.5 },
        lateGpu3_5: gpus.count { $0 > 3.5 }, lateGpu5_0: gpus.count { $0 > 5.0 },
        lateTotal8_33: totals.count { $0 > 8.333 }, lateTotal16_67: totals.count { $0 > 16.667 },
        parts: partSummaries
    )
    h.renderer.end()
    return m
}

@main @MainActor struct FrameBenchMain {
    static func main() async throws {
        setbuf(stdout, nil)
        // Pin main thread to User-Interactive QoS (matching an iOS UI render loop) so Apple Silicon schedules rounds consistently on P-cores.
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        let args = CommandLine.arguments
        func arg(_ name: String, default def: String = "") -> String {
            if let i = args.firstIndex(of: name), i + 1 < args.count { return args[i + 1] }
            return def
        }
        let mode = arg("--mode", default: "paths")
        let tag = arg("--tag", default: "run")
        let round = Int(arg("--round", default: "1")) ?? 1
        let filter = arg("--filter", default: "")
        let cacheRoot = URL(fileURLWithPath: arg("--cache", default: "/tmp/frame-bench-cache"))
        let recRoot = URL(fileURLWithPath: arg("--rec", default: FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Caches/santiago-frame-bench/recorded-net").path))
        let outDir = URL(fileURLWithPath: arg("--out", default: "/tmp/frame-bench-out"))
        let repoPath = ProcessInfo.processInfo.environment["SANTIAGO_REPO"] ?? FileManager.default.currentDirectoryPath
        let repoRoot = URL(fileURLWithPath: repoPath)

        GroundDrawing.folder = repoRoot.appending(path: "ios/Santiago/Resources/Data/Map")
        await WorldIndex.app?.warm()
        precondition(WorldIndex.app != nil && LandOverview.app != nil && BridgeFile.app() != nil && StationFile.bundled() != nil)
        let vehicles = VehicleResources(repoRoot: repoRoot)

        let paths = makePaths().filter { filter.isEmpty || $0.name == filter }
        let views = makeDenseViews().filter { filter.isEmpty || $0.name == filter }
        let places = makeEightPixelPlaces().filter { filter.isEmpty || $0.name == filter }
        let enc = JSONEncoder()

        switch mode {
        case "seed":
            let recorder = LiveRecorder(folder: recRoot)
            let liveFetch: TileFeed.Fetch = { url in try await recorder.fetch(url) }
            try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
            for p in paths {
                let d = cacheRoot.appending(path: "path-\(p.name)")
                try? FileManager.default.removeItem(at: d)
                let feed = TileFeed(folder: d, fetch: liveFetch)
                let h = try await FrameHarness(feed: feed, vehicles: vehicles)
                for kf in p.seedKeys { try await h.settle(at: p.cameraAt(kf), maxSeconds: 12.0) }
                h.renderer.end()
                try await waitForDiskFlush(folder: d)
                print("SEED path-\(p.name) net=\(feed.counts.network) disk=\(feed.counts.disk) bldg=\(h.buildings.store.cells.count) land=\(h.land.store.slots.count)")
            }
            for v in places {
                let d = cacheRoot.appending(path: "view-\(v.name)")
                try? FileManager.default.removeItem(at: d)
                let feed = TileFeed(folder: d, fetch: liveFetch)
                let h = try await FrameHarness(feed: feed, vehicles: vehicles)
                try await h.settle(at: v.camera, maxSeconds: 12.0)
                h.renderer.end()
                try await waitForDiskFlush(folder: d)
                print("SEED view-\(v.name) net=\(feed.counts.network) disk=\(feed.counts.disk) bldg=\(h.buildings.store.cells.count) land=\(h.land.store.slots.count)")
            }
            let rc = await recorder.counts()
            print("RECORDER hits=\(rc.hits) fetched=\(rc.fetched)")

        case "paths":
            let rec = RecordedNet(folder: recRoot)
            let recFetch: TileFeed.Fetch = { url in let e = rec.lookupOrFallback(url); return (e.data, e.status) }
            let tmp = FileManager.default.temporaryDirectory.appending(path: "fb-paths-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            for p in paths {
                let d = tmp.appending(path: p.name)
                try FileManager.default.copyItem(at: cacheRoot.appending(path: "path-\(p.name)"), to: d)
                let cams = (0..<p.frames).map { p.cameraAt($0) }
                let warm = p.seedKeys.map { p.cameraAt($0) }
                let m = try await measureSequence(tag: tag, mode: "path", round: round, name: p.name, cameras: cams, warmup: warm, cacheFolder: d, vehicles: vehicles, fetch: recFetch)
                print("JSON " + String(data: try enc.encode(m), encoding: .utf8)!)
            }

        case "views":
            let rec = RecordedNet(folder: recRoot)
            let recFetch: TileFeed.Fetch = { url in let e = rec.lookupOrFallback(url); return (e.data, e.status) }
            let tmp = FileManager.default.temporaryDirectory.appending(path: "fb-views-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            for v in views {
                let d = tmp.appending(path: v.name)
                try FileManager.default.copyItem(at: cacheRoot.appending(path: "view-\(v.name)"), to: d)
                let cams = Array(repeating: v.camera, count: 60)
                let m = try await measureSequence(tag: tag, mode: "view", round: round, name: v.name, cameras: cams, warmup: [v.camera], cacheFolder: d, vehicles: vehicles, fetch: recFetch)
                print("JSON " + String(data: try enc.encode(m), encoding: .utf8)!)
            }

        case "pixels":
            let rec = RecordedNet(folder: recRoot)
            let recFetch: TileFeed.Fetch = { url in let e = rec.lookupOrFallback(url); return (e.data, e.status) }
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            let tmp = FileManager.default.temporaryDirectory.appending(path: "fb-px-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            for isDark in [false, true] {
                let look = isDark ? "dark" : "light"
                for v in places {
                    let d = tmp.appending(path: "\(v.name)-\(look)")
                    let feed = TileFeed(folder: d, fetch: recFetch)
                    let h = try await FrameHarness(feed: feed, vehicles: vehicles, isDark: isDark)
                    h.setLines(around: v.camera.middle)
                    try await h.settle(at: v.camera, maxSeconds: 25.0)
                    h.updateTraffic(around: v.camera.middle, phase: 0)
                    try await h.settle(at: v.camera, maxSeconds: 10.0)
                    try await Task.sleep(for: .milliseconds(550))
                    for _ in 0..<4 { _ = await h.drawOnce(v.camera) }
                    let px = h.pixelBytes()
                    let hash = SHA256.hash(data: px).map { String(format: "%02x", $0) }.joined()
                    try px.write(to: outDir.appending(path: "\(tag)-\(v.name)-\(look).bgra"))
                    h.writePNG(px, to: outDir.appending(path: "\(tag)-\(v.name)-\(look).png"))
                    print("PIXEL \(tag) \(v.name) \(look) sha=\(hash) draws=\(h.renderer.context.calls) tris=\(h.renderer.context.triangles)")
                    h.renderer.end()
                }
            }

        default:
            fatalError("Unknown mode: \(mode)")
        }
    }
}
