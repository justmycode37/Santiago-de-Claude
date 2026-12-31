// LOGIC_TEST
import CoreLocation
import Foundation
import QuartzCore
import simd
import Testing
@testable import Santiago

/// The journey's line on a ride, over real rides, their real land, bridges and tunnels (`RideHeightsTests`): it goes where its train goes, without a step or a kink no train could take.
nonisolated struct LineRideTests {
    init() throws {
        try RulesDoor.open()
    }

    /// What is drawn of one way with the eye over a place of it: the corners, and how high the line was at them before (each on the nearest deck that runs the same way, else on the land).
    struct Drawn { var corners: [WorldLines.Corner], old: [Double], ride: LineRide }

    static func files(_ w: RideHeightsTests.World) -> WorldRides.Files {
        WorldRides.Files(tracks: w.tracks)
    }

    /// The parts of a ride in tunnels, in shares of its length, to some metres.
    static func stretches(of way: [CLLocationCoordinate2D], _ mode: Kante_V1_Mode) -> [ClosedRange<Double>] {
        let line = LiveLine(way), n = max(1, Int(line.lengthKm * 50)),
            places = (0 ... n).compactMap { line.point(atKm: line.lengthKm * Double($0) / Double(n)) }
        guard places.count == n + 1 else { return [] }
        var out: [ClosedRange<Double>] = []
        for (k, isUnder) in TunnelHeights.along(from: Array(places.dropLast()), to: Array(places.dropFirst()), mode)
            .enumerated() where isUnder
        {
            let from = Double(k) / Double(n), to = Double(k + 1) / Double(n)
            if let last = out.last, last.upperBound >= from {
                out[out.count - 1] = last.lowerBound ... to
            } else { out.append(from ... to) }
        }
        return out
    }

    static func draw(
        _ w: RideHeightsTests.World,
        _ way: [CLLocationCoordinate2D],
        _ mode: Kante_V1_Mode,
        _ ride: LineRide,
        eye: CLLocationCoordinate2D,
        up: Double = 300,
        withOld: Bool = false
    ) -> Drawn {
        let rails = w.rails(ride.track.places), ground = RideHeightsTests.ground(w, rails), window = ride.window(
            eye,
            up: up
        )
        let shares = withOld ? stretches(of: way, mode) : []
        var l = WorldLines([WorldLine(ways: [way], tunnels: shares, on: .rail)], eye: eye, up: up)
        var old: [Double] = []
        if withOld {
            func lies(_ p: CLLocationCoordinate2D, _ toward: SIMD2<Double>) -> Double? {
                rails.lazy.compactMap { $0.height(at: p) }.first ?? w.bridges.carries(.rails, at: p, toward: toward)
                    .map { w.bridges.height(
                        $0,
                        at: p
                    ) { w.land.at($0) } } ?? w.land.at(p)
            }
            let found = l.corners.indices
                .map { i -> Double? in
                    let p = WorldLines.place(l.corners[i].at); return l.corners[i].tunnel == nil ? lies(
                        p,
                        l.toward(i)
                    ) : w.land.at(p)
                }
            old = l.heights(found) { p, toward, _ in lies(p, toward) }.map { $0 ?? .nan }
        }
        l.ride(0, ride, ride.heights(ground, nil, in: window?.places ?? 0 ..< 0), land: ground.land)
        return Drawn(corners: l.corners, old: old, ride: ride)
    }

    /// Pieces between two corners that rise or fall more than the way does there, and by how much too much at most; and where.
    static func steps(_ d: Drawn, _ h: [Double],
                      _ mode: Kante_V1_Mode) -> (count: Int, worst: Double, at: CLLocationCoordinate2D)
    {
        var out = (count: 0, worst: 0.0, at: CLLocationCoordinate2D())
        let sea = d.ride.track.sea
        for (i, (a, b)) in zip(d.corners, d.corners.dropFirst()).enumerated() where !h[i].isNaN && !h[i + 1].isNaN {
            let far = b.along - a.along, k = min(sea.count - 1, Int(b.along / WayHeights.step)),
                near = max(0, k - 25) ... min(
                    sea.count - 1,
                    k + 25
                )
            let own = zip(sea[near], sea[near].dropFirst()).map { abs($1 - $0) / WayHeights.step }.filter { !$0.isNaN }
                .max() ?? 0
            let most = 0.25 + max(RideProfile.steepest(mode), own) * 1.25 * far, rise = abs(h[i + 1] - h[i])
            if rise > most { out.count += 1; if rise - most > out.worst { (out.worst, out.at) = (
                rise - most,
                WorldLines.place(b.at)
            ) } }
        }
        return out
    }

    @Test func noLineOfARealRideHasAStepOrAKink() async throws {
        let w = try #require(RideHeightsTests.world), files = Self.files(w)
        struct Found: Sendable { var name: String, mode = Kante_V1_Mode.rail, new = 0, old = 0, worst = 0.0, was = 0.0,
                                     at = CLLocationCoordinate2D(), metres = 0.0, deep = 0, sharp = 0.0,
                                     sharpAt = CLLocationCoordinate2D(), dark = 0.0
        }
        let all = w.fixture.rides.filter { RideTrack.runsOnRails(Kante_V1_Mode(rawValue: $0.mode) ?? .rail) }
        let found = try await withThrowingTaskGroup(of: [Found].self) { g in
            for r in all {
                g.addTask {
                    let mode = Kante_V1_Mode(rawValue: r.mode) ?? .rail
                    return r.ways.compactMap { n in
                        let way = EncodedPath(w.fixture.ways[n].path).line.points
                        guard let ride = LineRide(way, mode, files) else { return nil }
                        var f = Found(name: r.name, mode: mode)
                        f.metres = ride.track.length
                        // (near enough everywhere: what is far from the eye is the survey's, and comes to the drawn heights on the way)
                        for k in stride(from: 0, to: ride.track.places.count, by: 700) {
                            let d = Self.draw(w, way, mode, ride, eye: ride.track.places[k], withOld: true),
                                h = d.corners.map { $0.height ?? .nan }
                            let new = Self.steps(d, h, mode), old = Self.steps(d, d.old, mode)
                            f.new += new.count
                            f.old += old.count
                            f.was = max(f.was, old.worst)
                            if new.worst > f.worst { (f.worst, f.at) = (new.worst, new.at) }
                            for (a, b) in zip(d.corners, d.corners.dropFirst()) {
                                f.dark = max(f.dark, Double(abs(a.deep - b.deep)) / max(1, b.along - a.along))
                                if a.deep == 1 { f.deep += 1 }
                            }
                            // sideways: from one piece of 20 m to the next
                            for j in d.corners.indices where d.corners[j].along - d.corners[0].along > 20 {
                                let c = d.corners[j]
                                guard let a = d.corners[..<j].last(where: { c.along - $0.along >= 20 }),
                                      let b = d.corners[j...].first(where: { $0.along - c.along >= 20 }),
                                      b.along - a.along < 70 else { continue }
                                let u = c.at - a.at, v = b.at - c.at, turn = abs(atan2(
                                    u.x * v.y - u.y * v.x,
                                    simd_dot(u, v)
                                )) * 180 / .pi
                                if turn > f.sharp { (f.sharp, f.sharpAt) = (turn, WorldLines.place(c.at)) }
                            }
                        }
                        return f
                    }
                }
            }
            return try await g.reduce(into: []) { $0 += $1 }
        }
        for f in found where ProcessInfo.processInfo.environment["RIDE_REPORT"] != nil {
            print(
                "line: \(f.name) \(Int(f.metres)) m, steps before \(f.old) up to \(f.was), now \(f.new) up to \(f.worst) at \(f.at.latitude),\(f.at.longitude); turns \(f.sharp) at \(f.sharpAt.latitude),\(f.sharpAt.longitude); deep \(f.deep), \(f.dark) a metre"
            )
        }
        #expect(found.count > 60 && found.reduce(0) { $0 + $1.metres } > 400_000)
        for f in found {
            #expect(
                f.new == 0,
                "\(f.name): \(f.new) steps, up to \(f.worst) m too much at \(f.at.latitude), \(f.at.longitude)"
            )
            #expect(f.dark < 0.045, "\(f.name): it goes under the ground at once")
            // (within 40 m: a tram round a street's corner, and the narrowest curves of the mountain railways)
            #expect(
                f.sharp < (f.mode == .tram ? 60 : 40),
                "\(f.name): a turn of \(f.sharp)° at \(f.sharpAt.latitude), \(f.sharpAt.longitude)"
            )
        }
        #expect(found.count { $0.deep > 0 } > 10, "some of them go through tunnels")
        #expect(found.reduce(0) { $0 + $1.old } > 50, "each place on what is nearest was rough")
    }

    /// Below the marshalling yard in the Limmattal the S12 goes under a flyover that runs nearly the way it does: the line hopped up on it before the tunnel, 8 m high, and down again.
    @Test func besideAFlyoverTheLineStaysOnItsOwnTrack() throws {
        let w = try #require(RideHeightsTests.world),
            r = try #require(w.fixture.rides.first { $0.name.hasPrefix("S12 ") }),
            way = EncodedPath(w.fixture.ways[r.ways[0]].path).line.points
        let ride = try #require(LineRide(way, .rail, Self.files(w))), eye = CLLocationCoordinate2D(
            latitude: 47.42185,
            longitude: 8.386
        )
        let d = Self.draw(w, way, .rail, ride, eye: eye, withOld: true),
            here = d.corners.indices.filter { LiveGeo.distM(
                WorldLines.place(d.corners[$0].at),
                eye
            ) < 400 }
        let old = here.map { d.old[$0] }, new = here.compactMap { d.corners[$0].height }
        #expect(old.max()! - old.min()! > 6, "\(old)")
        #expect(new.count == here.count && new.max()! - new.min()! < 3 && new.max()! < 393, "\(new)")
        #expect(here.contains { d.corners[$0].deep == 1 } && here.contains { d.corners[$0].deep == 0 })
    }

    @Test func aTunnelBeginsAndEndsSoftly() {
        func deep(_ s: String) -> [Float] {
            LineRide.deep(s.map { $0 == "#" })
        }
        let long = deep("....####################....")
        #expect(long[3] == 0 && long[4] > 0 && long[4] < 0.05 && long[13] == 1 && long[24] == 0)
        #expect(zip(long, long.dropFirst()).allSatisfy { abs($0 - $1) < 0.25 })
        #expect(deep(".....#####.....").allSatisfy { $0 == 0 }, "a bridge over the tracks is no tunnel")
        #expect(
            deep("##############...##############")
                .allSatisfy { $0 > 0.99 || $0 < 1 } && deep("##############...##############")[15] == 1,
            "nor is a shaft its end"
        )
        #expect(deep("##########....").first == 1, "it begins in the tunnel")
    }

    /// Where a level of a station is looked at the line lies on that, and comes there from its own height without a step.
    @Test func itComesToALevelSoftly() throws {
        let way = stride(from: 0.0, through: 1000, by: 10).map { LiveGeo.offset(
            CLLocationCoordinate2D(latitude: 47, longitude: 8),
            east: $0,
            north: 0
        ) }
        var line = WorldLine(ways: [way], on: .road)
        line.heights = way.indices.map { (40 ... 60).contains($0) ? 494 : .nan }
        let ride = try #require(LineRide(way, .bus, WorldRides.Files(tracks: nil))),
            ground = RideHeightsTests.ground { _ in 500 }
        var l = WorldLines([line], eye: way[50], up: 100)
        l.ride(
            0,
            ride,
            ride.heights(ground, nil, in: try #require(ride.window(way[50], up: 100)).places),
            land: ground.land
        )
        let h = l.corners.map { $0.height ?? .nan }
        #expect(h.first == 500 && h.min() == 494 && h.allSatisfy { (494 ... 500).contains($0) })
        #expect(zip(h, h.dropFirst()).allSatisfy { abs($0 - $1) < 0.95 }, "\(h)")
    }

    /// The line of a whole ride, and each of its trains from one stop to the next on the kilometre it is on: the same height, to a forearm near the eye, as a rule to a hair.
    @Test func theLineIsAsHighAsTheTrainOnIt() async throws {
        let w = try #require(RideHeightsTests.world), files = Self.files(w)
        struct Found: Sendable { var name: String, off: [Double], at: CLLocationCoordinate2D }
        let all = w.fixture.rides.filter { RideTrack.runsOnRails(Kante_V1_Mode(rawValue: $0.mode) ?? .rail) }
        let found = await withTaskGroup(of: Found?.self) { g in
            for r in all {
                g.addTask {
                    let mode = Kante_V1_Mode(rawValue: r.mode) ?? .rail
                    // (one way from the first stop to the last, as the journey has it; what the engine left out between two is not there)
                    var leg: [CLLocationCoordinate2D] = [], hops: [(way: LiveLine, from: Double)] = []
                    for n in r.ways {
                        let l = EncodedPath(w.fixture.ways[n].path).line
                        if let last = leg.last, let first = l.points.first, LiveGeo.distM(last, first) > 1 { continue }
                        hops.append((
                            l,
                            LiveGeo.lengthKm(leg) * 1000 + (leg.last.map { LiveGeo.distM($0, l.points[0]) } ?? 0)
                        ))
                        leg += l.points
                    }
                    guard let ride = LineRide(leg, mode, files) else { return nil }
                    var out = Found(name: r.name, off: [], at: leg[0]), worst = 0.0
                    for hop in hops {
                        guard let track = RideTrack(hop.way, mode, w.tracks) else { continue }
                        let ground = RideHeightsTests.ground(w, w.rails(track.places)),
                            n = Int(WorldRides.reach / WayHeights.step)
                        for middle in stride(from: 500.0, to: max(501, track.length), by: 1000) {
                            let k = Int(middle / WayHeights.step),
                                part = (k - n ..< k + n + 1).clamped(to: 0 ..< track.places.count)
                            guard !part.isEmpty, let h = RideProfile.heights(track, ground, in: part),
                                  let eye = hop.way.point(atKm: min(
                                      middle,
                                      track.length
                                  ) / 1000), let window = ride.window(eye, up: 300) else { continue }
                            let line = ride.heights(
                                RideHeightsTests.ground(w, w.rails(Array(ride.track.places[window.places]))),
                                nil,
                                in: window.places
                            )
                            for m in stride(from: max(0, middle - 500), to: min(track.length, middle + 500), by: 25) {
                                let i = Int(m / WayHeights.step), p = track.places[i]
                                guard let sea = ride.at(
                                    hop.from + Double(i) * WayHeights.step,
                                    line,
                                    land: w.land.at(p)
                                )?.sea else { continue }
                                let off = abs(sea - Double(h.heights[i]))
                                out.off.append(off)
                                if off > worst { (worst, out.at) = (off, p) }
                            }
                        }
                    }
                    return out
                }
            }
            var out: [Found] = []
            for await f in g { if let f { out.append(f) } }
            return out
        }
        let off = found.flatMap(\.off).sorted()
        if ProcessInfo.processInfo.environment["RIDE_REPORT"] != nil {
            print(
                "train: \(off.count) places, half within \(off[off.count / 2]), 99 % within \(off[off.count * 99 / 100]), 99.9 % within \(off[off.count * 999 / 1000]), most \(off.last!)"
            )
            for f in found.sorted(by: { $0.off.max() ?? 0 > $1.off.max() ?? 0 })
                .prefix(14) { print("train: \(f.name) \(f.off.max() ?? 0) at \(f.at.latitude),\(f.at.longitude)") }
        }
        #expect(off.count > 10_000 && off[off.count / 2] < 0.02 && off[off.count * 99 / 100] < 0.25)
        for f in found { #expect(
            f.off.max() ?? 0 < 0.6,
            "\(f.name): \(f.off.max() ?? 0) m at \(f.at.latitude), \(f.at.longitude)"
        ) }
    }

    /// Through an open level the line has more points: it is the same ride, not looked for again, and everywhere as high as with those it had.
    @Test func aLineWithMorePointsIsTheSameRide() throws {
        let w = try #require(RideHeightsTests.world),
            r = try #require(w.fixture.rides.first { $0.name.hasPrefix("S12 ") }),
            way = EncodedPath(w.fixture.ways[r.ways[0]].path).line.points
        let ride = try #require(LineRide(way, .rail, Self.files(w))), middle = way[way.count / 2],
            ground = RideHeightsTests.ground(
                w,
                w.rails(ride.track.places)
            )
        let finer = LevelStretches.fine(way, round: middle) { LiveGeo.distM($0, middle) < 1500 }
        #expect(finer.count > way.count + 50)
        let window = try #require(ride.window(middle, up: 300)), h = ride.heights(ground, nil, in: window.places)
        let known = LinePart.Ride(way: way, mode: .rail, it: ride, heights: h, window: window)
        #expect(known.isOf(WorldLine(ways: [finer], ride: .rail, plain: way)) && known.isOf(WorldLine(
            ways: [way],
            ride: .rail
        )) && !known.isOf(WorldLine(ways: [finer], ride: .rail)) && !known.isOf(WorldLine(ways: [way], ride: .tram)))
        var a = WorldLines([WorldLine(ways: [way])], eye: middle, up: 300), b = WorldLines(
            [WorldLine(ways: [finer], plain: way)],
            eye: middle,
            up: 300
        )
        a.ride(0, ride, h, land: ground.land)
        b.ride(0, ride, h, cum: ride.metres(of: finer), land: ground.land)
        let cum = LiveLine(way).cum
        for c in b.corners {
            let p = WorldLines.place(c.at), on = try #require(LiveLine(way).project(p)), asked = LinePart.height(
                [known],
                along: way,
                .rail,
                metres: on.km * 1000,
                land: ground.land(p)?.sea
            )
            #expect(abs(try #require(c.height) - (try #require(asked))) < 0.06, "at \(on.km) km of \(cum.last!)")
        }
        #expect(a.corners.allSatisfy { k in
            b.corners.contains { abs($0.along - k.along) < 6 && abs($0.height! - k.height!) < 0.3 }
        })
        #expect(LinePart.height([known], along: finer, .rail, metres: 100, land: nil) == nil && LinePart.height(
            [known],
            along: way,
            .bus,
            metres: 100,
            land: nil
        ) == nil)
    }

    /// How long one ride takes to be found on the tracks: only told.
    @Test(.enabled(if: ProcessInfo.processInfo
            .environment["RIDE_REPORT"] != nil)) func howLongARideIsLookedFor() throws
    {
        let w = try #require(RideHeightsTests.world), files = Self.files(w)
        let long = try #require(w.fixture.ways.map { EncodedPath($0.path).line }.max { $0.lengthKm < $1.lengthKm }),
            began = CACurrentMediaTime(), ride = try #require(LineRide(
                long.points,
                .rail,
                files
            )), found = CACurrentMediaTime()
        _ = ride.heights(RideHeightsTests.ground(w, []), nil, in: 0 ..< 1000)
        print(
            "ride: \(long.lengthKm) km, \(ride.track.places.count) places, found in \((found - began) * 1000) ms, heights \((CACurrentMediaTime() - found) * 1000) ms"
        )
    }
}
