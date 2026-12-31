// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// The levels of a station on the map: which there are, what is left out for them, what they weigh (docs/world-levels.md).
@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) struct LevelTests {
    nonisolated static func model(_ key: String) throws -> (Station3D.Model, Station3D.Solid) {
        var model = try StationScriptPayload.decode(
            Station3D.Model.self,
            from: RepoFiles.data("data/stations3d/\(key).js")
        )
        let solid = try StationScriptPayload.decode(
            Station3D.Solid.self,
            from: RepoFiles.data("data/stations3d/\(key).solid.js")
        )
        // (as the loader gives it)
        model.solid = solid
        return (model, solid)
    }
    nonisolated static let resources = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources")
    nonisolated static var stations: StationFile? {
        (try? Data(contentsOf: resources.appending(path: "Stations/stations.bin"))).flatMap { try? StationFile($0) }
    }

    /// `LEVEL_LOOK`: a file with "name light|dark|photo latitude,longitude,zoom,pitch,bearing station level[>level@share]", one a line: the real places as the app draws them, into the folder `LEVEL_SHOTS`.
    nonisolated private static let look = (
        list: ProcessInfo.processInfo.environment["LEVEL_LOOK"],
        folder: ProcessInfo.processInfo.environment["LEVEL_SHOTS"]
    )
    @MainActor @Test(.enabled(
        if: look.list != nil && look.folder != nil,
        "no pictures are asked for"
    )) func pictures() async throws {
        let list = try #require(Self.look.list), folder = try #require(Self.look.folder)
        let resources = Self.resources
        GroundDrawing.folder = resources.appending(path: "Data/Map")
        let feed = TileFeed(folder: URL.cachesDirectory.appending(path: "santiago-levels/world")), part = LevelPart()
        let p = try #require(await WorldPicture(size: CGSize(width: 402, height: 640), scale: 2, feed: feed) { r in
            r.add(LandPart()); r.add(part); r
                .add(LandmarkPart { try? Data(contentsOf: resources.appending(path: "Landmarks/\($0)")) })
            r
                .add(BridgePart {
                    (try? Data(contentsOf: resources.appending(path: "Data/Map/bridges.bin")))
                        .flatMap { BridgeFile($0) }
                }); r.add(TunnelPart())
            r.add(StationPart(file: { Self.stations })); r.add(BuildingPart()); r.add(TreePart())
        })
        for t in p.renderer.troubles { print("TROUBLE \(t.prefix(3000))") }
        var made: [String: LevelScene] = [:]
        for row in try String(contentsOfFile: list, encoding: .utf8).split(separator: "\n") where !row.hasPrefix("#") {
            let w = row.split(separator: " ").map(String.init), n = w[2].split(separator: ",").compactMap { Double($0) }
            p.renderer.context.look = w[1] == "dark" ? .dark : .light
            let camera = p.camera(n[0], n[1], n[2], n[3], n[4]), began = Date()
            func rest() async throws -> Double {
                var quiet = 0, last = -1, gpu: [Double] = []
                let from = Date()
                while quiet < 25, Date().timeIntervalSince(from) < 120 {
                    let d = await p.draw(camera)
                    if let e = d.error { print("ERROR \(e)") }
                    gpu.append(d.gpu)
                    try await Task.sleep(for: .milliseconds(40))
                    let c = feed.counts, now = c.disk + c.network + c.empty
                    quiet = now == last && p.renderer.context.ground?.isThere == true && !feed.isBusy ? quiet + 1 : 0
                    last = now
                }
                return gpu.suffix(15).min() ?? 0
            }
            var numbers = ""
            if w.count > 4 {
                part.show(nil)
                numbers += String(format: "outside %.2f ms, ", try await rest() * 1000)
                if made[w[3]] == nil {
                    let heights = try #require(p.renderer.context.ground?.heights), m = try Self.model(w[3]), t = Date()
                    let s = try #require(LevelScene(m.0, m.1, stations: Self.stations, land: { heights($0) }))
                    made[w[3]] = s
                    print(
                        String(format: "MADE %@ in %.0f ms: street %.2f m, %d KB, %d x %d", w[3],
                               Date().timeIntervalSince(t) * 1000, s.sea, s.mesh.bytes / 1024,
                               s.mesh.floors[0].field.width,
                               s.mesh.floors[0].field.height),
                        s.mesh.floors
                            .map { "\($0.id): \($0.solid.count / 3) triangles, soil \($0.soil), under \($0.under)" }
                    )
                }
                let scene = made[w[3]]!, steps = w[4].split(separator: ">").map { $0.split(separator: "@") }
                part.stand(scene)
                for s in steps {
                    part.show(Double(s[0]).map { scene.floor(of: $0) })
                    if s.count > 1,
                       let to = Double(s[1]) { while part.share < to || part.share == 1 { await p.draw(camera) } }
                    else { numbers += String(
                        format: "inside %.2f ms ",
                        try await rest() * 1000
                    ) }
                }
            } else { part.stand(nil); _ = try await rest() }
            p.write("\(folder)/\(w[0]).png")
            print(
                "LOOK \(w[0]) \(numbers) \(part.numbers) calls \(p.renderer.context.calls) triangles \(p.renderer.context.triangles) \(Int(Date().timeIntervalSince(began))) s"
            )
        }
    }

    /// One looks into a pit: before the level its front side stands up to the land, in the land's own colour (here a red nothing else has), and the floor shines through it a little. Beyond its edge there is only the level.
    /// (Without that side nothing hides the floor, and the station floats over the land.)
    @MainActor @Test(arguments: [false, true]) func aLevelLiesInAPit(isDark: Bool) async throws {
        let s = try await LevelWordsTests.scene("zurich"), part = LevelPart(), floor = s.floor(of: -4),
            f = s.mesh.floors[floor]
        let made = await WorldPicture(
            size: CGSize(width: 402, height: 640),
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))
        ) { $0.add(RedLand(s.frame, height: s.sea)); $0.add(part) }
        let p = try #require(made), points = stride(from: 0, to: f.rings.points.count, by: 4).map { k in
            let v = f.rings.points[k ..< k + 4].map(Double.init); return (
                at: SIMD2(v[0], v[1]),
                inwards: SIMD2(v[2], v[3])
            )
        }
        #expect(p.renderer.troubles == [])
        p.renderer.context.look = isDark ? .dark : .light
        // (the south side of the largest place, seen from the south)
        let n = try #require(f.rings.sizes.indices.max { f.rings.sizes[$0] < f.rings.sizes[$1] }),
            first = f.rings.sizes[..<n].reduce(0) { $0 + Int($1) },
            ring = points[first ..< first + Int(f.rings.sizes[n])],
            front = ring.filter { $0.inwards.y > 0.9 }.map(\.at)
        let middle = s.frame.place(try #require(front.dropFirst(front.count / 2).first)),
            camera = p.camera(
                middle.latitude,
                middle.longitude,
                17,
                50
            )
        part.stand(s)
        part.show(floor)
        #expect(await p.rest(camera, isStill: true) { part.now == floor && part.share == 1 })
        let frame = try #require(p.renderer.frame)
        /// How much of the land's red there is, 1 on the land.
        func red(_ at: CGPoint) -> Double {
            let c = p.colour(at); return c.x - c.z
        }
        func on(_ q: SIMD2<Double>, _ z: Double) -> CGPoint? {
            frame.point(frame.metres(
                s.frame.place(q),
                height: s.sea + z
            ))
        }
        var land: [Double] = [], side: [Double] = [], beyond: [Double] = []
        for i in stride(from: 0, to: front.count, by: 4) {
            // (upright: what the front side shows from its foot to its edge)
            guard let foot = on(front[i], f.top), let edge = on(front[i], 0), edge.x > 20, foot.x > 20,
                  edge.x < 380, foot.x < 380, edge.y > 40, foot.y < 600, foot.y - edge.y > 20 else { continue }
            func along(_ t: Double) -> CGPoint {
                CGPoint(
                    x: foot.x + (edge.x - foot.x) * t,
                    y: foot.y + (edge.y - foot.y) * t
                )
            }
            land.append(red(along(-0.25)))
            side += [0.4, 0.7].map { red(along($0)) }
            beyond.append(red(along(1.3)))
        }
        try #require(land.count > 8, "\(land.count)")
        func mean(_ v: [Double]) -> Double {
            v.reduce(0, +) / Double(v.count)
        }
        let whole = mean(land)
        #expect(whole > 0.1 && land.allSatisfy { abs($0 - whole) < 0.03 }, "\(land)")
        #expect(side.allSatisfy { $0 > 0.55 * whole && $0 < 0.9 * whole }, "of \(whole): \(side)")
        #expect(beyond.allSatisfy { $0 < 0.1 * whole }, "\(beyond)")
    }
}

