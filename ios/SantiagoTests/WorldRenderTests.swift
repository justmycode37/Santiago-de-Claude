// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// The world drawn into a picture: the shaders compile, and things are where the camera has them.
@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) struct WorldRenderTests {
    private func grid(_ picture: (WorldPicture) async throws -> Void) async throws {
        let p = await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))) {
            $0.add(GridPart(CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391), height: 540))
        }
        try await picture(try #require(p))
    }

    /// A mistake in a shader shows here, not on a phone: every part of the app's world is built.
    @Test func everyPartIsBuilt() async throws {
        let made = await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))) { WorldParts.add(to: $0) }
        let p = try #require(made)
        #expect(p.renderer.isBuilt && p.renderer.troubles == [])
    }

    /// Rails before decks, decks before the land; and a train does not climb onto a road's bridge.
    @MainActor @Test func aWayStandsOnRailsOnDecksOrOnTheLand() async throws {
        final class Over: WorldRails, WorldDecks {
            func rail(at p: CLLocationCoordinate2D) -> (height: Double, before: Float)? { p.longitude < 7 ? (600, 2) : nil }
            func deck(at p: CLLocationCoordinate2D, toward: SIMD2<Double>, on way: WorldWay) -> (height: Double, before: Float)? { way == .road ? (580, 1) : nil }
        }
        let feed = TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world")), over = Over()
        let station = CLLocationCoordinate2D(latitude: 46.9, longitude: 6.9), valley = CLLocationCoordinate2D(latitude: 46.9, longitude: 7.1), ground = GridPart(valley, height: 540)
        let p = try #require(await WorldPicture(feed: feed) { $0.add(ground) }), world = p.renderer.context
        world.ground = ground
        func height(_ at: CLLocationCoordinate2D, _ way: WorldWay) -> Double? { world.way(at: at, toward: .zero, on: way)?.height }
        #expect(height(station, .rail) == 540 && height(valley, .road) == 540)
        (world.rails, world.decks) = (over, over)
        #expect(height(station, .rail) == 600 && height(station, .road) == 580 && height(station, .path) == 540)
        #expect(height(valley, .rail) == 540 && height(valley, .road) == 580)
    }

    /// The numbers in the shaders' own structures lie where Swift puts them.
    @Test func bothSidesAgreeOnTheLayout() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let l = try await device.makeLibrary(source: WorldShaders.common + """
        kernel void sizes(device uint* out [[buffer(0)]], constant World& w [[buffer(1)]], constant Place& p [[buffer(2)]]) {
            out[0] = sizeof(World); out[1] = sizeof(Place); out[2] = uint(w.focal); out[3] = uint(w.rise); out[4] = uint(p.rise);
        }
        """, options: nil)
        let state = try await device.makeComputePipelineState(function: try #require(l.makeFunction(name: "sizes")))
        let c = try #require(device.makeCommandQueue()?.makeCommandBuffer()), e = try #require(c.makeComputeCommandEncoder())
        let out = try #require(device.makeBuffer(length: 64, options: .storageModeShared))
        var u = WorldUniforms(), p = WorldPlace(offset: .zero, scale: 1, rise: 9)
        (u.focal, u.rise) = (17, 5)
        e.setComputePipelineState(state)
        e.setBuffer(out, offset: 0, index: 0)
        e.setBytes(&u, length: MemoryLayout<WorldUniforms>.stride, index: 1)
        e.setBytes(&p, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        e.endEncoding()
        await withCheckedContinuation { done in c.addCompletedHandler { _ in done.resume() }; c.commit() }
        let v = out.contents().bindMemory(to: UInt32.self, capacity: 5)
        #expect((0..<5).map { Int(v[$0]) } == [MemoryLayout<WorldUniforms>.stride, MemoryLayout<WorldPlace>.stride, 17, 5, 9])
    }

    /// A red post of 100 m at the middle of the map stands on the middle of the screen, as tall as the camera says.
    @Test(arguments: [(60.0, 0.0), (35, 200)]) func thePostStandsWhereItShould(pitch: Double, bearing: Double) async throws {
        try await grid { p in
            let c = p.camera(46.9489, 7.4391, 16, pitch, bearing), out = await p.draw(c)
            #expect(out.error == nil && p.renderer.blend == 1)
            let f = try #require(p.renderer.frame), at = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)
            @MainActor func red(_ height: Double) throws -> Bool { let v = p.colour(try #require(f.point(f.metres(at, height: 540 + height)))); return v.x > 0.4 && v.y < 0.3 && v.z < 0.3 }
            #expect(try red(3) && red(50) && red(96) && !red(108))
        }
    }

    /// What a frame on its way still reads is free after it, and then the memory goes back to the system: blocks nothing is in any more, and the pictures it draws into.
    @MainActor @Test func aWarningGivesMemoryBack() async throws {
        try await grid { @MainActor p in
            let c = p.camera(46.9489, 7.4391, 16, 60), arena = p.renderer.gpu.arena
            await p.draw(c)
            let slice = try #require(arena.take(1 << 20)), held = arena.held
            // (given back in the frame that is not even begun yet: nothing may take it before that one is done)
            arena.give(slice, after: p.renderer.gpu.ring.frame + 1)
            p.renderer.shrink()
            #expect(arena.held == held && arena.used >= 1 << 20)
            await p.draw(c)
            p.renderer.shrink()
            for _ in 0..<200 where arena.held > 0 { try await Task.sleep(for: .milliseconds(5)) }
            #expect(arena.held == 0 && arena.used == 0)
            // …and the world is there again in the next frame.
            #expect(await p.draw(c).error == nil)
        }
    }

    /// Too much for the chip's own memory: less is drawn, for a while with a copy outside; and it is said once, not for ever.
    @Test func aLostFrameTakesAStepDown() {
        var b = Budget()
        b.lost()
        #expect(b.step == 1)
        for _ in 0..<600 { b.frame(interval: 1 / 60, due: 1 / 60) }
        #expect(b.step == 1, "not back up within ten seconds")
        for _ in 0..<2400 { b.frame(interval: 1 / 60, due: 1 / 60) }
        #expect(b.step == 0)
    }

    @Test func flatThereIsNoWorld() async throws {
        try await grid { p in
            await p.draw(p.camera(46.9489, 7.4391, 16, 1))
            #expect(p.renderer.blend == 0 && p.colour(CGPoint(x: 100, y: 100)) == SIMD3(1, 0, 1))
        }
    }

    // MARK: Flights benchmark & fixed-view visual verification

    private struct Waypoint { var lat, lon, zoom, pitch, bearing: Double }
    private struct Flight { var name: String; var points: [Waypoint]; var frames: Int = 120 }
    private struct ViewSpec { var name: String; var dark: Bool; var at: Waypoint }

    private static let flights: [Flight] = [
        Flight(name: "bern", points: [
            Waypoint(lat: 46.9489, lon: 7.4391, zoom: 16.0, pitch: 60, bearing: 75),
            Waypoint(lat: 46.9482, lon: 7.4455, zoom: 16.4, pitch: 59, bearing: 100),
            Waypoint(lat: 46.9478, lon: 7.4515, zoom: 16.7, pitch: 58, bearing: 125),
        ]),
        Flight(name: "zurich", points: [
            Waypoint(lat: 47.3779, lon: 8.5385, zoom: 15.8, pitch: 60, bearing: 45),
            Waypoint(lat: 47.3772, lon: 8.5418, zoom: 16.2, pitch: 59, bearing: 115),
            Waypoint(lat: 47.3755, lon: 8.5445, zoom: 16.4, pitch: 58, bearing: 185),
        ]),
        Flight(name: "zurich-z14", points: [
            Waypoint(lat: 47.3770, lon: 8.5400, zoom: 14.0, pitch: 58, bearing: 0),
            Waypoint(lat: 47.3770, lon: 8.5400, zoom: 14.0, pitch: 58, bearing: 180),
            Waypoint(lat: 47.3770, lon: 8.5400, zoom: 14.0, pitch: 58, bearing: 360),
        ]),
        Flight(name: "bern-street", points: [
            Waypoint(lat: 46.9490, lon: 7.4385, zoom: 16.8, pitch: 60, bearing: 70),
            Waypoint(lat: 46.9486, lon: 7.4420, zoom: 16.8, pitch: 60, bearing: 95),
            Waypoint(lat: 46.9482, lon: 7.4455, zoom: 16.8, pitch: 60, bearing: 120),
        ]),
        Flight(name: "cold-pan", points: [
            Waypoint(lat: 47.0502, lon: 8.3093, zoom: 15.2, pitch: 60, bearing: 45),
            Waypoint(lat: 47.0520, lon: 8.3160, zoom: 15.2, pitch: 60, bearing: 90),
            Waypoint(lat: 47.0540, lon: 8.3220, zoom: 15.2, pitch: 60, bearing: 135),
        ]),
        Flight(name: "jungfrau", points: [
            Waypoint(lat: 46.9000, lon: 7.4800, zoom: 12.6, pitch: 60, bearing: 142),
            Waypoint(lat: 46.7200, lon: 7.7200, zoom: 13.2, pitch: 62, bearing: 145),
            Waypoint(lat: 46.5800, lon: 7.9500, zoom: 13.8, pitch: 62, bearing: 148),
        ]),
        Flight(name: "lauterbrunnen", points: [
            Waypoint(lat: 46.6010, lon: 7.9080, zoom: 14.5, pitch: 60, bearing: 175),
            Waypoint(lat: 46.5865, lon: 7.9060, zoom: 14.9, pitch: 60, bearing: 186),
            Waypoint(lat: 46.5720, lon: 7.9040, zoom: 15.3, pitch: 60, bearing: 198),
        ]),
    ]

    private static let views: [ViewSpec] = [
        ("bern-station", Waypoint(lat: 46.9489, lon: 7.4391, zoom: 16.2, pitch: 60, bearing: 85)),
        ("bern-oldtown", Waypoint(lat: 46.9478, lon: 7.4468, zoom: 16.5, pitch: 58, bearing: 105)),
        ("zurich-hb", Waypoint(lat: 47.3779, lon: 8.5402, zoom: 16.0, pitch: 60, bearing: 135)),
        ("zurich-z14", Waypoint(lat: 47.3770, lon: 8.5400, zoom: 14.0, pitch: 58, bearing: 0)),
        ("bern-street", Waypoint(lat: 46.9490, lon: 7.4385, zoom: 16.8, pitch: 60, bearing: 85)),
        ("bern-jungfrau", Waypoint(lat: 46.7600, lon: 7.6800, zoom: 13.0, pitch: 60, bearing: 144)),
        ("lauterbrunnen", Waypoint(lat: 46.5935, lon: 7.9091, zoom: 14.6, pitch: 60, bearing: 182)),
    ].flatMap { [ViewSpec(name: "\($0.0)-light", dark: false, at: $0.1), ViewSpec(name: "\($0.0)-dark", dark: true, at: $0.1)] }

    private static func lerp(_ a: Waypoint, _ b: Waypoint, _ t: Double) -> Waypoint {
        Waypoint(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t, zoom: a.zoom + (b.zoom - a.zoom) * t,
                 pitch: a.pitch + (b.pitch - a.pitch) * t, bearing: a.bearing + (b.bearing - a.bearing) * t)
    }

    private static func point(along f: Flight, t: Double) -> Waypoint {
        let segs = f.points.count - 1, s = min(Double(segs) - 1e-9, max(0, t * Double(segs))), i = Int(s)
        return lerp(f.points[i], f.points[i + 1], s - Double(i))
    }

    private nonisolated static let offline: TileFeed.Fetch = { _ in throw URLError(.notConnectedToInternet) }

    @MainActor private static func makeWorld(cache: URL, fetch: Bool, only: Set<String>?) async throws -> (WorldPicture, [String]) {
        GroundDrawing.folder = RepoFiles.root.appending(path: "ios/Santiago/Resources/Data/Map")
        let landmarkDir = RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Landmarks")
        let stationURL = RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Stations/stations.bin")
        let stopsURL = RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Stations/stops.bin")
        let bridgeURL = RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Data/Map/bridges.bin")
        let sbURL = RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Data/Map/station-buildings.bin")
        let stationFile = FileManager.default.fileExists(atPath: stationURL.path) ? try StationFile(Data(contentsOf: stationURL)) : nil
        let stopsFile = FileManager.default.fileExists(atPath: stopsURL.path) ? try StationFile(Data(contentsOf: stopsURL)) : nil
        let bridgeFile = FileManager.default.fileExists(atPath: bridgeURL.path) ? BridgeFile(try Data(contentsOf: bridgeURL)) : nil
        let stationBuildings = FileManager.default.fileExists(atPath: sbURL.path) ? StationBuildings(try Data(contentsOf: sbURL)) : nil
        let landmarkFiles: LandmarkPart.Files = { name in try? Data(contentsOf: landmarkDir.appendingPathComponent(name), options: .alwaysMapped) }
        let apart: Set<UInt64> = (landmarkFiles("landmarks.json").flatMap { try? LandmarkIndex($0) }.map { Set($0.landmarks.flatMap(\.replaces).map { BuildingMesh.key($0) }).subtracting([0]) }) ?? []

        let feed = TileFeed(folder: cache, fetch: fetch ? TileFeed.web : Self.offline)
        var names: [String] = []
        func want(_ name: String) -> Bool { only == nil || only!.contains(name) }
        let p = try #require(await WorldPicture(size: CGSize(width: 402, height: 874), scale: 3, feed: feed) { r in
            if want("land") { r.add(LandPart()); names.append("land") }
            if want("landmark") { r.add(LandmarkPart(files: landmarkFiles)); names.append("landmark") }
            if want("bridge") { r.add(BridgePart(file: { bridgeFile })); names.append("bridge") }
            if want("station") { r.add(StationPart(file: { stationFile }, apart: { apart })); names.append("station") }
            if want("stops") { r.add(StationPart(file: { stopsFile }, apart: { [] }, onLand: true)); names.append("stops") }
            if want("building") { r.add(BuildingPart(stations: { stationBuildings })); names.append("building") }
            if want("tree") { r.add(TreePart()); names.append("tree") }
        })
        #expect(p.renderer.isBuilt && p.renderer.troubles.isEmpty)
        return (p, names)
    }

    @MainActor private static func settle(_ p: WorldPicture, _ cameras: [MapCamera], fetch: Bool, waitPages: Bool = false, from startTime: Double) async -> Double {
        let feed = p.renderer.context.feed, maxWait = fetch ? 25.0 : 20.0, began = Date()
        var t = startTime
        #if !WORLD_OLD
        p.renderer.clock = { t }
        #endif
        var quiet = 0, last = -1, step = 0
        while quiet < (fetch ? 14 : 8), Date().timeIntervalSince(began) < maxWait {
            let c = cameras[step % cameras.count]
            step += 1
            t += 0.05
            _ = await p.draw(c)
            try? await Task.sleep(for: .milliseconds(fetch ? 35 : 10))
            let n = feed.counts.disk + feed.counts.network + feed.counts.empty + feed.counts.failed
            let land = p.renderer.parts.compactMap { $0 as? LandPart }.first
            let pagesMissing = waitPages ? (land?.picture.numbers.missing ?? 0) : 0
            let stationComing = p.renderer.parts.compactMap { $0 as? StationPart }.reduce(0) { $0 + $1.numbers.coming }
            let bridgeMaking = p.renderer.parts.compactMap { $0 as? BridgePart }.reduce(0) { $0 + $1.numbers.making }
            let busy = feed.isBusy || pagesMissing > 0 || stationComing > 0 || bridgeMaking > 0
            quiet = (!busy && n == last && step >= cameras.count) ? quiet + 1 : 0
            last = n
        }
        if !waitPages, let first = cameras.first {
            let pageEnd = Date().addingTimeInterval(fetch ? 6.0 : 2.5)
            while Date() < pageEnd {
                t += 0.05
                _ = await p.draw(first)
                let land = p.renderer.parts.compactMap { $0 as? LandPart }.first
                if !feed.isBusy && (land?.picture.numbers.missing ?? 0) == 0 { break }
                try? await Task.sleep(for: .milliseconds(15))
            }
        }
        return t
    }

    private static func pct(_ sorted: [Double], _ p: Double) -> Double {
        sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
    }

    /// `WORLD_BENCH=all` (or comma list: bern,zurich,jungfrau,lauterbrunnen) measures the 4 fixed camera flights.
    /// `WORLD_SHOTS=<dir>` writes 10 fixed views (light + dark); `WORLD_COMPARE=<dir>` diffs them against baseline PNGs.
    /// `WORLD_FETCH=1` populates the local tile cache from swisstopo once; without it, runs 100% offline on stored tiles.
    @Test @MainActor func flightsAndViews() async throws {
        let env = ProcessInfo.processInfo.environment
        let bench = env["WORLD_BENCH"], shots = env["WORLD_SHOTS"], compare = env["WORLD_COMPARE"], fetch = env["WORLD_FETCH"] == "1"
        guard bench != nil || shots != nil || compare != nil || fetch else { return }
        print("MTL_DEVICE=\(MTLCreateSystemDefaultDevice()?.name ?? "nil")")
        let cache = env["WORLD_CACHE"].map { URL(fileURLWithPath: $0) } ?? URL.cachesDirectory.appending(path: "santiago-frame-bench")
        let only = env["WORLD_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        let runs = max(1, Int(env["WORLD_RUNS"] ?? "1") ?? 1)
        let profile = env["WORLD_PROFILE"] == "1"

        if let bench = bench ?? (fetch ? "all" : nil) {
            let chosen = bench == "all" || bench == "1" ? Self.flights : Self.flights.filter { bench.split(separator: ",").map(String.init).contains($0.name) }
            for flight in chosen {
                let isCold = flight.name == "cold-pan"
                let flightCache = isCold ? FileManager.default.temporaryDirectory.appending(path: "santiago-cold-\(UUID().uuidString)") : cache
                defer { if isCold { try? FileManager.default.removeItem(at: flightCache) } }
                let (p, partNames) = try await Self.makeWorld(cache: flightCache, fetch: fetch && !isCold, only: only)
                #if !WORLD_OLD
                p.renderer.profileParts = profile
                #endif
                let warmCams = stride(from: 0, through: 10, by: 1).map { i -> MapCamera in
                    let w = Self.point(along: flight, t: Double(i) / 10.0)
                    return p.camera(w.lat, w.lon, w.zoom, w.pitch, w.bearing)
                }
                var simTime = isCold ? (ProcessInfo.processInfo.systemUptime + 10.0) : await Self.settle(p, warmCams, fetch: fetch, from: ProcessInfo.processInfo.systemUptime + 10.0)
                if fetch {
                    print("FETCH \(flight.name): counts=\(p.renderer.context.feed.counts)")
                }
                guard env["WORLD_BENCH"] != nil else { continue }

                var bestGpu50 = Double.infinity, bestSummary = ""
                var bestProfile = ""
                for run in 0..<runs {
                    simTime += 5.0
                    var now = simTime
                    #if !WORLD_OLD
                    p.renderer.clock = { now }
                    #endif
                    let first = Self.point(along: flight, t: 0)
                    let startCam = p.camera(first.lat, first.lon, first.zoom, first.pitch, first.bearing)
                    for _ in 0..<8 {
                        now += 1.0 / 120.0
                        _ = await p.drawMeasured(startCam, due: 1.0 / 120.0)
                    }
                    var cpuTot: [Double] = [], prep: [Double] = [], enc: [Double] = [], gpu: [Double] = [], instr: [Double] = [], draws: [Double] = [], tris: [Double] = []
                    var partPrepSum = [Double](repeating: 0, count: partNames.count), partEncSum = [Double](repeating: 0, count: partNames.count)
                    var partPrepMax = [Double](repeating: 0, count: partNames.count), partEncMax = [Double](repeating: 0, count: partNames.count)
                    for i in 0..<flight.frames {
                        now += 1.0 / 120.0
                        let w = Self.point(along: flight, t: Double(i) / Double(max(1, flight.frames - 1)))
                        let s = await p.drawMeasured(p.camera(w.lat, w.lon, w.zoom, w.pitch, w.bearing), due: 1.0 / 120.0)
                        #expect(s.error == nil)
                        cpuTot.append((s.prepare + s.encode) * 1000)
                        prep.append(s.prepare * 1000); enc.append(s.encode * 1000); gpu.append(s.gpu * 1000)
                        instr.append(Double(s.instructions) / 1e6)
                        draws.append(Double(s.draws)); tris.append(Double(s.triangles))
                        if profile {
                            for k in partNames.indices where k < s.partPrepare.count {
                                let mp = s.partPrepare[k] * 1000, me = s.partEncode[k] * 1000
                                partPrepSum[k] += mp; partEncSum[k] += me
                                partPrepMax[k] = max(partPrepMax[k], mp); partEncMax[k] = max(partEncMax[k], me)
                            }
                        }
                    }
                    simTime = now
                    cpuTot.sort(); prep.sort(); enc.sort(); gpu.sort(); instr.sort(); draws.sort(); tris.sort()
                    func fmt(_ v: [Double]) -> String {
                        String(format: "%.3f/%.3f/%.3f/%.3f", Self.pct(v, 0.5), Self.pct(v, 0.95), Self.pct(v, 0.99), v.last ?? 0)
                    }
                    #if WORLD_OLD
                    let icbFlag = 0
                    #else
                    let icbFlag = p.renderer.gpu.icb != nil ? 1 : 0
                    #endif
                    let line = "BENCH \(flight.name) icb=\(icbFlag) run=\(run): cpu=\(fmt(cpuTot))ms prep=\(fmt(prep))ms enc=\(fmt(enc))ms gpu=\(fmt(gpu))ms Minstr=\(fmt(instr)) draws=\(Int(Self.pct(draws, 0.5)))/\(Int(Self.pct(draws, 0.95)))/\(Int(draws.last ?? 0)) tris=\(Int(Self.pct(tris, 0.5)))/\(Int(Self.pct(tris, 0.95)))/\(Int(tris.last ?? 0))"
                    print(line)
                    if Self.pct(gpu, 0.5) < bestGpu50 {
                        bestGpu50 = Self.pct(gpu, 0.5)
                        bestSummary = line.replacingOccurrences(of: "run=\(run)", with: "BEST")
                        if profile {
                            bestProfile = "PROFILE \(flight.name): " + partNames.indices.map { k in
                                String(format: "%@(prep %.3f/max %.3f, enc %.3f/max %.3f)", partNames[k],
                                       partPrepSum[k] / Double(flight.frames), partPrepMax[k], partEncSum[k] / Double(flight.frames), partEncMax[k])
                            }.joined(separator: " | ")
                        }
                    }
                }
                if runs > 1 { print(bestSummary) }
                if profile && !bestProfile.isEmpty { print(bestProfile) }
            }
        }

        if shots != nil || compare != nil {
            if let shots { try FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true) }
            for v in Self.views {
                let (p, _) = try await Self.makeWorld(cache: cache, fetch: fetch, only: only)
                p.renderer.context.look = v.dark ? .dark : .light
                let cam = p.camera(v.at.lat, v.at.lon, v.at.zoom, v.at.pitch, v.at.bearing)
                var simTime = await Self.settle(p, [cam], fetch: fetch, waitPages: true, from: ProcessInfo.processInfo.systemUptime + 10.0)
                simTime += 5.0
                var now = simTime
                #if !WORLD_OLD
                p.renderer.clock = { now }
                p.renderer.context.generation &+= 1
                #endif
                var lastStats = await p.drawMeasured(cam)
                let activeStats = lastStats
                for _ in 0..<5 { now += 1.0 / 60.0; lastStats = await p.drawMeasured(cam) }
                #expect(lastStats.error == nil)
                #expect(activeStats.draws > 0, "view \(v.name) drew nothing")
                if let shots { p.write("\(shots)/\(v.name).png") }
                if let compare, let base = WorldPicture.readPNG("\(compare)/\(v.name).png") {
                    let cur = p.pixels()
                    let d = WorldPicture.diff(base.bgra, cur)
                    print(String(format: "DIFF %@: mean=%.3f p95=%.0f p99=%.0f max=%d over5=%.2f%% gpu=%.3fms idleGpu=%.3fms draws=%d/%d tris=%d",
                                 v.name, d.mean, d.p95, d.p99, d.max, d.over5, activeStats.gpu * 1000, lastStats.gpu * 1000, activeStats.draws, lastStats.draws, activeStats.triangles))
                } else {
                    print(String(format: "SHOT %@: gpu=%.3fms idleGpu=%.3fms draws=%d/%d tris=%d", v.name, activeStats.gpu * 1000, lastStats.gpu * 1000, activeStats.draws, lastStats.draws, activeStats.triangles))
                }
            }
        }
    }
}

