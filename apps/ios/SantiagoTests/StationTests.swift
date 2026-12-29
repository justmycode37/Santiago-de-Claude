// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import os
import simd
import Testing
@testable import Santiago

/// The stations: from their file to what the graphics chip gets. `apps/ios/scripts/world-stations/look.sh` draws pictures with it.
@Suite(.serialized) struct StationTests {
    private static let environment = ProcessInfo.processInfo.environment
    private static var file: StationFile? {
        get throws {
            let url = environment["STATIONS"].map { URL(fileURLWithPath: $0) } ?? RepoFiles.root
                .appendingPathComponent("apps/ios/Santiago/Resources/Stations/stations.bin")
            return FileManager.default.fileExists(atPath: url.path) ? try StationFile(Data(contentsOf: url)) : nil
        }
    }

    /// Those of trams, buses and boats.
    private static var stops: StationFile? {
        try? StationFile(Data(contentsOf: RepoFiles.root
                .appendingPathComponent("apps/ios/Santiago/Resources/Stations/stops.bin")))
    }

    @MainActor private static var feed: TileFeed {
        TileFeed(folder: URL.cachesDirectory.appending(path: "santiago-stations/world"))
    }

    @Test func everyStationCanBeRead() throws {
        let file = try #require(try Self.file)
        #expect(!file.rows.isEmpty && zip(file.own, file.own.dropFirst()).allSatisfy { $0.key < $1.key })
        for i in file.rows.indices {
            let p = try file.plan(i), r = file.rows[i]
            #expect((45.7 ... 47.9).contains(r.place.latitude) && (5.9 ... 10.6).contains(r.place.longitude))
            for t in p.tracks { #expect(t.line.count > 1 && (0.5 ... 2).contains(t.gauge), "\(p.name)") }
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
            for q in p
                .platforms
            {
                #expect(q.over < 1 && q.rings
                    .allSatisfy { $0.count > 2 && $0.allSatisfy { abs($0.z - q.over) < 0.03 } })
            }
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
        func track(_ line: [SIMD3<Float>]) -> WorldStationPlan.Track {
            .init(
                line: line,
                gauge: 1.435,
                onBridge: false,
                rack: false,
                funicular: false,
                inStreet: false,
                wires: [],
                fades: (false, false)
            )
        }
        let f = LocalFrame(CLLocationCoordinate2D(latitude: 46.949, longitude: 7.439))
        let r = StationRails(
            [track([[-100, 0, 1], [0, 0, 1], [100, 0, 3]]), track([[-100, 4, 2], [100, 4, 2]])],
            frame: f,
            level: 540
        )
        func up(_ x: Double, _ y: Double) -> Double? {
            r.height(at: f.place(SIMD2(x, y)))
        }
        #expect(abs((up(-50, 0) ?? 0) - 541) < 0.01 && abs((up(50, 1) ?? 0) - 542) < 0.01)
        #expect(abs((up(50, 3) ?? 0) - 542) < 0.01, "the nearer of two")
        #expect(up(0, 2) == nil && up(0, 40) == nil && up(103, 0) == nil && up(9000, 0) == nil)
        guard let file = try Self.file else { return }
        for i in file.rows.indices.filter({ $0 % 100 == 0 }) {
            let plan = try file.plan(i), row = file.rows[i], all = StationRails(
                plan.tracks,
                frame: row.frame,
                level: row.level
            )
            for t in plan.tracks { for p in t.line where abs(p.x) < 4000 && abs(p.y) < 4000 { #expect(
                all.height(at: row.frame.place(SIMD2(Double(p.x), Double(p.y)))) != nil,
                "\(plan.name)"
            ) } }
        }
    }

    @Test func theFilmsRailsGoRoundWithoutCorners() {
        // A curve of 200 m radius with a point every 15 m.
        let on = (0 ..< 8).map { i in let a = Float(i) * 15 / 200; return SIMD3<Float>(
            200 * sin(a),
            200 * (1 - cos(a)),
            1
        ) }, line = WorldStationMesh.rounded(on)
        #expect(line.count > on.count * 2)
        #expect(on.allSatisfy { p in line.contains { simd_distance($0, p) < 1e-4 } })
        // (on the circle all along, but for the ends, where it cannot know how it goes on)
        #expect(line.dropFirst(3).dropLast(3).allSatisfy { abs(simd_distance($0, SIMD3(0, 200, 1)) - 200) < 0.02 })
        // A real corner stays one.
        let bent: [SIMD3<Float>] = [[0, 0, 0], [20, 0, 0], [20, 20, 0]]
        #expect(WorldStationMesh.rounded(bent).allSatisfy { min(abs($0.y), abs($0.x - 20)) < 1e-3 })
        // Measured a few centimetres beside it, with corners near and far from each other, it still goes round evenly, and no piece turns by more than one sees.
        var s: Float = 0
        let rough = (0 ..< 30).map { i in s += [4, 8, 2, 6][i % 4]; let a = s / 200, r: Float = 200 + [
            0.02,
            -0.02,
            0.01,
            0,
            -0.01
        ][i % 5]; return SIMD3<Float>(r * sin(a), 200 - r * cos(a), 1) }, round = WorldStationMesh.rounded(rough)
        #expect(round.dropFirst(20).dropLast(20).allSatisfy { abs(simd_distance($0, SIMD3(0, 200, 1)) - 200) < 0.015 })
        let ways = zip(round.dropFirst(), round).map { simd_normalize($0 - $1) }.dropFirst(20).dropLast(20)
        #expect(zip(ways.dropFirst(), ways).allSatisfy { simd_distance($0, $1) < 0.007 })
    }

