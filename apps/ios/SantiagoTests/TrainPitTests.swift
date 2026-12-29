// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import Metal
import simd
import Synchronization
import Testing
@testable import Santiago

/// A train that goes over, under or into a station's open level (docs/world-levels.md, "The journey, the signs and the vehicles").
@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) struct TrainPitTests {
    /// A way through a station: the track of its model with the most of it in the pit, straight on at both ends.
    nonisolated struct Way {
        var line: [SIMD2<Double>], sea: Double
        private var cum: [Double] = [0]
        /// Metres along it where the pit begins and ends.
        var from = 0.0, to = 0.0
        /// …and where the station's own track does; what is beyond is only led straight on.
        var plan: ClosedRange<Double> { cum[1] ... cum[cum.count - 2] }

        /// - Parameters:
        ///   - track: the level whose tracks it goes on
        ///   - pit: the level that is looked at
        init?(_ s: LevelScene, track: Int, pit: Int) {
            let field = s.mesh.floors[pit].field
            var best: (inside: Int, line: [SIMD2<Double>])?
            for t in s.plans[track].tracks {
                var m = t.map(s.frame.metres)
                guard m.count > 1 else { continue }
                let a = simd_normalize(m[0] - m[1]), b = simd_normalize(m[m.count - 1] - m[m.count - 2])
                m = [m[0] + a * 700] + m + [m[m.count - 1] + b * 700]
                let inside = zip(m, m.dropFirst()).reduce(0) { n, l in
                    let d = simd_length(l.1 - l.0)
                    return n + stride(from: 0.0, to: d, by: 2)
                        .count { field.contains(l.0 + (l.1 - l.0) * ($0 / d)) }
                }
                if inside > best?.inside ?? 0 { best = (inside, m) }
            }
            guard let best else { return nil }
            (line, sea) = (best.line, s.height(ofLevel: s.levels[track].id) - 0.9)
            for (a, b) in zip(line, line.dropFirst()) { cum.append(cum.last! + simd_length(b - a)) }
            let all = stride(from: 0.0, to: cum.last!, by: 1).filter { field.contains(at($0)) }
            (from, to) = (all.first ?? 0, all.last ?? 0)
        }
        func at(_ d: Double) -> SIMD2<Double> {
            let i = min(max(1, cum.firstIndex { $0 >= d } ?? cum.count - 1), cum.count - 1)
            return line[i - 1] + (line[i] - line[i - 1]) * ((d - cum[i - 1]) / max(0.001, cum[i] - cum[i - 1]))
        }
        /// - Parameter head: metres along it where the train's front is
        @MainActor func train(_ make: VehicleMake, head: Double, there: Double = 1) -> [Traffic.Coach] {
            let long = make.parts.reduce(0, +) + make.gap * Double(make.parts.count - 1)
            var x = head - long, out: [Traffic.Coach] = []
            for i in make.parts.indices {
                let a = at(x), b = at(x + make.parts[i])
                var c = Traffic.Coach(
                    rear: SIMD3(Float(a.x), Float(a.y), Float(sea)),
                    width: Float(make.width),
                    front: SIMD3(Float(b.x), Float(b.y), Float(sea)),
                    height: 4.4,
                    colour: Traffic.colour(0xEC2B1B, there),
                    before: 3
                )
                if i < make.looks.count {
                    let l = make.looks[i]
                    (c.width, c.height, c.flags) = (Float(l.width), Float(l.height), Traffic.Coach.model(l))
                }
                if i == make.parts.count - 1 { c.flags |= Traffic.Coach.cabFront } else { c.link = Float(make.gap) }
                if i == 0 { c.flags |= Traffic.Coach.cabRear | Traffic.Coach.tail }
                out.append(c)
                x += make.parts[i] + make.gap
            }
            return out
        }
    }

    /// Which train, on which level's tracks, as it is seen on which level: over a pit, under one, on the level itself.
    nonisolated struct Case: Sendable { var station: String, track: Double, shown: Double, isHere: Bool }
    nonisolated static let cases = [
        Case(station: "baden", track: 0, shown: -1, isHere: false),
        Case(station: "hardbruecke", track: 0, shown: -1, isHere: false),
        Case(station: "zurich", track: 0, shown: -4, isHere: false),
        Case(station: "zurich", track: -5, shown: -3, isHere: false),
        Case(station: "zurich", track: -3, shown: -5, isHere: false),
        Case(station: "zurich", track: -5, shown: -5, isHere: true),
        Case(station: "zurich", track: -4, shown: -4, isHere: true)
    ]

    /// However it goes, no coach comes or goes at once: from one frame to the next (half a metre, a train of 110 km/h at 60 a second) only as much less of it is seen as has gone under the rim. All of
    /// its coaches are handed to the world in each frame, and which level it is on changes only where nothing of it is at the rim.
    @MainActor @Test(arguments: cases) func noCoachComesOrGoesAtOnce(_ c: Case) async throws {
        let s = try await LevelWordsTests.scene(c.station), fleet = try #require(VehicleRosterTests.fleet),
            shown = s.floor(of: c.shown), sight = LevelSight(scene: s, floor: shown),
            way = try #require(Way(s, track: s.floor(of: c.track), pit: shown))
        for name in ["rabe511-6", "dpz"] {
            let make = try #require(fleet.make(name)), long = make.length, n = make.parts.count
            var last: [Float]?, was: (isHere: Bool, whole: Float)?, most: Float = 0, least: Float = 1
            // (led straight on beyond its plan, a track may come over another level's: no train goes there)
            let alien = stride(from: way.from - 30, through: way.to + 30, by: 5).filter { d in
                !way.plan.contains(d) && s.rails.rail(at: way.at(d), sea: way.sea)
                    .map { $0.floor != s.floor(of: c.track) } ?? false
            }
            let begin = alien.last { $0 < way.plan.lowerBound }.map { $0 + long + 10 } ?? way.from - 30,
                end = alien.first { $0 > way.plan.upperBound }.map { $0 - 10 } ?? way.to + long + 30
            for head in stride(from: begin, through: end, by: 0.5) {
                let train = way.train(make, head: head), isHere = sight.has(train, round: s.frame),
                    seen = sight.seen(train, round: s.frame, on: isHere ? 1 : 0)
                #expect(seen.count == n, "\(name), \(head)")
                let each = seen.map { sight.out([$0], round: s.frame) }, whole = sight.out(train, round: s.frame)
                if let was, was.isHere != isHere { #expect(min(was.whole, whole) > 0.999, "\(name), \(head)") }
                if let last { most = max(most, zip(last, each).map { abs($0 - $1) }.max()!) }
                (last, was, least) = (each, (isHere, whole), min(least, each.min()!))
            }
            // (one step of five along a coach goes over 2.5 m: 0.2 of it, a third of that at most in half a metre)
            #expect(most < 0.08, "\(name): \(most) of a coach at once")
            #expect(c.isHere ? least == 1 : least == 0, "\(name): \(least)")
        }
    }

    /// The level it is found on goes over in a moment, not at once; who comes new is there as it is.
    @Test nonisolated func itGoesOverFromLevelToLevel() {
        var l = LevelStay(), last: Float = 0
        #expect(!l.go(false, isNew: false, now: 10) && l.on == 0)
        for k in 1 ... 60 {
            let isGoing = l.go(true, isNew: false, now: 10 + Double(k) / 60)
            #expect(l.on >= last && l.on - last < 0.05 && isGoing == (l.on < 1))
            last = l.on
        }
        #expect(l.on == 1)
        var new = LevelStay(), opened = LevelStay()
        #expect(!new.go(true, isNew: false, now: 5) && new.on == 1)
        #expect(opened.go(true, isNew: true, now: 5) && opened.on == 0)
    }

    /// Whether the file that was missing can be read.
    private final class Door: Sendable { let isOpen = Mutex(false) }

    /// All kinds of vehicles, each of their cars in both of its shapes: a train is one thing, as long as any of its files is still to come it is plain, with it all of it goes over, and where one is missing all of it stays plain.
    @MainActor @Test func aTrainIsNeverHalfAModel() async throws {
        let fleet = try #require(VehicleRosterTests.fleet), here = CLLocationCoordinate2D(
            latitude: 46.9489,
            longitude: 7.4391
        )
        let mixed = fleet.formations.compactMap { n in fleet.make(n).map { (n, $0) } }
            .filter { Set($0.1.looks.map { fleet.cars[$0.car].file }).count > 1 }
        #expect(!mixed.isEmpty)
        for (name, make) in mixed.prefix(6) {
            let file = try #require(make.looks.last.map { fleet.cars[$0.car].file }), traffic = Traffic(),
                door = Door(),
                trains = TrafficPart(
                    roster: { fleet },
                    files: { $0 == file && !door.isOpen.withLock { $0 } ? nil : VehicleRosterTests.file($0) }
                )
            // (on land: without any the world draws nothing at all, and leaves the vehicles to the map)
            let made = await WorldPicture(feed: TileFeed(folder: URL.temporaryDirectory.appending(path: "no-world"))) {
                $0.add(GridPart(here, height: 540))
                $0.add(trains)
            }
            // (from where all of them have the simpler shape: none is between that and the finer one at the end)
            let p = try #require(made), camera = p.camera(here.latitude, here.longitude, 17.6, 50)
            trains.blend = { 1 }
            trains.models.again = 0
            // (its last cars are in the middle of the picture: those of the file that is missing, and the one before them)
            let last = make.looks.lastIndex { fleet.cars[$0.car].file != file } ?? 0,
                joint = make.parts[...last].reduce(0) { $0 + $1 + make.gap }
            var seen = 0, isReal = false
            for k in 0 ..< 1000 where !isReal {
                if k == 60 { door.isOpen.withLock { $0 = true } }
                p.renderer.gpu.arena.pause = 0
                traffic.begin(round: here)
                var x = Float(-joint)
                traffic.add(make.looks.enumerated().map { i, l in
                    defer { x += Float(make.parts[i] + make.gap) }
                    return Traffic.Coach(
                        rear: SIMD3(x, 0, 540),
                        width: Float(l.width),
                        front: SIMD3(x + Float(make.parts[i]), 0, 540),
                        height: Float(l.height),
                        colour: 0xff20_4060,
                        flags: Traffic.Coach.model(l)
                    )
                })
                trains.drive(traffic)
                await p.draw(camera)
                let c = trains.counts, models = c.whole + c.simple
                if k == 0 { seen = c.plain }
                // (with the file they all go over in the same frame)
                #expect(
                    k < 60 ? models == 0 && c.plain == seen : models == 0 && c.plain == seen || models == seen && c
                        .plain == 0,
                    "\(name), \(k): \(c)"
                )
                isReal = models == seen && !trains.isBetween
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(seen >= 2 && isReal, "\(name): \(seen) coaches")
        }
    }

    nonisolated private static let film = (
        shots: ProcessInfo.processInfo.environment["TRAIN_FILM"],
        folder: ProcessInfo.processInfo.environment["TRAIN_FILM_OUT"],
        cut: ProcessInfo.processInfo.environment["TRAIN_FILM_CUT"].flatMap(Float.init)
    )
    /// `TRAIN_FILM`: a file with "name light|dark station level-of-the-tracks level-shown zoom pitch bearing metres-a-frame rim|out formation[,formation]", one a line: the train goes in at the rim (`rim`) or out of it (`out`), a picture a
    /// frame into the folder `TRAIN_FILM_OUT` (`TRAIN_FILM_CUT`: how much is left out of one that is not on the level, to compare: 0.75 leaves a pale train over the pit), and what is seen of it in each: how much of the picture is another than without it.
    @MainActor @Test(.enabled(if: film.shots != nil && film.folder != nil, "no film is asked for"))
    func films() async throws {
        let list = try #require(Self.film.shots), folder = try #require(Self.film.folder),
            resources = LevelTests.resources, fleet = try #require(VehicleRosterTests.fleet)
        GroundDrawing.folder = resources.appending(path: "Data/Map")
        let feed = TileFeed(folder: URL.cachesDirectory.appending(path: "santiago-levels/world")), part = LevelPart(),
            trains = TrafficPart(roster: { fleet }, files: { VehicleRosterTests.file($0) }), traffic = Traffic()
        let p = try #require(await WorldPicture(size: CGSize(width: 402, height: 640), scale: 2, feed: feed) { r in
            r.add(LandPart()); r.add(part); r.add(TunnelPart())
            r.add(StationPart(file: { LevelTests.stations })); r.add(BuildingPart()); r.add(trains)
        })
        #expect(p.renderer.troubles == [])
        trains.blend = { 1 }
        for row in try String(contentsOfFile: list, encoding: .utf8).split(separator: "\n") where !row.hasPrefix("#") {
            let w = row.split(separator: " ").map(String.init), key = w[2]
            p.renderer.context.look = w[1] == "dark" ? .dark : .light
            let first = try await LevelWordsTests.scene(key), here = first.frame.place(.zero),
                start = p.camera(here.latitude, here.longitude, Double(w[5])!, Double(w[6])!, Double(w[7])!)
            func rest(_ camera: MapCamera) async throws {
                var quiet = 0, last = -1
                let from = Date()
                while quiet < 25, Date().timeIntervalSince(from) < 90 {
                    await p.draw(camera)
                    try await Task.sleep(for: .milliseconds(30))
                    let c = feed.counts, now = c.disk + c.network + c.empty
                    quiet = now == last && p.renderer.context.ground?.isThere == true && !feed.isBusy ? quiet + 1 : 0
                    last = now
                }
            }
            part.stand(nil)
            part.show(nil)
            traffic.begin(round: here)
            trains.drive(traffic)
            try await rest(start)
            let heights = try #require(p.renderer.context.ground?.heights), m = try LevelTests.model(key),
                s = try #require(LevelScene(m.0, m.1, stations: LevelTests.stations, land: { heights($0) }))
            let shown = s.floor(of: Double(w[4])!), way = try #require(Way(
                s,
                track: s.floor(of: Double(w[3])!),
                pit: shown
            )), step = Double(w[8])!, isOut = w[9] == "out", rim = isOut ? way.to : way.from
            let makes = try w[10].split(separator: ",").map { try #require(fleet.make(String($0)), "\($0)") }
            let long = makes[0].parts.reduce(0, +) + 6, look = s.frame.place(way.at(rim)),
                camera = p.camera(look.latitude, look.longitude, Double(w[5])!, Double(w[6])!, Double(w[7])!)
            part.stand(s)
            part.show(shown)
            func pose(_ head: Double) {
                traffic.begin(round: here)
                let train = way.train(makes[0], head: head)
                let all = p.renderer.context.levelSight.map { l in
                    l.seen(train, round: s.frame, on: l.has(train, round: s.frame) ? 1 : 0)
                } ?? []
                traffic.add(all.map { c in
                    var c = c
                    func moved(_ v: SIMD3<Float>) -> SIMD3<Float> {
                        let q = traffic.zero.metres(s.frame.place(SIMD2(Double(v.x), Double(v.y))))
                        return SIMD3(Float(q.x), Float(q.y), v.z)
                    }
                    c.lies(from: moved(c.rear), to: moved(c.front))
                    if let cut = Self.film.cut, c.cut > 0 { c.cut = cut }
                    return c
                })
                trains.drive(traffic)
            }
            try await rest(camera)
            pose(rim + long / 2)
            try await rest(camera)
            traffic.begin(round: here)
            trains.drive(traffic)
            for _ in 0 ..< 3 { await p.draw(camera) }
            let empty = Self.bytes(p)
            var seen: [Double] = [], n = 0
            for head in stride(from: rim - 12, through: rim + long + 12, by: step) {
                pose(head)
                await p.draw(camera)
                let now = Self.bytes(p)
                var sum = 0
                for i in stride(from: 0, to: now.count, by: 4) {
                    sum += min(
                        60,
                        abs(Int(now[i]) - Int(empty[i])) + abs(Int(now[i + 1]) - Int(empty[i + 1])) +
                            abs(Int(now[i + 2]) - Int(empty[i + 2]))
                    )
                }
                seen.append(Double(sum) / 60)
                p.write("\(folder)/\(w[0])-\(String(format: "%03d", n)).png")
                n += 1
            }
            let most = seen.max() ?? 1, steps = zip(seen, seen.dropFirst()).map { abs($1 - $0) / most }
            print(String(
                format: "FILM %@: %d frames, %.0f points at most, from one to the next %.1f %% at most, %.1f %% as a rule",
                w[0], n, most, (steps.max() ?? 0) * 100, steps.sorted()[steps.count / 2] * 100
            ))
        }
    }
    @MainActor private static func bytes(_ p: WorldPicture) -> [UInt8] {
        let row = p.picture.width * 4
        var v = [UInt8](repeating: 0, count: row * p.picture.height)
        p.picture.getBytes(
            &v,
            bytesPerRow: row,
            from: MTLRegionMake2D(0, 0, p.picture.width, p.picture.height),
            mipmapLevel: 0
        )
        return v
    }
}
