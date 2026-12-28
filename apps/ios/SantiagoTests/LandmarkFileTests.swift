// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// The landmarks in the app: every file opens, is whole, stands where the list says, and a damaged one is refused.
struct LandmarkFileTests {
    private nonisolated static let folder = (ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
        .map { URL(fileURLWithPath: $0) }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../Santiago/Resources/Data"))
        .appending(path: "../Landmarks").standardizedFileURL
    private nonisolated static let index =
        try? LandmarkIndex(Data(contentsOf: folder.appending(path: "landmarks.json")))
    private nonisolated static let ids = index?.landmarks.map(\.id) ?? []

    private func file(_ id: String) throws -> Data {
        try Data(contentsOf: Self.folder.appending(path: "\(id).slm"))
    }

    @Test func theListIsThere() throws {
        let i = try #require(Self.index)
        #expect(i.version == 1 && !i.landmarks.isEmpty && i.materials.count < 256)
        #expect(Set(i.landmarks.map(\.id)).count == i.landmarks.count)
        for m in i.materials { for t in [m.light, m.dark, m.satellite] { #expect(
            LandmarkIndex.Material.rgb(t) != nil,
            "\(m.name)"
        ) } }
        #expect(i.landmarks.reduce(0) { $0 + $1.bytes } < 25_000_000)
    }