    /// In the tour's film a platform's white line goes softly round a corner of its edge, inwards or outwards; the ribbon it is on neither hangs over the edge there nor leaves a gap.
    @Test(arguments: [Float(1.4), -1.4]) func theFilmsWhiteLineStaysOnThePlatform(bend: Float) throws {
        let ring: [SIMD3<Float>] = [[-40, 0, 0.55], [0, bend, 0.55], [40, 0, 0.55], [40, 9, 0.55], [-40, 9, 0.55]]
        var plan = WorldStationPlan()
        plan.platforms = [.init(
            rings: [ring],
            corners: [0, 1, 4, 1, 2, 3, 1, 3, 4],
            kerbs: [true, true, false, false, false],
            over: 0.55,
            deep: 1
        )]
        // (a stop in a street, without rails, has its line nearer to the edge)
        plan.tracks = [.init(
            line: [[-40, -1.7, 0], [40, -1.7, 0]],
            gauge: 1.435,
            onBridge: false,
            rack: false,
            funicular: false,
            inStreet: false,
            wires: [],
            fades: (false, false)
        )]
        let mesh = WorldStationMesh(plan, reach: 100, isFilm: true)
        func edge(_ x: Float) -> Float {
            bend * (1 - abs(x) / 40)
        }
        let line = mesh.vertices.filter { $0.tone == StationTone.kerb.rawValue }.map { (
            x: Float($0.x) * mesh.step,
            y: Float($0.y) * mesh.step,
            v: Float($0.v) / 512
        ) }
        try #require(line.count > 12)
        #expect(line.allSatisfy { $0.y > edge($0.x) - 0.04 })
        #expect(line.filter { $0.v < 0.01 }.allSatisfy { abs($0.y - edge($0.x)) < 0.04 })
        // (and at the corner the line itself is no longer where the edge is)
        let inner = try #require(line.filter { $0.v > 1.1 }.min { abs($0.x) < abs($1.x) })
        #expect(abs(abs(inner.y - edge(inner.x) - 1.15) - 0.2) < 0.1, "\(inner)")
    }

    /// Both faces of a clock show the time as whoever stands before them reads it, 10:08: they were mirrored, ten to two.
    @Test(arguments: [Float(0), 0.7, 3.9], [Float(-1), 1]) func aClockGoesClockwiseOnBothSides(
        turn: Float,
        side: Float
    ) throws {
        var plan = WorldStationPlan()
        plan.things = [.init(kind: .clock, at: .zero, turn: turn, text: "", size: 0)]
        let mesh = WorldStationMesh(plan, reach: 100)
        let front = SIMD3<Float>(cos(turn), sin(turn), 0) * side, right = simd_cross(SIMD3<Float>(0, 0, 1), front)
        // What is dark on this side: to the right of the middle and above it, four corners each.
        var ink: [SIMD2<Float>] = []
        for v in mesh.vertices where v.tone == StationTone.ink.rawValue {
            let p = SIMD3<Float>(Float(v.x), Float(v.y), Float(v.z)) * mesh.step - SIMD3<Float>(0, 0, 3.35)
            if simd_dot(p, front) > 0 { ink.append(SIMD2<Float>(simd_dot(p, right), p.z)) }
        }
        // A hand begins at the middle, a mark does not.
        var hands: [SIMD2<Float>] = []
        for i in stride(from: 0, to: ink.count - 3, by: 4) {
            let ends = ink[i ..< i + 4].filter { simd_length($0) > 0.1 }
            if ends.count == 2 { hands.append((ends[0] + ends[1]) / 2) }
        }
        try #require(hands.count == 2)
        hands.sort { simd_length($0) < simd_length($1) }
        let degrees = hands.map { (v: SIMD2<Float>) -> Float in
            let a = atan2(v.x, v.y) * 180 / Float.pi
            return a < 0 ? a + 360 : a
        }
        #expect(abs(degrees[0] - 304) < 8 && abs(degrees[1] - 48) < 8, "\(degrees)")
    }