/// Pure-CPU frame-preparation benchmark that runs even on headless runners without a Metal device (`MTLCreateSystemDefaultDevice() == nil`).
struct WorldFrameBenchTests {
    private struct Waypoint { var lat, lon, zoom, pitch, bearing: Double }
    private struct Flight { var name: String; var points: [Waypoint]; var frames: Int = 120 }

    private static let flights: [Flight] = [
        Flight(name: "bern", points: [
            Waypoint(lat: 46.9489, lon: 7.4391, zoom: 16.0, pitch: 60, bearing: 75),
            Waypoint(lat: 46.9482, lon: 7.4455, zoom: 16.4, pitch: 59, bearing: 100),
            Waypoint(lat: 46.9478, lon: 7.4515, zoom: 16.7, pitch: 58, bearing: 125),
        ]),
        Flight(name: "zurich", points: [
            Waypoint(lat: 47.3779, lon: 8.5385, zoom: 15.8, pitch: 60, bearing: 45),
            Waypoint(lat: 47.3772, lon: 8.5418, zoom: 16.2, pitch: 59, bearing: 115),
            Waypoint(lat: 47.3755, lon: 8.5445, zoom: 16.4, pitch: 58, bearing: 185),
        ]),
        Flight(name: "zurich-z14", points: [
            Waypoint(lat: 47.3770, lon: 8.5400, zoom: 14.0, pitch: 58, bearing: 0),
            Waypoint(lat: 47.3770, lon: 8.5400, zoom: 14.0, pitch: 58, bearing: 180),
            Waypoint(lat: 47.3770, lon: 8.5400, zoom: 14.0, pitch: 58, bearing: 360),
        ]),
        Flight(name: "bern-street", points: [
            Waypoint(lat: 46.9490, lon: 7.4385, zoom: 16.8, pitch: 60, bearing: 70),
            Waypoint(lat: 46.9486, lon: 7.4420, zoom: 16.8, pitch: 60, bearing: 95),
            Waypoint(lat: 46.9482, lon: 7.4455, zoom: 16.8, pitch: 60, bearing: 120),
        ]),
        Flight(name: "cold-pan", points: [
            Waypoint(lat: 47.0502, lon: 8.3093, zoom: 15.2, pitch: 60, bearing: 45),
            Waypoint(lat: 47.0520, lon: 8.3160, zoom: 15.2, pitch: 60, bearing: 90),
            Waypoint(lat: 47.0540, lon: 8.3220, zoom: 15.2, pitch: 60, bearing: 135),
        ]),
        Flight(name: "jungfrau", points: [
            Waypoint(lat: 46.9000, lon: 7.4800, zoom: 12.6, pitch: 60, bearing: 142),
            Waypoint(lat: 46.7200, lon: 7.7200, zoom: 13.2, pitch: 62, bearing: 145),
            Waypoint(lat: 46.5800, lon: 7.9500, zoom: 13.8, pitch: 62, bearing: 148),
        ]),
        Flight(name: "lauterbrunnen", points: [
            Waypoint(lat: 46.6010, lon: 7.9080, zoom: 14.5, pitch: 60, bearing: 175),
            Waypoint(lat: 46.5865, lon: 7.9060, zoom: 14.9, pitch: 60, bearing: 186),
            Waypoint(lat: 46.5720, lon: 7.9040, zoom: 15.3, pitch: 60, bearing: 198),
        ]),
    ]

