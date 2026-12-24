// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// Real trains through Bern on 24 December 2026 (the engine's ways, `Fixtures/bern-rides.json`) on the app's own tracks: a train whose platform is another one than the line's usual one goes there over the
/// points. Until version 6 it was pushed sideways instead, slantwise over tracks and platforms.
nonisolated struct TrackNetTests {
    struct Fixture: Decodable {
        struct Way: Decodable { var path: Int, start: Double, end: Double }
        struct Ride: Decodable { var name: String, from: [Double], to: [Double], onto: [Double]?, behind: Way?, way: Way?, onward: Way? }
        var rides: [Ride], ways: [String]
    }
    struct World: Sendable { var tracks: RailTracks, net: TrackNet, hops: [(name: String, hop: VehicleHop)] }
    static let world: World? = try? {
        guard let tracks = RailTracks(try RepoFiles.data("ios/Santiago/Resources/Data/Map/rails.bin")) else { return nil }
        let f: Fixture = try RepoFiles.json("ios/SantiagoTests/Fixtures/bern-rides.json")
        func at(_ p: [Double]) -> CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: p[0], longitude: p[1]) }
        func way(_ w: Fixture.Way?) -> HopWayData? { w.map { HopWayData(path: f.ways[$0.path], start: $0.start, end: $0.end) } }
        return World(tracks: tracks, net: TrackNet(tracks), hops: f.rides.map { r in
            var v = VehicleHop(from: at(r.from), to: at(r.to), dep: 0, arr: 300, nextSeq: 3, way: way(r.way), mode: .rail)
            v.behind = way(r.behind)
            if let onto = r.onto { v.onward = OnwardHop(nextSeq: 4, to: at(onto), dep: 360, arr: 700, way: way(r.onward) ?? HopWayData()) }
            return (r.name, v)
        })
    }()

    private static func isBern(_ c: CLLocationCoordinate2D) -> Bool { LiveGeo.distM(c, CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4378)) < 700 }

    /// Metres of a line, from its beginning on, that are on no track that runs its way.
    private static func off(_ points: [CLLocationCoordinate2D], metres: Double, _ tracks: RailTracks) -> Double {
        let l = LiveLine(points), step = 5.0
        return stride(from: 0, to: min(metres, l.lengthKm * 1000 - step), by: step).reduce(0) { sum, d in
            guard let a = l.point(atKm: d / 1000), let b = l.point(atKm: (d + step) / 1000) else { return sum }
            let v = LiveGeo.xy(b, from: a), u = SIMD2(v.x, v.y) / max(0.01, hypot(v.x, v.y))
            return tracks.places(near: a, room: 1.6).contains { abs(simd_dot($0.toward, u)) > 0.985 } ? sum : sum + step
        }
    }

    /// What the train goes on, away from a stop of Bern: led (`side`) and as the engine has it.
    private struct Way { var name: String, stop: CLLocationCoordinate2D, laid: [CLLocationCoordinate2D], own: [CLLocationCoordinate2D] }
    private static func led(_ w: World) -> [Way] {
        w.hops.flatMap { name, v -> [Way] in
            let l = w.net.lay(v)
            func way(_ x: HopWayData?, _ stop: CLLocationCoordinate2D, isEnd: Bool) -> Way? {
                guard let path = x?.path, (isEnd ? path.side?.to : path.side?.from) != nil, isBern(stop) else { return nil }
                let a = path.line.points, b = EncodedPath(path.text).line.points
                return Way(name: name, stop: stop, laid: isEnd ? a.reversed() : a, own: isEnd ? b.reversed() : b)
            }
            let to = v.standing ? v.from : v.to
            return [way(l.behind, v.from, isEnd: true), way(l.way, v.from, isEnd: false), way(l.way, v.to, isEnd: true), way(l.onward?.way, to, isEnd: false)].compactMap { $0 }
        }
    }

    @Test func trainsThroughBernStayOnTheTracks() throws {
        let w = try #require(Self.world), led = Self.led(w)
        #expect(led.count > 80)
        for l in led {
            #expect(LiveGeo.distM(l.laid[0], l.own[0]) > 1.6 || LiveGeo.distM(l.laid[0], l.stop) < 5)
            #expect(LiveGeo.distM(l.laid[0], l.stop) < 5, "\(l.name): beside its boarding point")
            #expect(Self.off(l.laid, metres: 550, w.tracks) == 0, "\(l.name): on the tracks, points included")
            #expect(Self.off(l.laid, metres: 1000, w.tracks) <= Self.off(l.own, metres: 1000, w.tracks) + 10, "\(l.name): where it joins the line's usual way")
        }
        // What version 6 did, by the same measure: pushed to its platform for 170 m, then back over 180.
        let pushed = try #require(led.first { LiveGeo.distM($0.laid[0], $0.own[0]) > 12 }), line = LiveLine(pushed.own), a = LiveGeo.xy(pushed.laid[0], from: pushed.own[0])
        let bow = stride(from: 0.0, to: 600, by: 10).compactMap { d in line.point(atKm: d / 1000).map { p in
            let k = d < 170 ? 1 : d > 350 ? 0 : (1 + cos(.pi * (d - 170) / 180)) / 2
            return LiveGeo.offset(p, east: a.x * k, north: a.y * k)
        } }
        #expect(Self.off(bow, metres: 550, w.tracks) > 30)
    }

    @Test func aTrainLeavesFromTheTrackItCameOn() throws {
        let w = try #require(Self.world)
        var n = 0
        for (name, v) in w.hops {
            let l = w.net.lay(v)
            func meet(_ a: HopWayData?, _ b: HopWayData?) {
                guard let a, let b, a.end >= 1, b.start <= 0, let p = a.path?.line.points.last, let q = b.path?.line.points.first else { return }
                n += 1
                #expect(LiveGeo.distM(p, q) < 0.5, "\(name)")
            }
            if v.standing {
                meet(l.behind, l.onward?.way)
                if let p = l.behind?.path, p.side != nil, l.behind?.end == 1 { #expect(LiveGeo.distM(VehicleMotion.standing(l, paths: HopPaths()), p.line.points[p.line.points.count - 1]) < 0.01) }
            } else { meet(l.behind, l.way); meet(l.way, l.onward?.way) }
        }
        #expect(n > 100)
    }

    @Test func twoPlatformsAreTwoTracks() throws {
        let w = try #require(Self.world), led = Self.led(w)
        for (i, a) in led.enumerated() { for b in led[i...] {
            // (as far apart as two tracks, across the platforms)
            let v = LiveGeo.xy(b.stop, from: a.stop), n = LiveGeo.xy(a.laid[min(6, a.laid.count - 1)], from: a.laid[0]), across = abs(v.x * n.y - v.y * n.x) / max(0.1, hypot(n.x, n.y))
            guard across > 7, hypot(v.x, v.y) < 60 else { continue }
            #expect(LiveGeo.distM(a.laid[0], b.laid[0]) > 2.5, "\(a.name) and \(b.name)")
        } }
    }

    /// Its times and its speed are the engine's: each place is as far along as before, and hardly faster gone over.
    @Test func itIsAsLongAsTheEngines() throws {
        let w = try #require(Self.world)
        for (name, v) in w.hops {
            guard let path = w.net.lay(v).way?.path, path.side != nil else { continue }
            let l = path.line, own = EncodedPath(path.text).line
            #expect(abs(l.lengthKm - own.lengthKm) < 0.0002, "\(name)")
            #expect(zip(l.cum, l.cum.dropFirst()).allSatisfy { $0 < $1 })
            for km in stride(from: 0, to: l.lengthKm - 0.2, by: 0.1) {
                let a = LiveGeo.segAt(l.cum, km), b = LiveGeo.segAt(l.cum, km + 0.2)
                guard b > a, l.cum[b] - l.cum[a] > 0.1 else { continue }
                #expect(abs(LiveGeo.lengthKm(Array(l.points[a...b])) / (l.cum[b] - l.cum[a]) - 1) < 0.05, "\(name) at \(km)")
            }
        }
    }

    /// The engine sends only what lies round the map's view: another view is the same track.
    @Test func aPartOfAWayIsLedAsAllOfIt() throws {
        let w = try #require(Self.world)
        var n = 0
        for (name, v) in w.hops {
            guard let way = v.way, way.start <= 0, way.end >= 1, case let l = w.net.lay(v), let side = l.way?.path?.side, let to = side.to else { continue }
            let all = way.path!.line, whole = l.way!.path!.line, total = all.lengthKm, cut = max(total * 0.3, total - 1.2)
            guard total > 1.5 else { continue }
            let k = LiveGeo.segAt(all.cum, cut), share = all.cum[k] / total, rest = Array(all.points[k...])
            var part = v
            part.way = HopWayData(path: Polyline.encode(rest, precision: Polyline.hopPrecision), start: share, end: 1)
            guard let p = w.net.lay(part).way?.path, p.side?.to == to else { continue }
            n += 1
            for d in stride(from: 0.0, to: 0.5, by: 0.05) { #expect(LiveGeo.distM(p.line.point(atKm: p.line.lengthKm - d)!, whole.point(atKm: total - d)!) < 8, "\(name)") }
            #expect(LiveGeo.distM(p.line.points.last!, whole.points.last!) < 0.01)
        }
        #expect(n > 5)
    }

    /// The platform at the next stop but one is looked at only on the way there: until then the train is on the way first sent, and then it is led on without a leap.
    @Test func aPlatformKnownLaterIsNoLeap() throws {
        let w = try #require(Self.world), paths = HopPaths()
        let v = try #require(w.hops.map(\.hop).first { v in w.net.lay(v).way?.path?.side?.to != nil && v.way!.start <= 0 && v.way!.end >= 1 && v.way!.path!.line.lengthKm > 2.5 })
        var early = v
        early.way = w.net.lay({ var x = v; x.to = LiveGeo.offset(v.to, east: 200, north: 200); return x }()).way
        let late = w.net.lay(v)
        var s: VehicleMotion.Shown?, last: CLLocationCoordinate2D?
        for t in stride(from: 0.0, through: 330, by: 0.5) {
            s = VehicleMotion.show(s, answer: t < 20 ? early : late, at: t, dt: 0.5, paths: paths)
            let c = try #require(s).coordinate
            if let last { #expect(LiveGeo.distM(last, c) < 40, "at \(t)") }
            last = c
        }
        #expect(LiveGeo.distM(try #require(last), try #require(late.way?.path?.line.points.last)) < 0.5)
    }

    /// Where it is not clear the engine's way stays: on another platform's track, but on a track.
    @Test func whatIsNotClearStaysAsItIs() throws {
        let w = try #require(Self.world), v = try #require(w.hops.map(\.hop).first { w.net.lay($0).way?.path?.side?.to != nil })
        // (in the middle of a platform; far from any track)
        for stop in [CLLocationCoordinate2D(latitude: 46.9497502, longitude: 7.4387275), LiveGeo.offset(v.to, east: 0, north: 3000)] {
            var x = v
            x.to = stop
            x.onward = nil
            #expect(w.net.lay(x).way?.path?.side?.to == nil)
        }
        for mode in [Kante_V1_Mode.tram, .metro, .bus, .funicular] { var x = v; x.mode = mode; #expect(w.net.lay(x).way == v.way, "only trains") }
        #expect(w.net.lay([v.from, v.from], from: nil, to: nil) == nil && w.net.track(at: v.to, []) == nil)
        let broken = CLLocationCoordinate2D(latitude: .nan, longitude: .infinity)
        #expect(w.net.track(at: v.to, [.init(to: [broken, v.to])]) == nil && w.net.track(at: broken, [.init(to: [v.from, v.to])]) == nil)
    }

    /// The line of a journey is the way of its train.
    @Test func aJourneysLineIsTheTrainsWay() throws {
        let w = try #require(Self.world)
        var n = 0
        for (name, v) in w.hops {
            guard !v.standing, let a = v.way, let b = v.onward?.way, a.start <= 0, a.end >= 1, b.start <= 0, b.end >= 1, let p = a.path?.line.points, let q = b.path?.line.points, LiveGeo.distM(p[p.count - 1], q[0]) < 0.1 else { continue }
            var x = v
            x.behind = nil
            let line = p + q.dropFirst(), l = w.net.lay(x), laid = w.net.lay(line, stops: [(0, v.from), (p.count - 1, v.to), (line.count - 1, v.onward!.to)])
            guard let first = l.way?.path, first.side != nil, let laid else { continue }
            n += 1
            #expect(abs(laid.lengthKm - LiveGeo.lengthKm(line)) < 0.001 && zip(laid.cum, laid.cum.dropFirst()).allSatisfy { $0 < $1 }, "\(name)")
            for km in stride(from: 0, to: first.line.lengthKm, by: 0.05) { #expect(LiveGeo.distM(laid.point(atKm: km)!, first.line.point(atKm: km)!) < 0.5, "\(name) at \(km)") }
        }
        #expect(n > 5)
        #expect(w.net.lay([v0, v0], stops: []) == nil && w.net.lay([v0, v0], stops: [(0, v0), (5, v0)]) == nil && w.net.lay([v0, v0], stops: [(1, v0), (0, v0)]) == nil)
    }
    private let v0 = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44)

    @Test func eachWayIsLaidOnce() async throws {
        let w = try #require(Self.world), tracks = w.tracks, hops = w.hops.map(\.hop), ways = TrackWays(rest: 0.05) { tracks }
        let a = await ways.lay(hops), n = await ways.count, b = await ways.lay(hops)
        #expect(await ways.count == n && zip(a, b).allSatisfy { $0.way == $1.way && $0.behind == $1.behind && $0.onward == $1.onward })
        #expect(zip(a, hops).contains { $0.way != $1.way })
        for _ in 0..<200 where await ways.hasNet { try await Task.sleep(for: .milliseconds(50)) }
        #expect(await !ways.hasNet, "the survey is let go")
        // (also when nobody waits for the answer any more)
        let left = TrackWays(rest: 0.05) { tracks }, task = Task { await left.lay(hops) }
        task.cancel()
        _ = await task.value
        for _ in 0..<200 where await left.hasNet { try await Task.sleep(for: .milliseconds(50)) }
        #expect(await !left.hasNet)
        let none = await TrackWays { nil }.lay(hops)
        #expect(zip(none, hops).allSatisfy { $0.way == $1.way }, "without a survey the engine's")
    }
}
