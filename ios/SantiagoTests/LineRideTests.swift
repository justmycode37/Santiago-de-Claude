// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The journey's line on a ride, over real rides, their real land, bridges and tunnels (`RideHeightsTests`): it goes where its train goes, without a step or a kink no train could take.
nonisolated struct LineRideTests {
    /// What is drawn of one way with the eye over a place of it: the corners, and how high the line was at them before (each on the nearest deck that runs the same way, else on the land).
    struct Drawn { var corners: [WorldLines.Corner], old: [Double], ride: LineRide }

    static func files(_ w: RideHeightsTests.World) -> WorldRides.Files { WorldRides.Files(tracks: w.tracks, tunnels: w.tunnels, deep: nil) }

    static func draw(_ w: RideHeightsTests.World, _ way: [CLLocationCoordinate2D], _ mode: Kante_V1_Mode, _ ride: LineRide, eye: CLLocationCoordinate2D, up: Double = 300, withOld: Bool = false) -> Drawn {
        let rails = w.rails(ride.track.places), ground = RideHeightsTests.ground(w, rails), window = ride.window(eye, up: up)
        let shares = withOld ? w.tunnels.stretches(of: way, mode == .tram ? .tram : .train) : []
        var l = WorldLines([WorldLine(ways: [way], tunnels: shares, on: .rail)], eye: eye, up: up)
        var old: [Double] = []
        if withOld {
            func lies(_ p: CLLocationCoordinate2D, _ toward: SIMD2<Double>) -> Double? {
                rails.lazy.compactMap { $0.height(at: p) }.first ?? w.bridges.carries(.rails, at: p, toward: toward).map { w.bridges.height($0, at: p) { w.land.at($0) } } ?? w.land.at(p)
            }
            let found = l.corners.indices.map { i -> Double? in let p = WorldLines.place(l.corners[i].at); return l.corners[i].tunnel == nil ? lies(p, l.toward(i)) : w.land.at(p) }
            old = l.heights(found) { p, toward, _ in lies(p, toward) }.map { $0 ?? .nan }
        }
        l.ride(0, ride, ride.heights(ground, nil, in: window?.places ?? 0..<0), land: ground.land)
        return Drawn(corners: l.corners, old: old, ride: ride)
    }

    /// Pieces between two corners that rise or fall more than the way does there, and by how much too much at most; and where.
    static func steps(_ d: Drawn, _ h: [Double], _ mode: Kante_V1_Mode) -> (count: Int, worst: Double, at: CLLocationCoordinate2D) {
        var out = (count: 0, worst: 0.0, at: CLLocationCoordinate2D())
        let sea = d.ride.track.sea
        for (i, (a, b)) in zip(d.corners, d.corners.dropFirst()).enumerated() where !h[i].isNaN && !h[i + 1].isNaN {
            let far = b.along - a.along, k = min(sea.count - 1, Int(b.along / WayHeights.step)), near = max(0, k - 25)...min(sea.count - 1, k + 25)
            let own = zip(sea[near], sea[near].dropFirst()).map { abs($1 - $0) / WayHeights.step }.filter { !$0.isNaN }.max() ?? 0
            let most = 0.25 + max(RideProfile.steepest(mode), own) * 1.25 * far, rise = abs(h[i + 1] - h[i])
            if rise > most { out.count += 1; if rise - most > out.worst { (out.worst, out.at) = (rise - most, WorldLines.place(b.at)) } }
        }
        return out
    }

    @Test func noLineOfARealRideHasAStepOrAKink() async throws {
        let w = try #require(RideHeightsTests.world), files = Self.files(w)
        struct Found: Sendable { var name: String, mode = Kante_V1_Mode.rail, new = 0, old = 0, worst = 0.0, was = 0.0, at = CLLocationCoordinate2D(), metres = 0.0, deep = 0, sharp = 0.0, sharpAt = CLLocationCoordinate2D(), dark = 0.0 }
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
                            let d = Self.draw(w, way, mode, ride, eye: ride.track.places[k], withOld: true), h = d.corners.map { $0.height ?? .nan }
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
                                guard let a = d.corners[..<j].last(where: { c.along - $0.along >= 20 }), let b = d.corners[j...].first(where: { $0.along - c.along >= 20 }), b.along - a.along < 70 else { continue }
                                let u = c.at - a.at, v = b.at - c.at, turn = abs(atan2(u.x * v.y - u.y * v.x, simd_dot(u, v))) * 180 / .pi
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
            print("line: \(f.name) \(Int(f.metres)) m, steps before \(f.old) up to \(f.was), now \(f.new) up to \(f.worst) at \(f.at.latitude),\(f.at.longitude); turns \(f.sharp) at \(f.sharpAt.latitude),\(f.sharpAt.longitude); deep \(f.deep), \(f.dark) a metre")
        }
        #expect(found.count > 60 && found.reduce(0) { $0 + $1.metres } > 400_000)
        for f in found {
            #expect(f.new == 0, "\(f.name): \(f.new) steps, up to \(f.worst) m too much at \(f.at.latitude), \(f.at.longitude)")
            #expect(f.dark < 0.045, "\(f.name): it goes under the ground at once")
            // (within 40 m: a tram round a street's corner, and the narrowest curves of the mountain railways)
            #expect(f.sharp < (f.mode == .tram ? 60 : 40), "\(f.name): a turn of \(f.sharp)° at \(f.sharpAt.latitude), \(f.sharpAt.longitude)")
        }
        #expect(found.count { $0.deep > 0 } > 10, "some of them go through tunnels")
        #expect(found.reduce(0) { $0 + $1.old } > 50, "each place on what is nearest was rough")
    }

    /// Below the marshalling yard in the Limmattal the S12 goes under a flyover that runs nearly the way it does: the line hopped up on it before the tunnel, 8 m high, and down again.
    @Test func besideAFlyoverTheLineStaysOnItsOwnTrack() throws {
        let w = try #require(RideHeightsTests.world), r = try #require(w.fixture.rides.first { $0.name.hasPrefix("S12 ") }), way = EncodedPath(w.fixture.ways[r.ways[0]].path).line.points
        let ride = try #require(LineRide(way, .rail, Self.files(w))), eye = CLLocationCoordinate2D(latitude: 47.42185, longitude: 8.386)
        let d = Self.draw(w, way, .rail, ride, eye: eye, withOld: true), here = d.corners.indices.filter { LiveGeo.distM(WorldLines.place(d.corners[$0].at), eye) < 400 }
        let old = here.map { d.old[$0] }, new = here.compactMap { d.corners[$0].height }
        #expect(old.max()! - old.min()! > 6, "\(old)")
        #expect(new.count == here.count && new.max()! - new.min()! < 3 && new.max()! < 393, "\(new)")
        #expect(here.contains { d.corners[$0].deep == 1 } && here.contains { d.corners[$0].deep == 0 })
    }

    @Test func aTunnelBeginsAndEndsSoftly() {
        func deep(_ s: String) -> [Float] { LineRide.deep(s.map { $0 == "#" }) }
        let long = deep("....####################....")
        #expect(long[3] == 0 && long[4] > 0 && long[4] < 0.05 && long[13] == 1 && long[24] == 0)
        #expect(zip(long, long.dropFirst()).allSatisfy { abs($0 - $1) < 0.25 })
        #expect(deep(".....#####.....").allSatisfy { $0 == 0 }, "a bridge over the tracks is no tunnel")
        #expect(deep("##############...##############").allSatisfy { $0 > 0.99 || $0 < 1 } && deep("##############...##############")[15] == 1, "nor is a shaft its end")
        #expect(deep("##########....").first == 1, "it begins in the tunnel")
    }

    /// Where a level of a station is looked at the line lies on that, and comes there from its own height without a step.
    @Test func itComesToALevelSoftly() throws {
        let way = stride(from: 0.0, through: 1000, by: 10).map { LiveGeo.offset(CLLocationCoordinate2D(latitude: 47, longitude: 8), east: $0, north: 0) }
        var line = WorldLine(ways: [way], on: .road)
        line.heights = way.indices.map { (40...60).contains($0) ? 494 : .nan }
        let ride = try #require(LineRide(way, .bus, WorldRides.Files(tracks: nil, tunnels: nil, deep: nil))), ground = RideHeightsTests.ground { _ in 500 }
        var l = WorldLines([line], eye: way[50], up: 100)
        l.ride(0, ride, ride.heights(ground, nil, in: try #require(ride.window(way[50], up: 100)).places), land: ground.land)
        let h = l.corners.map { $0.height ?? .nan }
        #expect(h.first == 500 && h.min() == 494 && h.allSatisfy { (494...500).contains($0) })
        #expect(zip(h, h.dropFirst()).allSatisfy { abs($0 - $1) < 0.95 }, "\(h)")
    }
}
