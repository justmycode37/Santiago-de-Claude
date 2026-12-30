// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// Bridges to look at on the Mac, with the real land, houses and ground round them.
struct BridgeLookTests {
    private static let environment = ProcessInfo.processInfo.environment

    /// `BRIDGE_LOOK`: a file with "name light|dark latitude,longitude,zoom,tilt,direction", one a line; the pictures go into the folder `BRIDGE_SHOTS`. `BRIDGE_BARE`: without houses, stations and trees; if it is `trees`, only without those.
    @Test(.enabled(if: ProcessInfo.processInfo
            .environment["BRIDGE_LOOK"] != nil)) @MainActor func pictures() async throws
    {
        let list = try #require(Self.environment["BRIDGE_LOOK"])
        let folder = try #require(Self.environment["BRIDGE_SHOTS"])
        let resources = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources"),
            bare = Self.environment["BRIDGE_BARE"], isBare = bare != nil && bare != "trees"
        GroundDrawing.folder = resources.appending(path: "Data/Map")
        let feed = TileFeed(folder: URL.cachesDirectory.appending(path: "santiago-bridge-look/world"))
        let bridges = BridgePart {
            (try? Data(contentsOf: resources.appending(path: "Data/Map/bridges.bin"))).flatMap { BridgeFile($0) }
        }
        let stations =
            StationPart(file: {
                (try? Data(contentsOf: resources.appending(path: "Stations/stations.bin")))
                    .flatMap { try? StationFile($0) }
            })
        let made = await WorldPicture(size: CGSize(width: 500, height: 500), scale: 2, feed: feed) {
            $0.add(LandPart())
            $0.add(LandmarkPart { try? Data(contentsOf: resources.appending(path: "Landmarks/\($0)")) })
            $0.add(bridges)
            if !isBare { $0.add(stations); $0.add(BuildingPart()) }
            if bare == nil { $0.add(TreePart()) }
        }
        let p = try #require(made)
        for t in p.renderer.troubles { Issue.record("\(t.prefix(1500))") }
        for row in try String(contentsOfFile: list, encoding: .utf8).split(separator: "\n") where !row.hasPrefix("#") {
            let w = row.split(separator: " ").map(String.init), n = w[2].split(separator: ",").compactMap { Double($0) }
            guard n.count == 5 else { Issue.record("\(row)"); continue }
            p.renderer.context.look = w[1] == "dark" ? .dark : .light
            let camera = p.camera(n[0], n[1], n[2], n[3], n[4]), began = Date()
            var quiet = 0, last = -1, shown: Date?
            // (the finest land comes last, and without it the ends of the bridges hang in the air)
            while quiet < 25, Date().timeIntervalSince(shown ?? began) < (shown == nil ? 60 : 90) {
                let d = await p.draw(camera)
                #expect(d.error == nil)
                try await Task.sleep(for: .milliseconds(30))
                let c = feed.counts, now = c.disk + c.network + c.empty
                if shown == nil,
                   simd_distance(p.colour(CGPoint(x: 250, y: 250)), SIMD3(1, 0, 1)) > 0.1 { shown = Date() }
                quiet = shown != nil && now == last && p.renderer.context.ground?.isThere == true && !feed
                    .isBusy && bridges.numbers.making == 0 && (isBare || stations.numbers.coming == 0) ? quiet + 1 : 0
                last = now
            }
            p.write("\(folder)/\(w[0]).png")
            print(
                "LOOK \(w[0]) \(quiet < 25 ? "NOT ALL THERE " : "")\(bridges.numbers) calls \(p.renderer.context.calls) \(String(format: "%.1f", Date().timeIntervalSince(began))) s"
            )
        }
    }
}