    private static func point(along f: Flight, t: Double) -> Waypoint {
        let segs = f.points.count - 1, s = min(Double(segs) - 1e-9, max(0, t * Double(segs))), i = Int(s)
        let a = f.points[i], b = f.points[i + 1], u = s - Double(i)
        return Waypoint(lat: a.lat + (b.lat - a.lat) * u, lon: a.lon + (b.lon - a.lon) * u, zoom: a.zoom + (b.zoom - a.zoom) * u,
                        pitch: a.pitch + (b.pitch - a.pitch) * u, bearing: a.bearing + (b.bearing - a.bearing) * u)
    }

    private static func pct(_ sorted: [Double], _ p: Double) -> Double {
        sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
    }

    private nonisolated static let offline: TileFeed.Fetch = { _ in throw URLError(.notConnectedToInternet) }

    /// Measures pure-CPU frame preparation (`WorldAnchor` + `WorldFrame` + `LandTree` + `GroundPages` + `BuildingChoice`/`BuildingDetail` + `TreeGrid` + `StationFile`)
    /// across the 4 fixed flights without requiring a Metal device. Enabled by `WORLD_CPU_BENCH=all` (or automatically when `WORLD_BENCH` is set and Metal is absent).
    @Test @MainActor func cpuPrepareFlights() async throws {
        let env = ProcessInfo.processInfo.environment
        let hasMetal = MTLCreateSystemDefaultDevice() != nil
        let spec = env["WORLD_CPU_BENCH"] ?? (!hasMetal ? env["WORLD_BENCH"] : nil)
        guard let spec else { return }
        print("MTL_DEVICE=\(MTLCreateSystemDefaultDevice()?.name ?? "nil")")

        let cache = env["WORLD_CACHE"].map { URL(fileURLWithPath: $0) } ?? URL.cachesDirectory.appending(path: "santiago-frame-bench")
        let fetch = env["WORLD_FETCH"] == "1"
        let runs = max(1, Int(env["WORLD_RUNS"] ?? "1") ?? 1)
        let chosen = spec == "all" || spec == "1" ? Self.flights : Self.flights.filter { spec.split(separator: ",").map(String.init).contains($0.name) }
        let stationURL = RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Stations/stations.bin")
        let stationFile = FileManager.default.fileExists(atPath: stationURL.path) ? try StationFile(Data(contentsOf: stationURL)) : nil
        let sets = BuildingSets.last()
        let size = CGSize(width: 402, height: 874)

        struct BuildingStub {
            var cell: BuildingCell, frame: LocalFrame, head: BuildingMesh.Head, triangles: SIMD4<Int32>
            var fade = BuildingFade(), away = 0.0
        }
        struct TreeStub { var rect: MercatorRect, low: Float, range: Float, tallest: Float, count: Int }

        for flight in chosen {
            let feed = TileFeed(folder: cache, fetch: fetch ? TileFeed.web : Self.offline)
            var slots: [TileKey: LandSlot] = [:], emptyLand: Set<TileKey> = [], placeID = 0
            var bCells: [TileKey: BuildingStub] = [:], bEmpty: Set<TileKey> = []
            var tGroves: [TileKey: TreeStub] = [:], tEmpty: Set<TileKey> = []

            let landSrc = feed.add(LandSource()) { key, blob in
                guard let blob, let sheet = LandSheet(key, blob) else { emptyLand.insert(key); return }
                placeID += 1
                slots[key] = LandSlot(sheet, steps: LandSheet.Steps(), place: placeID, born: 0)
            }
            let bSrc = feed.add(BuildingSource(sets: sets)) { key, blob in
                guard let blob, let cell = sets.cell(key),
                      let head = blob.value(BuildingMesh.Block.head.rawValue, as: BuildingMesh.Head.self) else { bEmpty.insert(key); return }
                let parts = blob.array(BuildingMesh.Block.parts.rawValue, as: BuildingMesh.Part.self)
                let tris = parts.reduce(into: SIMD4<Int32>()) { $0 &+= SIMD4(Int32($1.near.count / 3), Int32($1.middle.count / 3), Int32($1.far.count / 3), Int32($1.block.count / 3)) }
                bCells[key] = BuildingStub(cell: cell, frame: LocalFrame(cell.middle), head: head, triangles: tris)
            }
            let tSrc = feed.add(TreeSource()) { key, blob in
                guard let blob else { tEmpty.insert(key); return }
                let head = blob.array(0, as: Float.self), trees = blob.array(1, as: TreeFile.Tree.self)
                guard head.count == 4, !trees.isEmpty else { tEmpty.insert(key); return }
                tGroves[key] = TreeStub(rect: TreeGrid.rect(key), low: head[0], range: head[1], tallest: head[2], count: trees.count)
            }

            func height(at p: CLLocationCoordinate2D) -> Double? {
                let x = LocalFrame.x(p.longitude), y = LocalFrame.y(p.latitude)
                for level in stride(from: LandTree.last, through: LandTree.first, by: -1) {
                    let n = Double(1 << level)
                    let kx = Int((p.longitude + 180) / 180 * n), ky = Int((p.latitude + 90) / 180 * n)
                    if let s = slots[TileKey(level, kx, ky)]?.sheet.spot(mercator: x, y) { return Double(s.height) }
                }
                return nil
            }

            // Warmup & load tiles from disk (or network if WORLD_FETCH=1) along the flight.
            var anchor = WorldAnchor(), tree = LandTree(), pages = GroundPages(count: 160)
            let warmCams = (0...10).map { i -> MapCamera in
                let w = Self.point(along: flight, t: Double(i) / 10.0)
                return MapCamera(middle: CLLocationCoordinate2D(latitude: w.lat, longitude: w.lon), zoom: w.zoom, pitch: w.pitch, bearing: w.bearing, size: size)
            }
            var t = 10.0, quiet = 0, lastCounts = -1, step = 0
            let deadline = Date().addingTimeInterval(fetch ? 35.0 : 12.0)
            while quiet < (fetch ? 10 : 5), Date() < deadline {
                _ = feed.deliver()
                let c = warmCams[step % warmCams.count]; step += 1; t += 0.05
                let (f, _) = anchor.frame(for: c, scale: 3, time: t, step: 0.05) { height(at: $0) }
                tree.choose(f, error: 1.0, slots: slots, empty: emptyLand)
                feed.want(landSrc, tree.wishes)
                let bw = BuildingChoice.wishes(f, sets.sets, BuildingChoice.Limits(), reach: BuildingChoice.reach, land: height(at: f.middle) ?? f.shift) { bCells[$0] != nil || bEmpty.contains($0) }
                feed.want(bSrc, bw)
                if f.rise > 0.01 {
                    let k = TreeGrid.key(f.anchor.place(SIMD2(f.eye.x, f.eye.y))), sz = TreeGrid.rect(k)
                    let across = max(1, Int((TreePart.reach / (sz.width / f.anchor.metre)).rounded(.up)))
                    let down = max(1, Int((TreePart.reach / (sz.height / f.anchor.metre)).rounded(.up)))
                    var tw: [TileQueue.Wish] = []
                    for y in Int(k.y) - down...Int(k.y) + down {
                        for x in Int(k.x) - across...Int(k.x) + across {
                            let tk = TileKey(TreeGrid.level, x, y)
                            if tGroves[tk] == nil && !tEmpty.contains(tk) && TreeGrid.exists(tk) { tw.append(.init(key: tk, rank: 1)) }
                        }
                    }
                    feed.want(tSrc, tw)
                }
                try? await Task.sleep(for: .milliseconds(fetch ? 25 : 5))
                let cnt = feed.counts.disk + feed.counts.network + feed.counts.empty + feed.counts.failed
                quiet = (!feed.isBusy && cnt == lastCounts && step >= warmCams.count) ? quiet + 1 : 0
                lastCounts = cnt
            }
            if fetch { print("CPU_FETCH \(flight.name): land=\(slots.count) bldg=\(bCells.count) trees=\(tGroves.count) counts=\(feed.counts)") }

            let bKeys = Array(bCells.keys), tKeys = Array(tGroves.keys)
            var bArray = bKeys.map { bCells[$0]! }
            let tArray = tKeys.map { tGroves[$0]! }
            let mapBounds = GroundMaker.Kind.map(dark: false).bounds

            for run in 0..<runs {
                var prepMs: [Double] = [], instrM: [Double] = [], landTris: [Double] = [], landRuns: [Double] = []
                var bChosenAt = -1.0, bTight = 1.0, bCrowd = Double.infinity, bWishing = false
                var pHeights: [TileKey: (Double, Double)] = [:]
                var now = t + 10.0
                for i in 0..<flight.frames {
                    now += 1.0 / 120.0
                    let w = Self.point(along: flight, t: Double(i) / Double(max(1, flight.frames - 1)))
                    let cam = MapCamera(middle: CLLocationCoordinate2D(latitude: w.lat, longitude: w.lon), zoom: w.zoom, pitch: w.pitch, bearing: w.bearing, size: size)
                    let i0 = WorldPicture.processInstructions()
                    let t0 = WorldPicture.threadSeconds()

                    let (f, _) = anchor.frame(for: cam, scale: 3, time: now, step: 1.0 / 120.0) { height(at: $0) }
                    tree.choose(f, error: 1.0, slots: slots, empty: emptyLand)
                    var left = 6
                    pages.choose(f, sharp: 2.0, count: i + 1, bounds: mapBounds, most: GroundPages.last) { k in
                        if let cached = pHeights[k] { return cached }
                        if left == 0 { return (150, 4700) }
                        left -= 1
                        let r = GroundPages.rect(k), half = r.width / f.anchor.metre / 2
                        let mid = CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - (r.north + r.south)))) * 180 / .pi, longitude: (r.west + r.east) * 180 - 180)
                        let out = height(at: mid).map { (max(150, $0 - half), min(4700, $0 + half)) } ?? (150, 4700)
                        pHeights[k] = out
                        return out
                    }
                    if now - bChosenAt >= 0.1 {
                        bChosenAt = now
                        var seen: [(away: Double, triangles: SIMD4<Int32>)] = [], near: [Double] = []
                        for idx in bArray.indices {
                            let c = SIMD2(bArray[idx].frame.x - f.anchor.x, f.anchor.y - bArray[idx].frame.y) / f.anchor.metre
                            let r = SIMD2<Double>(bArray[idx].head.reach)
                            let low = SIMD3(c.x - r.x, c.y - r.y, f.up(bArray[idx].head.level + Double(bArray[idx].head.low)))
                            let high = SIMD3(c.x + r.x, c.y + r.y, f.up(bArray[idx].head.level + Double(bArray[idx].head.high)))
                            bArray[idx].away = simd_distance(simd_clamp(f.eye, low, high), f.eye)
                            if f.sees(low: low, high: high) {
                                if bArray[idx].away <= BuildingChoice.reach { near.append(bArray[idx].away) }
                                if !bArray[idx].fade.isGone(now) { seen.append((bArray[idx].away, bArray[idx].triangles)) }
                            }
                        }
                        bCrowd = BuildingDetail.within(near, most: max(80, Budget.calls - tree.runs.count - 60), now: bCrowd)
                        bTight = BuildingDetail.tight(seen, focal: f.focal, most: Budget.triangles.buildings, now: bTight)
                        for idx in bArray.indices {
                            let stands = bArray[idx].fade.level != nil
                            let isNear = f.zoom >= BuildingChoice.zoom && bArray[idx].away <= min(BuildingChoice.reach * (stands ? 1.1 : 1), bCrowd)
                            bArray[idx].fade.go(to: isNear ? BuildingDetail.level(away: bArray[idx].away, focal: f.focal, tight: bTight, now: bArray[idx].fade.level) : nil, at: now)
                        }
                        bWishing = true
                    } else if bWishing {
                        bWishing = false
                        _ = BuildingChoice.wishes(f, sets.sets, BuildingChoice.Limits(), reach: min(bCrowd, BuildingChoice.reach), land: height(at: f.middle) ?? f.shift) { bCells[$0] != nil || bEmpty.contains($0) }
                    }
                    var visB = 0
                    for idx in bArray.indices where !bArray[idx].fade.isGone(now) {
                        let c = SIMD2(bArray[idx].frame.x - f.anchor.x, f.anchor.y - bArray[idx].frame.y) / f.anchor.metre
                        let r = SIMD2<Double>(bArray[idx].head.reach)
                        let low = SIMD3(c.x - r.x, c.y - r.y, f.up(bArray[idx].head.level + Double(bArray[idx].head.low)))
                        let high = SIMD3(c.x + r.x, c.y + r.y, f.up(bArray[idx].head.level + Double(bArray[idx].head.high)))
                        if f.sees(low: low, high: high) { visB += 1 }
                    }
                    var visT = 0
                    for g in tArray {
                        let low = SIMD3((g.rect.west - f.anchor.x) / f.anchor.metre, (f.anchor.y - g.rect.south) / f.anchor.metre, f.up(Double(g.low)))
                        let high = SIMD3((g.rect.east - f.anchor.x) / f.anchor.metre, (f.anchor.y - g.rect.north) / f.anchor.metre, f.up(Double(g.low + g.range + g.tallest)))
                        if f.sees(low: low, high: high) { visT += 1 }
                    }
                    if let sf = stationFile, i % 12 == 0 {
                        let ex = f.anchor.x + f.eye.x * f.anchor.metre, ey = f.anchor.y - f.eye.y * f.anchor.metre
                        for r in sf.rows {
                            let d = SIMD2(r.frame.x - ex, r.frame.y - ey) / f.anchor.metre
                            if simd_length(d) - r.reach < StationDetail.reach.none { visB += 1 }
                        }
                    }
                    let t1 = WorldPicture.threadSeconds()
                    let i1 = WorldPicture.processInstructions()
                    prepMs.append((t1 - t0) * 1000)
                    instrM.append(Double(i1 >= i0 ? i1 - i0 : 0) / 1e6)
                    landTris.append(Double(tree.triangles))
                    landRuns.append(Double(tree.runs.count + visB + visT))
                }
                t = now
                prepMs.sort(); instrM.sort(); landTris.sort(); landRuns.sort()
                func fmt(_ v: [Double]) -> String { String(format: "%.3f/%.3f/%.3f/%.3f", Self.pct(v, 0.5), Self.pct(v, 0.95), Self.pct(v, 0.99), v.last ?? 0) }
                print("CPU_BENCH \(flight.name) run=\(run): prep=\(fmt(prepMs))ms Minstr=\(fmt(instrM)) draws=\(Int(Self.pct(landRuns, 0.5)))/\(Int(Self.pct(landRuns, 0.95)))/\(Int(landRuns.last ?? 0)) tris=\(Int(Self.pct(landTris, 0.5)))/\(Int(Self.pct(landTris, 0.95)))/\(Int(landTris.last ?? 0))")
            }
        }
    }
}
