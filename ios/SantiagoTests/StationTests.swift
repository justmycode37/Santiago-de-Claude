// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The stations: from their file to what the graphics chip gets. `ios/scripts/world-stations/look.sh` draws pictures with it.
@Suite struct StationTests {
    private static let environment = ProcessInfo.processInfo.environment
    private static var file: StationFile? {
        get throws {
            let url = environment["STATIONS"].map { URL(fileURLWithPath: $0) } ?? RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Stations/stations.bin")
            return FileManager.default.fileExists(atPath: url.path) ? try StationFile(Data(contentsOf: url)) : nil
        }
    }

    @Test func everyStationCanBeRead() throws {
        guard let file = try Self.file else { return }
        #expect(!file.rows.isEmpty && zip(file.own, file.own.dropFirst()).allSatisfy { $0.key < $1.key })
        for i in file.rows.indices {
            let p = try file.plan(i), r = file.rows[i]
            #expect((45.7...47.9).contains(r.place.latitude) && (5.9...10.6).contains(r.place.longitude))
            for t in p.tracks { #expect(t.line.count > 1 && (0.5...2).contains(t.gauge), "\(p.name)") }
            for q in p.platforms { #expect(q.rings.allSatisfy { $0.count > 2 } && !q.corners.isEmpty, "\(p.name)") }
        }
    }

    @Test func damagedOnesAreNoticed() throws {
        #expect(throws: StationFile.Failure.self) { try StationFile(Data("SST".utf8)) }
        #expect(throws: StationFile.Failure.self) { try StationFile(Data(repeating: 7, count: 400)) }
        guard let file = try Self.file, file.rows.count > 0 else { return }
        var r = StationReader(bytes: [200, 200, 200], step: 0.02)
        #expect(throws: StationFile.Failure.self) { try StationPlan(&r) }
        r = StationReader(bytes: [1, 65, 90], step: 0.02)
        #expect(throws: StationFile.Failure.self) { try StationPlan(&r) }
    }

    @Test func aStationHasLessFromAfar() {
        let far = StationDetail.reach, f = StationDetail.focal
        #expect(StationDetail.level(away: 100, focal: f, tight: 1, now: nil) == .near)
        #expect(StationDetail.level(away: far.middle + 10, focal: f, tight: 1, now: .near) == .near)
        #expect(StationDetail.level(away: far.middle + 10, focal: f, tight: 1, now: nil) == .middle)
        #expect(StationDetail.level(away: 2000, focal: f, tight: 1, now: nil) == .far)
        #expect(StationDetail.level(away: 9000, focal: f, tight: 1, now: .far) == nil)
        let many = [(away: 100.0, triangles: SIMD3<Int32>(400_000, 60_000, 4_000)), (away: 600, triangles: SIMD3(400_000, 60_000, 4_000))]
        #expect(StationDetail.tight(many, focal: f, now: 1) < 1)
    }

    /// `STATION_LOOK`: "name light|dark Station_name,zoom,pitch,bearing,metres east,metres north", one a line; into the folder `STATION_SHOTS`.
    @Test @MainActor func pictures() async throws {
        guard let list = Self.environment["STATION_LOOK"], let folder = Self.environment["STATION_SHOTS"], let file = try Self.file else { return }
        GroundDrawing.folder = RepoFiles.root.appending(path: "ios/Santiago/Resources/Data/Map")
        var places: [String: CLLocationCoordinate2D] = [:]
        for i in file.rows.indices { places[try file.plan(i).name.replacingOccurrences(of: " ", with: "_")] = file.rows[i].place }
        let feed = TileFeed(folder: FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Caches/santiago-stations/world"))
        let part = StationPart(file: file)
        let made = await WorldPicture(size: CGSize(width: 600, height: 600), scale: 2, feed: feed) {
            $0.add(LandPart()); $0.add(part); $0.add(BuildingPart(stations: nil)); $0.add(TreePart())
        }
        let p = try #require(made)
        for t in p.renderer.troubles { print("TROUBLE \(t.prefix(1500))") }
        for row in list.split(separator: "\n") {
            let w = row.split(separator: " ").map(String.init), q = w[2].split(separator: ",").map(String.init), n = q.dropFirst().map { Double($0) ?? 0 } + [0, 0]
            guard let at = places[q[0]] else { print("LOOK no station \(q[0])"); continue }
            p.renderer.context.look = w[1] == "dark" ? .dark : .light
            let camera = p.camera(at.latitude + n[4] / 111_200, at.longitude + n[3] / 76_000, n[0], n[1], n[2]), began = Date()
            var quiet = 0, last = -1, gpu: [Double] = []
            while quiet < 15, Date().timeIntervalSince(began) < 20 {
                let d = await p.draw(camera)
                #expect(d.error == nil)
                try await Task.sleep(for: .milliseconds(60))
                let c = feed.counts, now = c.disk + c.network + c.empty + part.numbers.standing * 1000 - part.numbers.coming
                quiet = now == last && c.disk + c.network > 0 && part.numbers.coming == 0 ? quiet + 1 : 0
                last = now
                gpu.append(d.gpu)
            }
            p.write("\(folder)/\(w[0]).png")
            print("LOOK \(w[0]) \(part.numbers) gpu \(gpu.suffix(20).min() ?? 0) \(feed.counts) \(Int(Date().timeIntervalSince(began))) s")
        }
    }
}
