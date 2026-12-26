// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// The landmarks in the app: every file opens, is whole, stands where the list says, and a damaged one is refused.
struct LandmarkFileTests {
    private nonisolated static let folder = (ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"].map { URL(fileURLWithPath: $0) }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../Santiago/Resources/Data")).appending(path: "../Landmarks").standardizedFileURL
    private nonisolated static let index = try? LandmarkIndex(Data(contentsOf: folder.appending(path: "landmarks.json")))
    private nonisolated static let ids = index?.landmarks.map(\.id) ?? []

    private func file(_ id: String) throws -> Data { try Data(contentsOf: Self.folder.appending(path: "\(id).slm")) }

    @Test func theListIsThere() throws {
        let i = try #require(Self.index)
        #expect(i.version == 1 && !i.landmarks.isEmpty && i.materials.count < 256)
        #expect(Set(i.landmarks.map(\.id)).count == i.landmarks.count)
        for m in i.materials { for t in [m.light, m.dark, m.satellite] { #expect(LandmarkIndex.Material.rgb(t) != nil, "\(m.name)") } }
        #expect(i.landmarks.reduce(0) { $0 + $1.bytes } < 25_000_000)
    }

    /// What is in the folder is in the app: a model that is not in the list would only make it larger.
    @Test func theFolderHasWhatTheListHas() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path).filter { $0.hasSuffix(".slm") }.map { String($0.dropLast(4)) }
        #expect(Set(files) == Set(Self.ids), "not in the list: \(Set(files).subtracting(Self.ids).sorted()), no file: \(Set(Self.ids).subtracting(files).sorted())")
    }

    @Test(arguments: ids) func aLandmarkIsWhole(id: String) throws {
        let i = try #require(Self.index), e = try #require(i.landmarks.first { $0.id == id }), data = try file(id), f = try LandmarkFile(data)
        #expect(data.count == e.bytes && f.replaces == e.replaces && f.levels.count == 3)
        #expect(abs(f.origin.latitude - e.lat) < 1e-9 && abs(f.origin.longitude - e.lon) < 1e-9)
        #expect((45.7...47.9).contains(e.lat) && (5.9...10.6).contains(e.lon), "in Switzerland")
        #expect(f.foot > 190 && f.top > f.foot && f.top < 4700)
        var before = Int.max
        for k in f.levels.indices {
            let (v, n) = try f.level(k)
            #expect(v.count == f.levels[k].vertices && n.count == f.levels[k].indices && n.count < before)
            before = n.count
            #expect(!f.isNarrow(k) || v.count <= 65536)
            #expect(v.allSatisfy { Int($0.material) < i.materials.count })
            #expect(v.allSatisfy { (110...130).contains(simd_length(SIMD3(Float($0.nx), Float($0.ny), Float($0.nz)))) }, "normals are one long")
            // Faces are wound so that they look the way their corners do.
            var against = 0
            for t in stride(from: 0, to: n.count, by: 3) {
                let (a, b, c) = (v[Int(n[t])], v[Int(n[t + 1])], v[Int(n[t + 2])])
                func p(_ q: LandmarkVertex) -> SIMD3<Float> { SIMD3(Float(q.x), Float(q.y), Float(q.z)) }
                let face = simd_cross(p(b) - p(a), p(c) - p(a)), seen = SIMD3(Float(a.nx) + Float(b.nx) + Float(c.nx), Float(a.ny) + Float(b.ny) + Float(c.ny), Float(a.nz) + Float(b.nz) + Float(c.nz))
                if simd_dot(face, seen) < 0, simd_length(face) > 4000 { against += 1 }
            }
            #expect(against * 200 <= n.count / 3, "\(against) faces inside out")
            // It fills its box.
            let top = v.map { f.middle.z + f.step * Float($0.z) }.max() ?? 0
            #expect(k > 0 || abs(top - f.top) < 0.05)
        }
    }

    /// A model is left out when its box is out of the picture: the box holds all of it, so that no castle goes while its lower walls are still seen.
    @Test(arguments: ids) func theBoxHoldsTheWholeModel(id: String) throws {
        let e = try #require(Self.index?.landmarks.first { $0.id == id }), f = try LandmarkFile(file(id)), box = e.box(f), s = LandmarkFile.stretch(latitude: e.lat)
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        for k in f.levels.indices {
            for c in try f.level(k).vertices {
                let p = SIMD3<Double>(f.middle + f.step * SIMD3<Float>(Float(c.x), Float(c.y), Float(c.z))) * SIMD3(s.x, s.y, 1)
                (low, high) = (simd_min(low, p), simd_max(high, p))
            }
        }
        for i in 0..<3 { #expect(low[i] >= box.low[i] - 0.02 && high[i] <= box.high[i] + 0.02, "\(i): \(low[i]) – \(high[i]) in \(box.low[i]) – \(box.high[i])") }
        // Before its file is read it is only asked how far away it is.
        #expect(e.box(nil).low.z == Double(e.foot) - 15)
    }

    /// The houses under a viaduct stay: whatever stands for pieces of the bridges' file alone covers nothing.
    @Test func aBridgeHidesNoHouses() throws {
        let i = try #require(Self.index), place = Footprint(LocalFrame(CLLocationCoordinate2D(latitude: 47, longitude: 8)), [(SIMD2(0, 0), SIMD2(20, 0), SIMD2(0, 20))]), bridges = Set(try #require(BridgeFile.whole).pieces.map(\.id))
        #expect(place != nil)
        var over = 0
        for e in i.landmarks {
            let isBridge = !e.replaces.isEmpty && e.replaces.allSatisfy { bridges.contains(UInt32(truncatingIfNeeded: BuildingMesh.key($0) >> 16)) }
            if isBridge { #expect(e.covers(place) == nil, "\(e.id) hides what stands under it"); over += 1 }
            if e.bridge != true { #expect(e.covers(place) != nil, "\(e.id)") }
        }
        #expect(over > 10)
    }

    /// Ways that do not lie on their model's deck: how far off they may be (nil: not compared), and why. The scripts say more (`OFF_LINE` in `ios/scripts/landmarks/models/`).
    private nonisolated static let offTheirDeck: [UInt32: (most: Double?, why: String)] = [
        0xDEE0E08F: (0.17, "Kornhaus: the road, over the tracks that lie in it"), 0xE2464736: (0.07, "Mittlere Brücke: a track, over its road"), 0x908B9B19: (0.07, "Mittlere Brücke: the other one"),
        0xE9625E97: (0.13, "Wettstein: the road, under the tracks that lie in it"), 0x82E8C3DD: (0.13, "Wettstein: its second piece"),
        0xD27EE25F: (0.26, "Wettstein: a way across to the stairs, as high as the pavement"), 0x2BF47BBF: (0.26, "Wettstein: the other one"),
        0x9687A6B2: (0.14, "Quaibrücke: the lane on the trams' tracks"), 0x1C110C85: (0.4, "Sitter, SBB: the walk, higher at its ends in the scan"),
        0x5E009CBC: (0.5, "Polybahn: the top of the rails, over the sleepers and the floor"), 0x49A8CAFB: (0.5, "Polybahn: where it divides"), 0x7BF199F1: (0.5, "Polybahn: the other track"),
        0x8316CE16: (1.2, "Bietschtal: flights of stairs over each other"), 0xFD6900E1: (nil, "Grandfey: stairs that reach the walk elsewhere"), 0x25F7D5AE: (nil, "Grandfey: the other ones"),
        0x19AC93E9: (nil, "Dreirosen: a lane beside the trams, up to 2.7 m under its street"), 0x4A961AB1: (nil, "Dreirosen: the lane on their other side"),
        0xE15CB8E7: (nil, "Dreirosen: the motorway, level from bank to bank under the lower deck"), 0x53444D98: (nil, "Dreirosen: the motorway's other half"),
        0x0E33168D: (0.08, "Dreirosen: a crossing on the street"), 0xF37FFCD4: (0.3, "Schwarzwald: a lane that crosses over with a step"),
        0x5C66E135: (0.12, "Schwarzwald: a crossing on the street"), 0x1D03AEEC: (0.08, "Schwarzwald: the footbridge's first metres lie on the street")]
    /// What a bridge's model stands for beside pieces of `bridges.bin`.
    private nonisolated static let noWay: [UInt32: String] = [0x1CE42FD2: "Mittlere Brücke: the chapel, a house"]

    /// Trains, buses and walkers take their height from `bridges.bin`, a model has its deck in its own file: made on another day, the two would lie apart, and a tram would run in the air or in the stone.
    /// Every 2 m along each way a model stands for, the first face that looks up from 2.5 m over the way downwards lies within 5 cm of it, as `check.py` had it when the model was made.
    /// (Not the last 24 m before an end where nothing goes on: there both come to the land, which is not in the app. Of a piece no longer than that its middle counts, where they do not yet.)
    @Test func aBridgesDeckLiesOnItsLine() throws {
        let bridges = try #require(BridgeFile.whole), pieces = Dictionary(grouping: bridges.pieces.indices) { bridges.pieces[$0].id }
        var compared = 0
        for e in try #require(Self.index).landmarks where e.bridge == true {
            let f = try LandmarkFile(file(e.id)), (v, n) = try f.level(0), s = LandmarkFile.stretch(latitude: f.origin.latitude), frame = LocalFrame(f.origin), cell = 4.0
            func corner(_ k: Int) -> SIMD3<Double> { let c = v[Int(n[k])]; return SIMD3<Double>(f.middle + f.step * SIMD3<Float>(Float(c.x), Float(c.y), Float(c.z))) }
            // What looks up, by squares of 4 m.
            var up: [SIMD2<Int>: [[SIMD3<Double>]]] = [:]
            for t in stride(from: 0, to: n.count, by: 3) {
                let c = [corner(t), corner(t + 1), corner(t + 2)], across = simd_cross(c[1] - c[0], c[2] - c[0])
                guard across.z > 0.5 * simd_length(across), across.z > 1e-9 else { continue }
                let low = simd_min(simd_min(c[0], c[1]), c[2]) / cell, high = simd_max(simd_max(c[0], c[1]), c[2]) / cell
                for x in Int(low.x.rounded(.down))...Int(high.x.rounded(.down)) { for y in Int(low.y.rounded(.down))...Int(high.y.rounded(.down)) { up[SIMD2(x, y), default: []].append(c) } }
            }
            func deck(_ p: SIMD3<Double>) -> Double? {
                var best: Double?
                for c in up[SIMD2(Int((p.x / cell).rounded(.down)), Int((p.y / cell).rounded(.down)))] ?? [] {
                    let a = c[1] - c[0], b = c[2] - c[0], q = p - c[0], whole: Double = a.x * b.y - a.y * b.x
                    let i: Double = (q.x * b.y - q.y * b.x) / whole, j: Double = (a.x * q.y - a.y * q.x) / whole
                    guard i > -1e-6, j > -1e-6, i + j < 1 + 1e-6 else { continue }
                    let z: Double = c[0].z + i * a.z + j * b.z
                    if z < p.z + 2.5 { best = max(best ?? z, z) }
                }
                return best
            }
            for id in e.replaces.map({ UInt32(truncatingIfNeeded: BuildingMesh.key($0) >> 16) }) where Self.noWay[id] == nil {
                let name = String(id, radix: 16, uppercase: true), other = Self.offTheirDeck[id]
                #expect(pieces[id] != nil, "\(e.id): \(name) is no piece of bridges.bin any more")
                guard let most = other == nil ? 0.05 : other?.most else { continue }
                for k in pieces[id] ?? [] {
                    let piece = bridges.pieces[k], first: Double = piece.goesOn.first ? 0.1 : 24, last: Double = piece.goesOn.last ? 0.1 : 24
                    var line: [SIMD3<Double>] = [], along: [Double] = []
                    for p in bridges.points[piece.points] {
                        let q = frame.metres(BridgeFile.place(p)) / s
                        along.append(line.last.map { along[along.count - 1] + simd_distance(SIMD2($0.x, $0.y), q) } ?? 0)
                        line.append(SIMD3(q.x, q.y, Double(p.z) / 100))
                    }
                    var worst = (off: 0.0, at: 0.0)
                    let whole = along[along.count - 1], places = whole - last > first ? Array(stride(from: first, through: whole - last, by: 2)) : [whole / 2]
                    for at in places {
                        let i = max(1, along.firstIndex { $0 >= at } ?? line.count - 1), t: Double = (at - along[i - 1]) / (along[i] - along[i - 1])
                        let p = line[i - 1] + (line[i] - line[i - 1]) * t, off: Double = (deck(p) ?? p.z - 99) - p.z
                        if abs(off) > abs(worst.off) { worst = (off, at) }
                        compared += 1
                    }
                    #expect(abs(worst.off) <= most, "\(e.id): the deck lies \(worst.off) m over \(name), \(Int(worst.at)) m along it, at most \(most): make the model anew (ios/docs/landmarks.md, Bridges)")
                }
            }
        }
        #expect(compared > 3000)
    }

    /// What runs over a bridge is painted by name, in the tones of all bridges: a name nobody has would leave a road in those of a wall.
    @Test func whatRunsOverABridgeHasItsTone() async throws {
        let names = try #require(Self.index).materials.map(\.name)
        // The name in a model, the one in the shader of the bridges built from the survey, and what that paints there on a light and on a dark map.
        let rows: [(String, String, Float, Float)] = [("ballast", "kBed", 0.78, 0.145), ("rail", "kRail", 0.64, 0.55), ("road", "kRoad", 1, 0.22), ("road-edge", "kRoadEdge", 0.808, 0.065), ("motorway", "kMotorway", 1, 0.267),
                                                      ("motorway-edge", "kMotorwayEdge", 0.737, 0.065), ("rail-in-road", "kRailInRoad", 0.68, 0.45)]
        #expect(LandmarkIndex.ways == rows.map(\.0))
        for r in rows { #expect(names.contains(r.0) && BridgeShader.source.contains(r.1), "\(r.0)") }
        let ours = rows.indices.map { "wayTone(\($0 + 1), false).x, wayTone(\($0 + 1), true).x" }, theirs = rows.map { "wayTone(\($0.1), false).x, wayTone(\($0.1), true).x" }
        let tones = try await shaded((ours + theirs).joined(separator: ", "), count: rows.count * 4), wanted = rows.flatMap { [$0.2, $0.3] }
        #expect(tones == wanted + wanted)
    }

    /// A bridge's walls are lighter than a house's on a dark map only: over the aerial pictures it has its own colours, with a dark phone too.
    @Test func aBridgesWallsAreLighterOnADarkMapOnly() async throws {
        for (dark, satellite, times) in [(0, 0, 1), (1, 0, 1.45), (0, 1, 1), (1, 1, 1)] as [(Float, Float, Float)] {
            var u = WorldUniforms()
            (u.dark, u.satellite, u.wall) = (dark, satellite, SIMD4(0.2, 0.2, 0.2, 1))
            let wall = try await shaded("bridgeWall(w).x", count: 1, u)
            #expect(abs(wall[0] - 0.2 * times) < 1e-5, "dark \(dark), satellite \(satellite)")
        }
    }

    /// Numbers as the shaders have them. - Parameter values: Metal, with commas between them
    private func shaded(_ values: String, count: Int, _ uniforms: WorldUniforms = WorldUniforms()) async throws -> [Float] {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let l = try await device.makeLibrary(source: WorldShaders.common + "kernel void values(device float* out [[buffer(0)]], constant World& w [[buffer(1)]]) { const float v[] = {\(values)}; for (int i = 0; i < \(count); i++) out[i] = v[i]; }", options: nil)
        let state = try await device.makeComputePipelineState(function: try #require(l.makeFunction(name: "values")))
        let c = try #require(device.makeCommandQueue()?.makeCommandBuffer()), e = try #require(c.makeComputeCommandEncoder()), out = try #require(device.makeBuffer(length: count * 4, options: .storageModeShared))
        var u = uniforms
        e.setComputePipelineState(state)
        e.setBuffer(out, offset: 0, index: 0)
        e.setBytes(&u, length: MemoryLayout<WorldUniforms>.stride, index: 1)
        e.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        e.endEncoding()
        await withCheckedContinuation { done in c.addCompletedHandler { _ in done.resume() }; c.commit() }
        let v = out.contents().bindMemory(to: Float.self, capacity: count)
        return (0..<count).map { v[$0] }
    }

    @Test func aDamagedFileIsRefused() throws {
        let id = try #require(Self.ids.first), data = try file(id)
        #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(Data()) }
        #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(Data(repeating: 7, count: 400)) }
        #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(data.prefix(60)) }
        // (cut off in the middle: the last level is not there)
        #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(data.prefix(data.count / 2)) }
        var bent = data
        let whole = try LandmarkFile(data), start = data.count - 2000
        for i in stride(from: start, to: data.count, by: 37) { bent[i] ^= 0x5a }
        // Whatever comes out of a bent level, no triangle points outside its corners.
        if let f = try? LandmarkFile(bent), let (v, n) = try? f.level(whole.levels.count - 1) { #expect(n.allSatisfy { Int($0) < v.count }) }
    }

    @Test func modelsAndSurveyAreStretchedAlike() {
        let s = LandmarkFile.stretch(latitude: 46.9465), a = LocalFrame(CLLocationCoordinate2D(latitude: 46.9465, longitude: 7.4442))
        // 100 m to the east and to the north on the ellipsoid, in degrees, in the map's metres.
        let e2 = 0.0066943799901413165, w = 1 - e2 * pow(sin(46.9465 * .pi / 180), 2), n = 6_378_137 / w.squareRoot(), m = 6_378_137 * (1 - e2) / (w * w.squareRoot())
        let p = a.metres(CLLocationCoordinate2D(latitude: 46.9465 + 100 / m * 180 / .pi, longitude: 7.4442 + 100 / (n * cos(46.9465 * .pi / 180)) * 180 / .pi))
        #expect(abs(p.x - 100 * s.x) < 0.01 && abs(p.y - 100 * s.y) < 0.01)
    }
}
