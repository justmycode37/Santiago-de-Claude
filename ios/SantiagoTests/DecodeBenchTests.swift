// LOGIC_TEST
import CoreLocation
import Darwin
import Foundation
import simd
import Testing
@testable import Santiago

/// Alternating A/B benchmark (`DECODE_BENCH=1`, built with `-c release`) and old-vs-new equivalence test (`oldMatchesNew`)
/// comparing the baseline `OldDecode` snapshot against the production decoders in `Santiago`.
@Suite(.serialized) struct DecodeBenchTests {
    private static let env = ProcessInfo.processInfo.environment
    private static let cacheRoot = URL.cachesDirectory.appending(path: "santiago-decode-bench", directoryHint: .isDirectory)
    private static let groundNames: Set<String> = [
        "landcover", "landuse", "water", "waterway", "transportation",
        "building", "building_ln", "contour_line", "aeroway", "construct",
        "boundary", "park", "hachure", "scree",
    ]
    private static let vectorSourceNames: Set<String> = groundNames.union([
        "place", "mountain_peak", "water_name", "poi",
        "transportation_name", "area_name", "aerodrome_label", "spot_elevation",
    ])

    // MARK: Process-local measurement (proc_pid_rusage)

    struct Sample {
        var instructions: UInt64
        var cycles: UInt64
        var cpuNs: UInt64
        var peakDeltaBytes: UInt64
    }

    struct Stats {
        var samples: [Sample]
        private func med(_ a: [UInt64]) -> UInt64 { let s = a.sorted(); return s[s.count / 2] }
        private func spread(_ a: [UInt64]) -> (min: UInt64, max: UInt64) { let s = a.sorted(); return (s.first ?? 0, s.last ?? 0) }
        var medInstr: UInt64 { med(samples.map(\.instructions)) }
        var instrRange: (min: UInt64, max: UInt64) { spread(samples.map(\.instructions)) }
        var medCycles: UInt64 { med(samples.map(\.cycles)) }
        var medCpuNs: UInt64 { med(samples.map(\.cpuNs)) }
        var cpuRange: (min: UInt64, max: UInt64) { spread(samples.map(\.cpuNs)) }
        var medPeakBytes: UInt64 { med(samples.map(\.peakDeltaBytes)) }
    }