    @Test func aStationHasLessFromAfar() {
        let far = StationDetail.reach, f = StationDetail.focal
        #expect(StationDetail.level(away: 100, focal: f, tight: 1, now: nil) == .near)
        #expect(StationDetail.level(away: far.middle + 10, focal: f, tight: 1, now: .near) == .near)
        #expect(StationDetail.level(away: far.middle + 10, focal: f, tight: 1, now: nil) == .middle)
        #expect(StationDetail.level(away: 2000, focal: f, tight: 1, now: nil) == .far)
        #expect(StationDetail.level(away: 9000, focal: f, tight: 1, now: .far) == nil)
        let many = [
            (away: 100.0, triangles: SIMD3<Int32>(400_000, 60_000, 4_000)),
            (away: 600, triangles: SIMD3(400_000, 60_000, 4_000))
        ]
        #expect(StationDetail.tight(many, focal: f, now: 1) < 1)
    }

    /// On a map that lies flat a bridge is still above a station's tracks, which count as nearer to the eye than its deck does: else the middle of Zürich's Hardbrücke was gone while 3D was left.
    @Test(arguments: [false, true]) @MainActor func aBridgeStaysOverTheTracksOnAFlatMap(isDark: Bool) async throws {
        let file = try #require(try Self.file), stations = StationPart(file: { file }), bridges = BridgePart { .whole }
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world"))) { $0.add(LandPart()); $0.add(bridges); $0.add(stations) }
        let p = try #require(made),
            camera = p
            .camera(47.3850, 8.5166, 17,
                    WorldFrame.flat + 0.01) // (tilted no more the world is not drawn, unless it waits for the flat map)
        p.renderer.context.look = isDark ? .dark : .light
        // (its parts can all be there before the land is fine enough for the world to be shown: until then the picture is empty)
        #expect(await p
            .rest(camera, isStill: true) {
                p.renderer.blend == 1 && bridges.numbers.squares > 0 && bridges.numbers.making == 0 && stations.numbers
                    .standing > 0 && stations.numbers.coming == 0
            })
        let f = try #require(p.renderer.frame), index = try #require(bridges.index), way = SIMD2(-0.6, -0.8)
        #expect(f.rise < 1e-5)
        // Everywhere on the road's deck where a track runs below it.
        var deck: [CGPoint] = [], track: [CGPoint] = []
        for x in stride(from: 40.0, to: 360, by: 4) { for y in stride(from: 200.0, to: 700, by: 4) {
            let at = CGPoint(x: x, y: y), r = f.ray(at), t = -f.eye.z / r.z, place = f.anchor.place(SIMD2(
                f.eye.x + r.x * t,
                f.eye.y + r.y * t
            ))
            guard stations.rail(at: place) != nil else { continue }
            if index.carries(.roads, at: place, toward: way) != nil { deck.append(at) } else { track.append(at) }
        } }
        func grey(_ points: [CGPoint]) -> Double {
            p.colours(points).map(\.y).sorted()[points.count / 2]
        }
        #expect(deck.count > 20 && track.count > 200, "\(deck.count), \(track.count)")
        let (above, below) = (grey(deck), grey(track))
        #expect(
            abs(above - (isDark ? 0.22 : 0.93)) < 0.06 && abs(above - below) > 0.05,
            "deck \(above), tracks \(below)"
        )
    }

    /// A track goes on behind a piece of less than 3 m between two switches: up to the Gotthard's front, and in the yards.
    @Test(arguments: [
        ("Göschenen", 46.662854, 8.588810),
        ("Thayngen", 47.745572, 8.706563),
        ("Burgdorf", 47.060621, 7.624882),
        ("Poschiavo", 46.325723, 10.054427)
    ])
    func tracksGoOnBehindAShortPiece(_ name: String, _ latitude: Double, _ longitude: Double) throws {
        let file = try #require(try Self.file), at = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        let row = try file.rows.indices.first { try hypot(
            file.rows[$0].place.latitude - latitude,
            file.rows[$0].place.longitude - longitude
        ) < 0.02 && file.plan($0).name == name }, i = try #require(row)
        #expect(
            StationRails(try file.plan(i).tracks, frame: file.rows[i].frame, level: file.rows[i].level)
                .height(at: at) != nil,
            "\(name): there is no rail"
        )
    }

    /// Bern's Baldachin stands on the square, beside all platforms: it stays also where only the square is in view, whichever way one looks.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func theRoofOnTheSquareStaysWithoutAPlatformInView() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device)),
            file = try #require(try Self.file), part = StationPart(file: { file })
        let feed = TileFeed(
            folder: FileManager.default.temporaryDirectory.appending(path: "no-world"),
            fetch: { _ in (Data(), 404) }
        ), ctx = WorldContext(gpu: gpu, feed: feed)
        try await part.build(gpu)
        let square = CLLocationCoordinate2D(latitude: 46.94770, longitude: 7.44037), anchor = LocalFrame(square)
        var time = 10.0
        func look(_ zoom: Double, _ pitch: Double, _ bearing: Double) {
            time += 0.2
            _ = part.prepare(
                WorldFrame(MapCamera(
                    middle: square,
                    zoom: zoom,
                    pitch: pitch,
                    bearing: bearing,
                    size: CGSize(width: 402, height: 874)
                ), anchor: anchor, shift: 540, rise: 1, scale: 3, time: time),
                ctx
            )
        }
        repeat { look(18, 45, 0); try await Self.allHaveCome(part); look(18, 45, 0) } while part.numbers.coming > 0
        var alone = 0
        for (zoom, pitch) in [(18.0, 60.0), (19, 45), (19.5, 0), (20, 60)] { for bearing in stride(
            from: 0.0,
            to: 360,
            by: 30
        ) {
            look(zoom, pitch, bearing)
            let n = part.numbers
            #expect(n.roofs > 0, "zoom \(zoom), tilted by \(pitch), towards \(bearing): the roof is gone")
            if n.pieces == 0 { alone += 1 }
        } }
        #expect(alone > 0, "no platform is in view somewhere")
        feed.rest()
    }

    /// The Polybahn's bridge has its rails itself: the station's own track there, with the grey bridge under it, is a piece that goes when the landmark comes, and it is the only one.
    @Test func aLandmarksBridgeHasItsOwnRails() throws {
        let file = try #require(try Self.file),
            index =
            try LandmarkIndex(Data(contentsOf: RepoFiles.root
                    .appendingPathComponent("apps/ios/Santiago/Resources/Landmarks/landmarks.json")))
        let one = try #require(index.landmarks.first { $0.id == "polybahn" }),
            key = BuildingMesh.key(try #require(one.replaces.first)), rails = Double(try #require(one.rails))
        #expect(index.landmarks.filter { $0.rails != nil }.count == 1)
        var found = 0
        for (i, r) in file.rows.enumerated() where simd_length(r.frame.metres(one.origin)) < r.reach + rails {
            let plan = try file.plan(i), m = WorldStationMesh(
                plan,
                reach: Float(r.reach),
                carriers: StationPart.carriers(index.landmarks, r)
            ), middle = SIMD2<Float>(r.frame.metres(one.origin))
            /// How far from the bridge's middle the corners of the track are, and of what holds it, at a level.
            func away(_ l: StationLevel, _ isThere: Bool) -> [Float] {
                m.pieces.filter { ($0.key == key) == isThere }.flatMap { m.indices[$0.spans[l.rawValue]] }
                    .map { m.vertices[Int($0)] }
                    .filter { [.track, .bed, .rail, .bridge].map(\StationTone.rawValue).contains($0.tone) }
                    .map { simd_distance(
                        SIMD2(Float($0.x), Float($0.y)) * m.step,
                        middle
                    ) }
            }
            guard plan.tracks.contains(where: { $0.onBridge && $0.line.contains { simd_distance(
                SIMD2($0.x, $0.y),
                middle
            ) < Float(rails) } }) else { continue }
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

    /// Until what is being made is there, however long a busy Mac takes for it: each one comes to its end by itself, and only a new frame begins others.
    @MainActor private static func allHaveCome(_ part: StationPart) async throws {
        while part.numbers.coming > 0 { try await Task.sleep(for: .milliseconds(1)) }
    }

    /// Free `coming` slots fill in parallel (`3`), in-view stations launch strictly before behind-camera ones, completion continues immediately without waiting 0.1 s, and behind-camera stations are deferred rather than skipped.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func stationsFillAllSlotsInViewFirstAndContinueWithoutWaiting() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let file = try #require(try Self.file)
        let folder = FileManager.default.temporaryDirectory.appending(path: "station-c1-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        let part = StationPart(file: { file })
        try await part.build(gpu)

        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let cam = MapCamera(middle: zurich, zoom: 14.8, pitch: 60, bearing: 180, size: CGSize(width: 874, height: 402))
        func frame(_ time: Double) -> WorldFrame {
            WorldFrame(
                cam,
                anchor: LocalFrame(zurich),
                shift: 408,
                rise: 1,
                scale: 3,
                time: time
            )
        }
        let f0 = frame(10.0)
        let most = StationDetail.reach.none * min(1.5, f0.focal / StationDetail.focal)
        let ex = f0.anchor.x + f0.eye.x * f0.anchor.metre, ey = f0.anchor.y - f0.eye.y * f0.anchor.metre
        var inView: Set<Int> = [], behind: Set<Int> = [], nearBehind: Set<Int> = []
        for (i, r) in file.rows.enumerated() {
            let flat = simd_length(SIMD2(r.frame.x - ex, r.frame.y - ey) / f0.anchor.metre) - r.reach
            guard flat < most else { continue }
            let up = f0.up(r.level) - f0.eye.z, away = (max(0, flat) * max(0, flat) + up * up).squareRoot()
            guard away < most else { continue }
            let c = SIMD2(r.frame.x - f0.anchor.x, f0.anchor.y - r.frame.y) / f0.anchor.metre
            let seen = f0.sees(
                low: SIMD3(c.x - r.reach, c.y - r.reach, f0.up(r.level + r.low)),
                high: SIMD3(c.x + r.reach, c.y + r.reach, f0.up(r.level + r.high))
            )
            if seen { inView.insert(i) } else { behind.insert(i); if away < most * 0.85 { nearBehind.insert(i) } }
        }
        let expected = inView.count + behind.count
        #expect(
            inView.count >= 4 && !nearBehind.isEmpty,
            "need >= 4 in-view and >= 1 behind station (inView=\(inView.count), behind=\(behind.count))"
        )

        // Frame 0: must fill all 3 coming slots immediately.
        _ = part.prepare(f0, ctx)
        #expect(
            part.numbers.coming == 3,
            "must fill all 3 free coming slots on the first frame (got \(part.numbers.coming))"
        )

        // Let the first 3 tasks finish, then call prepare only 0.001 s later (< 0.1 s throttle).
        try await Self.allHaveCome(part)
        _ = part.prepare(frame(10.001), ctx)
        let firstUp = Set(part.up.map(\.row))
        #expect(
            firstUp.count == 3 && firstUp.isSubset(of: inView),
            "first 3 stations must all be in-view before behind-camera ones (first=\(firstUp), inView=\(inView))"
        )
        #expect(
            part.numbers.coming == min(3, expected - 3),
            "must immediately launch next batch without waiting 0.1 s (coming=\(part.numbers.coming))"
        )

        // Drain all remaining stations while keeping frame time strictly within < 0.09 s of frame 0 (never tripping 0.1 s).
        // (a frame that begins none while none is on its way: no more will come)
        var step = 2
        while true {
            if part.numbers.coming < 3 {
                let t = 10.0 + min(0.08, Double(step) * 0.0005)
                step += 1
                _ = part.prepare(frame(t), ctx)
                if part.numbers.coming == 0 { break }
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        _ = part.prepare(frame(10.085), ctx)
        let finalUp = Set(part.up.map(\.row))
        #expect(
            part.numbers.standing == expected && part.numbers.coming == 0,
            "all \(expected) stations in reach must finish within < 0.1 s of frame time (standing=\(part.numbers.standing), coming=\(part.numbers.coming))"
        )
        #expect(
            nearBehind.isSubset(of: finalUp),
            "behind-camera stations must be deferred, not skipped (missing=\(nearBehind.subtracting(finalUp)))"
        )
        feed.rest()
    }

    /// `StationPart` subtracts the known sizes of in-flight (`coming`) stations from `room` so concurrent launches cannot exceed `limit` and trigger a `full` stall.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func stationsSubtractInFlightSizesFromRoomBudget() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), gpu = try #require(WorldGPU(device))
        let file = try #require(try Self.file)
        let folder = FileManager.default.temporaryDirectory.appending(path: "station-room-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = TileFeed(folder: folder, fetch: { _ in (Data(), 404) })
        let ctx = WorldContext(gpu: gpu, feed: feed)
        ctx.lean = true
        let part = StationPart(file: { file })
        try await part.build(gpu)

        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
        let anchor = LocalFrame(zurich)
        let cam = MapCamera(middle: zurich, zoom: 16.0, pitch: 60, bearing: 180, size: CGSize(width: 402, height: 874))
        func frame(_ time: Double) -> WorldFrame {
            WorldFrame(
                cam,
                anchor: anchor,
                shift: 408,
                rise: 1,
                scale: 3,
                time: time
            )
        }
        let nearestRow = try #require(file.rows.indices.min {
            simd_length(SIMD2(file.rows[$0].frame.x - anchor.x, file.rows[$0].frame.y - anchor.y)) <
                simd_length(SIMD2(file.rows[$1].frame.x - anchor.x, file.rows[$1].frame.y - anchor.y))
        })

        // 1. Warm up every station in reach so `sizes` records every row's exact byte size, capturing the nearest (Zürich HB) station's exact byte size first.
        let gate = OSAllocatedUnfairLock(initialState: (
            active: true,
            allowed: Set<Int>([nearestRow]),
            begun: Set<Int>()
        ))
        part.beforeMake = { row in
            gate.withLock { _ = $0.begun.insert(row) }
            while gate.withLock({ $0.active && !$0.allowed.contains(row) }) {
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        _ = part.prepare(frame(1.0), ctx)
        // (the others are held: the first that is no longer on its way is the nearest)
        let begun = part.numbers.coming
        while gate.withLock({ $0.begun.count }) < begun { try await Task.sleep(for: .milliseconds(1)) }
        try #require(gate.withLock { $0.begun.contains(nearestRow) })
        while part.numbers.coming == begun { try await Task.sleep(for: .milliseconds(1)) }
        let firstSize = part.bytes
        #expect(firstSize > 100_000, "Zürich HB must be a large station (got \(firstSize))")

        // Release the remaining stations in reach at full speed so every station in reach populates `sizes`.
        gate.withLock { $0.active = false }
        var t = 1.2
        repeat {
            try await Self.allHaveCome(part)
            _ = part.prepare(frame(t), ctx)
            t += 0.15
        } while part.numbers.coming > 0
        #expect(
            part.numbers.standing >= 2 && part.numbers.coming == 0,
            "all stations in reach must finish warm-up (standing=\(part.numbers.standing), coming=\(part.numbers.coming))"
        )

        // Clear standing (`bytes == 0`) while keeping cached `sizes`.
        ctx.isSeen = false
        part.shrink()
        #expect(part.numbers.standing == 0 && part.bytes == 0)

        // Cap `limit` at `firstSize + 1`: Zürich HB (nearest, largest) fits alone (`room = 1` byte left), while every neighbor station is smaller than `firstSize` (so without subtracting in-flight `coming` sizes, Frame B sees `room = firstSize + 1` and launches 2 more stations!).
        part.memoryLimit = firstSize + 1
        gate.withLock { $0.active = true; $0.allowed = [] }

        // Frame A: launches only `firstRow` (`coming == 1`, held in flight by `beforeMake`).
        _ = part.prepare(frame(t + 1.0), ctx)
        #expect(
            part.numbers.coming == 1,
            "first frame must launch only 1 station under tight limit (got \(part.numbers.coming), limit=\(part.memoryLimit ?? 0))"
        )

        // Frame B (0.2 s later after a 10 m pan so `choose()` runs while `firstRow` is STILL in `coming` and `bytes == 0`): must subtract in-flight `sizes` from `room` and NOT launch a second station.
        let panned = MapCamera(
            middle: CLLocationCoordinate2D(latitude: zurich.latitude + 0.0001, longitude: zurich.longitude),
            zoom: 16.0,
            pitch: 60,
            bearing: 180,
            size: CGSize(width: 402, height: 874)
        )
        _ = part.prepare(WorldFrame(panned, anchor: anchor, shift: 408, rise: 1, scale: 3, time: t + 1.2), ctx)
        #expect(
            part.numbers.coming == 1,
            "must subtract in-flight coming sizes from room so a second station cannot launch and overflow limit (got coming=\(part.numbers.coming))"
        )

        // Release `firstRow`: finishes cleanly within `memoryLimit` without hitting `full` or discarding work.
        gate.withLock { $0.active = false }
        try await Self.allHaveCome(part)
        #expect(part.numbers.standing == 1 && part.bytes == firstSize)
        feed.rest()
    }

    /// `STATION_COST`: station names; how long a mesh takes, what a flight past the station costs in each frame.
    @Test @MainActor func whatItCosts() async throws {
        guard let list = Self.environment["STATION_COST"], let file = try Self.file else { return }
        let clock = ContinuousClock(), part = StationPart(file: { file }), letters = StationLetters()?.letters ?? [:]
        let p =
            try #require(await WorldPicture(size: CGSize(width: 402, height: 874), scale: 3, feed: Self.feed) {
                $0.add(LandPart()); $0.add(part)
            })
        for name in list.split(separator: ",") {
            guard let i = try file.rows.indices.first(where: { try file.plan($0).name == name })
            else { print("COST no station \(name)"); continue }
            let r = file.rows[i]
            var mesh: WorldStationMesh?
            let took = try (0 ..< 5).map { _ in try clock.measure { mesh = WorldStationMesh(
                try file.plan(i),
                reach: Float(r.reach),
                letters: letters
            ) } }.min()!
            let m = try #require(mesh), context = p.renderer.context
            var times: [Double] = [], most = (triangles: 0, calls: 0), gpu: [Double] = []
            for k in 0 ..< 200 {
                let c = p.camera(r.place.latitude, r.place.longitude, 16.2 + Double(k) / 200 * 3, 62, Double(k) * 1.5)
                gpu.append(await p.draw(c).gpu)
                if part.numbers.standing == 0 || k < 20 { try await Task.sleep(for: .milliseconds(60)); continue }
                guard let f = p.renderer.frame else { continue }
                times.append(Double(clock.measure { _ = part.prepare(f, context) }.components.attoseconds) / 1e15)
                most = (max(most.triangles, part.numbers.triangles), max(most.calls, part.numbers.calls))
            }
            times.sort(); gpu.sort()
            guard !times.isEmpty else { print("COST \(name): never there"); continue }
            print(
                "COST \(name): mesh \(took), \(m.bytes / 1024) KB, triangles near \(m.triangles(.near)) middle \(m.triangles(.middle)) far \(m.triangles(.far)); in view at most \(most.triangles) triangles, \(most.calls) calls; prepare ms half \(times[times.count / 2]) 99 % \(times[times.count * 99 / 100]); gpu ms 99 % \(gpu[gpu.count * 99 / 100] * 1000)"
            )
        }
    }

    /// On a map that stands still a stop is there also where the middle of its square lies far outside the picture: the land is fine only where it is seen. (Luzern Bahnhofquai: the platform under the picture's middle was missing for good.)
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func aStopIsThereWhereverTheMiddleOfItsSquareLies() async throws {
        let file = try #require(Self.stops), at = CLLocationCoordinate2D(latitude: 47.051514, longitude: 8.310127),
            size = CGSize(
                width: 402,
                height: 874
            )
        let folder = FileManager.default.temporaryDirectory.appending(path: "stop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        // (what the app brings along of the land is 90 m off, all that is finer is right)
        let coarse = LandTests.tile(2, low: 400, high: 600) { _, _ in 524 }, fine = LandTests.tile(
            2,
            low: 400,
            high: 600
        ) { _, _ in 434 }
        let feed = TileFeed(folder: folder, fetch: { url in
            guard url.path.hasSuffix(".terrain") else { return (Data(), 404) }
            return (Int(url.path.split(separator: "/").suffix(3).first ?? "") ?? 0 > 9 ? fine : coarse, 200)
        })
        let land = LandPart(), part = StationPart(file: { file }, apart: { [] }, onLand: true)
        let p = try #require(await WorldPicture(size: size, feed: feed) { $0.add(land); $0.add(part) })
        p.renderer.context.isSeen = true
        var all = 0
        for (zoom, pitch, bearing) in [(20.0, 45.0, 0.0), (20, 45, 180), (19, 60, 90), (18, 30, 270)] {
            let camera = p.camera(at.latitude, at.longitude, zoom, pitch, bearing), frame = WorldFrame(
                camera,
                anchor: LocalFrame(at),
                shift: 434,
                rise: 1
            )
            var still = 0
            let until = ContinuousClock.now + .seconds(60)
            while still < 80, ContinuousClock.now < until {
                p.prepare(camera)
                try await Task.sleep(for: .milliseconds(10))
                still = feed.isBusy || land.store.isBusy || part.numbers.coming > 0 ? 0 : still + 1
            }
            #expect(still == 80, "it comes to rest")
            #expect(
                part.numbers.pieces > 0,
                "zoom \(zoom), tilted by \(pitch), towards \(bearing): no platform is drawn"
            )
            // Every square with a platform that has a corner in the picture.
            for (i, r) in file.rows.enumerated() where simd_length(r.frame.metres(at)) < r.reach + 300 {
                let isSeen = try file.plan(i).platforms.contains { $0.rings.contains { $0.contains { c in
                    guard let q = frame
                        .point(frame.metres(r.frame.place(SIMD2(Double(c.x), Double(c.y))), height: 434))
                    else { return false }
                    return q.x > 0 && q.y > 0 && q.x < size.width && q.y < size.height
                } } }
                guard isSeen else { continue }
                all += 1
                let level = part.up.first { $0.row == i }?.level
                #expect(
                    level.map { abs($0 - 434) < 1.5 } ?? false,
                    "zoom \(zoom), tilted by \(pitch), towards \(bearing): square \(i) at \(level ?? .nan) m"
                )
            }
        }
        #expect(all >= 4, "there are stops in the pictures")
        feed.rest()
    }

    /// While finer land is on its way, the land of each stop's square that is not known well enough yet is gone through once, not ten times a second while the map moves.
    @Test(.enabled(
        if: MTLCreateSystemDefaultDevice() != nil,
        "there is no graphics chip"
    )) @MainActor func theLandOfAStopIsGoneThroughOnce() async throws {
        let file = try #require(Self.stops), at = CLLocationCoordinate2D(latitude: 47.051514, longitude: 8.310127),
            folder = FileManager.default.temporaryDirectory.appending(path: "stop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let coarse = LandTests.tile(2, low: 400, high: 600) { _, _ in 434 }
        let feed = TileFeed(folder: folder, fetch: { url in
            guard url.path.hasSuffix(".terrain") else { return (Data(), 404) }
            if Int(url.path.split(separator: "/").suffix(3).first ?? "") ?? 0 >
                9 { try await Task.sleep(for: .seconds(600)) }
            return (coarse, 200)
        })
        let land = LandPart(), part = StationPart(file: { file }, apart: { [] }, onLand: true)
        let p = try #require(await WorldPicture(feed: feed) { $0.add(land); $0.add(part) })
        p.renderer.context.isSeen = true
        func move(_ steps: Range<Int>) async throws {
            for i in steps { p.prepare(p.camera(
                at.latitude + Double(i) * 3 / 111_200,
                at.longitude,
                18,
                45
            )); try await Task.sleep(for: .milliseconds(115)) }
        }
        try await move(0 ..< 20)
        let news = land.store.news, before = part.looks,
            near = file.rows.filter { simd_length($0.frame.metres(at)) < $0.reach + 1500 }.count
        #expect(
            before > 0 && part.up.isEmpty && near > 3,
            "\(before) looks, \(part.up.count) stops there, \(near) near by"
        )
        try await move(20 ..< 40)
        #expect(land.store.news == news)
        #expect(part.looks - before <= 6, "\(part.looks - before) more in 20 steps, after \(before)")
        feed.rest()
    }

    /// `STATION_LOOK`: "name light|dark Station_name,zoom,pitch,bearing,metres east,metres north,metres it is panned there from the west (else it jumps)", one a line, or latitude/longitude for the name; into the folder `STATION_SHOTS`. `STATION_WITHOUT=trees` tells what is a tree.
    @Test @MainActor func pictures() async throws {
        guard let list = Self.environment["STATION_LOOK"], let folder = Self.environment["STATION_SHOTS"],
              let file = try Self.file else { return }
        let resources = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources")
        GroundDrawing.folder = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources/Data/Map")
        var places: [String: CLLocationCoordinate2D] = [:]
        for i in file.rows
            .indices { places[try file.plan(i).name.replacingOccurrences(of: " ", with: "_")] = file.rows[i].place }
        let feed = Self.feed
        let part = StationPart(file: { file }), few = Self.stops, stops = few.map { f in StationPart(
            file: { f },
            apart: { [] },
            onLand: true
        ) }
        let made = await WorldPicture(size: CGSize(width: 600, height: 600), scale: 2, feed: feed) {
            $0.add(LandPart()); $0
                .add(LandmarkPart { try? Data(contentsOf: resources.appending(path: "Landmarks/\($0)")) }); $0
                .add(BridgePart {
                    (try? Data(contentsOf: resources.appending(path: "Data/Map/bridges.bin")))
                        .flatMap { BridgeFile($0) }
                }); $0.add(part); if let stops { $0.add(stops) }; $0.add(BuildingPart()); if Self
                .environment["STATION_WITHOUT"] != "trees" { $0.add(TreePart()) }
        }
        let p = try #require(made)
        for t in p.renderer.troubles { print("TROUBLE \(t.prefix(1500))") }
        for row in list.split(separator: "\n") {
            let w = row.split(separator: " ").map(String.init), q = w[2].split(separator: ",").map(String.init),
                n = q.dropFirst().map { Double($0) ?? 0 } + [
                    0,
                    0
                ]
            let degrees = q[0].split(separator: "/").compactMap { Double($0) }
            guard let at = places[q[0]] ?? (degrees.count == 2 ? CLLocationCoordinate2D(
                latitude: degrees[0],
                longitude: degrees[1]
            ) : nil) else { print("LOOK no station \(q[0])"); continue }
            p.renderer.context.look = w[1] == "dark" ? .dark : .light
            let camera = p.camera(at.latitude + n[4] / 111_200, at.longitude + n[3] / 76_000, n[0], n[1], n[2]),
                began = Date()
            // (a pan at 400 m a second, over land that is only coming)
            if n.count > 7 { for i in 0 ..< Int(n[5] / 16) {
                let d = await p.draw(p.camera(
                    at.latitude + n[4] / 111_200,
                    at.longitude + (n[3] - n[5] + Double(i) * 16) / 76_000,
                    n[0],
                    n[1],
                    n[2]
                ))
                #expect(d.error == nil)
                try await Task.sleep(for: .milliseconds(40))
            } }
            var quiet = 0, last = -1, gpu: [Double] = [], shown: Date?
            // (on a busy Mac the land takes a while: the time counts from when there is something to see)
            while quiet < 40, Date().timeIntervalSince(shown ?? began) < (shown == nil ? 120 : 20) {
                let d = await p.draw(camera)
                #expect(d.error == nil)
                try await Task.sleep(for: .milliseconds(60))
                let c = feed.counts,
                    now = c.disk + c.network + c.empty + part.numbers.standing * 1000 - part.numbers.coming
                if shown == nil,
                   simd_distance(p.colour(CGPoint(x: 300, y: 300)), SIMD3(1, 0, 1)) > 0.1 { shown = Date() }
                quiet = shown != nil && now == last && p.renderer.context.ground?.isThere == true && part.numbers
                    .coming + (stops?.numbers.coming ?? 0) == 0 && !feed.isBusy ? quiet + 1 : 0
                last = now
                gpu.append(d.gpu)
            }
            p.write("\(folder)/\(w[0]).png")
            if let stops, let few, let ground = p.renderer.context.ground {
                // Each is counted from the whole metre under its first corner (where the land is not known well enough there, from another one): more off than that, it lies on land that is no longer there.
                var worst = 0.0
                for s in stops.up {
                    guard let c = try few.plan(s.row).platforms.first?.rings.first?.first,
                          case let q = few.rows[s.row].frame.place(SIMD2(
                              Double(c.x),
                              Double(c.y)
                          )), ground.off(at: q) ?? 99 < 12, let h = ground.height(at: q) else { continue }
                    worst = max(worst, abs(h - s.level))
                }
                print("LOOK \(w[0]) \(stops.up.count) squares of stops up, at most \(worst) m from the land")
                #expect(worst < 1.5, "\(w[0])")
            }
            print(
                "LOOK \(w[0]) \(part.numbers)\(stops.map { " stops \($0.numbers)" } ?? "") gpu \(gpu.suffix(20).min() ?? 0) \(feed.counts) \(Int(Date().timeIntervalSince(began))) s"
            )
        }
    }
}
