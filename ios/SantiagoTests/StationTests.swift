// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The stations: from their file to what the graphics chip gets. `ios/scripts/world-stations/look.sh` draws pictures with it.
@Suite(.serialized) struct StationTests {
    private static let environment = ProcessInfo.processInfo.environment
    private static var file: StationFile? {
        get throws {
            let url = environment["STATIONS"].map { URL(fileURLWithPath: $0) } ?? RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Stations/stations.bin")
            return FileManager.default.fileExists(atPath: url.path) ? try StationFile(Data(contentsOf: url)) : nil
        }
    }

    /// Those of trams, buses and boats.
    private static var stops: StationFile? { try? StationFile(Data(contentsOf: RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Stations/stops.bin"))) }

    @MainActor private static var feed: TileFeed { TileFeed(folder: URL.cachesDirectory.appending(path: "santiago-stations/world")) }

    @Test func everyStationCanBeRead() throws {
        let file = try #require(try Self.file)
        #expect(!file.rows.isEmpty && zip(file.own, file.own.dropFirst()).allSatisfy { $0.key < $1.key })
        for i in file.rows.indices {
            let p = try file.plan(i), r = file.rows[i]
            #expect((45.7...47.9).contains(r.place.latitude) && (5.9...10.6).contains(r.place.longitude))
            for t in p.tracks { #expect(t.line.count > 1 && (0.5...2).contains(t.gauge), "\(p.name)") }
            for q in p.platforms { #expect(q.rings.allSatisfy { $0.count > 2 } && !q.corners.isEmpty, "\(p.name)") }
        }
    }

    /// All stops of trams, buses and boats can be read, and lie on the land.
    @Test func stopsLieOnTheLand() throws {
        guard let file = Self.stops else { return }
        #expect(file.own.isEmpty && file.rows.count > 1000)
        var signs = 0, plates = 0
        for i in file.rows.indices {
            let p = try file.plan(i)
            #expect(p.laid(on: [], round: file.rows[i].frame) == nil && p.tracks.isEmpty)
            signs += p.things.count { $0.kind == .stop }
            plates += p.platforms.count
            for q in p.platforms { #expect(q.over < 1 && q.rings.allSatisfy { $0.count > 2 && $0.allSatisfy { abs($0.z - q.over) < 0.03 } }) }
        }
        #expect(signs > 20_000 && plates > 10_000)
    }

    @Test func damagedOnesAreNoticed() throws {
        #expect(throws: StationFile.Failure.self) { try StationFile(Data("SST".utf8)) }
        #expect(throws: StationFile.Failure.self) { try StationFile(Data(repeating: 7, count: 400)) }
        var r = StationReader(bytes: [200, 200, 200], step: 0.02)
        #expect(throws: StationFile.Failure.self) { try WorldStationPlan(&r) }
        r = StationReader(bytes: [1, 65, 90], step: 0.02)
        #expect(throws: StationFile.Failure.self) { try WorldStationPlan(&r) }
    }

    /// The journey's line and the vehicles lie on the rails, not on the land as it is drawn.
    @Test func theHeightOfARailIsKnown() throws {
        func track(_ line: [SIMD3<Float>]) -> WorldStationPlan.Track { .init(line: line, gauge: 1.435, onBridge: false, rack: false, funicular: false, inStreet: false, wires: [], fades: (false, false)) }
        let f = LocalFrame(CLLocationCoordinate2D(latitude: 46.949, longitude: 7.439))
        let r = StationRails([track([[-100, 0, 1], [0, 0, 1], [100, 0, 3]]), track([[-100, 4, 2], [100, 4, 2]])], frame: f, level: 540)
        func up(_ x: Double, _ y: Double) -> Double? { r.height(at: f.place(SIMD2(x, y))) }
        #expect(abs((up(-50, 0) ?? 0) - 541) < 0.01 && abs((up(50, 1) ?? 0) - 542) < 0.01)
        #expect(abs((up(50, 3) ?? 0) - 542) < 0.01, "the nearer of two")
        #expect(up(0, 2) == nil && up(0, 40) == nil && up(103, 0) == nil && up(9000, 0) == nil)
        guard let file = try Self.file else { return }
        for i in file.rows.indices.filter({ $0 % 100 == 0 }) {
            let plan = try file.plan(i), row = file.rows[i], all = StationRails(plan.tracks, frame: row.frame, level: row.level)
            for t in plan.tracks { for p in t.line where abs(p.x) < 4000 && abs(p.y) < 4000 { #expect(all.height(at: row.frame.place(SIMD2(Double(p.x), Double(p.y)))) != nil, "\(plan.name)") } }
        }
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

    /// On a map that lies flat a bridge is still above a station's tracks, which count as nearer to the eye than its deck does: else the middle of Zürich's Hardbrücke was gone while 3D was left.
    @Test(arguments: [false, true]) @MainActor func aBridgeStaysOverTheTracksOnAFlatMap(isDark: Bool) async throws {
        let file = try #require(try Self.file), stations = StationPart(file: { file }), bridges = BridgePart { .whole }
        let made = await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))) { $0.add(LandPart()); $0.add(bridges); $0.add(stations) }
        let p = try #require(made), camera = p.camera(47.3850, 8.5166, 17, WorldFrame.flat + 0.01) // (tilted no more the world is not drawn, unless it waits for the flat map)
        p.renderer.context.look = isDark ? .dark : .light
        #expect(await p.rest(camera, isStill: true) { bridges.numbers.squares > 0 && bridges.numbers.making == 0 && stations.numbers.standing > 0 && stations.numbers.coming == 0 })
        let f = try #require(p.renderer.frame), index = try #require(bridges.index), way = SIMD2(-0.6, -0.8)
        #expect(f.rise < 1e-5)
        // Everywhere on the road's deck where a track runs below it.
        var deck: [CGPoint] = [], track: [CGPoint] = []
        for x in stride(from: 40.0, to: 360, by: 4) { for y in stride(from: 200.0, to: 700, by: 4) {
            let at = CGPoint(x: x, y: y), r = f.ray(at), t = -f.eye.z / r.z, place = f.anchor.place(SIMD2(f.eye.x + r.x * t, f.eye.y + r.y * t))
            guard stations.rail(at: place) != nil else { continue }
            if index.carries(.roads, at: place, toward: way) != nil { deck.append(at) } else { track.append(at) }
        } }
        func grey(_ points: [CGPoint]) -> Double { p.colours(points).map(\.y).sorted()[points.count / 2] }
        #expect(deck.count > 20 && track.count > 200, "\(deck.count), \(track.count)")
        let (above, below) = (grey(deck), grey(track))
        #expect(abs(above - (isDark ? 0.22 : 0.93)) < 0.06 && abs(above - below) > 0.05, "deck \(above), tracks \(below)")
    }

    /// The Polybahn's bridge has its rails itself: the station's own track there, with the grey bridge under it, is a piece that goes when the landmark comes, and it is the only one.
    @Test func aLandmarksBridgeHasItsOwnRails() throws {
        let file = try #require(try Self.file), index = try LandmarkIndex(Data(contentsOf: RepoFiles.root.appendingPathComponent("ios/Santiago/Resources/Landmarks/landmarks.json")))
        let one = try #require(index.landmarks.first { $0.id == "polybahn" }), key = BuildingMesh.key(try #require(one.replaces.first)), rails = Double(try #require(one.rails))
        #expect(index.landmarks.filter { $0.rails != nil }.count == 1)
        var found = 0
        for (i, r) in file.rows.enumerated() where simd_length(r.frame.metres(one.origin)) < r.reach + rails {
            let plan = try file.plan(i), m = WorldStationMesh(plan, reach: Float(r.reach), carriers: StationPart.carriers(index.landmarks, r)), middle = SIMD2<Float>(r.frame.metres(one.origin))
            /// How far from the bridge's middle the corners of the track are, and of what holds it, at a level.
            func away(_ l: StationLevel, _ isThere: Bool) -> [Float] {
                m.pieces.filter { ($0.key == key) == isThere }.flatMap { m.indices[$0.spans[l.rawValue]] }.map { m.vertices[Int($0)] }
                    .filter { [.track, .bed, .rail, .bridge].map(\StationTone.rawValue).contains($0.tone) }.map { simd_distance(SIMD2(Float($0.x), Float($0.y)) * m.step, middle) }
            }
            guard plan.tracks.contains(where: { $0.onBridge && $0.line.contains { simd_distance(SIMD2($0.x, $0.y), middle) < Float(rails) } }) else { continue }
            found += 1
            for l in StationLevel.allCases {
                // (what stays ends where the landmark's rails do, and leaves no hole: the survey's bridge ends 0.4 m before that, and a track is 1.3 m to each side)
                let rest = away(l, false).min() ?? .infinity, gone = away(l, true)
                #expect(rest > Float(rails) - 0.8 && rest < Float(rails) + 1, "\(plan.name), \(l): \(rest) m")
                #expect(!gone.isEmpty && gone.allSatisfy { $0 < Float(rails) + 1 }, "\(plan.name), \(l)")
            }
        }
        #expect(found > 0)
    }

    /// `STATION_COST`: station names; how long a mesh takes, what a flight past the station costs in each frame.
    @Test @MainActor func whatItCosts() async throws {
        guard let list = Self.environment["STATION_COST"], let file = try Self.file else { return }
        let clock = ContinuousClock(), part = StationPart(file: { file }), letters = StationLetters()?.letters ?? [:]
        let p = try #require(await WorldPicture(size: CGSize(width: 402, height: 874), scale: 3, feed: Self.feed) { $0.add(LandPart()); $0.add(part) })
        for name in list.split(separator: ",") {
            guard let i = try file.rows.indices.first(where: { try file.plan($0).name == name }) else { print("COST no station \(name)"); continue }
            let r = file.rows[i]
            var mesh: WorldStationMesh?
            let took = try (0..<5).map { _ in try clock.measure { mesh = WorldStationMesh(try file.plan(i), reach: Float(r.reach), letters: letters) } }.min()!
            let m = try #require(mesh), context = p.renderer.context
            var times: [Double] = [], most = (triangles: 0, calls: 0), gpu: [Double] = []
            for k in 0..<200 {
                let c = p.camera(r.place.latitude, r.place.longitude, 16.2 + Double(k) / 200 * 3, 62, Double(k) * 1.5)
                gpu.append(await p.draw(c).gpu)
                if part.numbers.standing == 0 || k < 20 { try await Task.sleep(for: .milliseconds(60)); continue }
                guard let f = p.renderer.frame else { continue }
                times.append(Double(clock.measure { _ = part.prepare(f, context) }.components.attoseconds) / 1e15)
                most = (max(most.triangles, part.numbers.triangles), max(most.calls, part.numbers.calls))
            }
            times.sort(); gpu.sort()
            guard !times.isEmpty else { print("COST \(name): never there"); continue }
            print("COST \(name): mesh \(took), \(m.bytes / 1024) KB, triangles near \(m.triangles(.near)) middle \(m.triangles(.middle)) far \(m.triangles(.far)); in view at most \(most.triangles) triangles, \(most.calls) calls; prepare ms half \(times[times.count / 2]) 99 % \(times[times.count * 99 / 100]); gpu ms 99 % \(gpu[gpu.count * 99 / 100] * 1000)")
        }
    }

    /// `STATION_LOOK`: "name light|dark Station_name,zoom,pitch,bearing,metres east,metres north,metres it is panned there from the west (else it jumps)", one a line, or latitude/longitude for the name; into the folder `STATION_SHOTS`. `STATION_WITHOUT=trees` tells what is a tree.
    @Test @MainActor func pictures() async throws {
        guard let list = Self.environment["STATION_LOOK"], let folder = Self.environment["STATION_SHOTS"], let file = try Self.file else { return }
        let resources = RepoFiles.root.appending(path: "ios/Santiago/Resources")
        GroundDrawing.folder = RepoFiles.root.appending(path: "ios/Santiago/Resources/Data/Map")
        var places: [String: CLLocationCoordinate2D] = [:]
        for i in file.rows.indices { places[try file.plan(i).name.replacingOccurrences(of: " ", with: "_")] = file.rows[i].place }
        let feed = Self.feed
        let part = StationPart(file: { file }), few = Self.stops, stops = few.map { f in StationPart(file: { f }, apart: { [] }, onLand: true) }
        let made = await WorldPicture(size: CGSize(width: 600, height: 600), scale: 2, feed: feed) {
            $0.add(LandPart()); $0.add(LandmarkPart { try? Data(contentsOf: resources.appending(path: "Landmarks/\($0)")) }); $0.add(BridgePart { (try? Data(contentsOf: resources.appending(path: "Data/Map/bridges.bin"))).flatMap { BridgeFile($0) } }); $0.add(part); if let stops { $0.add(stops) }; $0.add(BuildingPart()); if Self.environment["STATION_WITHOUT"] != "trees" { $0.add(TreePart()) }
        }
        let p = try #require(made)
        for t in p.renderer.troubles { print("TROUBLE \(t.prefix(1500))") }
        for row in list.split(separator: "\n") {
            let w = row.split(separator: " ").map(String.init), q = w[2].split(separator: ",").map(String.init), n = q.dropFirst().map { Double($0) ?? 0 } + [0, 0]
            let degrees = q[0].split(separator: "/").compactMap { Double($0) }
            guard let at = places[q[0]] ?? (degrees.count == 2 ? CLLocationCoordinate2D(latitude: degrees[0], longitude: degrees[1]) : nil) else { print("LOOK no station \(q[0])"); continue }
            p.renderer.context.look = w[1] == "dark" ? .dark : .light
            let camera = p.camera(at.latitude + n[4] / 111_200, at.longitude + n[3] / 76_000, n[0], n[1], n[2]), began = Date()
            // (a pan at 400 m a second, over land that is only coming)
            if n.count > 7 { for i in 0..<Int(n[5] / 16) {
                let d = await p.draw(p.camera(at.latitude + n[4] / 111_200, at.longitude + (n[3] - n[5] + Double(i) * 16) / 76_000, n[0], n[1], n[2]))
                #expect(d.error == nil)
                try await Task.sleep(for: .milliseconds(40))
            } }
            var quiet = 0, last = -1, gpu: [Double] = [], shown: Date?
            // (on a busy Mac the land takes a while: the time counts from when there is something to see)
            while quiet < 40, Date().timeIntervalSince(shown ?? began) < (shown == nil ? 120 : 20) {
                let d = await p.draw(camera)
                #expect(d.error == nil)
                try await Task.sleep(for: .milliseconds(60))
                let c = feed.counts, now = c.disk + c.network + c.empty + part.numbers.standing * 1000 - part.numbers.coming
                if shown == nil, simd_distance(p.colour(CGPoint(x: 300, y: 300)), SIMD3(1, 0, 1)) > 0.1 { shown = Date() }
                quiet = shown != nil && now == last && p.renderer.context.ground?.isThere == true && part.numbers.coming + (stops?.numbers.coming ?? 0) == 0 && !feed.isBusy ? quiet + 1 : 0
                last = now
                gpu.append(d.gpu)
            }
            p.write("\(folder)/\(w[0]).png")
            if let stops, let few, let ground = p.renderer.context.ground {
                // Each is counted from the whole metre under its first corner: more off than that, it lies on land that is no longer there.
                var worst = 0.0
                for s in stops.up {
                    guard let c = try few.plan(s.row).platforms.first?.rings.first?.first, let h = ground.height(at: few.rows[s.row].frame.place(SIMD2(Double(c.x), Double(c.y)))) else { continue }
                    worst = max(worst, abs(h - s.level))
                }
                print("LOOK \(w[0]) \(stops.up.count) squares of stops up, at most \(worst) m from the land")
                #expect(worst < 1.5, "\(w[0])")
            }
            print("LOOK \(w[0]) \(part.numbers)\(stops.map { " stops \($0.numbers)" } ?? "") gpu \(gpu.suffix(20).min() ?? 0) \(feed.counts) \(Int(Date().timeIntervalSince(began))) s")
        }
    }
}
