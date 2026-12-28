// LOGIC_TEST
import AVFoundation
import CoreImage
import CoreLocation
import Foundation
import Metal
import simd
import Testing
import VideoToolbox
@testable import Santiago

/// Makes the pictures and the films of the tour, frame by frame, with the app's own world and vehicles (`apps/ios/scripts/tour-film.sh`, docs/tour.md). Nothing here is a test: without
/// `TOUR_FILM`, the file that says which shots there are, it does nothing.
struct TourFilmTests {
    private static let environment = ProcessInfo.processInfo.environment

    /// One shot. What moves is given at some seconds, `[second, …]`, and goes softly from one to the next.
    struct Shot: Decodable {
        var name: String
        var dark: Bool?
        /// Where the track is taken, and the compass direction the metres along it count in.
        var at: [Double]
        var toward: Double
        /// No track: straight axes from there on, so many metres above the sea. For a flight.
        var sea: Double?
        var trains: [Train]?
        /// Of the camera and of what it looks at: metres along the track, metres to its right, metres above the rails. `rides`: along counts from the first train's front.
        var eye: [[Double]]
        var look: [[Double]]
        var rides: Bool?
        /// Degrees from top to bottom.
        var lens: [[Double]]
        /// Where the sun stands: compass direction and height, degrees; what of the world it throws shadows in: a square round `[along, right, up]`, so many metres wide; how dark they are.
        var sun: [Double]?, lit: [Double]?, shade: Double?
        /// Where no trees are drawn: `[along, right, metres round it]`.
        var bare: [[Double]]?
        /// Where no houses are drawn, which would stand before all else: `[along from, to, right from, to]`.
        var gone: [[Double]]?
        /// Metres round the camera, wherever it comes along, without trees; 60 if it is not said.
        var clear: Double?
        /// How much of `forward` there is (`WorldUniforms`).
        var forward: Double?
        /// Nearer than the first the picture gets soft, from the second on as soft as it gets, by the third: pixels of an iPhone Pro Max. And how high a lake stands, metres above the sea.
        var blur: [Double]?, water: Double?
        /// How much of what is behind it a lake mirrors, 0…1.
        var mirror: Double?
        /// Metres to each side of its axis a lamp lights up, and no platform beside it; without it there is no such edge.
        var beam: Double?
        /// What the film builds itself.
        var set: FilmSet?
        /// A walk through a station that is cut open. A plan has such shots only, or none: the station is another one then.
        var walk: FilmWalk?
        /// Metres the land lies lower.
        var sink: Double?
        /// Nothing of the map's lines on land that looks up less than this: 0.8, steeper than some 40°.
        var bareCliffs: Double?
        /// What the clocks show: `[hour, minute]`. And how much paler what is far off is, 0…1.
        var clock: [Int]?, pale: Double?
        /// false: no wires over the tracks of a station.
        var wires: Bool?
        var seconds: Double?, still: [Double]?
    }
    struct Train: Decodable {
        var formation: String
        /// Where its front is: `[second, metres along]`.
        var front: [[Double]]
        /// Another track beside it: a place on that one. `against`: it goes the other way.
        var at: [Double]?, against: Bool?, toward: Double?
        /// Metres it is lifted, where the land lies a little over the rails.
        var up: Double?
        /// Its lamps ahead: metres to each side, above the rails, behind the very front.
        var lamps: [Double]?
    }
    struct Plan: Decodable {
        var width: Double?, height: Double?
        var scale: Int?, down: Int?, fps: Int?, megabits: Double?, within: Double?
        /// After a shot's stills so many frames of its film, only to see how long one takes.
        var pace: Int?
        /// Pixels of the sun's picture each way.
        var sun: Int?
        var shots: [Shot]
    }

    /// A frame some of whose ground or houses never came: no film with a hole in it.
    struct NotWhole: Error {}
    struct NoRoom: Error {}
    /// Somebody measures on this Mac: they hold this lock as long as that takes, and nothing is drawn.
    private static var isMeasuring: Bool {
        #if os(macOS)
            let ask = Process(), locks = NSTemporaryDirectory() + "santiago-ios-locks"
            try? FileManager.default.createDirectory(atPath: locks, withIntermediateDirectories: true)
            ask.executableURL = URL(filePath: "/usr/bin/lockf")
            ask.arguments = ["-s", "-k", "-t", "0", locks + "/quiet-lock", "/usr/bin/true"]
            guard (try? ask.run()) != nil else { return false }
            ask.waitUntilExit()
            return ask.terminationStatus != 0
        #else
            return false
        #endif
    }