    /// What is in the folder is in the app: a model that is not in the list would only make it larger.
    @Test func theFolderHasWhatTheListHas() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path)
            .filter { $0.hasSuffix(".slm") }.map { String($0.dropLast(4)) }
        #expect(
            Set(files) == Set(Self.ids),
            "not in the list: \(Set(files).subtracting(Self.ids).sorted()), no file: \(Set(Self.ids).subtracting(files).sorted())"
        )
    }

    @Test(arguments: ids) func aLandmarkIsWhole(id: String) throws {
        let i = try #require(Self.index), e = try #require(i.landmarks.first { $0.id == id }), data = try file(id),
            f = try LandmarkFile(data)
        #expect(data.count == e.bytes && f.replaces == e.replaces && f.levels.count == 3)
        #expect(abs(f.origin.latitude - e.lat) < 1e-9 && abs(f.origin.longitude - e.lon) < 1e-9)
        #expect((45.7 ... 47.9).contains(e.lat) && (5.9 ... 10.6).contains(e.lon), "in Switzerland")
        #expect(f.foot > 190 && f.top > f.foot && f.top < 4700)
        var before = Int.max
        for k in f.levels.indices {
            let (v, n) = try f.level(k)
            #expect(v.count == f.levels[k].vertices && n.count == f.levels[k].indices && n.count < before)
            before = n.count
            #expect(v.allSatisfy { Int($0.material) < i.materials.count })
            #expect(
                v.allSatisfy { (110 ... 130).contains(simd_length(SIMD3(Float($0.nx), Float($0.ny), Float($0.nz)))) },
                "normals are one long"
            )
            // Faces are wound so that they look the way their corners do.
            var against = 0
            for t in stride(from: 0, to: n.count, by: 3) {
                let (a, b, c) = (v[Int(n[t])], v[Int(n[t + 1])], v[Int(n[t + 2])])
                func p(_ q: LandmarkVertex) -> SIMD3<Float> {
                    SIMD3(Float(q.x), Float(q.y), Float(q.z))
                }
                let face = simd_cross(p(b) - p(a), p(c) - p(a)), seen = SIMD3(
                    Float(a.nx) + Float(b.nx) + Float(c.nx),
                    Float(a.ny) + Float(b.ny) + Float(c.ny),
                    Float(a.nz) + Float(b.nz) + Float(c.nz)
                )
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
        let e = try #require(Self.index?.landmarks.first { $0.id == id }), f = try LandmarkFile(file(id)),
            box = e.box(f), s = LandmarkFile.stretch(latitude: e.lat)
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        for k in f.levels.indices {
            for c in try f.level(k).vertices {
                let p = SIMD3<Double>(f.middle + f.step * SIMD3<Float>(Float(c.x), Float(c.y), Float(c.z))) * SIMD3(
                    s.x,
                    s.y,
                    1
                )
                (low, high) = (simd_min(low, p), simd_max(high, p))
            }
        }
        for i in 0 ..< 3 { #expect(
            low[i] >= box.low[i] - 0.02 && high[i] <= box.high[i] + 0.02,
            "\(i): \(low[i]) – \(high[i]) in \(box.low[i]) – \(box.high[i])"
        ) }
        // Before its file is read it is only asked how far away it is.
        #expect(e.box(nil).low.z == Double(e.foot) - 15)
    }

    /// The houses under a viaduct stay: whatever stands for pieces of the bridges' file alone covers nothing.
    @Test func aBridgeHidesNoHouses() throws {
        let i = try #require(Self.index), place = Footprint(
            LocalFrame(CLLocationCoordinate2D(latitude: 47, longitude: 8)),
            [(SIMD2(0, 0), SIMD2(20, 0), SIMD2(0, 20))]
        ), bridges = Set(try #require(BridgeFile.whole).pieces.map(\.id))
        #expect(place != nil)
        var over = 0
        for e in i.landmarks {
            let isBridge = !e.replaces.isEmpty && e.replaces
                .allSatisfy { bridges.contains(UInt32(truncatingIfNeeded: BuildingMesh.key($0) >> 16)) }
            if isBridge { #expect(e.covers(place) == nil, "\(e.id) hides what stands under it"); over += 1 }
            if e.bridge != true { #expect(e.covers(place) != nil, "\(e.id)") }
        }
        #expect(over > 10)
    }

    /// Ways that do not lie on their model's deck: how far off they may be (nil: not compared), and why. The scripts say more (`OFF_LINE` in `apps/ios/scripts/landmarks/models/`).
    private nonisolated static let offTheirDeck: [UInt32: (most: Double?, why: String)] = [
        0xDEE0E08F: (0.17, "Kornhaus: the road, over the tracks that lie in it"), 0x9727AB40: (
            0.06,
            "Kornhaus: its last piece"
        ), 0xE2464736: (0.07, "Mittlere Brücke: a track, over its road"), 0x908B9B19: (
            0.07,
            "Mittlere Brücke: the other one"
        ),
        0xE9625E97: (0.13, "Wettstein: the road, under the tracks that lie in it"), 0x82E8C3DD: (
            0.13,
            "Wettstein: its second piece"
        ),
        0xD27EE25F: (0.26, "Wettstein: a way across to the stairs, as high as the pavement"), 0x2BF47BBF: (
            0.26,
            "Wettstein: the other one"
        ),
        0x9687A6B2: (0.14, "Quaibrücke: the lane on the trams' tracks"), 0x1C110C85: (
            0.4,
            "Sitter, SBB: the walk, higher at its ends in the scan"
        ),
        0x5E009CBC: (0.5, "Polybahn: the top of the rails, over the sleepers and the floor"), 0x49A8CAFB: (
            0.5,
            "Polybahn: where it divides"
        ), 0x7BF199F1: (0.5, "Polybahn: the other track"),
        0x8316CE16: (1.2, "Bietschtal: flights of stairs over each other"), 0xFD6900E1: (
            nil,
            "Grandfey: stairs that reach the walk elsewhere"
        ), 0x25F7D5AE: (nil, "Grandfey: the other ones"),
        0xFD11A0FB: (0.36, "Felsenau: the end of a slip road, which begins under the lanes it crosses"), 0xF37FFCD4: (
            0.3,
            "Schwarzwald: a lane that crosses over with a step"
        ),
        0x5C66E135: (0.12, "Schwarzwald: a crossing on the street"), 0x1D03AEEC: (
            0.08,
            "Schwarzwald: the footbridge's first metres lie on the street"
        )
    ]
    /// What a bridge's model stands for beside pieces of `bridges.bin`.
    private nonisolated static let noWay: [UInt32: String] = [
        0x1CE42FD2: "Mittlere Brücke: the chapel, a house",
        0x62E48E33: "Bad Säckingen: the roof, a house"
    ]

    /// What of a model looks up, by squares of 4 m.
    private struct Top {
        private var up: [SIMD2<Int>: [[SIMD3<Double>]]] = [:]
        private static let cell = 4.0

        init(_ f: LandmarkFile) throws {
            let (v, n) = try f.level(0)
            func corner(_ k: Int)
                -> SIMD3<Double>
            {
                let c = v[Int(n[k])]; return SIMD3<Double>(f.middle + f.step * SIMD3<Float>(
                    Float(c.x),
                    Float(c.y),
                    Float(c.z)
                ))
            }
            for t in stride(from: 0, to: n.count, by: 3) {
                let c = [corner(t), corner(t + 1), corner(t + 2)], across = simd_cross(c[1] - c[0], c[2] - c[0])
                guard across.z > 0.5 * simd_length(across), across.z > 1e-9 else { continue }
                let low = simd_min(simd_min(c[0], c[1]), c[2]) / Self.cell,
                    high = simd_max(simd_max(c[0], c[1]), c[2]) / Self.cell
                for x in Int(low.x.rounded(.down)) ...
                    Int(high.x.rounded(.down))
                { for y in Int(low.y.rounded(.down)) ... Int(high.y.rounded(.down)) { up[
                    SIMD2(x, y),
                    default: []
                ].append(c) } }
            }
        }
        /// The highest face at a place that is no more than so much over it.
        func under(_ p: SIMD3<Double>, _ over: Double) -> Double? {
            var best: Double?
            for c in up[SIMD2(Int((p.x / Self.cell).rounded(.down)), Int((p.y / Self.cell).rounded(.down)))] ?? [] {
                let a = c[1] - c[0], b = c[2] - c[0], q = p - c[0], whole: Double = a.x * b.y - a.y * b.x
                let i: Double = (q.x * b.y - q.y * b.x) / whole, j: Double = (a.x * q.y - a.y * q.x) / whole
                guard i > -1e-6, j > -1e-6, i + j < 1 + 1e-6 else { continue }
                let z: Double = c[0].z + i * a.z + j * b.z
                if z < p.z + over { best = max(best ?? z, z) }
            }
            return best
        }
    }

    /// Where a bridge's deck ends on the land its street, path or track goes on from edge to edge of it, as high as it is, and becomes as wide there as the ground's picture has it: measured in the app's own mesh, against the model.
    /// (On flat land: how that lies there the app only knows when it has it.)
    @Test func aBridgesDeckGoesOverIntoItsWay() throws {
        let bridges = try #require(BridgeTests.whole), list = try #require(Self.index), ends = list.ends,
            pieces = Dictionary(bridges.file.pieces.indices.map { (
                bridges.file.pieces[$0].id,
                $0
            ) }) { a, _ in a }
        var before = SIMD2<Double>.zero, after = SIMD2<Double>.zero, count = 0, none = 0, with: Set<String> = []
        for e in list.landmarks where e.bridge == true {
            #expect(
                e.ends?.isEmpty == false,
                "\(e.id): the app does not know where its deck ends, which would be a straight cut: make the list anew (`make.index()`, apps/ios/docs/landmarks.md)"
            )
            let f = try LandmarkFile(file(e.id)), s = LandmarkFile.stretch(latitude: f.origin.latitude),
                frame = LocalFrame(f.origin), top = try Top(f)
            for end in e.ends ?? [] {
                let id = try #require(UInt32(end.piece, radix: 16)), n = try #require(pieces[id]),
                    p = bridges.file.pieces[n]
                // (a funicular's deck stays as steep and as high as it was measured, and ends in its station)
                guard !p.isFunicular else { continue }
                let key = try #require(bridges.cells.first { $0.value.pieces.contains { Int($0) == n } }?.key),
                    points = bridges.file.points[p.points]
                func place(_ q: BridgeFile.Point) -> SIMD2<Double> {
                    frame.metres(BridgeFile.place(q))
                }
                let at = place(end.end == 0 ? points.first! : points.last!),
                    back = place(end.end == 0 ? points[points.startIndex + 1] : points[points.endIndex - 2]),
                    out = simd_normalize(at - back), right = SIMD2(
                        out.y,
                        -out.x
                    ), z = Double((end.end == 0 ? points.first! : points.last!).z) / 100
                func deck(_ x: Double,
                          _ inside: Double) -> Double?
                {
                    let q = (at + out * ((end.on ?? 0) - inside) + right * x) /
                        s; return top.under(
                            SIMD3(q.x, q.y, z),
                            1
                        )
                }
                guard let middle = deck(0, 0.4)
                else { Issue.record("\(e.id) \(end.piece)/\(end.end): no deck there"); continue }
                /// Metres from the deck's two corners to the nearest of what goes on there, and up or down to that.
                func gap(_ ends: [UInt64: LandmarkIndex.End], _ land: Double) -> SIMD2<Double> {
                    var laid: [(q: SIMD2<Double>, z: Double)] = [], worst = SIMD2<Double>.zero
                    for isLong in [true, false] {
                        let m = BridgeMesh(
                            bridges,
                            key,
                            isLong: isLong,
                            without: Set(e.replaces.map { UInt32(truncatingIfNeeded: BuildingMesh.key($0) >> 16) }),
                            ends: ends
                        ) { _, _ in land }
                        for k in Set(m.part(.laid).map { m.indices[$0] }) {
                            let v = m.vertices[Int(k)], q = SIMD2(Double(v.x), Double(v.y)) * (m.step * m.frame.metre)
                            if v.tone == p.way.rawValue | BridgeMesh.laid { laid.append((
                                SIMD2(m.frame.x - frame.x + q.x, frame.y - m.frame.y + q.y) / frame.metre,
                                m.base + Double(v.z) * m.step
                            )) }
                        }
                    }
                    for (x, up) in [(-end.deck.x, end.rise?[0] ?? 0), (end.deck.y, end.rise?[4] ?? 0)] {
                        let q = at + out * (end.on ?? 0) + right * x
                        guard let near = laid.min(by: { simd_distance($0.q, q) < simd_distance($1.q, q) })
                        else { return SIMD2(repeating: 999) }
                        worst = simd_max(worst, SIMD2(simd_distance(near.q, q), abs(near.z - z - up)))
                    }
                    return worst
                }
                let was = gap([:], middle - 0.06), now = gap(ends, z + (end.rise?.min() ?? 0) - 0.06)
                before = simd_max(before, was.x < 20 ? was : .zero); none += was.x < 20 ? 0 : 1; after = simd_max(
                    after,
                    now
                ); count += 1; with.insert(e.id)
                #expect(
                    now.x < 0.15 && now.y < 0.05,
                    "\(e.id) \(end.piece)/\(end.end): \(now), without the model's numbers \(was)"
                )
                // What the list says of the deck is so in the model: it reaches as far as that. (A parapet on its edge is looked past, and a slit beside a rail.)
                for (x, up) in [(-end.deck.x, end.rise?[0] ?? 0), (end.deck.y, end.rise?[4] ?? 0)] {
                    let off = [0.2, 0.4].map { inside -> Double in
                        let q = (at + out * ((end.on ?? 0) - 0.4) + right * (x < 0 ? x + inside : x - inside)) / s
                        return abs((top.under(SIMD3(q.x, q.y, middle), 0.45) ?? -99) - z - up)
                    }
                    #expect(
                        off.min()! < 0.3,
                        "\(e.id) \(end.piece)/\(end.end): \(off) m off \(up), beside its edge \(x) m to the right"
                    )
                }
            }
        }
        print(
            "ENDS \(count) of \(with.count) bridges: at most \(before.x) m beside a deck's corner and \(before.y) m over or under it before, and nothing at \(none); \(after.x) m and \(after.y) m now"
        )
        #expect(count > 30)
    }

    /// Trains, buses and walkers take their height from `bridges.bin`, a model has its deck in its own file: made on another day, the two would lie apart, and a tram would run in the air or in the stone.
    /// Every 2 m along each way a model stands for, the first face that looks up from 2.5 m over the way downwards lies within 5 cm of it, as `check.py` had it when the model was made.
    /// (Not the last 24 m before an end where nothing goes on: there both come to the land, which is not in the app. Of a piece no longer than that its middle counts, where they do not yet.)
    @Test func aBridgesDeckLiesOnItsLine() throws {
        let bridges = try #require(BridgeFile.whole),
            pieces = Dictionary(grouping: bridges.pieces.indices) { bridges.pieces[$0].id }
        var compared = 0
        for e in try #require(Self.index).landmarks where e.bridge == true {
            let f = try LandmarkFile(file(e.id)), s = LandmarkFile.stretch(latitude: f.origin.latitude),
                frame = LocalFrame(f.origin), top = try Top(f)
            func deck(_ p: SIMD3<Double>) -> Double? {
                top.under(p, 2.5)
            }
            for id in e.replaces.map({ UInt32(truncatingIfNeeded: BuildingMesh.key($0) >> 16) })
                where Self.noWay[id] == nil
            {
                let name = String(id, radix: 16, uppercase: true), other = Self.offTheirDeck[id]
                #expect(pieces[id] != nil, "\(e.id): \(name) is no piece of bridges.bin any more")
                guard let most = other == nil ? 0.05 : other?.most else { continue }
                for k in pieces[id] ?? [] {
                    let piece = bridges.pieces[k], first: Double = piece.goesOn.first ? 0.1 : 24,
                        last: Double = piece.goesOn.last ? 0.1 : 24
                    var line: [SIMD3<Double>] = [], along: [Double] = []
                    for p in bridges.points[piece.points] {
                        let q = frame.metres(BridgeFile.place(p)) / s
                        along
                            .append(line.last.map { along[along.count - 1] + simd_distance(SIMD2($0.x, $0.y), q) } ?? 0)
                        line.append(SIMD3(q.x, q.y, Double(p.z) / 100))
                    }
                    var worst = (off: 0.0, at: 0.0)
                    let whole = along[along.count - 1], places = whole - last > first ? Array(stride(
                        from: first,
                        through: whole - last,
                        by: 2
                    )) : [whole / 2]
                    for at in places {
                        let i = max(1, along.firstIndex { $0 >= at } ?? line.count - 1),
                            t: Double = (at - along[i - 1]) / (along[i] - along[i - 1])
                        let p = line[i - 1] + (line[i] - line[i - 1]) * t, off: Double = (deck(p) ?? p.z - 99) - p.z
                        if abs(off) > abs(worst.off) { worst = (off, at) }
                        compared += 1
                    }
                    #expect(
                        abs(worst.off) <= most,
                        "\(e.id): the deck lies \(worst.off) m over \(name), \(Int(worst.at)) m along it, at most \(most): make the model anew (apps/ios/docs/landmarks.md, Bridges)"
                    )
                }
            }
        }
        #expect(compared > 3000)
    }

    /// What runs over a bridge is painted by name, in the tones of all bridges: a name nobody has would leave a road in those of a wall.
    @Test func whatRunsOverABridgeHasItsTone() async throws {
        let names = try #require(Self.index).materials.map(\.name)
        // The name in a model, the one in the shader of the bridges built from the survey, and what that paints there on a light and on a dark map.
        let rows: [(String, String, Float, Float)] = [
            ("ballast", "kBed", 0.78, 0.145),
            ("rail", "kRail", 0.64, 0.55),
            ("road", "kRoad", 1, 0.22),
            ("road-edge", "kRoadEdge", 0.808, 0.065),
            ("motorway", "kMotorway", 1, 0.267),
            ("motorway-edge", "kMotorwayEdge", 0.737, 0.065),
            ("rail-in-road", "kRailInRoad", 0.68, 0.45)
        ]
        #expect(LandmarkIndex.ways == rows.map(\.0))
        for r in rows { #expect(names.contains(r.0) && BridgeShader.source.contains(r.1), "\(r.0)") }
        let ours = rows.indices.map { "wayTone(\($0 + 1), false).x, wayTone(\($0 + 1), true).x" },
            theirs = rows.map { "wayTone(\($0.1), false).x, wayTone(\($0.1), true).x" }
        let tones = try await shaded((ours + theirs).joined(separator: ", "), count: rows.count * 4),
            wanted = rows.flatMap { [
                $0.2,
                $0.3
            ] }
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
    private func shaded(_ values: String, count: Int,
                        _ uniforms: WorldUniforms = WorldUniforms()) async throws -> [Float]
    {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let l = try await device.makeLibrary(
            source: WorldShaders
                .common +
                "kernel void values(device float* out [[buffer(0)]], constant World& w [[buffer(1)]]) { const float v[] = {\(values)}; for (int i = 0; i < \(count); i++) out[i] = v[i]; }",
            options: nil
        )
        let state = try await device.makeComputePipelineState(function: try #require(l.makeFunction(name: "values")))
        let c = try #require(device.makeCommandQueue()?.makeCommandBuffer()),
            e = try #require(c.makeComputeCommandEncoder()), out = try #require(device.makeBuffer(
                length: count * 4,
                options: .storageModeShared
            ))
        var u = uniforms
        e.setComputePipelineState(state)
        e.setBuffer(out, offset: 0, index: 0)
        e.setBytes(&u, length: MemoryLayout<WorldUniforms>.stride, index: 1)
        e.dispatchThreadgroups(
            MTLSize(width: 1, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1)
        )
        e.endEncoding()
        await withCheckedContinuation { done in c.addCompletedHandler { _ in done.resume() }; c.commit() }
        let v = out.contents().bindMemory(to: Float.self, capacity: count)
        return (0 ..< count).map { v[$0] }
    }

    @Test func aDamagedFileIsRefused() throws {
        let id = try #require(Self.ids.first), data = try file(id)
        #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(Data()) }
        #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(Data(repeating: 7, count: 400)) }
        #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(data.prefix(60)) }
        // (cut off in the middle: the last level is not there)
        #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(data.prefix(data.count / 2)) }
        var bent = data
        let start = data.count - 2000
        for i in stride(from: start, to: data.count, by: 37) { bent[i] ^= 0x5a }
        // Whatever comes out of a bent level, no triangle points outside its corners.
        if let f = try? LandmarkFile(bent) {
            for k in f.levels
                .indices { if let (v, n) = try? f.level(k) { #expect(n.allSatisfy { Int($0) < v.count }) } }
        }
        // The coarsest level lies first and does not need what comes after it.
        let whole = try LandmarkFile(data), far = whole.levels.count - 1,
            cut = try LandmarkFile(data.dropLast(2000) + Data(count: 2000))
        let (one, other) = (try cut.level(far), try whole.level(far))
        #expect(one.vertices == other.vertices && one.indices == other.indices)
        #expect(throws: LandmarkFile.Failure.self) { try cut.level(0) }
    }

    /// Two levels of a few corners, as `scripts/landmarks/kit/slm.py` writes them: near two triangles that share two places, far one.
    private nonisolated static let small = Data(base64Encoded: """
    U0xNMQIAAgAAAAAAAAAeQAAAAAAAQEdAAADIQ+EqN0QAAIhAAAAAAAAAAAAAgMpDCtcjPAAAQMAAAEDAAIDKQwAAQEAAAEBA4So3RAEAAACIAAAABgAAAAYAAACPwvU8BAAAAAIAAAAC\
    AAAAAwAAAAMAAAAAAMA/AwAAAAEAAAABAAAAAAECAwQFBgcICQoLDA0OD/03elhaAAABaSLeNgIAIQEQAAAAqHCOhuAAiQBMAwAAa7EMMP/1rz3HKRjjB1UYXB5d9/6U0ElbBXI6sUlJ\
    KfZ2R8xHj25psoq/dA865MBxlb2IVgKf3QKLSsDWZMP+ig8GRMLsHKr2SgAAAMsK++IAAWSKAQAAAMdW2hM+MA2LAgAAAAABWVo=
    """)

    @Test func aSmallFileComesBackAsItWasWritten() throws {
        func corner(
            _ x: Int16,
            _ y: Int16,
            _ z: Int16,
            _ material: UInt8,
            _ shade: UInt8,
            _ n: (Int8, Int8, Int8),
            _ tone: UInt8
        ) -> LandmarkVertex {
            LandmarkVertex(x: x, y: y, z: z, material: material, shade: shade, nx: n.0, ny: n.1, nz: n.2, tone: tone)
        }
        let f = try LandmarkFile(#require(Self.small)), near = try f.level(0), far = try f.level(1), up: (
            Int8,
            Int8,
            Int8
        ) = (0, 0, 127), west: (Int8, Int8, Int8) = (-127, 0, -1)
        #expect(f.levels.map(\.error) == [0.03, 1.5] && f.replaces == ["ID_00010203-0405-0607-0809-0A0B0C0D0E0F"] && f
            .origin.latitude == 46.5 && f.origin.longitude == 7.5 && f.reach == 4.25 && f.high.x == 3)
        #expect(near.vertices == [
            corner(-300, -300, 0, 2, 255, up, 128),
            corner(300, -300, 0, 2, 85, up, 128),
            corner(300, 300, 0, 2, 4, up, 128),
            corner(300, 300, 0, 7, 85, west, 28),
            corner(-300, -300, 32767, 7, 0, west, 28),
            corner(-300, -300, 0, 7, 255, west, 28)
        ])
        #expect(near.indices == [0, 1, 2, 3, 4, 5])
        #expect(far.vertices == [
            corner(300, 300, 0, 2, 4, up, 128),
            corner(-300, -300, 0, 2, 255, up, 128),
            corner(300, -300, 0, 2, 85, up, 128)
        ] && far.indices == [0, 1, 2])
    }

    /// Then the landmark is missing, and nothing else happens (`LandmarkPart.open`).
    @Test func noDamageBringsTheReaderDown() throws {
        let whole = try #require(Self.small), sound = try LandmarkFile(whole).level(0), stream = 148
        for n in 0 ..< whole.count { #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(whole.prefix(n)) } }
        for i in whole.indices {
            for bits: UInt8 in [0x01, 0x80, 0xff] {
                var bent = whole
                bent[i] ^= bits
                guard let f = try? LandmarkFile(bent) else { continue }
                for k in f.levels.indices { if let (v, n) = try? f.level(k) { #expect(
                    v.count == f.levels[k].vertices && n.allSatisfy { Int($0) < v.count },
                    "byte \(i)"
                ) } }
                // The near level comes last: who reads it reads all that is packed, and with it the check sum.
                if i >= stream, let (v, n) = try? f.level(0) { #expect(
                    v == sound.vertices && n == sound.indices,
                    "byte \(i)"
                ) }
            }
        }
    }

    /// `small` with another number in its head.
    private func with(_ number: UInt32,
                      at i: Int) throws
        -> Data
    {
        var d = try #require(Self.small); withUnsafeBytes(of: number.littleEndian) { d.replaceSubrange(
            i ..< i + 4,
            with: $0
        ) }; return d
    }

    /// 0xffff is no corner's number in 16 bits: 65,535 corners have the numbers up to 0xfffe.
    @Test func sixteenBitsAreEnoughForAllButTheirLastNumber() throws {
        for (corners, isNarrow) in [(65_535, true), (65_536, false)] {
            let f = try LandmarkFile(with(UInt32(corners), at: 84))
            #expect(f.levels[0].vertices == corners && f.isNarrow(0) == isNarrow && f.isNarrow(1) && !f.isNarrow(2))
        }
    }

    /// It says so in its head: the reader takes no memory for what it claims to hold.
    @Test func aFileThatClaimsTooMuchIsRefused() throws {
        let near = 84
        for (i, number) in [
            (near, UInt32(LandmarkFile.limit)),
            (near, .max),
            (near + 4, UInt32(LandmarkFile.limit) * 3),
            (near + 4, .max),
            (near + 12, .max),
            (80, .max)
        ] {
            #expect(throws: LandmarkFile.Failure.self, "\(number) at \(i)") { try LandmarkFile(with(number, at: i)) }
        }
        // More corners than there are, but not too many for the head: then the level is refused.
        #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(with(60_000, at: near)).level(0) }
    }

    @Test func modelsAndSurveyAreStretchedAlike() {
        let s = LandmarkFile.stretch(latitude: 46.9465), a = LocalFrame(CLLocationCoordinate2D(
            latitude: 46.9465,
            longitude: 7.4442
        ))
        // 100 m to the east and to the north on the ellipsoid, in degrees, in the map's metres.
        let e2 = 0.0066943799901413165, w = 1 - e2 * pow(sin(46.9465 * .pi / 180), 2), n = 6_378_137 / w.squareRoot(),
            m = 6_378_137 * (1 - e2) / (w * w.squareRoot())
        let p = a.metres(CLLocationCoordinate2D(
            latitude: 46.9465 + 100 / m * 180 / .pi,
            longitude: 7.4442 + 100 / (n * cos(46.9465 * .pi / 180)) * 180 / .pi
        ))
        #expect(abs(p.x - 100 * s.x) < 0.01 && abs(p.y - 100 * s.y) < 0.01)
    }
}