/// Flat red land that is left out over a level like the app's, and tells its colour as the ground's picture does.
private final class RedLand: WorldPart, WorldGround {
    private var plane: (any MTLRenderPipelineState)?, picture: (any MTLBuffer)?
    private let middle: LocalFrame, level: Double
    let heights: WorldHeights
    var isThere: Bool { true }
    var version: Int { 0 }

    init(_ middle: LocalFrame, height: Double) {
        (self.middle, level, heights) = (
            middle,
            height,
            WorldHeights { _ in height }
        )
    }
    func height(at p: CLLocationCoordinate2D) -> Double? {
        level
    }

    func build(_ gpu: WorldGPU) async throws {
        let l = try await gpu.library(Self.source)
        plane = try await gpu.pipeline(l, "redVertex", "redFragment")
        // (nothing but the colour there is where there is no picture)
        let bytes = MemoryLayout<GroundShader.Head>.stride + GroundPages
            .levels * (MemoryLayout<GroundShader.Level>.stride + GroundPages.window * GroundPages.window * 4)
        let b = try #require(gpu.device.makeBuffer(length: bytes, options: .storageModeShared))
        memset(b.contents(), 0, bytes)
        var head = GroundShader.Head()
        head.plain = SIMD4(0.8, 0.2, 0.2, 1)
        b.contents().copyMemory(from: &head, byteCount: MemoryLayout<GroundShader.Head>.size)
        picture = b
    }
    func bind(_ e: any MTLRenderCommandEncoder) {
        e.setFragmentBuffer(picture, offset: 0, index: 1)
    }
    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        false
    }
    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid, let plane else { return }
        var place = frame.place(middle, height: level)
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setRenderPipelineState(plane)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private static let source = """
    struct Out { float4 at [[position]]; float3 p; };
    vertex Out redVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& t [[buffer(2)]]) {
        float3 p = t.at(float3((float2(i & 1, i >> 1) * 2 - 1) * 3000, 0));
        return { clipOf(w, p), p };
    }
    fragment float4 redFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutAway(w, cut, in.at, in.p)) discard_fragment();
        return float4(hazed(w, float3(0.8, 0.2, 0.2) * (w.dark > 0 ? 1 : 0.978), in.p), 1);
    }
    """
}