    /// Gigabytes free on the disk.
    private static var free: Int {
        ((try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())[.systemFreeSize] as? Int) ?? 0) >>
            30
    }

    /// The world with its vehicles, looked at from one place: there are two, the camera's and the sun's.
    @MainActor private struct Side { var picture: WorldPicture, land: LandPart, traffic: TrafficPart, trees: TreePart,
                                         stations: StationPart, set: FilmSetPart
    }

    @Test @MainActor func film() async throws {
        guard let path = Self.environment["TOUR_FILM"], let folder = Self.environment["TOUR_FILM_OUT"] else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let file = URL(fileURLWithPath: path), waits = Self.environment["TOUR_FILM_WAITS"] != nil
        func read() throws -> (plan: Plan, at: Date) {
            (
                try JSONDecoder().decode(Plan.self, from: Data(contentsOf: file)),
                try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date ?? .distantPast
            )
        }
        var (plan, at) = try read()
        let resources = RepoFiles.root.appending(path: "apps/ios/Santiago/Resources"),
            data = resources.appending(path: "Data/Map")
        GroundDrawing.folder = data
        // (land, stations and bridges leave out what a landmark stands for: they read its list from here)
        setenv("SANTIAGO_LANDMARKS", resources.appending(path: "Landmarks").path, 1)
        CablewayRopes
            .shared =
            CablewayRopes(file: {
                (try? Data(contentsOf: data.appending(path: "cableways.bin"))).flatMap { CablewayFile($0) }
            })
        let tracks = try #require(RailTracks(Data(contentsOf: data.appending(path: "rails.bin")))),
            fleet = try #require(VehicleRoster.shared)
        let stations = try StationFile(Data(contentsOf: resources.appending(path: "Stations/stations.bin"))),
            stops = try? StationFile(Data(contentsOf: resources.appending(path: "Stations/stops.bin")))
        var feeds: [TileFeed] = []
        let walked = plan.shots.first { $0.walk != nil }
        let without = walked?.walk.map { $0.station + ".slm" },
            isAlone = walked == nil || plan.shots.allSatisfy { $0.walk != nil }
        #expect(isAlone, "a walk is filmed by itself")
        func side(_ size: CGSize, _ scale: Int, room: Int) async -> Side? {
            let feed = TileFeed(folder: URL.cachesDirectory.appending(path: "santiago-tour-film/world"))
            feeds.append(feed)
            let traffic = TrafficPart(roster: { fleet }, files: { file in
                // (some are made finer for the film alone: `scripts/vehicles/film.py`)
                Self.environment["TOUR_FILM_VEHICLES"]
                    .flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0).appending(path: "\(file).svm")) } ??
                    (try? Data(contentsOf: resources.appending(path: "Vehicles/\(file).svm")))
            })
            traffic.blend = { 1 }
            traffic.isFilm = true
            let trees = TreePart()
            trees.isFilm = true
            let land = LandPart(pictures: room), large = StationPart(file: { stations }), set = FilmSetPart()
            large.isFilm = true
            if let s = walked, let w = s.walk { large.cut = FilmWalk.clears(
                w.clear,
                axis: FilmAxis(toward: s.toward),
                origin: LocalFrame(CLLocationCoordinate2D(latitude: s.at[0], longitude: s.at[1]))
            ) }
            // (all of the land at its finest needs more memory than a phone may give)
            land.store.limit = 1 << 30
            return await WorldPicture(size: size, scale: scale, feed: feed) {
                $0.gpu.arena.limit = 2 << 30
                $0.add(land)
                $0
                    .add(LandmarkPart { name in
                        name == without ? nil : try? Data(contentsOf: resources.appending(path: "Landmarks/\(name)"))
                    })
                let bridges =
                    BridgePart(file: {
                        (try? Data(contentsOf: data.appending(path: "bridges.bin"))).flatMap { BridgeFile($0) }
                    })
                bridges.isFilm = true
                $0.add(bridges)
                $0.add(CablewayPart())
                $0.add(large)
                if let stops { $0.add(StationPart(file: { stops }, apart: { [] }, onLand: true)) }
                $0.add(BuildingPart(shader: FilmHouses.source))
                $0.add(set)
                $0.add(trees)
                $0.add(traffic)
            }.map { Side(picture: $0, land: land, traffic: traffic, trees: trees, stations: large, set: set) }
        }
        // (a little wider than the film: a lake at its side mirrors what stands beside it, and the soft shade there comes from things beside it, too)
        let aside = ((plan.width ?? 880) * 0.036).rounded(), size = CGSize(
            width: (plan.width ?? 880) + 2 * aside,
            height: plan.height ?? 1912
        ), scale = plan.scale ?? 3, down = plan.down ?? 2, across = plan.sun ?? 4096
        let main = try #require(await side(size, scale, room: 256 << 20)), sun = try #require(await side(
            CGSize(width: across, height: across),
            1,
            room: 64 << 20
        )), sides = [main, sun]
        let finish = try #require(TourFilmFinish(main.picture.renderer.gpu.device)), writer = FilmWriter(
            main.picture.renderer.gpu.device,
            width: (main.picture.picture.width - 2 * Int(aside) * scale) / down,
            height: main.picture.picture.height / down
        )
        for t in sides.flatMap(\.picture.renderer.troubles) { print("TROUBLE \(t.prefix(800))") }
        // (`TOUR_FILM_WAITS`: when all is made it waits for the file to be written again, for trying things out; without shots it ends)
        while !plan.shots.isEmpty {
            for shot in plan.shots {
                let began = Date()
                guard let way = shot.sea.map({ FilmTrack(at: shot.at, toward: shot.toward, sea: $0) }) ?? FilmTrack(
                    tracks,
                    at: shot.at,
                    toward: shot.toward
                ) else { print("NO FORM: no track at \(shot.name)"); continue }
                let isDark = shot.dark == true
                var look: WorldLook = isDark ? .dark : .light
                let from = shot.sun ?? [320, 38], h = from[0] * .pi / 180, high = from[1] * .pi / 180, toSun = SIMD3(
                    sin(h) * cos(high),
                    cos(h) * cos(high),
                    sin(high)
                )
                look.sun = SIMD3<Float>(toSun)
                // (the sun sees all where it is: moved towards it, as it is towards the camera, a train would stand in its own shade)
                for (i, s) in sides.enumerated() { (
                    s.picture.renderer.context.look,
                    s.picture.renderer.plane,
                    s.picture.renderer.forward
                ) = (look, way.sea(0), i == 0 ? Float(shot.forward ?? 0.25) : 0) }
                for s in sides { (s.picture.renderer.sink, s.picture.renderer.bareCliffs) = (
                    Float(shot.sink ?? 0),
                    Float(shot.bareCliffs ?? 0)
                ); s.set.build(shot.set, on: way) }
                if let c = shot.clock { for s in sides { s.stations.clock = (c[0], c[1]) } }
                for s in sides { s.stations.hasWires = shot.wires ?? true }
                // (and none close to the camera: there they stand before all else, and one sees the steps in their shade)
                let clear = shot.sea == nil ? shot.eye.map { [$0[1], $0[2], shot.clear ?? 60] } : []
                for s in sides { s.trees.bare = ((shot.bare ?? []) + clear).map { (
                    way.place($0[0], right: $0[1], up: 0).at,
                    $0[2]
                ) } }
                let trains = (shot.trains ?? []).compactMap { t -> (Train, FilmTrack, VehicleMake)? in
                    guard let make = fleet.make(t.formation) else { print("NO FORMATION \(t.formation)"); return nil }
                    let own = t.at.flatMap { FilmTrack(
                        tracks,
                        at: $0,
                        toward: (t.toward ?? shot.toward) + (t.against == true ? 180 : 0)
                    ) } ?? way
                    return (t, own, make)
                }
                // (houses are left out by their place, with a number none of them has)
                func corner(_ a: Double,
                            _ r: Double) -> SIMD2<Double>
                {
                    LocalFrame(way.place(0, right: 0, up: 0).at).metres(
                        way.place(
                            a,
                            right: r,
                            up: 0
                        ).at
                    )
                }
                let gone = ((shot.gone ?? []) + (shot.walk.map { [$0.clear] } ?? [])).flatMap { g in
                    let c = shot.sea == nil ? [
                        corner(g[0], g[2]),
                        corner(g[1], g[2]),
                        corner(g[1], g[3]),
                        corner(g[0], g[3])
                    ] : [SIMD2(g[0], g[2]), SIMD2(g[1], g[2]), SIMD2(g[1], g[3]), SIMD2(g[0], g[3])]
                        .map { FilmAxis(toward: shot.toward).back($0) }
                    return [(c[0], c[1], c[2]), (c[0], c[2], c[3])]
                }
                for s in sides { s.picture.renderer.context.replace(
                    ["ID_00000000-F11D"],
                    !gone.isEmpty,
                    by: Footprint(LocalFrame(way.place(0, right: 0, up: 0).at), gone)
                ) }
                var cut: FilmCut?
                if let w = shot.walk { cut = try FilmCut(w, toward: shot.toward, main.picture.renderer.gpu.device) }
                /// Where all is at a moment: both cameras, and the lamps.
                func stage(_ t: Double)
                    -> (cameras: [MapCamera], eyes: [(at: CLLocationCoordinate2D, sea: Double)],
                        lamps: () -> [TourFilmFinish.Lamp])
                {
                    let front = shot.rides == true ? trains.first
                        .map { FilmTrack.key($0.0.front, t, isEven: true)[0] } ?? 0 : 0
                    func place(_ k: [Double], _ from: Double) -> (at: CLLocationCoordinate2D, sea: Double) {
                        way.place(
                            from + k[0],
                            right: k[1],
                            up: k[2]
                        )
                    }
                    let eye = place(FilmTrack.key(shot.eye, t), front), to = place(FilmTrack.key(shot.look, t), front)
                    let ahead = trains.first.map { FilmTrack.key($0.0.front, t, isEven: true)[0] } ?? 0,
                        lit = shot.lit ?? [
                            ahead - 10,
                            0,
                            0,
                            260
                        ], middle = place(lit, shot.lit == nil ? 0 : front), wide = lit[3], far = max(
                            650,
                            wide * 0.7 / sin(high)
                        )
                    let zero = LocalFrame(middle.at), up = (
                        at: zero.place(SIMD2(toSun.x, toSun.y) * far),
                        sea: middle.sea + toSun.z * far
                    ), plane = way.sea(0)
                    let cameras = [
                        MapCamera(eye: eye, look: to, plane: plane, lens: FilmTrack.key(shot.lens, t)[0], size: size),
                        MapCamera(
                            eye: up,
                            look: middle,
                            plane: plane,
                            lens: 2 * atan(wide / 2 / far) * 180 / .pi,
                            size: CGSize(width: across, height: across)
                        )
                    ]
                    var fronts: [(
                        at: CLLocationCoordinate2D,
                        sea: Double,
                        toward: SIMD3<Float>,
                        cab: Float,
                        glass: SIMD3<Float>
                    )] = []
                    for (i, s) in sides.enumerated() {
                        let list = Traffic()
                        list.begin(round: middle.at)
                        for (train, own, make) in trains {
                            let cars = own.coaches(
                                make,
                                front: FilmTrack.key(train.front, t, isEven: true)[0],
                                up: train.up ?? 0,
                                round: list.zero,
                                s.picture.renderer.context
                            )
                            list.add(cars)
                            if i == 0, let c = cars.last {
                                // (an engine has nobody in it who reads: no doors in the first car)
                                let length = make.parts.reduce(0, +) + make.gap * Double(make.parts.count - 1),
                                    first = make.parts.last ?? 0
                                let cab = make.doors
                                    .contains { $0 > length - first } ? 6.5 : first + 0.6 // (its rear pane leans back)
                                let u = simd_normalize(c.front - c.rear), l = simd_normalize(SIMD3(-u.y, u.x, 0))
                                // (seen a little before the pane, which leans)
                                let lamps = (train.lamps ?? [0.85, 1.15, 0]).map { Float($0) }
                                for side in [-0.85, 0.85] as [Float] {
                                    let p = c.front + l * side + SIMD3(0, 0, 1.15) + u * 0.1
                                    fronts.append((
                                        list.zero.place(SIMD2(Double(p.x), Double(p.y))),
                                        Double(p.z),
                                        simd_normalize(u - SIMD3(0, 0, 0.05)),
                                        Float(cab),
                                        c
                                            .front + l * (side < 0 ? -lamps[0] : lamps[0]) + SIMD3(0, 0, lamps[1]) + u *
                                            (0.1 - lamps[2]) - p
                                    ))
                                }
                            }
                        }
                        s.traffic.drive(list)
                    }
                    return (cameras, [eye, up], {
                        guard isDark, let f = main.picture.renderer.frame else { return [] }
                        return fronts.map { TourFilmFinish.Lamp(
                            at: SIMD3<Float>(f.metres($0.at, height: $0.sea) - f.eye),
                            toward: $0.toward,
                            cab: $0.cab,
                            glass: SIMD3<Float>(f.metres($0.at, height: $0.sea) - f.eye) + $0.glass
                        ) }
                    })
                }
                // (the land is one and the same in the whole shot)
                let path = stride(from: 0, through: shot.seconds ?? 0, by: 0.25).map { stage($0).eyes }
                for (i, s) in sides.enumerated() { s.land.path = path.map { let p = LocalFrame($0[i].at); return (
                    p.x,
                    p.y,
                    $0[i].sea
                ) } }
                func frame(_ t: Double, within: Double,
                           calm: Double = 0) async -> (isWhole: Bool, lamps: [TourFilmFinish.Lamp])
                {
                    while Self.isMeasuring { try? await Task.sleep(for: .seconds(10)) }
                    let began = ContinuousClock.now
                    // (`calm`: so many seconds nothing of it may change. A station whose file is still being read is not missed by anybody: it comes, with its shade, a moment later)
                    var last: [Int] = [], since = began
                    while true {
                        // (what is loaded for the first frame moves nothing: the trains are laid anew once the rails are there)
                        for (i, s) in sides.enumerated() {
                            await s.picture.draw(stage(t).cameras[i])
                            if !s.picture.renderer.isWhole { _ = await s.picture.rest(
                                stage(t).cameras[i],
                                within: within
                            ) { s.picture.renderer.isWhole } }
                        }
                        let now = stage(t)
                        for (i, s) in sides.enumerated() { await s.picture.draw(now.cameras[i]) }
                        // (as it is drawn now, not as it was before: ground that is not there yet would be a black patch in the film)
                        let isWhole = sides.allSatisfy { $0.picture.renderer.isWhole }
                        let drawn = sides.flatMap { [
                            $0.picture.renderer.context.calls,
                            $0.picture.renderer.context.triangles
                        ] }
                        if !isWhole || drawn != last { (last, since) = (drawn, .now) }
                        if isWhole,
                           since
                               .duration(to: .now) <
                               .seconds(calm) { try? await Task.sleep(for: .milliseconds(50)); continue }
                        if isWhole || began.duration(to: .now) > .seconds(within) { return (isWhole, now.lamps()) }
                    }
                }
                func why() -> String {
                    sides
                        .map { s in
                            let r = s.picture
                                .renderer; return "ground \(r.context.ground?.pictures ?? .few) busy \(r.context.feed.isBusy) all there is \(r.hasWhatThereIs) not ready \(r.parts.filter { !$0.isReady }.map { "\(type(of: $0))" })"
                        }.joined(separator: " | ")
                }
                func finished(_ t: Double, _ lamps: [TourFilmFinish.Lamp], _ out: any MTLTexture) async {
                    await finish.draw(
                        main.picture,
                        sun: sun.picture,
                        lamps: lamps,
                        shade: Float(shot.shade ?? (isDark ? 0.62 : 0.5)),
                        lamplight: isDark ? 1 : 0,
                        lens: shot.blur
                            .map { .init(from: Float($0[0]), to: Float($0[1]), wide: Float($0[2] * 2)) } ?? .init(),
                        water: shot.water,
                        mirror: Float(shot.mirror ?? 0),
                        beam: Float(shot.beam ?? 0),
                        isPlatform: shot.clock != nil,
                        isBank: shot.set?.bank != nil,
                        pale: Float(shot.pale ?? 0),
                        time: t,
                        cut: cut,
                        aside: aside * Double(scale),
                        into: out,
                        down: down
                    )
                }
                let r = main.picture.renderer, end = "\(isDark ? "-dark" : "")"
                if let stills = shot.still ?? (shot.seconds == nil ? [0] : nil) {
                    for t in stills {
                        let f = await frame(t, within: plan.within ?? 240, calm: 4)
                        let name = "\(shot.name)\(stills.count > 1 ? "-\(Int(t * 10))" : "")\(end).png"
                        guard f.isWhole else { print("TROUBLE \(name) is not whole, and not made: \(why())"); continue }
                        guard let b = writer.buffer() else { continue }
                        await finished(t, f.lamps, b.texture)
                        try writer.still(b.pixels, to: "\(folder)/\(name)")
                        print(
                            "\(Date.now.formatted(date: .omitted, time: .standard)) STILL \(name) calls \(r.context.calls) triangles \(r.context.triangles) trains \(main.traffic.counts) \(sun.traffic.counts) lost \(r.gpu.ring.failures) track \(way.reach) \(Int(Date().timeIntervalSince(began))) s"
                        )
                    }
                }
                if let n = plan.pace, shot.still != nil, !isDark, let seconds = shot.seconds {
                    for t in stride(from: 0, through: Double(n) / 60, by: 0.1) {
                        _ = await frame(t, within: 120, calm: 1)
                    }
                    let start = ContinuousClock.now
                    var missing = 0
                    for i in 0 ..< n {
                        let t = min(seconds, Double(i) / 60), f = await frame(t, within: 60)
                        if !f.isWhole { missing += 1 }
                        if let b = writer.buffer() { await finished(t, f.lamps, b.texture) }
                    }
                    print("FILM pace \(shot.name): \(n) frames in \(start.duration(to: .now)), \(missing) not whole")
                }
                if let seconds = shot.seconds, shot.still == nil {
                    let fps = plan.fps ?? 60, count = Int((seconds * Double(fps)).rounded())
                    // Once along the whole way, so that nothing comes in later than it is seen.
                    for t in stride(from: 0, through: seconds, by: 0.5) { _ = await frame(
                        t,
                        within: 120,
                        calm: t == 0 ? 6 : 1.5
                    ) }
                    // (it gets its name once it is all there: one that was broken off is not taken for a film)
                    let file = "\(folder)/\(shot.name)\(end).mov", part = "\(folder)/\(shot.name)\(end).part.mov"
                    try writer.begin(part, fps: fps, megabits: plan.megabits ?? 80)
                    for i in 0 ..< count {
                        let t = Double(i) / Double(fps), f = await frame(t, within: 300)
                        guard f.isWhole
                        else {
                            print("TROUBLE \(shot.name)\(end) at \(t) s is not whole: \(why())"); throw NotWhole()
                        }
                        guard let b = writer.buffer() else { print("TROUBLE no buffer"); break }
                        await finished(t, f.lamps, b.texture)
                        if i == 0 { try writer.still(b.pixels, to: "\(folder)/\(shot.name)\(end).png") }
                        try await writer.add(b.pixels, i)
                        if i % 60 == 59 {
                            guard Self.free >= 14
                            else { print("TROUBLE less than 14 GB free: stopped"); throw NoRoom() }
                            print(
                                "FILM \(Date.now.formatted(date: .omitted, time: .standard)) \(shot.name)\(end) \(i + 1) of \(count)"
                            )
                        }
                    }
                    let bytes = try await writer.end()
                    try? FileManager.default.removeItem(atPath: file)
                    try FileManager.default.moveItem(atPath: part, toPath: file)
                    print(
                        "FILM \(file.split(separator: "/").last!) \(count) frames, all whole, \(bytes / 1024) kB, \(Int(Date().timeIntervalSince(began))) s"
                    )
                }
            }
            guard waits else { break }
            print("FILM waits")
            var next: (plan: Plan, at: Date)?
            while next ==
                nil
            {
                try await Task.sleep(for: .milliseconds(300)); next = (try? read()).flatMap { $0.at > at ? $0 : nil }
            }
            (plan, at) = next!
        }
        for f in feeds { f.rest() }
    }
}

