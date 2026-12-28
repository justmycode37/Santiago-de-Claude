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
        (
            try StationScriptPayload.decode(Station3D.Model.self, from: RepoFiles.data("data/stations3d/\(key).js")),
            try StationScriptPayload.decode(
                Station3D.Solid.self,
                from: RepoFiles.data("data/stations3d/\(key).solid.js")
            )
        )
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
}
