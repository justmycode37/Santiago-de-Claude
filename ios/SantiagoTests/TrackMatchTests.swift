// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// Real ways of trains, trams and rack railways on 27 December 2026 (`Fixtures/track-ways.json`), first those that lay furthest beside the drawn rails: until version 15 a train went along the engine's line,
/// which is rounded to a metre and up to 36 m beside the rails.
nonisolated struct TrackMatchTests {
    struct Fixture: Decodable { var name: String, mode: Int, path: String, at: [Double]? }
    struct World: Sendable { var tracks: RailTracks, net: TrackNet, ways: [(name: String, mode: Kante_V1_Mode, own: LiveLine, at: CLLocationCoordinate2D?)] }
    static let world: World? = try? {
        guard let tracks = RailTracks(try RepoFiles.data("ios/Santiago/Resources/Data/Map/rails.bin")) else { return nil }
        let all: [Fixture] = try RepoFiles.json("ios/SantiagoTests/Fixtures/track-ways.json")
        return World(tracks: tracks, net: TrackNet(tracks), ways: all.map { f in
            (f.name, Kante_V1_Mode(rawValue: f.mode) ?? .rail, EncodedPath(f.path).line, f.at.map { CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) })
        })
    }()

    /// How far a line is from the nearest track that goes its way, every few metres; where there is none near the engine's own way (abroad) it does not count.
    private static func off(_ l: LiveLine, _ own: LiveLine, _ tracks: RailTracks, _ mode: Kante_V1_Mode, step: Double = 5) -> [(km: Double, off: Double)] {
        stride(from: step, to: l.lengthKm * 1000 - step, by: step).compactMap { d in
            let km = d / 1000
            guard let a = l.point(atKm: km - 0.002), let p = l.point(atKm: km), let b = l.point(atKm: km + 0.002), let q = own.point(atKm: km), case let v = LiveGeo.xy(b, from: a), hypot(v.x, v.y) > 0.1 else { return nil }
            let to = SIMD2(v.x, v.y) / hypot(v.x, v.y)
            func away(_ c: CLLocationCoordinate2D) -> Double? { tracks.places(near: c, room: 45).first { abs(simd_dot($0.toward, to)) > 0.9 && (mode == .funicular || !tracks.kind(of: $0.line).contains(.funicular)) }?.away }
            return away(q) == nil ? nil : (km, away(p) ?? 45)
        }
    }

    @Test func everyWayIsOnTheDrawnRails() throws {
        let w = try #require(Self.world)
        var before: [Double] = [], after: [Double] = []
        #expect(w.ways.count > 30)
        for (name, mode, own, at) in w.ways {
            let l = try #require(w.net.match(own, mode), "\(name)"), now = Self.off(l, own, w.tracks, mode), was = Self.off(own, own, w.tracks, mode)
            let worst = try #require(now.max { $0.off < $1.off })
            #expect(worst.off < 0.3, "\(name): \(worst.off) m beside the rails, \(worst.km) km on, at \(String(describing: l.point(atKm: worst.km)))")
            // (beside the track it is on now: another one may be nearer)
            if let at { #expect(own.points.indices.dropFirst().contains { k in
                let p = LiveGeo.pointAt(own.points, own.cum, km: (own.cum[k - 1] + own.cum[k]) / 2)
                return [p, own.points[k]].contains { q in LiveGeo.distM(q, at) < 300 && l.project(q).map { $0.d > 1.5 } == true }
            }, "\(name): it was beside them there") }
            before += was.map(\.off)
            after += now.map(\.off)
        }
        #expect(before.filter { $0 > 1 }.count > before.count / 50 && after.filter { $0 > 0.05 }.count < after.count / 500, "\(before.filter { $0 > 1 }.count) of \(before.count) looks were over a metre off, \(after.filter { $0 > 0.05 }.count) are over 5 cm")
    }

    /// A funicular without a loop lies on the survey's track (the Sunnegga's was 5.6 m beside it, that at Neuchâtel's station 8); one with a loop keeps its own side of it.
    @Test func aFunicularLiesOnItsTrackToo() throws {
        let w = try #require(Self.world), way = try #require(w.ways.first { $0.name == "FUN Neuchâtel-gare" }).own
        func laid(_ text: String) throws -> EncodedPath {
            let p = Polyline.decode(text, precision: Polyline.hopPrecision)
            var v = VehicleHop(from: p[0], to: p[p.count - 1], dep: 0, arr: 90, nextSeq: 2, mode: .funicular)
            v.way = HopWayData()
            v.way?.path = EncodedPath(text, side: .of(.funicular))
            return try #require(w.net.lay(v).way?.path)
        }
        let l = try laid(Polyline.encode(way.points, precision: Polyline.hopPrecision)).line
        #expect(way.points.contains { l.project($0).map { $0.d > 6 } == true })
        for (_, off) in Self.off(l, way, w.tracks, .funicular) { #expect(off < 0.3) }
        let loop = try laid(FunicularTracksTests.up).line, own = TrackSide(passes: true).line(Polyline.decode(FunicularTracksTests.up, precision: Polyline.hopPrecision))
        #expect(loop.loop != nil && zip(loop.points, own.points).allSatisfy { LiveGeo.distM($0, $1) < 0.001 })
        // (the line of a journey goes the same way, measured as it was)
        let points = Polyline.decode(FunicularTracksTests.up, precision: Polyline.hopPrecision), journey = try #require(w.net.lay(points, stops: [(0, points[0]), (points.count - 1, points[points.count - 1])], .funicular))
        #expect(abs(journey.lengthKm - LiveGeo.lengthKm(points)) < 0.00001 && own.points.count == journey.points.count)
    }

    /// No step to the side, no way back, no hurry: each metre of it is a metre of the engine's way, near where that is.
    @Test func itNeverJumps() throws {
        let w = try #require(Self.world)
        for (name, mode, own, _) in w.ways {
            let l = try #require(w.net.match(own, mode))
            #expect(abs(l.lengthKm - own.lengthKm) < 0.00001 && zip(l.cum, l.cum.dropFirst()).allSatisfy { $0 < $1 }, "\(name)")
            for d in stride(from: 0.0, to: l.lengthKm - 0.06, by: 0.02) {
                let a = try #require(l.point(atKm: d)), b = try #require(l.point(atKm: d + 0.02)), c = try #require(l.point(atKm: d + 0.04)), q = try #require(own.point(atKm: d))
                #expect(abs(LiveGeo.distM(a, b) / 20 - 1) < 0.3 && LiveGeo.distM(a, q) < 60, "\(name) at \(d): \(LiveGeo.distM(a, b)) m, \(LiveGeo.distM(a, q)) m from the engine's")
                if mode == .rail { #expect(LiveGeo.turn(LiveGeo.bearing(a, b), LiveGeo.bearing(b, c)) < 40, "\(name) at \(d)") }
            }
        }
    }

    /// What is on its way, stands and goes on lies on one track all through, for a tram as for a train.
    @Test func aTramStandsOnItsTrackToo() throws {
        let w = try #require(Self.world), (_, _, own, _) = try #require(w.ways.first { $0.mode == .tram && $0.own.lengthKm > 0.3 })
        let k = own.points.count / 2, text = { (p: ArraySlice<CLLocationCoordinate2D>) in Polyline.encode(Array(p), precision: Polyline.hopPrecision) }, stop = own.points[k]
        var v = VehicleHop(from: stop, to: stop, dep: 0, arr: 0, nextSeq: 2, point: stop, mode: .tram)
        v.behind = HopWayData(path: text(own.points[...k]))
        v.onward = OnwardHop(nextSeq: 3, to: own.points[own.points.count - 1], dep: 0, arr: 60, way: HopWayData(path: text(own.points[k...])))
        let l = w.net.lay(v), a = try #require(l.behind?.path?.line.points.last), b = try #require(l.onward?.way.path?.line.points.first), p = try #require(l.point)
        #expect(LiveGeo.distM(a, b) < 0.5 && LiveGeo.distM(a, p) < 0.01)
        #expect(try #require(w.tracks.places(near: p, room: 5).first).away < 0.1)
        #expect(l.behind?.path == v.behind?.path && l.onward?.way.path == v.onward?.way.path, "the same ways for all that tells one from another")
        v.mode = .bus
        #expect(w.net.lay(v).point.map { LiveGeo.distM($0, stop) < 0.001 } == true)
    }

    /// At the end of its line half of a tram is beyond its way: on the tracks there, round the loop or straight on, not out over the street in the curve it came in.
    @Test func aTramAtItsLinesEndIsOnTheTracks() throws {
        let w = try #require(Self.world), bodies = VehicleBodies(paths: HopPaths())
        var was = 0.0, looks = 0
        for (name, _, own, _) in w.ways where name.hasPrefix("T ") {
            for points in [own.points, own.points.reversed()] {
                var v = VehicleHop(from: points[0], to: points[points.count - 1], dep: 0, arr: 90, nextSeq: 2, way: HopWayData(path: Polyline.encode(points, precision: Polyline.hopPrecision)), mode: .tram)
                func off(_ v: VehicleHop) throws -> Double {
                    let body = LiveLine(try #require(bodies.body(v, share: 1, length: 43, before: nil)))
                    return stride(from: 1.0, to: body.lengthKm * 1000 - 1, by: 2).compactMap { d in body.point(atKm: d / 1000).flatMap { w.tracks.places(near: $0, room: 45).first?.away } }.max() ?? 45
                }
                v = w.net.lay(v)
                #expect(try off(v) < 0.1, "\(name)")
                looks += 1
                v.way?.beyond = nil
                was = max(was, try off(v))
            }
        }
        #expect(looks >= 6 && was > 0.3, "\(was) m beside them without")
    }

    /// A journey's line, its train and the rails are one way, also where nobody says which points of the way its stops are: before the Limmattal tunnel the engine's has corners and leaves its track, and in the
    /// Schöllenen gorge the curves are tight.
    @Test func aJourneysLineItsTrainAndTheRailsAreOne() throws {
        struct Rides: Decodable { struct Ride: Decodable { var name: String, mode: Int, ways: [Int] }; struct Way: Decodable { var path: String }; var rides: [Ride], ways: [Way] }
        let w = try #require(Self.world), all: Rides = try RepoFiles.json("ios/SantiagoTests/Fixtures/ride-heights.json")
        for (name, near, stop, wasOff, wasBent) in [("S12 Zürich HB", (47.42185, 8.386), (47.40577, 8.40475), 1.0, 1.0), ("R44 Göschenen", (46.6560, 8.5880), nil, 0.3, 1.0)] {
            let r = try #require(all.rides.first { $0.name.hasPrefix(name) }), own = EncodedPath(all.ways[r.ways[0]].path).line, points = own.points, last = points.count - 1
            // (the line, of the whole ride, and the train, which goes from stop to stop)
            var leg = Kante_V1_RideLeg()
            leg.line.mode = .rail
            leg.path = Polyline.encode(points)
            (leg.from.quay.pos, leg.to.quay.pos) = (Kante_V1_Coord(points[0]), Kante_V1_Coord(points[last]))
            (leg.from.seq, leg.to.seq) = (1, 2)
            let ride = JourneyRide(legs: [leg]), line = try #require(w.net.lay(ride), "\(name)"), known = TrackNet.Matched()
            #expect(JourneyGeometry.rideStops(ride) == nil && abs(line.lengthKm - own.lengthKm) < 0.001)
            let cut = stop.flatMap { s in points.indices.min { LiveGeo.distM(points[$0], .init(latitude: s.0, longitude: s.1)) < LiveGeo.distM(points[$1], .init(latitude: s.0, longitude: s.1)) } }
            let trains = try [0...(cut ?? last), (cut ?? last)...last].filter { $0.count > 1 }.map { part in
                let p = Array(points[part]), v = VehicleHop(from: p[0], to: p[p.count - 1], dep: 0, arr: 90, nextSeq: 2, way: HopWayData(path: Polyline.encode(p, precision: Polyline.hopPrecision)), mode: .rail)
                return (from: own.cum[part.lowerBound], line: try #require(w.net.lay(v, known).way?.path).line)
            }
            let middle = try #require(own.project(.init(latitude: near.0, longitude: near.1))).km
            func train(_ km: Double) -> CLLocationCoordinate2D? { trains.last { $0.from <= km }.flatMap { $0.line.point(atKm: km - $0.from) } }
            var rails = (was: 0.0, now: 0.0), apart = (was: 0.0, now: 0.0), bent = (was: 0.0, now: 0.0)
            for km in stride(from: max(0.02, middle - 1), to: min(own.lengthKm - 0.02, middle + 1), by: 0.005) {
                func turn(_ l: LiveLine) -> Double {
                    guard let a = l.point(atKm: km - 0.01), let p = l.point(atKm: km), let b = l.point(atKm: km + 0.01) else { return 0 }
                    let d = abs(LiveGeo.bearing(a, p) - LiveGeo.bearing(p, b))
                    return min(d, 360 - d)
                }
                func off(_ l: LiveLine) -> Double {
                    guard let a = l.point(atKm: km - 0.002), let p = l.point(atKm: km), let b = l.point(atKm: km + 0.002) else { return 45 }
                    let v = LiveGeo.xy(b, from: a), to = SIMD2(v.x, v.y) / max(1e-9, hypot(v.x, v.y))
                    return w.tracks.places(near: p, room: 45).first { abs(simd_dot($0.toward, to)) > 0.9 }?.away ?? 45
                }
                let t = try #require(train(km))
                rails = (max(rails.was, off(own)), max(rails.now, off(line)))
                apart = (max(apart.was, LiveGeo.distM(own.point(atKm: km)!, t)), max(apart.now, LiveGeo.distM(line.point(atKm: km)!, t)))
                bent = (max(bent.was, turn(own)), max(bent.now, turn(line)))
            }
            #expect(rails.now < 0.1 && apart.now < 0.1 && bent.now < bent.was, "\(name): \(rails.now) m beside the rails, \(apart.now) m from its train, \(bent.now)° in 10 m")
            #expect(rails.was > wasOff && apart.was > wasBent, "\(name): it was \(rails.was) and \(apart.was) m")
        }
    }

    // MARK: Made-up tracks

    private static func at(_ e: Double, _ n: Double) -> CLLocationCoordinate2D { LiveGeo.offset(CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44), east: e, north: n) }
    private static func north(_ l: LiveLine, _ e: Double) -> Double { LiveGeo.xy(l.point(atKm: e / 1000)!, from: at(0, 0)).y }
    private static func way(_ to: Double, _ north: (Double) -> Double) -> LiveLine { LiveLine(stride(from: 0, through: to, by: 25).map { at($0, north($0)) }) }
    private static func made(_ lines: [[(Double, Double)]]) throws -> TrackNet { try TrackNetTests.made(lines.map { $0.map { SIMD3($0.0, $0.1, 500) } }).net }

    /// The engine's line wanders off between two tracks: the train stays on its own, and goes over to the other one only by points.
    @Test func itChangesItsTrackOnlyOverPoints() throws {
        let two: [[(Double, Double)]] = [[(-100, 0), (1000, 0)], [(1000, 0), (3000, 0)], [(-100, 4), (1080, 4)], [(1080, 4), (3000, 4)]], points: [[(Double, Double)]] = [[(1000, 0), (1080, 4)]]
        let astray = Self.way(2500) { $0 > 800 && $0 < 900 ? 2.6 : 0.4 }
        let l = try #require(try Self.made(two).match(astray, .rail))
        for e in stride(from: 0.0, through: 2500, by: 10) { #expect(abs(Self.north(l, e)) < 0.1, "\(e)") }
        let over = Self.way(2500) { $0 < 1000 ? 0.4 : $0 > 1080 ? 3.6 : 0.4 + ($0 - 1000) / 25 }
        let m = try #require(try Self.made(two + points).match(over, .rail))
        #expect(abs(Self.north(m, 990)) < 0.1 && abs(Self.north(m, 1040) - 2) < 0.2 && abs(Self.north(m, 1100) - 4) < 0.1 && abs(Self.north(m, 2400) - 4) < 0.1)
    }

    /// On no track of the survey (abroad, a new line) it is the engine's way, point by point, and comes over from it softly.
    @Test func whereThereIsNoTrackItStaysTheEngines() throws {
        let net = try Self.made([[(1000, 0), (4000, 0)]]), own = Self.way(2500) { _ in 6 }
        #expect(net.match(Self.way(900) { _ in 6 }, .rail) == nil && net.match(LiveLine([]), .rail) == nil)
        let l = try #require(net.match(own, .rail))
        for (p, km) in zip(own.points, own.cum) where km < 0.9 { #expect(l.points.contains { LiveGeo.distM($0, p) < 0.001 }, "\(km)") }
        #expect(abs(Self.north(l, 1100)) < 0.1 && abs(Self.north(l, 2400)) < 0.1)
        for e in stride(from: 0.0, to: 2400, by: 5) { #expect(abs(Self.north(l, e + 5) - Self.north(l, e)) < 1, "\(e)") }
    }

    /// The engine cuts a corner by more than its track may lie beside it: the line of the survey goes on there.
    @Test func aCornerThatIsCutIsGoneRound() throws {
        let net = try Self.made([[(-100, 0), (900, 0), (1000, 14), (1100, 14), (1200, 0), (3000, 0)]]), l = try #require(net.match(Self.way(2500) { _ in 0.5 }, .rail))
        #expect(abs(Self.north(l, 1050) - 14) < 0.5 && abs(Self.north(l, 500)) < 0.1 && abs(Self.north(l, 2000)) < 0.1)
    }
}