extension MapCamera {
    /// From one place to another, both with their heights above the sea: also up at the sky, as no map can.
    init(
        eye: (at: CLLocationCoordinate2D, sea: Double),
        look: (at: CLLocationCoordinate2D, sea: Double),
        plane: Double,
        lens: Double,
        size: CGSize
    ) {
        let at = LocalFrame(look.at), m = at.metres(eye.at), d = SIMD3(m.x, m.y, eye.sea - look.sea),
            far = simd_length(d)
        let pitch = acos(d.z / far) * 180 / .pi, bearing = atan2(-m.x, -m.y) * 180 / .pi
        let f = 1 / tan(lens * .pi / 360), away = Double(size.height) / 2 * f, points = away / far
        let world = points / at.metre, zoom = log2(world / 512)
        let near = 1.0, end = away * 100
        let glass = simd_double4x4(
            SIMD4(f * Double(size.height / size.width), 0, 0, 0),
            SIMD4(0, -f, 0, 0),
            SIMD4(0, 0, (end + near) / (near - end), -1),
            SIMD4(0, 0, 2 * end * near / (near - end), 0)
        )
        func turn(_ degrees: Double, _ axis: SIMD3<Double>) -> simd_double4x4 {
            simd_double4x4(simd_quatd(
                angle: degrees * .pi / 180,
                axis: axis
            ))
        }
        func move(_ x: Double, _ y: Double, _ z: Double) -> simd_double4x4 {
            simd_double4x4(
                SIMD4(1, 0, 0, 0),
                SIMD4(0, 1, 0, 0),
                SIMD4(0, 0, 1, 0),
                SIMD4(x, y, z, 1)
            )
        }
        self.init(middle: look.at, zoom: zoom, pitch: min(80, pitch), bearing: bearing, fieldOfView: lens, size: size,
                  projection: glass * move(0, 0, -away) * turn(pitch, SIMD3(1, 0, 0)) * turn(-bearing, SIMD3(0, 0, 1)) *
                      move(
                          -at.x * world,
                          -at.y * world,
                          -(look.sea - plane) * points
                      )
                      * simd_double4x4(diagonal: SIMD4(1, 1, points, 1)))
    }
}