    #if os(macOS)
    @_silgen_name("proc_reset_footprint_interval")
    private static func resetFootprintInterval(_ pid: pid_t) -> Int32

    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return (UInt64(tb.numer), UInt64(max(1, tb.denom)))
    }()

    private static func rusageSnapshot() -> (instr: UInt64, cycles: UInt64, cpuNs: UInt64, phys: UInt64, intervalPeak: UInt64) {
        var info = rusage_info_v6()
        _ = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        let ticks = info.ri_user_time &+ info.ri_system_time
        let ns = ticks / timebase.denom * timebase.numer + (ticks % timebase.denom) * timebase.numer / timebase.denom
        return (info.ri_instructions, info.ri_cycles, ns, info.ri_phys_footprint, info.ri_interval_max_phys_footprint)
    }

    private static func measureOnce(_ body: () throws -> Void) rethrows -> Sample {
        _ = resetFootprintInterval(getpid())
        let a = rusageSnapshot()
        try body()
        let b = rusageSnapshot()
        return Sample(
            instructions: b.instr >= a.instr ? b.instr - a.instr : 0,
            cycles: b.cycles >= a.cycles ? b.cycles - a.cycles : 0,
            cpuNs: b.cpuNs >= a.cpuNs ? b.cpuNs - a.cpuNs : 0,
            peakDeltaBytes: b.intervalPeak >= a.phys ? b.intervalPeak - a.phys : 0
        )
    }

    private static func measureOnceAsync(_ body: () async throws -> Void) async rethrows -> Sample {
        _ = resetFootprintInterval(getpid())
        let a = rusageSnapshot()
        try await body()
        let b = rusageSnapshot()
        return Sample(
            instructions: b.instr >= a.instr ? b.instr - a.instr : 0,
            cycles: b.cycles >= a.cycles ? b.cycles - a.cycles : 0,
            cpuNs: b.cpuNs >= a.cpuNs ? b.cpuNs - a.cpuNs : 0,
            peakDeltaBytes: b.intervalPeak >= a.phys ? b.intervalPeak - a.phys : 0
        )
    }
    #else
    private static func measureOnce(_ body: () throws -> Void) rethrows -> Sample {
        let a = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        try body()
        let b = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        return Sample(instructions: 0, cycles: 0, cpuNs: b >= a ? b - a : 0, peakDeltaBytes: 0)
    }

    private static func measureOnceAsync(_ body: () async throws -> Void) async rethrows -> Sample {
        let a = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        try await body()
        let b = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        return Sample(instructions: 0, cycles: 0, cpuNs: b >= a ? b - a : 0, peakDeltaBytes: 0)
    }
    #endif

    /// Alternating A/B measurement: runs 1 warmup of each, then `rounds` alternating rounds (even: old->new, odd: new->old).
    private static func compareAB(rounds: Int, old: () throws -> Void, new: () throws -> Void) rethrows -> (old: Stats, new: Stats) {
        try old(); try new()
        var o: [Sample] = [], n: [Sample] = []
        o.reserveCapacity(rounds); n.reserveCapacity(rounds)
        for r in 0..<rounds {
            if r % 2 == 0 {
                o.append(try measureOnce(old))
                n.append(try measureOnce(new))
            } else {
                n.append(try measureOnce(new))
                o.append(try measureOnce(old))
            }
        }
        return (Stats(samples: o), Stats(samples: n))
    }

    private static func compareABAsync(rounds: Int, old: () async throws -> Void, new: () async throws -> Void) async rethrows -> (old: Stats, new: Stats) {
        try await old(); try await new()
        var o: [Sample] = [], n: [Sample] = []
        o.reserveCapacity(rounds); n.reserveCapacity(rounds)
        for r in 0..<rounds {
            if r % 2 == 0 {
                o.append(try await measureOnceAsync(old))
                n.append(try await measureOnceAsync(new))
            } else {
                n.append(try await measureOnceAsync(new))
                o.append(try await measureOnceAsync(old))
            }
        }
        return (Stats(samples: o), Stats(samples: n))
    }

    // MARK: Real Swisstopo Views

    private struct Manifest: Decodable {
        struct BuildingItem: Decodable { let set: String, z: Int, x: Int, y: Int, file: String, bytes: Int }
        struct TileItem: Decodable { let z: Int, x: Int, y: Int, file: String, bytes: Int }
        struct View: Decodable {
            let buildings: [BuildingItem]
            let land: [TileItem]
            let trees: [TileItem]
            let base: [TileItem]
            let relief: [TileItem]
        }
        let bern: View
        let zurich: View
        let lauterbrunnen: View
    }

    private struct LoadedView {
        let name: String
        let title: String
        let center: CLLocationCoordinate2D
        let zoom: Double
        let pitch: Double
        let bearing: Double
        let stationName: String
        let landmarkIds: [String]
        let buildings: [(key: TileKey, cell: BuildingCell, data: Data)]
        let land: [(key: TileKey, data: Data)]
        let trees: [(key: TileKey, data: Data)]
        let baseVT: [(key: TileKey, data: Data)]
        let reliefVT: [(key: TileKey, data: Data)]
        let groundPages: [TileKey]
    }

    private static func loadViews() throws -> [LoadedView]? {
        let manifestURL = cacheRoot.appending(path: "manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return nil }
        let m = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        let sets = BuildingSets.built
        func load(_ name: String, _ title: String, _ v: Manifest.View, _ lat: Double, _ lon: Double, _ zoom: Double, _ pitch: Double, _ bearing: Double, _ station: String, _ landmarks: [String]) throws -> LoadedView {
            let buildings: [(TileKey, BuildingCell, Data)] = try v.buildings.compactMap { b in
                let k = TileKey(b.z, b.x, b.y)
                guard let cell = sets.cell(k) else { return nil }
                return (k, cell, try Data(contentsOf: cacheRoot.appending(path: b.file)))
            }
            let land = try v.land.map { (TileKey($0.z, $0.x, $0.y), try Data(contentsOf: cacheRoot.appending(path: $0.file))) }
            let trees = try v.trees.map { (TileKey($0.z, $0.x, $0.y), try Data(contentsOf: cacheRoot.appending(path: $0.file))) }
            let baseVT = try v.base.map { (TileKey($0.z, $0.x, $0.y), try Data(contentsOf: cacheRoot.appending(path: $0.file))) }
            let reliefVT = try v.relief.map { (TileKey($0.z, $0.x, $0.y), try Data(contentsOf: cacheRoot.appending(path: $0.file))) }
            let c14 = baseVT.first { $0.0.level == 14 }?.0 ?? TileKey(14, 8530, 5766)
            let pages = [
                c14,
                TileKey(15, Int(c14.x) * 2, Int(c14.y) * 2),
                TileKey(16, Int(c14.x) * 4 + 1, Int(c14.y) * 4 + 1),
                TileKey(17, Int(c14.x) * 8 + 2, Int(c14.y) * 8 + 2),
            ]
            return LoadedView(name: name, title: title, center: CLLocationCoordinate2D(latitude: lat, longitude: lon), zoom: zoom, pitch: pitch, bearing: bearing,
                              stationName: station, landmarkIds: landmarks, buildings: buildings, land: land, trees: trees, baseVT: baseVT, reliefVT: reliefVT, groundPages: pages)
        }
        return [
            try load("bern", "Bern old town", m.bern, 46.9480, 7.4474, 16.0, 58, 25, "Bern", ["bundeshaus", "zytglogge", "kaefigturm", "heiliggeistkirche"]),
            try load("zurich", "Zürich HB", m.zurich, 47.3779, 8.5403, 16.0, 58, 20, "Zürich HB", ["andreasturm"]),
            try load("lauterbrunnen", "Lauterbrunnen", m.lauterbrunnen, 46.5935, 7.9091, 14.5, 60, 180, "Lauterbrunnen", []),
        ]
    }

    private static func stationData() throws -> Data {
        try Data(contentsOf: RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Stations/stations.bin"))
    }

    private static func stationRowByName(_ file: StationFile) -> [String: Int] {
        var map: [String: Int] = [:]
        for i in file.rows.indices {
            if let p = try? file.plan(i), ["Bern", "Zürich HB", "Lauterbrunnen"].contains(p.name) { map[p.name] = i }
        }
        return map
    }

    private static func landmarkData(_ id: String) throws -> Data {
        try Data(contentsOf: RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Landmarks/\(id).slm"))
    }

    private static func styleData(dark: Bool) throws -> Data {
        let file = dark ? "ground-dark.json" : "ground-light.json"
        return try Data(contentsOf: RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Data/Map/\(file)"))
    }

    private static func extractDracoBuffers(_ b3dm: Data) -> [(Data, Int, Int?)] {
        var out: [(Data, Int, Int?)] = []
        b3dm.withUnsafeBytes { b in
            func word(_ at: Int) -> Int {
                guard at >= 0, at + 4 <= b.count else { return 0 }
                return Int(UInt32(littleEndian: b.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
            }
            guard b.count >= 28, word(0) == 0x6d64_3362 else { return }
            let glb = 28 + word(12) + word(16) + word(20) + word(24)
            guard glb + 20 <= b.count, word(glb) == 0x4654_6c67 else { return }
            let len = word(glb + 12)
            guard glb + 20 + len <= b.count else { return }
            var jsonBytes = UnsafeRawBufferPointer(rebasing: b[(glb + 20)..<(glb + 20 + len)])
            while let last = jsonBytes.last, last == 0 || last == 0x20 { jsonBytes = UnsafeRawBufferPointer(rebasing: jsonBytes.dropLast()) }
            guard let gltf = (try? JSONSerialization.jsonObject(with: Data(jsonBytes))) as? [String: Any] else { return }
            let binAt = glb + 20 + len
            guard binAt + 8 <= b.count, word(binAt + 4) == 0x004e_4942 else { return }
            let binSize = word(binAt)
            guard binAt + 8 + binSize <= b.count else { return }
            let bin = UnsafeRawBufferPointer(rebasing: b[(binAt + 8)..<(binAt + 8 + binSize)])
            let shapes = gltf["meshes"] as? [[String: Any]] ?? [], views = gltf["bufferViews"] as? [[String: Any]] ?? []
            for s in shapes {
                for p in s["primitives"] as? [[String: Any]] ?? [] where p["mode"] as? Int ?? 4 == 4 {
                    guard let draco = (p["extensions"] as? [String: Any])?["KHR_draco_mesh_compression"] as? [String: Any],
                          let names = draco["attributes"] as? [String: Int], let pos = names["POSITION"],
                          let v = draco["bufferView"] as? Int, views.indices.contains(v),
                          let size = views[v]["byteLength"] as? Int else { continue }
                    let at = views[v]["byteOffset"] as? Int ?? 0
                    guard at >= 0, size >= 0, at + size <= bin.count else { continue }
                    out.append((Data(bin[at..<(at + size)]), pos, names["_BATCHID"]))
                }
            }
        }
        return out
    }

    // MARK: Equivalence checks (OldDecode vs Santiago)

    private static func assertBuildingsMatch(_ old: OldDecode.BuildingMesh, _ new: BuildingMesh, label: String) {
        #expect(old.head.level == new.head.level, "\(label) level")
        #expect(abs(old.head.low - new.head.low) <= 0.11 && abs(old.head.high - new.head.high) <= 0.11, "\(label) low/high")
        #expect(abs(old.head.reach.x - new.head.reach.x) <= 0.11 && abs(old.head.reach.y - new.head.reach.y) <= 0.11, "\(label) reach")
        #expect(old.infos.count == new.infos.count, "\(label) infos count \(old.infos.count) vs \(new.infos.count)")
        #expect(old.keys == new.keys, "\(label) keys")
        for i in 0..<min(old.infos.count, new.infos.count) {
            #expect(abs(old.infos[i].foot - new.infos[i].foot) <= 0.05 && abs(old.infos[i].top - new.infos[i].top) <= 0.05, "\(label) info[\(i)]")
            #expect(old.infos[i].key == new.infos[i].key && old.infos[i].flags == new.infos[i].flags, "\(label) info flags[\(i)]")
            #expect(abs(old.middles[i].x - new.middles[i].x) <= 0.05 && abs(old.middles[i].y - new.middles[i].y) <= 0.05, "\(label) middles[\(i)]")
        }
        #expect(old.parts.count == new.parts.count, "\(label) parts count")
        for p in 0..<min(old.parts.count, new.parts.count) {
            let op = old.parts[p], np = new.parts[p]
            #expect(op.near.count == np.near.count, "\(label) p\(p) near count \(op.near.count) vs \(np.near.count)")
            #expect(op.middle.count == np.middle.count, "\(label) p\(p) middle count \(op.middle.count) vs \(np.middle.count)")
            #expect(op.far.count == np.far.count, "\(label) p\(p) far count \(op.far.count) vs \(np.far.count)")
            #expect(op.block.count == np.block.count, "\(label) p\(p) block count \(op.block.count) vs \(np.block.count)")
            let spans: [(String, Range<Int>, Range<Int>)] = [
                ("near", op.near.range, np.near.range),
                ("middle", op.middle.range, np.middle.range),
                ("far", op.far.range, np.far.range),
                ("block", op.block.range, np.block.range),
            ]
            var maxPos = 0, maxNorm = 0, wayDiff = 0
            let ovBase = Int(op.vertices.start), nvBase = Int(np.vertices.start)
            for (sname, orng, nrng) in spans where orng.count == nrng.count {
                for k in 0..<orng.count {
                    let ov = old.vertices[ovBase + Int(old.indices[orng.lowerBound + k])]
                    let nv = new.vertices[nvBase + Int(new.indices[nrng.lowerBound + k])]
                    let dp = max(abs(Int(ov.x) - Int(nv.x)), abs(Int(ov.y) - Int(nv.y)), abs(Int(ov.z) - Int(nv.z)))
                    let dn = max(abs(Int(ov.nx) - Int(nv.nx)), abs(Int(ov.ny) - Int(nv.ny)), abs(Int(ov.nz) - Int(nv.nz)))
                    if dp > maxPos { maxPos = dp }
                    if dn > maxNorm { maxNorm = dn }
                    if ov.building != nv.building { #expect(ov.building == nv.building, "\(label) \(sname) building mismatch at \(k)"); return }
                    if ov.way != nv.way {
                        let d = abs(Int(ov.way) - Int(nv.way))
                        let wrap = ov.way < 254 && nv.way < 254 ? min(d, 254 - d) : d
                        if wrap > 1 { wayDiff += 1 }
                    }
                }
            }
            #expect(maxPos <= 1, "\(label) p\(p) maxPos=\(maxPos)")
            #expect(maxNorm <= 2, "\(label) p\(p) maxNorm=\(maxNorm)")
            #expect(wayDiff == 0, "\(label) p\(p) wayDiff=\(wayDiff)")
        }
    }

    private static func assertLandMatch(_ k: TileKey, _ old: OldDecode.LandMesh, _ new: LandMesh, _ oldS: OldDecode.LandSheet, _ newS: LandSheet, _ oldAbove: OldDecode.LandSheet?, _ newAbove: LandSheet?, label: String) {
        #expect(old.low == new.low && abs(old.range - new.range) <= 1e-4, "\(label) range")
        #expect(old.points.count == new.points.count && old.triangles == new.triangles, "\(label) topology")
        var maxPt = 0, maxLean = 0
        for i in 0..<min(old.points.count, new.points.count) {
            let a = old.points[i], b = new.points[i]
            maxPt = max(maxPt, abs(Int(a.x) - Int(b.x)), abs(Int(a.y) - Int(b.y)), abs(Int(a.h) - Int(b.h)))
            maxLean = max(maxLean, abs(Int(a.lean.x) - Int(b.lean.x)), abs(Int(a.lean.y) - Int(b.lean.y)))
        }
        #expect(maxPt <= 1 && maxLean <= 1, "\(label) maxPt=\(maxPt) maxLean=\(maxLean)")
        let oBuf = UnsafeMutablePointer<OldDecode.LandVertex>.allocate(capacity: oldS.points)
        let nBuf = UnsafeMutablePointer<LandVertex>.allocate(capacity: newS.points)
        defer { oBuf.deallocate(); nBuf.deallocate() }
        let oSt = oldS.write(to: oBuf, above: oldAbove)
        let nSt = newS.write(to: nBuf, above: newAbove)
        var maxStep: Float = 0, maxAbove = 0
        for i in 0..<min(oldS.points, newS.points) {
            maxStep = max(maxStep, abs(Float(oBuf[i].step) - Float(nBuf[i].step)))
            maxAbove = max(maxAbove, abs(Int(oBuf[i].leanAbove.x) - Int(nBuf[i].leanAbove.x)), abs(Int(oBuf[i].leanAbove.y) - Int(nBuf[i].leanAbove.y)))
        }
        #expect(maxStep <= 0.15 && maxAbove <= 1, "\(label) write maxStep=\(maxStep) maxAbove=\(maxAbove)")
        #expect(abs(oSt.usual - nSt.usual) <= 0.15 && abs(oSt.most - nSt.most) <= 0.15 && abs(oSt.edge - nSt.edge) <= 0.15, "\(label) steps")
    }

    private static func assertStationsMatch(_ old: OldDecode.WorldStationMesh, _ new: WorldStationMesh, label: String) {
        #expect(old.step == new.step && old.vertices.count == new.vertices.count && old.indices == new.indices && old.mouths.count == new.mouths.count, "\(label) counts")
        #expect(old.pieces.count == new.pieces.count && old.wells == new.wells && old.tails == new.tails && old.letters == new.letters && old.glass == new.glass && old.wires == new.wires && old.panes == new.panes, "\(label) spans")
        var maxD = 0
        for i in 0..<min(old.vertices.count, new.vertices.count) {
            let a = old.vertices[i], b = new.vertices[i]
            maxD = max(maxD, abs(Int(a.x) - Int(b.x)), abs(Int(a.y) - Int(b.y)), abs(Int(a.z) - Int(b.z)),
                       abs(Int(a.nx) - Int(b.nx)), abs(Int(a.ny) - Int(b.ny)), abs(Int(a.nz) - Int(b.nz)),
                       abs(Int(a.u) - Int(b.u)), abs(Int(a.v) - Int(b.v)))
            #expect(a.tone == b.tone && a.shade == b.shade && a.share == b.share, "\(label) attr[\(i)]")
        }
        #expect(maxD <= 1, "\(label) maxD=\(maxD)")
    }

    private static func assertLandmarksMatch(_ old: OldDecode.LandmarkFile, _ new: LandmarkFile, label: String) throws {
        #expect(old.levels.count == new.levels.count && old.replaces == new.replaces && old.step == new.step, "\(label) head")
        for l in 0..<old.levels.count {
            let (ov, oi) = try old.level(l)
            let (nv, ni) = try new.level(l)
            #expect(ov.count == nv.count && oi == ni, "\(label) L\(l) counts/indices")
            for i in 0..<min(ov.count, nv.count) {
                let a = ov[i], b = nv[i]
                #expect(a.x == b.x && a.y == b.y && a.z == b.z && a.material == b.material && a.shade == b.shade && a.nx == b.nx && a.ny == b.ny && a.nz == b.nz && a.tone == b.tone, "\(label) L\(l) v[\(i)]")
            }
        }
    }

    private static func assertGroundPagesMatch(_ a: UnsafeMutableRawPointer, _ b: UnsafeMutableRawPointer, label: String) {
        let n = GroundPages.full * GroundPages.full * 4
        let pa = a.bindMemory(to: UInt8.self, capacity: n), pb = b.bindMemory(to: UInt8.self, capacity: n)
        var maxRGB = 0, diffPx = 0, waterDiff = 0
        for i in stride(from: 0, to: n, by: 4) {
            let m = max(abs(Int(pa[i]) - Int(pb[i])), abs(Int(pa[i + 1]) - Int(pb[i + 1])), abs(Int(pa[i + 2]) - Int(pb[i + 2])))
            if m > maxRGB { maxRGB = m }
            if m > 1 { diffPx += 1 }
            if pa[i + 3] != pb[i + 3] { waterDiff += 1 }
        }
        #expect(maxRGB <= 2 && diffPx <= 12 && waterDiff <= 12, "\(label) maxRGB=\(maxRGB) diffPx=\(diffPx) waterDiff=\(waterDiff)")
    }

    // MARK: Always-on Equivalence Test (OldDecode vs Santiago)

    @Test func oldMatchesNew() async throws {
        // 1. In-repo fixtures (always present in CI & locally)
        let fixCell = BuildingCell(BuildingSets.built.sets[0], 1320, 1630)
        let fixData = try Data(contentsOf: RepoFiles.root.appendingPathComponent("tools/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm"))
        let oldFixM = try #require(OldDecode.BuildingMesh(try OldDecode.BuildingFile(fixData), origin: fixCell.middle))
        let newFixM = try #require(BuildingMesh(try BuildingFile(fixData), origin: fixCell.middle))
        Self.assertBuildingsMatch(oldFixM, newFixM, label: "repo/building-fixture")

        // Overview terrain tiles
        let overview = try LandTests.overview()
        for (name, lat, lon) in [("bern", 46.9480, 7.4474), ("zurich", 47.3779, 8.5403), ("lauterbrunnen", 46.5935, 7.9091), ("jungfrau", 46.5475, 7.9851)] {
            let k = LandGrid.key(9, CLLocationCoordinate2D(latitude: lat, longitude: lon))
            let d = try #require(overview.tile(k))
            let oQM = try OldDecode.QuantizedMesh(d), nQM = try QuantizedMesh(d)
            #expect(oQM.u == nQM.u && oQM.v == nQM.v && oQM.h == nQM.h && oQM.triangles == nQM.triangles)
            let oLM = OldDecode.LandMesh(oQM, k), nLM = LandMesh(nQM, k)
            let oLS = try #require(OldDecode.LandSheet(k, try oLM.blob()))
            let nLS = try #require(LandSheet(k, try nLM.blob()))
            Self.assertLandMatch(k, oLM, nLM, oLS, nLS, nil, nil, label: "repo/land-\(name)")
        }

        // Bundled stations (Bern, Zürich HB, Lauterbrunnen)
        let sData = try Self.stationData()
        let oldSF = try OldDecode.StationFile(sData), newSF = try StationFile(sData)
        let sRows = Self.stationRowByName(newSF)
        let letters = StationLetters()?.letters ?? [:]
        for name in ["Bern", "Zürich HB", "Lauterbrunnen"] {
            let row = try #require(sRows[name])
            let reach = Float(newSF.rows[row].reach)
            let oldSM = OldDecode.WorldStationMesh(try oldSF.plan(row), reach: reach, letters: letters)
            let newSM = WorldStationMesh(try newSF.plan(row), reach: reach, letters: letters)
            Self.assertStationsMatch(oldSM, newSM, label: "repo/station-\(name)")
        }

        // Bundled landmarks
        for id in ["bundeshaus", "zytglogge", "kaefigturm", "heiliggeistkirche", "andreasturm", "kkl", "kapellbruecke"] {
            let d = try Self.landmarkData(id)
            try Self.assertLandmarksMatch(try OldDecode.LandmarkFile(d), try LandmarkFile(d), label: "repo/landmark-\(id)")
        }

        // TreeShape
        for (name, spec) in [("near", TreeShape.near), ("middle", TreeShape.middle), ("coarse", TreeShape.coarse)] {
            let om = OldDecode.TreeShape.mesh(sides: spec.sides, at: spec.rings, trunk: spec.trunk)
            let nm = TreeShape.mesh(sides: spec.sides, at: spec.rings, trunk: spec.trunk)
            #expect(om.points.count == nm.points.count && om.triangles == nm.triangles && om.each == nm.each, "treeshape \(name)")
            for i in 0..<om.points.count {
                #expect(simd_distance(om.points[i].at, nm.points[i].at) < 1e-4 && simd_distance(om.points[i].up, nm.points[i].up) < 1e-4, "treeshape \(name)[\(i)]")
            }
        }

        // 2. Full real swisstopo 3-view equivalence (when tiles are cached, e.g. in bench-decode.yml and locally)
        guard let views = try Self.loadViews() else { return }
        let lightData = try Self.styleData(dark: false), darkData = try Self.styleData(dark: true)
        let oldStyles = [false: try OldDecode.GroundStyle(lightData).world(dark: false), true: try OldDecode.GroundStyle(darkData).world(dark: true)]
        let newStyles = [false: try GroundStyle(lightData).world(dark: false), true: try GroundStyle(darkData).world(dark: true)]
        let pageBytes = GroundPages.full * GroundPages.full * 4
        let bufA = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: 16)
        let bufB = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: 16)
        defer { bufA.deallocate(); bufB.deallocate() }
        let memA = GroundMaker.Memory(to: bufA), memB = GroundMaker.Memory(to: bufB)

        for v in views {
            // Buildings + Draco
            for b in v.buildings {
                let oBF = try OldDecode.BuildingFile(b.data), nBF = try BuildingFile(b.data)
                let oM = try OldDecode.BuildingMesh(oBF, origin: b.cell.middle)
                let nM = try BuildingMesh(nBF, origin: b.cell.middle)
                #expect((oM == nil) == (nM == nil))
                if let oM, let nM { Self.assertBuildingsMatch(oM, nM, label: "\(v.name)/bldg-\(b.key.x)-\(b.key.y)") }
            }

            // Land + LandSheet + write(to:above:)
            var oSheets: [TileKey: OldDecode.LandSheet] = [:], nSheets: [TileKey: LandSheet] = [:]
            var oMeshes: [TileKey: OldDecode.LandMesh] = [:], nMeshes: [TileKey: LandMesh] = [:]
            for (k, d) in v.land {
                let oLM = OldDecode.LandMesh(try OldDecode.QuantizedMesh(d), k)
                let nLM = LandMesh(try QuantizedMesh(d), k)
                oMeshes[k] = oLM; nMeshes[k] = nLM
                let oLS = try #require(OldDecode.LandSheet(k, try oLM.blob()))
                let nLS = try #require(LandSheet(k, try nLM.blob()))
                oSheets[k] = oLS
                nSheets[k] = nLS
            }
            for (k, oLM) in oMeshes {
                let nLM = try #require(nMeshes[k]), oS = try #require(oSheets[k]), nS = try #require(nSheets[k])
                Self.assertLandMatch(k, oLM, nLM, oS, nS, oSheets[LandGrid.parent(k)], nSheets[LandGrid.parent(k)], label: "\(v.name)/land-\(k.level)-\(k.x)-\(k.y)")
            }

            // VectorTile.only + GroundDrawing (light + dark)
            let bSrc = VectorSource(name: "base"), rSrc = VectorSource(name: "relief")
            var oBase: [TileKey: OldDecode.TileBlob] = [:], oRel: [TileKey: OldDecode.TileBlob] = [:]
            var nBase: [TileKey: TileBlob] = [:], nRel: [TileKey: TileBlob] = [:]
            for (k, d) in v.baseVT {
                oBase[k] = try OldDecode.vectorOnlyBlob(d, names: Self.vectorSourceNames)
                nBase[k] = try bSrc.decode(d, k)
            }
            for (k, d) in v.reliefVT {
                oRel[k] = try OldDecode.vectorOnlyBlob(d, names: Self.vectorSourceNames)
                nRel[k] = try rSrc.decode(d, k)
            }
            let oldDrawer = OldDecode.GroundDrawing(oldStyles)
            let newDrawer = GroundDrawing(newStyles)
            for dark in [false, true] {
                for page in v.groundPages {
                    let up = max(0, Int(page.level) - 14), pkey = GroundPages.parent(page, up: up)
                    let decks = page.level >= BridgePart.level
                    memset(bufA, 0, pageBytes); memset(bufB, 0, pageBytes)
                    _ = await oldDrawer.map(page, dark: dark, decks: decks, base: oBase[pkey], relief: oRel[pkey], memA)
                    _ = await newDrawer.map(page, dark: dark, decks: decks, base: nBase[pkey], relief: nRel[pkey], memB)
                    Self.assertGroundPagesMatch(bufA, bufB, label: "\(v.name)/ground-\(dark ? "dark" : "light")-\(page.level)-\(page.x)-\(page.y)")
                }
            }

            // Trees (TreeFile + TreeHouses + TreeStand.place)
            let oHouses = v.baseVT.filter { $0.0.level == 14 }.compactMap { (k, d) -> OldDecode.TreeHouses? in
                (try? OldDecode.VectorTile(d, names: ["building", "transportation"])).map { OldDecode.TreeHouses($0, k) }
            }
            let nHouses = v.baseVT.filter { $0.0.level == 14 }.compactMap { (k, d) -> TreeHouses? in
                (try? VectorTile(d, names: ["building", "transportation"])).map { TreeHouses($0, k) }
            }
            let oSorted = oSheets.values.sorted { $0.key.level > $1.key.level }
            let nSorted = nSheets.values.sorted { $0.key.level > $1.key.level }
            for (k, d) in v.trees {
                let oTF = try OldDecode.TreeFile(d, k), nTF = try TreeFile(d, k)
                #expect(oTF.trees.count == nTF.trees.count && abs(oTF.low - nTF.low) <= 0.01 && abs(oTF.range - nTF.range) <= 0.01)
                guard !oTF.trees.isEmpty else { continue }
                let rect = TreeGrid.rect(k), span = (Double(oTF.low) - 80, Double(oTF.low + oTF.range) + 80)
                let oStands = OldDecode.TreeStand.place(oTF.trees, low: oTF.low, range: oTF.range, rect: rect, span: span, sheets: oSorted.filter { $0.rect.meets(rect) }, houses: oHouses)
                let nStands = TreeStand.place(nTF.trees, low: nTF.low, range: nTF.range, rect: rect, span: span, sheets: nSorted.filter { $0.rect.meets(rect) }, houses: nHouses)
                #expect(oStands.count == nStands.count, "\(v.name)/tree-\(k.x)-\(k.y) count \(oStands.count) vs \(nStands.count)")
                var maxD = 0
                for i in 0..<min(oStands.count, nStands.count) {
                    let a = oStands[i], b = nStands[i]
                    maxD = max(maxD, abs(Int(a.x) - Int(b.x)), abs(Int(a.y) - Int(b.y)), abs(Int(a.foot) - Int(b.foot)),
                               abs(Int(a.tall) - Int(b.tall)), abs(Int(a.broad) - Int(b.broad)),
                               abs(Int(a.lean.x) - Int(b.lean.x)), abs(Int(a.lean.y) - Int(b.lean.y)))
                    #expect(a.form == b.form && a.turn == b.turn && a.seed == b.seed && a.hemmed == b.hemmed)
                }
                #expect(maxD <= 1, "\(v.name)/tree-\(k.x)-\(k.y) maxD=\(maxD)")
            }
        }
    }

    // MARK: Alternating 5-Round A/B Benchmark (`DECODE_BENCH=1`)

    @Test func benchmark() async throws {
        guard let mode = Self.env["DECODE_BENCH"], !mode.isEmpty else { return }
        guard let views = try Self.loadViews() else {
            print("DECODE_BENCH: tile cache missing at \(Self.cacheRoot.path)")
            return
        }
        let rounds = max(1, Int(Self.env["DECODE_ROUNDS"] ?? "") ?? 5)
        let sData = try Self.stationData()
        let oldSF = try OldDecode.StationFile(sData), newSF = try StationFile(sData)
        let sRows = Self.stationRowByName(newSF)
        let letters = StationLetters()?.letters ?? [:]
        let lightData = try Self.styleData(dark: false), darkData = try Self.styleData(dark: true)
        let oldStyles = [false: try OldDecode.GroundStyle(lightData).world(dark: false), true: try OldDecode.GroundStyle(darkData).world(dark: true)]
        let newStyles = [false: try GroundStyle(lightData).world(dark: false), true: try GroundStyle(darkData).world(dark: true)]
        let pageBytes = GroundPages.full * GroundPages.full * 4
        let pageBuf = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: 16)
        defer { pageBuf.deallocate() }
        let pageMem = GroundMaker.Memory(to: pageBuf)

        let selected = mode == "1" || mode == "all" ? views : views.filter { mode.contains($0.name) }

        struct Row { let stage: String; let old: Stats; let new: Stats }
        var stageRows: [Row] = []
        var viewRows: [Row] = []

        // Pre-prepare shared inputs across all selected views for clean stage-by-stage alternating A/B
        let allDraco = selected.flatMap { v in v.buildings.flatMap { Self.extractDracoBuffers($0.data) } }
        let allBuildings = selected.flatMap(\.buildings)
        let allLand = selected.flatMap(\.land)
        let allBaseVT = selected.flatMap(\.baseVT)
        let allReliefVT = selected.flatMap(\.reliefVT)
        let allTrees = selected.flatMap(\.trees)
        let allStationRows = try selected.map { try #require(sRows[$0.stationName]) }
        let allLandmarkData = try selected.flatMap(\.landmarkIds).map { try Self.landmarkData($0) }

        // 1. DracoMesh
        do {
            let ab = try Self.compareAB(rounds: rounds, old: {
                var c = 0
                for (buf, pos, bat) in allDraco { c &+= try buf.withUnsafeBytes { try OldDecode.DracoMesh($0, position: pos, batch: bat).corners.count } }
                precondition(c > 0)
            }, new: {
                var c = 0
                for (buf, pos, bat) in allDraco { c &+= try buf.withUnsafeBytes { try DracoMesh($0, position: pos, batch: bat).corners.count } }
                precondition(c > 0)
            })
            stageRows.append(Row(stage: "DracoMesh", old: ab.old, new: ab.new))
        }

        // 2. BuildingFile (b3dm + glTF + Draco)
        var oldBFiles: [(BuildingCell, OldDecode.BuildingFile)] = []
        var newBFiles: [(BuildingCell, BuildingFile)] = []
        do {
            let ab = try Self.compareAB(rounds: rounds, old: {
                var out: [(BuildingCell, OldDecode.BuildingFile)] = []
                out.reserveCapacity(allBuildings.count)
                for b in allBuildings { out.append((b.cell, try OldDecode.BuildingFile(b.data))) }
                oldBFiles = out
            }, new: {
                var out: [(BuildingCell, BuildingFile)] = []
                out.reserveCapacity(allBuildings.count)
                for b in allBuildings { out.append((b.cell, try BuildingFile(b.data))) }
                newBFiles = out
            })
            stageRows.append(Row(stage: "BuildingFile", old: ab.old, new: ab.new))
        }

        // 3. BuildingMesh + Blob (Roofs + Faces + Mesh + TileBlob)
        var oldBBlobs: [OldDecode.TileBlob] = [], newBBlobs: [TileBlob] = []
        do {
            let ab = try Self.compareAB(rounds: rounds, old: {
                var out: [OldDecode.TileBlob] = []
                out.reserveCapacity(oldBFiles.count)
                for (cell, bf) in oldBFiles { if let m = try OldDecode.BuildingMesh(bf, origin: cell.middle) { out.append(try m.blob()) } }
                oldBBlobs = out
            }, new: {
                var out: [TileBlob] = []
                out.reserveCapacity(newBFiles.count)
                for (cell, bf) in newBFiles { if let m = try BuildingMesh(bf, origin: cell.middle) { out.append(try m.blob()) } }
                newBBlobs = out
            })
            stageRows.append(Row(stage: "BuildingMesh+Blob", old: ab.old, new: ab.new))
        }

        // 4. BuildingCells (x50)
        do {
            let s0 = BuildingSets.built.sets[0]
            let oldSet = OldDecode.BuildingSet(base: s0.base, name: s0.name, west: s0.west, south: s0.south, east: s0.east, north: s0.north, level: s0.level)
            let frames = selected.map { v -> (WorldFrame, CLLocationCoordinate2D) in
                let cam = MapCamera(middle: v.center, zoom: v.zoom, pitch: v.pitch, bearing: v.bearing, size: CGSize(width: 402, height: 874))
                return (WorldFrame(cam, anchor: LocalFrame(v.center), shift: 500, rise: 1), v.center)
            }
            let ab = Self.compareAB(rounds: rounds, old: {
                var n = 0
                for _ in 0..<50 { for (wf, c) in frames {
                    let corners = OldDecode.BuildingChoice.seen(wf, reach: OldDecode.BuildingChoice.reach, low: 150)
                    n += oldSet.cells(in: corners).count + oldSet.cells(round: c, radius: OldDecode.BuildingChoice.round).count
                } }
                precondition(n > 0)
            }, new: {
                var n = 0
                for _ in 0..<50 { for (wf, c) in frames {
                    let corners = BuildingChoice.seen(wf, reach: BuildingChoice.reach, low: 150)
                    n += s0.cells(in: corners).count + s0.cells(round: c, radius: BuildingChoice.round).count
                } }
                precondition(n > 0)
            })
            stageRows.append(Row(stage: "BuildingCells(x50)", old: ab.old, new: ab.new))
        }

        // 5. QuantizedMesh
        var oldQMs: [(TileKey, OldDecode.QuantizedMesh)] = [], newQMs: [(TileKey, QuantizedMesh)] = []
        do {
            let ab = try Self.compareAB(rounds: rounds, old: {
                var out: [(TileKey, OldDecode.QuantizedMesh)] = []
                out.reserveCapacity(allLand.count)
                for (k, d) in allLand { out.append((k, try OldDecode.QuantizedMesh(d))) }
                oldQMs = out
            }, new: {
                var out: [(TileKey, QuantizedMesh)] = []
                out.reserveCapacity(allLand.count)
                for (k, d) in allLand { out.append((k, try QuantizedMesh(d))) }
                newQMs = out
            })
            stageRows.append(Row(stage: "QuantizedMesh", old: ab.old, new: ab.new))
        }

        // 6. LandMesh + Blob (including calm)
        var oldLBlobs: [(TileKey, OldDecode.TileBlob)] = [], newLBlobs: [(TileKey, TileBlob)] = []
        do {
            let ab = try Self.compareAB(rounds: rounds, old: {
                var out: [(TileKey, OldDecode.TileBlob)] = []
                out.reserveCapacity(oldQMs.count)
                for (k, qm) in oldQMs { out.append((k, try OldDecode.LandMesh(qm, k).blob())) }
                oldLBlobs = out
            }, new: {
                var out: [(TileKey, TileBlob)] = []
                out.reserveCapacity(newQMs.count)
                for (k, qm) in newQMs { out.append((k, try LandMesh(qm, k).blob())) }
                newLBlobs = out
            })
            stageRows.append(Row(stage: "LandMesh+Blob", old: ab.old, new: ab.new))
        }

        // 7. LandSheet + Write (spatial grid + parent morph)
        var oldSheetsByView: [[OldDecode.LandSheet]] = [], newSheetsByView: [[LandSheet]] = []
        do {
            let ab = Self.compareAB(rounds: rounds, old: {
                var map: [TileKey: OldDecode.LandSheet] = [:], maxP = 0
                for (k, b) in oldLBlobs { if let s = OldDecode.LandSheet(k, b) { map[k] = s; maxP = max(maxP, s.points) } }
                let out = UnsafeMutablePointer<OldDecode.LandVertex>.allocate(capacity: max(1, maxP))
                defer { out.deallocate() }
                var sum: Float = 0
                for (k, s) in map { sum += s.write(to: out, above: map[LandGrid.parent(k)]).most }
                precondition(sum >= 0)
                oldSheetsByView = selected.map { v in v.land.compactMap { map[$0.key] }.sorted { $0.key.level > $1.key.level } }
            }, new: {
                var map: [TileKey: LandSheet] = [:], maxP = 0
                for (k, b) in newLBlobs { if let s = LandSheet(k, b) { map[k] = s; maxP = max(maxP, s.points) } }
                let out = UnsafeMutablePointer<LandVertex>.allocate(capacity: max(1, maxP))
                defer { out.deallocate() }
                var sum: Float = 0
                for (k, s) in map { sum += s.write(to: out, above: map[LandGrid.parent(k)]).most }
                precondition(sum >= 0)
                newSheetsByView = selected.map { v in v.land.compactMap { map[$0.key] }.sorted { $0.key.level > $1.key.level } }
            })
            stageRows.append(Row(stage: "LandSheet+Write", old: ab.old, new: ab.new))
        }

        // 8. VectorTile.only + LZFSE
        var oldBaseB: [TileKey: OldDecode.TileBlob] = [:], oldRelB: [TileKey: OldDecode.TileBlob] = [:]
        var newBaseB: [TileKey: TileBlob] = [:], newRelB: [TileKey: TileBlob] = [:]
        do {
            let bSrc = VectorSource(name: "base"), rSrc = VectorSource(name: "relief")
            let ab = try Self.compareAB(rounds: rounds, old: {
                var bb: [TileKey: OldDecode.TileBlob] = [:], rb: [TileKey: OldDecode.TileBlob] = [:]
                for (k, d) in allBaseVT { if let b = try OldDecode.vectorOnlyBlob(d, names: Self.vectorSourceNames) { bb[k] = b } }
                for (k, d) in allReliefVT { if let b = try OldDecode.vectorOnlyBlob(d, names: Self.vectorSourceNames) { rb[k] = b } }
                oldBaseB = bb; oldRelB = rb
            }, new: {
                var bb: [TileKey: TileBlob] = [:], rb: [TileKey: TileBlob] = [:]
                for (k, d) in allBaseVT { if let b = try bSrc.decode(d, k) { bb[k] = b } }
                for (k, d) in allReliefVT { if let b = try rSrc.decode(d, k) { rb[k] = b } }
                newBaseB = bb; newRelB = rb
            })
            stageRows.append(Row(stage: "VectorTile.only+LZFSE", old: ab.old, new: ab.new))
        }

        // 9. VectorTile.init
        var oldVTs: [TileKey: OldDecode.VectorTile] = [:], newVTs: [TileKey: VectorTile] = [:]
        do {
            let ab = try Self.compareAB(rounds: rounds, old: {
                var m: [TileKey: OldDecode.VectorTile] = [:]
                for (k, d) in allBaseVT { m[k] = try OldDecode.VectorTile(d, names: Self.groundNames) }
                for (_, d) in allReliefVT { _ = try OldDecode.VectorTile(d, names: Self.groundNames) }
                oldVTs = m
            }, new: {
                var m: [TileKey: VectorTile] = [:]
                for (k, d) in allBaseVT { m[k] = try VectorTile(d, names: Self.groundNames) }
                for (_, d) in allReliefVT { _ = try VectorTile(d, names: Self.groundNames) }
                newVTs = m
            })
            stageRows.append(Row(stage: "VectorTile.init", old: ab.old, new: ab.new))
        }

        // 10. GroundDrawing (8 pages per view = 24 pages total)
        do {
            let allPages = selected.flatMap(\.groundPages)
            let ab = await Self.compareABAsync(rounds: rounds, old: {
                let d = OldDecode.GroundDrawing(oldStyles)
                for dark in [false, true] {
                    for page in allPages {
                        let up = max(0, Int(page.level) - 14), pkey = GroundPages.parent(page, up: up)
                        _ = await d.map(page, dark: dark, decks: true, base: oldBaseB[pkey], relief: oldRelB[pkey], pageMem)
                    }
                }
            }, new: {
                let d = GroundDrawing(newStyles)
                for dark in [false, true] {
                    for page in allPages {
                        let up = max(0, Int(page.level) - 14), pkey = GroundPages.parent(page, up: up)
                        _ = await d.map(page, dark: dark, decks: true, base: newBaseB[pkey], relief: newRelB[pkey], pageMem)
                    }
                }
            })
            stageRows.append(Row(stage: "GroundDrawing(\(allPages.count * 2)pg)", old: ab.old, new: ab.new))
        }

        // 11. TreeFile + Blob
        var oldTFs: [TileKey: OldDecode.TreeFile] = [:], newTFs: [TileKey: TreeFile] = [:]
        do {
            let ab = try Self.compareAB(rounds: rounds, old: {
                var m: [TileKey: OldDecode.TreeFile] = [:]
                for (k, d) in allTrees { let tf = try OldDecode.TreeFile(d, k); _ = try tf.blob(); m[k] = tf }
                oldTFs = m
            }, new: {
                var m: [TileKey: TreeFile] = [:]
                for (k, d) in allTrees { let tf = try TreeFile(d, k); _ = try tf.blob(); m[k] = tf }
                newTFs = m
            })
            stageRows.append(Row(stage: "TreeFile+Blob", old: ab.old, new: ab.new))
        }

        // 12. TreeHouses + TreeStand.place
        do {
            let ab = Self.compareAB(rounds: rounds, old: {
                var n = 0
                for (vi, v) in selected.enumerated() {
                    let houses = v.baseVT.compactMap { (k, _) -> OldDecode.TreeHouses? in
                        guard k.level == 14, let vt = oldVTs[k] else { return nil }
                        return OldDecode.TreeHouses(vt, k)
                    }
                    let sheets = oldSheetsByView[vi]
                    for (k, _) in v.trees {
                        guard let tf = oldTFs[k], !tf.trees.isEmpty else { continue }
                        let rect = TreeGrid.rect(k), span = (Double(tf.low) - 80, Double(tf.low + tf.range) + 80)
                        n += OldDecode.TreeStand.place(tf.trees, low: tf.low, range: tf.range, rect: rect, span: span, sheets: sheets.filter { $0.rect.meets(rect) }, houses: houses).count
                    }
                }
                precondition(n > 0)
            }, new: {
                var n = 0
                for (vi, v) in selected.enumerated() {
                    let houses = v.baseVT.compactMap { (k, _) -> TreeHouses? in
                        guard k.level == 14, let vt = newVTs[k] else { return nil }
                        return TreeHouses(vt, k)
                    }
                    let sheets = newSheetsByView[vi]
                    for (k, _) in v.trees {
                        guard let tf = newTFs[k], !tf.trees.isEmpty else { continue }
                        let rect = TreeGrid.rect(k), span = (Double(tf.low) - 80, Double(tf.low + tf.range) + 80)
                        n += TreeStand.place(tf.trees, low: tf.low, range: tf.range, rect: rect, span: span, sheets: sheets.filter { $0.rect.meets(rect) }, houses: houses).count
                    }
                }
                precondition(n > 0)
            })
            stageRows.append(Row(stage: "TreeHouses+Stand", old: ab.old, new: ab.new))
        }

        // 13. TreeShape (3 LODs)
        do {
            let ab = Self.compareAB(rounds: rounds, old: {
                var n = 0
                for s in [OldDecode.TreeShape.near, OldDecode.TreeShape.middle, OldDecode.TreeShape.coarse] {
                    n += OldDecode.TreeShape.mesh(sides: s.sides, at: s.rings, trunk: s.trunk).points.count
                }
                precondition(n > 0)
            }, new: {
                var n = 0
                for s in [TreeShape.near, TreeShape.middle, TreeShape.coarse] {
                    n += TreeShape.mesh(sides: s.sides, at: s.rings, trunk: s.trunk).points.count
                }
                precondition(n > 0)
            })
            stageRows.append(Row(stage: "TreeShape(3LOD)", old: ab.old, new: ab.new))
        }

        // 14. StationFile.plan
        var oldPlans: [(Int, OldDecode.WorldStationPlan)] = [], newPlans: [(Int, WorldStationPlan)] = []
        do {
            let ab = try Self.compareAB(rounds: rounds, old: {
                var out: [(Int, OldDecode.WorldStationPlan)] = []
                for r in allStationRows { out.append((r, try oldSF.plan(r))) }
                oldPlans = out
            }, new: {
                var out: [(Int, WorldStationPlan)] = []
                for r in allStationRows { out.append((r, try newSF.plan(r))) }
                newPlans = out
            })
            stageRows.append(Row(stage: "StationFile.plan", old: ab.old, new: ab.new))
        }

        // 15. WorldStationMesh
        do {
            let ab = Self.compareAB(rounds: rounds, old: {
                var n = 0
                for (r, p) in oldPlans { n += OldDecode.WorldStationMesh(p, reach: Float(oldSF.rows[r].reach), letters: letters).vertices.count }
                precondition(n > 0)
            }, new: {
                var n = 0
                for (r, p) in newPlans { n += WorldStationMesh(p, reach: Float(newSF.rows[r].reach), letters: letters).vertices.count }
                precondition(n > 0)
            })
            stageRows.append(Row(stage: "WorldStationMesh", old: ab.old, new: ab.new))
        }

        // 16. LandmarkFile
        if !allLandmarkData.isEmpty {
            let ab = try Self.compareAB(rounds: rounds, old: {
                var n = 0
                for d in allLandmarkData { let f = try OldDecode.LandmarkFile(d); for l in f.levels.indices { n += try f.level(l).vertices.count } }
                precondition(n > 0)
            }, new: {
                var n = 0
                for d in allLandmarkData { let f = try LandmarkFile(d); for l in f.levels.indices { n += try f.level(l).vertices.count } }
                precondition(n > 0)
            })
            stageRows.append(Row(stage: "LandmarkFile", old: ab.old, new: ab.new))
        }

        // 17. TileBlob.init
        do {
            let oldData = oldBBlobs.map(\.data) + oldLBlobs.map(\.1.data)
            let newData = newBBlobs.map(\.data) + newLBlobs.map(\.1.data)
            let ab = try Self.compareAB(rounds: rounds, old: {
                var n = 0
                for d in oldData { n &+= try OldDecode.TileBlob(d).bytes }
                precondition(n > 0)
            }, new: {
                var n = 0
                for d in newData { n &+= try TileBlob(d).bytes }
                precondition(n > 0)
            })
            stageRows.append(Row(stage: "TileBlob.init", old: ab.old, new: ab.new))
        }

        // Whole views (end-to-end downloaded bytes -> GPU-ready meshes & ground pages)
        for v in selected {
            let row = try #require(sRows[v.stationName]), reach = Float(newSF.rows[row].reach)
            let lmData = try v.landmarkIds.map { try Self.landmarkData($0) }
            let bSrc = VectorSource(name: "base"), rSrc = VectorSource(name: "relief")

            let ab = try await Self.compareABAsync(rounds: rounds, old: {
                for b in v.buildings {
                    let bf = try OldDecode.BuildingFile(b.data)
                    if let m = try OldDecode.BuildingMesh(bf, origin: b.cell.middle) { _ = try m.blob() }
                }
                var sheets: [TileKey: OldDecode.LandSheet] = [:], maxP = 0
                for (k, d) in v.land {
                    let blob = try OldDecode.LandMesh(try OldDecode.QuantizedMesh(d), k).blob()
                    if let s = OldDecode.LandSheet(k, blob) { sheets[k] = s; maxP = max(maxP, s.points) }
                }
                let lvBuf = UnsafeMutablePointer<OldDecode.LandVertex>.allocate(capacity: max(1, maxP))
                defer { lvBuf.deallocate() }
                for (k, s) in sheets { _ = s.write(to: lvBuf, above: sheets[LandGrid.parent(k)]) }
                var bb: [TileKey: OldDecode.TileBlob] = [:], rb: [TileKey: OldDecode.TileBlob] = [:]
                for (k, d) in v.baseVT { if let blob = try OldDecode.vectorOnlyBlob(d, names: Self.vectorSourceNames) { bb[k] = blob } }
                for (k, d) in v.reliefVT { if let blob = try OldDecode.vectorOnlyBlob(d, names: Self.vectorSourceNames) { rb[k] = blob } }
                let drawer = OldDecode.GroundDrawing(oldStyles)
                for dark in [false, true] {
                    for page in v.groundPages {
                        let up = max(0, Int(page.level) - 14), pkey = GroundPages.parent(page, up: up)
                        _ = await drawer.map(page, dark: dark, decks: true, base: bb[pkey], relief: rb[pkey], pageMem)
                    }
                }
                var houses: [OldDecode.TreeHouses] = []
                for (k, blob) in bb where k.level == 14 {
                    if let vt = OldDecode.vectorTileFromBlob(blob, names: ["building", "transportation"]) { houses.append(OldDecode.TreeHouses(vt, k)) }
                }
                let sorted = sheets.values.sorted { $0.key.level > $1.key.level }
                for (k, d) in v.trees {
                    let tf = try OldDecode.TreeFile(d, k); _ = try tf.blob()
                    if !tf.trees.isEmpty {
                        let rect = TreeGrid.rect(k), span = (Double(tf.low) - 80, Double(tf.low + tf.range) + 80)
                        _ = OldDecode.TreeStand.place(tf.trees, low: tf.low, range: tf.range, rect: rect, span: span, sheets: sorted.filter { $0.rect.meets(rect) }, houses: houses)
                    }
                }
                _ = OldDecode.WorldStationMesh(try oldSF.plan(row), reach: reach, letters: letters)
                for d in lmData { let f = try OldDecode.LandmarkFile(d); for l in f.levels.indices { _ = try f.level(l) } }
            }, new: {
                for b in v.buildings {
                    let bf = try BuildingFile(b.data)
                    if let m = try BuildingMesh(bf, origin: b.cell.middle) { _ = try m.blob() }
                }
                var sheets: [TileKey: LandSheet] = [:], maxP = 0
                for (k, d) in v.land {
                    let blob = try LandMesh(try QuantizedMesh(d), k).blob()
                    if let s = LandSheet(k, blob) { sheets[k] = s; maxP = max(maxP, s.points) }
                }
                let lvBuf = UnsafeMutablePointer<LandVertex>.allocate(capacity: max(1, maxP))
                defer { lvBuf.deallocate() }
                for (k, s) in sheets { _ = s.write(to: lvBuf, above: sheets[LandGrid.parent(k)]) }
                var bb: [TileKey: TileBlob] = [:], rb: [TileKey: TileBlob] = [:]
                for (k, d) in v.baseVT { if let blob = try bSrc.decode(d, k) { bb[k] = blob } }
                for (k, d) in v.reliefVT { if let blob = try rSrc.decode(d, k) { rb[k] = blob } }
                let drawer = GroundDrawing(newStyles)
                for dark in [false, true] {
                    for page in v.groundPages {
                        let up = max(0, Int(page.level) - 14), pkey = GroundPages.parent(page, up: up)
                        _ = await drawer.map(page, dark: dark, decks: true, base: bb[pkey], relief: rb[pkey], pageMem)
                    }
                }
                var houses: [TreeHouses] = []
                for (k, blob) in bb where k.level == 14 {
                    if let vt = VectorSource.tile(blob, names: ["building", "transportation"]) { houses.append(TreeHouses(vt, k)) }
                }
                let sorted = sheets.values.sorted { $0.key.level > $1.key.level }
                for (k, d) in v.trees {
                    let tf = try TreeFile(d, k); _ = try tf.blob()
                    if !tf.trees.isEmpty {
                        let rect = TreeGrid.rect(k), span = (Double(tf.low) - 80, Double(tf.low + tf.range) + 80)
                        _ = TreeStand.place(tf.trees, low: tf.low, range: tf.range, rect: rect, span: span, sheets: sorted.filter { $0.rect.meets(rect) }, houses: houses)
                    }
                }
                _ = WorldStationMesh(try newSF.plan(row), reach: reach, letters: letters)
                for d in lmData { let f = try LandmarkFile(d); for l in f.levels.indices { _ = try f.level(l) } }
            })
            viewRows.append(Row(stage: v.title, old: ab.old, new: ab.new))
        }

        // Per-tile latency distribution (median and p95 CPU time + peak memory per tile kind)
        struct TileDist {
            let kind: String, count: Int
            let oldMedNs: UInt64, oldP95Ns: UInt64, newMedNs: UInt64, newP95Ns: UInt64
            let oldPeakB: UInt64, newPeakB: UInt64
        }
        func pct(_ vals: [UInt64], _ p: Double) -> UInt64 {
            guard !vals.isEmpty else { return 0 }
            let s = vals.sorted()
            let idx = min(s.count - 1, max(0, Int(ceil(p * Double(s.count))) - 1))
            return s[idx]
        }
        func dist(_ kind: String, _ o: [Sample], _ n: [Sample]) -> TileDist {
            let oc = o.map(\.cpuNs), nc = n.map(\.cpuNs)
            return TileDist(kind: kind, count: o.count, oldMedNs: pct(oc, 0.5), oldP95Ns: pct(oc, 0.95), newMedNs: pct(nc, 0.5), newP95Ns: pct(nc, 0.95),
                            oldPeakB: o.map(\.peakDeltaBytes).max() ?? 0, newPeakB: n.map(\.peakDeltaBytes).max() ?? 0)
        }
        var tileDists: [TileDist] = []
        do {
            var o: [Sample] = [], n: [Sample] = []
            for b in allBuildings {
                o.append(try Self.measureOnce { let bf = try OldDecode.BuildingFile(b.data); if let m = try OldDecode.BuildingMesh(bf, origin: b.cell.middle) { _ = try m.blob() } })
                n.append(try Self.measureOnce { let bf = try BuildingFile(b.data); if let m = try BuildingMesh(bf, origin: b.cell.middle) { _ = try m.blob() } })
            }
            tileDists.append(dist("Building tile (b3dm→blob)", o, n))
        }
        do {
            var o: [Sample] = [], n: [Sample] = []
            for (k, d) in allLand {
                o.append(try Self.measureOnce { _ = try OldDecode.LandMesh(try OldDecode.QuantizedMesh(d), k).blob() })
                n.append(try Self.measureOnce { _ = try LandMesh(try QuantizedMesh(d), k).blob() })
            }
            tileDists.append(dist("Land tile (terrain→blob)", o, n))
        }
        do {
            let allPages = selected.flatMap(\.groundPages)
            let od = OldDecode.GroundDrawing(oldStyles), nd = GroundDrawing(newStyles)
            var o: [Sample] = [], n: [Sample] = []
            for dark in [false, true] {
                for page in allPages {
                    let up = max(0, Int(page.level) - 14), pkey = GroundPages.parent(page, up: up)
                    o.append(await Self.measureOnceAsync { _ = await od.map(page, dark: dark, decks: true, base: oldBaseB[pkey], relief: oldRelB[pkey], pageMem) })
                    n.append(await Self.measureOnceAsync { _ = await nd.map(page, dark: dark, decks: true, base: newBaseB[pkey], relief: newRelB[pkey], pageMem) })
                }
            }
            tileDists.append(dist("Ground page (map draw)", o, n))
        }
        do {
            var o: [Sample] = [], n: [Sample] = []
            for (_, d) in allBaseVT + allReliefVT {
                o.append(try Self.measureOnce { _ = try OldDecode.VectorTile(d, names: Self.groundNames) })
                n.append(try Self.measureOnce { _ = try VectorTile(d, names: Self.groundNames) })
            }
            tileDists.append(dist("Vector tile (pbf decode)", o, n))
        }
        do {
            var o: [Sample] = [], n: [Sample] = []
            for (vi, v) in selected.enumerated() {
                let oHouses = v.baseVT.compactMap { (k, _) -> OldDecode.TreeHouses? in guard k.level == 14, let vt = oldVTs[k] else { return nil }; return OldDecode.TreeHouses(vt, k) }
                let nHouses = v.baseVT.compactMap { (k, _) -> TreeHouses? in guard k.level == 14, let vt = newVTs[k] else { return nil }; return TreeHouses(vt, k) }
                let oSheets = oldSheetsByView[vi], nSheets = newSheetsByView[vi]
                for (k, d) in v.trees {
                    let rect = TreeGrid.rect(k)
                    o.append(try Self.measureOnce {
                        let tf = try OldDecode.TreeFile(d, k); _ = try tf.blob()
                        if !tf.trees.isEmpty {
                            let span = (Double(tf.low) - 80, Double(tf.low + tf.range) + 80)
                            _ = OldDecode.TreeStand.place(tf.trees, low: tf.low, range: tf.range, rect: rect, span: span, sheets: oSheets.filter { $0.rect.meets(rect) }, houses: oHouses)
                        }
                    })
                    n.append(try Self.measureOnce {
                        let tf = try TreeFile(d, k); _ = try tf.blob()
                        if !tf.trees.isEmpty {
                            let span = (Double(tf.low) - 80, Double(tf.low + tf.range) + 80)
                            _ = TreeStand.place(tf.trees, low: tf.low, range: tf.range, rect: rect, span: span, sheets: nSheets.filter { $0.rect.meets(rect) }, houses: nHouses)
                        }
                    })
                }
            }
            tileDists.append(dist("Tree tile (i3dm→stand)", o, n))
        }

        // Format Markdown report
        func ratio(_ o: UInt64, _ n: UInt64) -> String { n > 0 ? String(format: "%.2fx", Double(o) / Double(n)) : "—" }
        func mi(_ v: UInt64) -> String { String(format: "%.2f", Double(v) / 1e6) }
        func ms(_ v: UInt64) -> String { String(format: "%.2f", Double(v) / 1e6) }
        func kb(_ v: UInt64) -> String { String(format: "%.0f", Double(v) / 1024.0) }

        var md: [String] = []
        md.append("## 3D Decode Benchmark (alternating OLD vs NEW, \(rounds) rounds, `-O` release)")
        md.append("")
        md.append("### Whole Views (end-to-end bytes → meshes & ground pages)")
        md.append("| View | OLD M ins (min..max) | NEW M ins (min..max) | Ins × | OLD M cyc | NEW M cyc | OLD ms (min..max) | NEW ms (min..max) | CPU × | OLD KB | NEW KB |")
        md.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        for r in viewRows {
            let oir = r.old.instrRange, nir = r.new.instrRange, ocr = r.old.cpuRange, ncr = r.new.cpuRange
            md.append("| \(r.stage) | \(mi(r.old.medInstr)) (\(mi(oir.min))..\(mi(oir.max))) | \(mi(r.new.medInstr)) (\(mi(nir.min))..\(mi(nir.max))) | **\(ratio(r.old.medInstr, r.new.medInstr))** | \(mi(r.old.medCycles)) | \(mi(r.new.medCycles)) | \(ms(r.old.medCpuNs)) (\(ms(ocr.min))..\(ms(ocr.max))) | \(ms(r.new.medCpuNs)) (\(ms(ncr.min))..\(ms(ncr.max))) | **\(ratio(r.old.medCpuNs, r.new.medCpuNs))** | \(kb(r.old.medPeakBytes)) | \(kb(r.new.medPeakBytes)) |")
        }
        let totOldI = viewRows.reduce(UInt64(0)) { $0 + $1.old.medInstr }, totNewI = viewRows.reduce(UInt64(0)) { $0 + $1.new.medInstr }
        let totOldY = viewRows.reduce(UInt64(0)) { $0 + $1.old.medCycles }, totNewY = viewRows.reduce(UInt64(0)) { $0 + $1.new.medCycles }
        let totOldC = viewRows.reduce(UInt64(0)) { $0 + $1.old.medCpuNs }, totNewC = viewRows.reduce(UInt64(0)) { $0 + $1.new.medCpuNs }
        let totOldP = viewRows.map(\.old.medPeakBytes).max() ?? 0, totNewP = viewRows.map(\.new.medPeakBytes).max() ?? 0
        md.append("| **All 3 Views** | **\(mi(totOldI))** | **\(mi(totNewI))** | **\(ratio(totOldI, totNewI))** | **\(mi(totOldY))** | **\(mi(totNewY))** | **\(ms(totOldC))** | **\(ms(totNewC))** | **\(ratio(totOldC, totNewC))** | \(kb(totOldP)) | \(kb(totNewP)) |")
        md.append("")
        md.append("### Per Tile Latency (median and p95 CPU ms, peak memory)")
        md.append("| Tile Kind | N | OLD med ms | OLD p95 ms | NEW med ms | NEW p95 ms | Med × | p95 × | OLD peak KB | NEW peak KB |")
        md.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        for d in tileDists {
            md.append("| \(d.kind) | \(d.count) | \(ms(d.oldMedNs)) | \(ms(d.oldP95Ns)) | \(ms(d.newMedNs)) | \(ms(d.newP95Ns)) | **\(ratio(d.oldMedNs, d.newMedNs))** | **\(ratio(d.oldP95Ns, d.newP95Ns))** | \(kb(d.oldPeakB)) | \(kb(d.newPeakB)) |")
        }
        md.append("")
        md.append("### Per Stage (all 3 views combined, sorted by NEW instructions)")
        md.append("| Stage | OLD M ins (min..max) | NEW M ins (min..max) | Ins × | OLD M cyc | NEW M cyc | OLD ms (min..max) | NEW ms (min..max) | CPU × | OLD KB | NEW KB |")
        md.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        for r in stageRows.sorted(by: { $0.new.medInstr > $1.new.medInstr }) {
            let oir = r.old.instrRange, nir = r.new.instrRange, ocr = r.old.cpuRange, ncr = r.new.cpuRange
            md.append("| \(r.stage) | \(mi(r.old.medInstr)) (\(mi(oir.min))..\(mi(oir.max))) | \(mi(r.new.medInstr)) (\(mi(nir.min))..\(mi(nir.max))) | **\(ratio(r.old.medInstr, r.new.medInstr))** | \(mi(r.old.medCycles)) | \(mi(r.new.medCycles)) | \(ms(r.old.medCpuNs)) (\(ms(ocr.min))..\(ms(ocr.max))) | \(ms(r.new.medCpuNs)) (\(ms(ncr.min))..\(ms(ncr.max))) | **\(ratio(r.old.medCpuNs, r.new.medCpuNs))** | \(kb(r.old.medPeakBytes)) | \(kb(r.new.medPeakBytes)) |")
        }

        let report = md.joined(separator: "\n") + "\n"
        print("DECODE_BENCH_START")
        print(report)
        print("DECODE_BENCH_END")
        if let summaryPath = Self.env["DECODE_SUMMARY_MD"], !summaryPath.isEmpty {
            let url = URL(fileURLWithPath: summaryPath)
            let data = Data(report.utf8)
            if FileManager.default.fileExists(atPath: summaryPath), let h = try? FileHandle(forWritingTo: url) {
                _ = try? h.seekToEnd(); _ = try? h.write(contentsOf: data); _ = try? h.close()
            } else {
                _ = try? data.write(to: url)
            }
        }
    }
}