/// Some kilometres of one track, measured along it, with its heights: what trains run on and the camera goes beside.
struct FilmTrack {
    let zero: LocalFrame
    /// A point each metre, the first `back` metres before the place it was asked for at. `soft`: without the small bends, for the camera.
    private var points: [SIMD3<Double>] = [], soft: [SIMD3<Double>] = [], back = 0.0

    init?(_ tracks: RailTracks, at: [Double], toward: Double, reach: Double = 2500) {
        let c = CLLocationCoordinate2D(latitude: at[0], longitude: at[1]), h = toward * .pi / 180, way = SIMD2(
            sin(h),
            cos(h)
        )
        zero = LocalFrame(c)
        guard let first = tracks.places(near: c, room: 120)
            .first(where: { !tracks.kind(of: $0.line).contains(.funicular) && abs(simd_dot(
                $0.toward,
                way
            )) > 0.5 }) else { return nil }
        // Every line that begins or ends somewhere.
        var ends: [SIMD2<Int32>: [Int32]] = [:]
        for l in 0 ..< Int32(tracks.count) { let p = tracks.points(of: l); for e in [p.first!, p.last!] { ends[
            SIMD2(e.x, e.y),
            default: []
        ].append(l) } }
        let zero = zero
        func metres(_ p: SIMD3<Int32>) -> SIMD3<Double> {
            SIMD3(
                zero.metres(CLLocationCoordinate2D(latitude: Double(p.y) / 1e6, longitude: Double(p.x) / 1e6)),
                Double(p.z) / 20
            )
        }
        func walk(_ ahead: Bool) -> [SIMD3<Double>] {
            var line = first.line, p = Array(tracks.points(of: line)), along = simd_dot(first.toward, way) > 0
            if along != ahead { p.reverse() }
            var i = along == ahead ? first.point + 1 : p.count - 1 - first.point
            var out = [SIMD3<Double>](), length = 0.0
            let a = metres(tracks.points(of: line)[tracks.points(of: line).startIndex + first.point]),
                b = metres(tracks.points(of: line)[tracks.points(of: line).startIndex + first.point + 1])
            out.append(a + (b - a) * first.t)
            while length < reach {
                while i < p
                    .count
                {
                    let m = metres(p[i]); let d = simd_distance(m, out.last!); if d >
                        0.05 { length += d; out.append(m) }; i += 1
                }
                guard out.count > 1 else { break }
                let end = p.last!, going = simd_normalize(out[out.count - 1] - out[out.count - 2])
                // (the straightest one on)
                var best: (line: Int32, points: [SIMD3<Int32>], turn: Double)?
                for l in ends[SIMD2(end.x, end.y)] ?? [] where l != line {
                    var q = Array(tracks.points(of: l))
                    if SIMD2(q[0].x, q[0].y) != SIMD2(end.x, end.y) { q.reverse() }
                    guard q.count > 1 else { continue }
                    let t = simd_dot(simd_normalize(metres(q[1]) - metres(q[0])), going)
                    if t > 0.8, t > best?.turn ?? 0 { best = (l, q, t) }
                }
                guard let best else { break }
                (line, p, i, along) = (best.line, best.points, 1, true)
            }
            return out
        }
        let before = walk(false), after = walk(true), all = before.reversed() + after.dropFirst()
        guard all.count > 2 else { return nil }
        // Each metre.
        var s = 0.0, next = 0.0, even: [SIMD3<Double>] = []
        let length = zip(before, before.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
        for (a, b) in zip(all, all.dropFirst()) {
            let d = simd_distance(a, b)
            while next <= s + d { even.append(a + (b - a) * ((next - s) / d)); next += 1 }
            s += d
        }
        back = length
        points = Self.smooth(even, 4)
        soft = Self.smooth(even, 30)
    }

    /// Straight and level, for a camera that flies.
    init(at: [Double], toward: Double, sea: Double) {
        let h = toward * .pi / 180
        zero = LocalFrame(CLLocationCoordinate2D(latitude: at[0], longitude: at[1]))
        points = [-5000, 5000].map { SIMD3(sin(h) * $0, cos(h) * $0, sea) }
        points = (0 ... 10_000).map { points[0] + (points[1] - points[0]) * (Double($0) / 10_000) }
        (soft, back) = (points, 5000)
    }

    private static func smooth(_ p: [SIMD3<Double>], _ by: Double) -> [SIMD3<Double>] {
        let n = Int(by * 3), w = (-n ... n).map { exp(-Double($0 * $0) / (2 * by * by)) }
        return p.indices.map { i in
            var sum = SIMD3<Double>.zero, all = 0.0
            // (as many on both sides, or its ends would creep in)
            let k = min(n, i, p.count - 1 - i)
            for j in -k ... k { let q = w[j + n]; sum += p[i + j] * q; all += q }
            return sum / all
        }
    }
    private func at(_ s: Double, _ p: [SIMD3<Double>]) -> SIMD3<Double> {
        // (beyond its ends it goes on straight)
        let i = Int(min(max(0, s + back), Double(p.count - 2)))
        return p[i] + (p[i + 1] - p[i]) * (s + back - Double(i))
    }
    /// Metres of it before and after the place it was asked for at.
    var reach: String { "\(Int(back))+\(points.count - 1 - Int(back))" }

    func sea(_ s: Double) -> Double {
        at(s, soft).z
    }
    /// Beside the rails the trains run on, metres round `zero`, the height above the sea.
    func rail(_ s: Double, right: Double, up: Double) -> SIMD3<Double> {
        let m = at(s, points), d = at(s + 3, points) - at(s - 3, points), way = simd_normalize(SIMD2(d.x, d.y))
        return m + SIMD3(way.y * right, -way.x * right, up)
    }
    func place(_ s: Double, right: Double, up: Double) -> (at: CLLocationCoordinate2D, sea: Double) {
        let m = at(s, soft), d = at(s + 5, soft) - at(s - 5, soft), way = simd_normalize(SIMD2(d.x, d.y)), q = SIMD2(
            m.x,
            m.y
        ) + SIMD2(way.y, -way.x) * right
        return (zero.place(q), m.z + up)
    }

    /// Each car on its stretch of the track, as `VehicleLayer` lays them.
    func coaches(_ make: VehicleMake, front: Double, up: Double, round to: LocalFrame,
                 _ world: WorldContext) -> [Traffic.Coach]
    {
        var out: [Traffic.Coach] = [], s = front - make.length
        for (i, look) in make.looks.enumerated() {
            let a = at(s, points), b = at(s + make.parts[i], points), toward = SIMD2(b.x - a.x, b.y - a.y)
            func put(_ m: SIMD3<Double>) -> SIMD3<Float> {
                SIMD3<Float>(SIMD3(
                    to.metres(zero.place(SIMD2(m.x, m.y))),
                    m.z + up
                ))
            }
            func before(_ m: SIMD3<Double>) -> Float {
                guard let on = world.way(at: zero.place(SIMD2(m.x, m.y)), toward: toward, on: .rail) else { return 5 }
                let deep = on.height - m.z
                return deep > 0 && deep < 3 ? min(5, on.before + 2 * Float(deep)) : on.before
            }
            var c = Traffic.Coach(
                rear: put(a),
                width: Float(look.width),
                front: put(b),
                height: Float(look.height),
                colour: Traffic.colour(look.colour, 1),
                flags: Traffic.Coach.model(look),
                before: max(before(a), before(b))
            )
            if i == make.looks.count - 1 { c.flags |= Traffic.Coach.cabFront }
            else if look.isJoined { c.link = Float(make.gap) }
            if i == 0 { c.flags |= make.cabs == 2 ? Traffic.Coach.cabRear | Traffic.Coach.tail : Traffic.Coach.tail }
            out.append(c)
            s += make.parts[i] + make.gap
        }
        return out
    }

    /// What there is at a moment: softly from one to the next, at rest at both ends. - Parameter isEven: it comes in and goes out at its pace, as a train that drives by
    static func key(_ keys: [[Double]], _ t: Double, isEven: Bool = false) -> [Double] {
        guard keys.count > 1, t > keys[0][0] || isEven else { return Array(keys[0].dropFirst()) }
        let n = keys.count, i = max(0, min(n - 2, (keys.lastIndex { $0[0] <= t } ?? 0))), a = keys[i], b = keys[i + 1],
            d = b[0] - a[0], raw = (t - a[0]) / d, u = isEven ? raw : min(
                1,
                raw
            )
        func slope(_ k: Int, _ c: Int) -> Double {
            func between(_ x: Int) -> Double {
                (keys[x + 1][c] - keys[x][c]) / (keys[x + 1][0] - keys[x][0])
            }
            if k == 0 { return isEven ? between(0) : 0 }
            if k == n - 1 { return isEven ? between(n - 2) : 0 }
            let p = between(k - 1), q = between(k)
            return p * q <= 0 ? 0 : 2 * p * q / (p + q)
        }
        return (1 ..< a.count).map { c in
            if u < 0 || u > 1 { return u < 0 ? a[c] + slope(i, c) * (t - a[0]) : b[c] + slope(i + 1, c) * (t - b[0]) }
            let u2 = u * u, u3 = u2 * u
            return (2 * u3 - 3 * u2 + 1) * a[c] + (u3 - 2 * u2 + u) * d * slope(i, c) + (3 * u2 - 2 * u3) * b[c] +
                (u3 - u2) * d * slope(
                    i + 1,
                    c
                )
        }
    }
}

/// Out of the graphics chip into a film, picture by picture, ten bits a colour: a sky has no steps then.
@MainActor final class FilmWriter {
    private let device: any MTLDevice, width: Int, height: Int
    private var cache: CVMetalTextureCache?, pool: CVPixelBufferPool?
    private var writer: AVAssetWriter?, input: AVAssetWriterInput?, adaptor: AVAssetWriterInputPixelBufferAdaptor?,
                fps = 60
    private let context = CIContext(options: [.cacheIntermediates: false])

    init(_ device: any MTLDevice, width: Int, height: Int) {
        (self.device, self.width, self.height) = (device, width, height)
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        CVPixelBufferPoolCreate(
            nil,
            nil,
            [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_ARGB2101010LEPacked,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferMetalCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [:]
            ] as CFDictionary,
            &pool
        )
    }

    func buffer() -> (pixels: CVPixelBuffer, texture: any MTLTexture)? {
        var b: CVPixelBuffer?, t: CVMetalTexture?
        guard let pool, let cache, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b) == kCVReturnSuccess,
              let b else { return nil }
        CVBufferSetAttachment(
            b,
            kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_ITU_R_709_2,
            .shouldPropagate
        )
        CVBufferSetAttachment(
            b,
            kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_sRGB,
            .shouldPropagate
        )
        CVBufferSetAttachment(b, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        let usage = [kCVMetalTextureUsage: MTLTextureUsage([.shaderRead, .shaderWrite]).rawValue] as CFDictionary
        guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, b, usage, .bgr10a2Unorm, width, height, 0, &t) ==
            kCVReturnSuccess, let t, let texture = CVMetalTextureGetTexture(t) else { return nil }
        return (b, texture)
    }

    func still(_ b: CVPixelBuffer, to path: String) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        try context.writePNGRepresentation(
            of: CIImage(cvPixelBuffer: b, options: [.colorSpace: space]),
            to: URL(fileURLWithPath: path),
            format: .RGBA8,
            colorSpace: space
        )
    }

    func begin(_ path: String, fps: Int, megabits: Double) throws {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.removeItem(at: url)
        let w = try AVAssetWriter(outputURL: url, fileType: .mov)
        w.shouldOptimizeForNetworkUse = true
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(megabits * 1e6),
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 4,
                AVVideoAllowFrameReorderingKey: true
            ] as [String: Any],
        ])
        i.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: nil)
        w.add(i)
        guard w.startWriting() else { throw w.error ?? CocoaError(.fileWriteUnknown) }
        w.startSession(atSourceTime: .zero)
        (writer, input, self.fps) = (w, i, fps)
    }
    func add(_ b: CVPixelBuffer, _ i: Int) async throws {
        while input?.isReadyForMoreMediaData == false { try await Task.sleep(for: .milliseconds(2)) }
        guard adaptor?
            .append(b, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))) == true
        else { throw writer?.error ?? CocoaError(.fileWriteUnknown) }
    }
    /// - Returns: its bytes
    func end() async throws -> Int {
        guard let writer else { return 0 }
        input?.markAsFinished()
        await writer.finishWriting()
        if let e = writer.error { throw e }
        return (try? FileManager.default.attributesOfItem(atPath: writer.outputURL.path)[.size] as? Int) ?? 0
    }
}
