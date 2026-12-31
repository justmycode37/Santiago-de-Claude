// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// Real trains through Bern on 24 December 2026 (the engine's ways, `Fixtures/bern-rides.json`) on the app's own tracks: a train whose platform is another one than the line's usual one goes there over the
/// points. Until version 6 it was pushed sideways instead, slantwise over tracks and platforms.
nonisolated struct TrackNetTests {
    init() throws {
        try RulesDoor.open()
    }

    struct Fixture: Decodable {
        struct Way: Decodable { var path: Int, start: Double, end: Double }
        struct Ride: Decodable { var name: String, from: [Double], to: [Double], onto: [Double]?, behind: Way?,
                                     way: Way?, onward: Way?
        }
        var rides: [Ride], ways: [String]
    }
    struct World: Sendable { var tracks: RailTracks, net: TrackNet, hops: [(name: String, hop: VehicleHop)] }
    static let world: World? = try? {
        guard let tracks = RailTracks(try RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/rails.bin"))
        else { return nil }
        let f: Fixture = try RepoFiles.json("apps/ios/SantiagoTests/Fixtures/bern-rides.json")
        func at(_ p: [Double]) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: p[0], longitude: p[1])
        }
        func way(_ w: Fixture.Way?) -> HopWayData? {
            w.map { HopWayData(
                path: f.ways[$0.path],
                start: $0.start,
                end: $0.end
            ) }
        }
        return World(tracks: tracks, net: TrackNet(tracks), hops: f.rides.map { r in
            var v = VehicleHop(
                from: at(r.from),
                to: at(r.to),
                dep: 0,
                arr: 300,
                nextSeq: 3,
                way: way(r.way),
                mode: .rail
            )
            v.behind = way(r.behind)
            if let onto = r.onto { v.onward = OnwardHop(
                nextSeq: 4,
                to: at(onto),
                dep: 360,
                arr: 700,
                way: way(r.onward) ?? HopWayData()
            ) }
            return (r.name, v)
        })
    }()

    private static func isBern(_ c: CLLocationCoordinate2D) -> Bool {
        LiveGeo.distM(
            c,
            CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4378)
        ) < 700
    }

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
    private struct Way { var name: String, stop: CLLocationCoordinate2D, laid: [CLLocationCoordinate2D],
                             own: [CLLocationCoordinate2D]
    }
    private static func led(_ w: World) -> [Way] {
        w.hops.flatMap { name, v -> [Way] in
            let l = w.net.lay(v)
            func way(_ x: HopWayData?, _ stop: CLLocationCoordinate2D, isEnd: Bool) -> Way? {
                guard let path = x?.path, (isEnd ? path.side?.to : path.side?.from) != nil,
                      isBern(stop) else { return nil }
                let a = path.line.points, b = EncodedPath(path.text).line.points
                return Way(name: name, stop: stop, laid: isEnd ? a.reversed() : a, own: isEnd ? b.reversed() : b)
            }
            let to = v.standing ? v.from : v.to
            return [
                way(l.behind, v.from, isEnd: true),
                way(l.way, v.from, isEnd: false),
                way(l.way, v.to, isEnd: true),
                way(l.onward?.way, to, isEnd: false)
            ].compactMap { $0 }
        }
    }

    @Test func trainsThroughBernStayOnTheTracks() throws {
        let w = try #require(Self.world), led = Self.led(w)
        // (the others are on their platform's track by themselves, now that the whole way lies on the survey's tracks)
        #expect(led.count > 70)
        for l in led {
            #expect(LiveGeo.distM(l.laid[0], l.own[0]) > 1.6 || LiveGeo.distM(l.laid[0], l.stop) < 5)
            #expect(LiveGeo.distM(l.laid[0], l.stop) < 5, "\(l.name): beside its boarding point")
            #expect(Self.off(l.laid, metres: 550, w.tracks) == 0, "\(l.name): on the tracks, points included")
            #expect(
                Self.off(l.laid, metres: 1000, w.tracks) <= Self.off(l.own, metres: 1000, w.tracks) + 10,
                "\(l.name): where it joins the line's usual way"
            )
        }
        // What version 6 did, by the same measure: pushed to its platform for 170 m, then back over 180.
        let pushed = try #require(led.first { LiveGeo.distM($0.laid[0], $0.own[0]) > 12 }), line = LiveLine(pushed.own),
            a = LiveGeo.xy(
                pushed.laid[0],
                from: pushed.own[0]
            )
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
                guard let a, let b, a.end >= 1, b.start <= 0, let p = a.path?.line.points.last,
                      let q = b.path?.line.points.first else { return }
                n += 1
                #expect(LiveGeo.distM(p, q) < 0.5, "\(name)")
            }
            if v.standing {
                meet(l.behind, l.onward?.way)
                if let p = l.behind?.path, p.side != nil, l.behind?.end == 1 { #expect(LiveGeo.distM(
                    VehicleBodies().point(l, share: 0),
                    p.line.points[p.line.points.count - 1]
                ) < 0.01) }
            } else { meet(l.behind, l.way); meet(l.way, l.onward?.way) }
        }
        #expect(n > 100)
    }

    /// A train of 400 m that arrives, stands or leaves at Bern lies on the tracks with all of its length, also where it turns round there and half of it is beyond its way's end. Until version 7 that half went on in
    /// the curve the way ended in, slantwise over the platforms.
    @Test func allOfATrainIsOnTheTracks() throws {
        let w = try #require(Self.world), bodies = VehicleBodies(paths: HopPaths())
        var n = 0, turned = 0, guessed = 0.0
        for (name, v) in w.hops where v.standing && Self.isBern(v.from) {
            let l = w.net.lay(v)
            guard let came = l.behind, came.end >= 1 else { continue }
            func off(_ v: VehicleHop, _ share: Double = 0) throws -> Double {
                Self.off(
                    try #require(bodies.body(v, share: share, length: 400, before: nil)),
                    metres: 400,
                    w.tracks
                )
            }
            var leaves = l
            if let o = l.onward, o.way.path != nil, o.way.start <= 0 {
                (leaves.to, leaves.dep, leaves.arr, leaves.nextSeq, leaves.way, leaves.onward, leaves.point) = (
                    o.to,
                    o.dep,
                    o.arr,
                    o.nextSeq,
                    o.way,
                    nil,
                    nil
                )
                #expect(try off(leaves) <= 10, "\(name) leaves")
            }
            #expect(try off(l) <= 10, "\(name) stands")
            n += 1
            // (without what the net says of the tracks beyond, as it was)
            var was = l
            was.behind?.beyond = nil
            was.onward?.way.beyond = nil
            let before = try off(was)
            if before > 50 { turned += 1 }
            guessed = max(guessed, before)
        }
        #expect(
            n > 12 && turned > 5 && guessed > 100,
            "\(n) stand there, \(turned) of them with their front on no track, up to \(guessed) m of it"
        )
    }

    @Test func twoPlatformsAreTwoTracks() throws {
        let w = try #require(Self.world), led = Self.led(w)
        for (i, a) in led.enumerated() { for b in led[i...] {
            // (as far apart as two tracks, across the platforms)
            let v = LiveGeo.xy(b.stop, from: a.stop), n = LiveGeo.xy(a.laid[min(6, a.laid.count - 1)], from: a.laid[0]),
                across = abs(v.x * n.y - v.y * n.x) / max(
                    0.1,
                    hypot(n.x, n.y)
                )
            guard across > 7, hypot(v.x, v.y) < 60 else { continue }
            #expect(LiveGeo.distM(a.laid[0], b.laid[0]) > 2.5, "\(a.name) and \(b.name)")
        } }
    }

    /// The S6 comes up out of its tunnel at Stadelhofen: the survey says so for each point, and the shared fleet is told of it, as under a mountain the map's tunnels lie beside the survey's.
    @Test func aLaidWayKeepsItsTunnels() throws {
        let w = try #require(Self.world),
            text = "}ra`Heffs@_@R_Av@}@fA}@|Ao@~AaB`G]vAaArFgAnHUnA]pA_@hAc@bAc@z@",
            sent = EncodedPath(text).line
        var v = VehicleHop(from: sent.points[0], to: try #require(sent.points.last), dep: 0, arr: 300, nextSeq: 3,
                           way: HopWayData(path: text), mode: .rail)
        v = w.net.lay(v)
        let way = try #require(v.way), line = try #require(way.path).line, levels = try #require(line.levels)
        #expect(levels.count == line.points.count && levels.contains(1) && levels.contains(0))
        let beyond = try #require(way.beyond)
        for path in [beyond.start, beyond.end] { #expect(path.line.levels?.count == path.line.points.count) }

        let known = try #require(HopPaths().way(way, .rail)),
            bored = try #require(TunnelsWire.way(.init(id: UInt32(known.id), mode: Kante_V1_Mode.rail.rawValue))),
            under = levels.indices.dropFirst().filter { levels[$0] == 1 }
            .reduce(0.0) { $0 + (line.cum[$1] - line.cum[$1 - 1]) * 1000 }
        #expect(abs(bored.reduce(0) { $0 + $1[1] - $1[0] } - under) < 0.01)

        // The one somebody sits in goes through the shared track and comes back with them.
        let back = try #require(OwnWire.hop(v).vehicle().way)
        #expect(back.path?.line.levels == levels)
        #expect(back.beyond?.start.line.levels == beyond.start.line.levels)
        #expect(back.beyond?.end.line.levels == beyond.end.line.levels)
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
                #expect(
                    abs(LiveGeo.lengthKm(Array(l.points[a ... b])) / (l.cum[b] - l.cum[a]) - 1) < 0.05,
                    "\(name) at \(km)"
                )
            }
        }
    }

    /// The engine sends only what lies round the map's view: another view is the same track.
    @Test func aPartOfAWayIsLedAsAllOfIt() throws {
        let w = try #require(Self.world)
        var n = 0
        for (name, v) in w.hops {
            guard let way = v.way, way.start <= 0, way.end >= 1, case let l = w.net.lay(v),
                  let side = l.way?.path?.side,
                  let to = side.to else { continue }
            let all = way.path!.line, whole = l.way!.path!.line, total = all.lengthKm, cut = max(
                total * 0.3,
                total - 1.2
            )
            guard total > 1.5 else { continue }
            let k = LiveGeo.segAt(all.cum, cut), share = all.cum[k] / total, rest = Array(all.points[k...])
            var part = v
            part.way = HopWayData(path: Polyline.encode(rest, precision: Polyline.hopPrecision), start: share, end: 1)
            guard let p = w.net.lay(part).way?.path, p.side != nil else { continue }
            #expect(p.side?.to == to, "\(name)")
            n += 1
            for d in stride(from: 0.0, to: 0.5, by: 0.05) { #expect(
                LiveGeo.distM(p.line.point(atKm: p.line.lengthKm - d)!, whole.point(atKm: total - d)!) < 8,
                "\(name)"
            ) }
            #expect(LiveGeo.distM(p.line.points.last!, whole.points.last!) < 0.01)
        }
        #expect(n > 5)
    }

    /// Drives a train into its stop and out again, `other` being the answer from `metres` before the stop on (nil: while it stands there), and looks at its middle and at both its ends in each picture: each goes
    /// as far as it drives, and to another track only while nothing of it is seen. - Returns: how often it changed its track, and where it stood last and left from.
    private func drive(_ v: VehicleHop, then other: VehicleHop, at metres: Double?,
                       _ name: String) throws -> (changes: Int, stood: CLLocationCoordinate2D)
    {
        let drive = VehicleDrive(length: 200), step = 0.1, len = v.way?.path.map { $0.line.lengthKm * 1000 } ?? 0,
            arrives = v.arr,
            turns = metres.map { arrives - $0 / 20 } ?? arrives + 25
        var was: [CLLocationCoordinate2D] = [], eye: CLLocationCoordinate2D?, changes = 0,
            isGone = false, stood = v.to
        // (from some seconds before the first of the two)
        for t in stride(
            from: max(1, arrives - min(len, 1700) / 20, min(turns, arrives) - 10),
            through: arrives + 100,
            by: step
        ) {
            let x = drive.show(t < turns ? v : other, at: t, dt: step),
                body = try #require(drive.placed()?.cars?.first),
                now = [
                    x.coordinate,
                    body.0,
                    body.1
                ]
            // (halfway through a change it may be gone for two frames)
            if x.strength < 0.01 { if !isGone { changes += 1 } } else if !was.isEmpty {
                for (n, (a, b)) in zip(was, now).enumerated()
                    where LiveGeo
                    .distM(a, b) > max(x.speed, 25) * step +
                    1
                {
                    Issue
                        .record(
                            "\(name), changed \(metres ?? 0) m before: \(["its middle", "its rear", "its front"][n]) leaps \(LiveGeo.distM(a, b)) m, \(t - arrives) s after it came"
                        ); return (
                            changes,
                            stood
                        )
                }
            }
            // (the camera that goes with it glides over)
            if let eye { #expect(LiveGeo.distM(eye, x.eye) < 45) }
            (was, eye, isGone) = (now, x.eye, x.strength < 0.01)
            if x.stands || x.f >= 1 { stood = x.coordinate }
        }
        return (changes, stood)
    }

    /// Another platform on the way there, or once it stands: until then the train is on the way it was first seen on, and it never goes sideways. `goesOn`: false for one that ends there, of which no answer says
    /// that it stands. (Each pair of platforms at one of the eight: all of them at all are minutes of driving.)
    @Test(arguments: [1000, 400, 100, nil] as [Double?], [
        true,
        false
    ]) func anotherPlatformIsNoLeap(metres: Double?, goesOn: Bool) throws {
        let w = try #require(Self.world)
        var n = 0, changed = 0, pair = [1000, 400, 100, nil].firstIndex(of: metres)! * 2 + (goesOn ? 0 : 1)
        for (name, hop) in w.hops where !hop.standing && Self.isBern(hop.to) && hop.onward != nil {
            guard let way = hop.way, way.start <= 0, way.end >= 1, case let len = way.path!.line.lengthKm * 1000,
                  len > 1700 else { continue }
            var v = hop
            (v.dep, v.arr) = (0, len / 20)
            (v.onward!.dep, v.onward!.arr) = (v.arr + 60, v.arr + 360)
            if !goesOn { v.onward = nil }
            let a = w.net.lay(v)
            guard let end = a.way?.path?.line.points.last else { continue }
            for stop in Self.platforms(w) {
                var x = v
                x.to = stop
                let b = w.net.lay(x)
                guard let other = b.way?.path?.line.points.last, LiveGeo.distM(end, other) > 3 else { continue }
                pair += 1
                guard pair % 8 == 0 else { continue }
                n += 1
                let d = try drive(a, then: b, at: metres, name)
                #expect(LiveGeo.distM(d.stood, other) < 0.5, "\(name): it stands at its new platform")
                changed += d.changes
                // The track is known only now, of the same platform.
                var late = v
                late.to = stop
                // (what lies beyond a way is known of each that is shown)
                let usual = (w.net.match(way.path!.line, .rail) ?? way.path!.line).points
                // (as every way that is shown it is on the survey's tracks already, only not on its platform's)
                late.way?.path = way.path
                    .flatMap { p in w.net.match(p.line, .rail).map { EncodedPath(p.text, laid: $0) } }
                late.way?.beyond = .init(
                    start: EncodedPath("<", laid: LiveLine(w.net.beyond(usual.reversed()).line.reversed())),
                    end: EncodedPath(">", laid: LiveLine(w.net.beyond(usual).line))
                )
                let e = try drive(late, then: b, at: metres, name + ", known late")
                #expect(LiveGeo.distM(e.stood, other) < 0.5, "\(name)")
            }
        }
        #expect(n > 1 && changed == n, "once, at the stop")
    }
    /// One boarding point for each track of Bern that is led to.
    private static func platforms(_ w: World) -> [CLLocationCoordinate2D] {
        led(w)
            .reduce(into: [CLLocationCoordinate2D]()) { all, l in
                if !all.contains(where: { LiveGeo.distM($0, l.stop) < 6 }) { all.append(l.stop) }
            }.prefix(6).map { $0 }
    }

    /// However far away: gone here, then there, and the camera with it.
    @Test func farAwayItIsNoLeapEither() throws {
        let a = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44), b = LiveGeo.offset(a, east: 400, north: 0),
            paths = HopPaths()
        func stands(_ c: CLLocationCoordinate2D) -> VehicleHop {
            VehicleHop(
                from: c,
                to: c,
                dep: 0,
                arr: 0,
                nextSeq: 2,
                point: c,
                mode: .rail
            )
        }
        let drive = VehicleDrive()
        var s = drive.show(stands(a), at: 0, dt: 0), seen: [Double] = []
        for t in stride(from: 0.05, to: 2, by: 0.05) {
            let was = s
            s = drive.show(stands(b), at: t, dt: 0.05)
            if LiveGeo
                .distM(was.coordinate, s.coordinate) > 1 { #expect(s.strength < 0.01 && LiveGeo.distM(s.eye, b) < 0.1) }
            seen.append(s.strength)
        }
        #expect(LiveGeo.distM(s.coordinate, b) < 0.1 && seen.last == 1 && seen.filter { $0 < 0.01 }.count == 1)
    }

    /// The part of a way sent for another view may be a stub round the train, or reach less far than what is led.
    @Test func aWayIsLeftOnlyWhereBothAreTheSame() throws {
        let zero = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44), points = (0 ... 100).map { LiveGeo.offset(
            zero,
            east: Double($0) * 100,
            north: 0
        ) }, paths = HopPaths()
        func way(_ to: Double?, _ part: ClosedRange<Double> = 0 ... 1) -> HopWayData {
            let some = Array(points[Int(part.lowerBound * 100) ... Int(part.upperBound * 100)])
            var w = HopWayData(path: "", start: part.lowerBound, end: part.upperBound)
            w.path = EncodedPath(
                "\(part)",
                side: to.map { TrackSide(to: .init(LiveGeo.offset(zero, east: 0, north: $0))) },
                laid: LiveLine(some)
            )
            return w
        }
        func hop(_ w: HopWayData) -> VehicleHop {
            VehicleHop(
                from: points[0],
                to: points[100],
                dep: 0,
                arr: 500,
                nextSeq: 2,
                way: w,
                mode: .rail
            )
        }
        func after(_ f: Double, _ a: HopWayData, _ b: HopWayData) -> HopWayData? {
            let drive = VehicleDrive()
            _ = drive.show(hop(a), at: f * 500, dt: 0)
            _ = drive.show(hop(b), at: f * 500, dt: 0.1)
            return [a, b].first { $0.path == drive.placed()?.ride?.now }
        }
        let led = way(6), other = way(12)
        #expect(after(0.5, led, other) == other && after(0.76, led, other) == other)
        #expect(after(0.79, led, other) == led, "2.1 km before the stop its front is where it is led")
        #expect(after(0.5, led, way(nil, 0.4 ... 0.52)) == led, "a stub")
        #expect(after(0.42, led, way(nil, 0.4 ... 1)) == led, "its rear")
        #expect(after(0.5, led, way(nil, 0.2 ... 1)) == way(nil, 0.2 ... 1))
        // (0…0.7 of it is led from 0.15 on at most, not from 0.4)
        #expect(after(0.6, way(6, 0 ... 0.7), way(12, 0 ... 0.7)) == way(12, 0 ... 0.7))
    }

    // MARK: Made-up tracks

    /// Tracks of points in metres to the east and to the north and above the sea.
    static func made(_ lines: [[SIMD3<Double>]]) throws -> (net: TrackNet, tracks: RailTracks) {
        func word(_ n: Int) -> Data {
            withUnsafeBytes(of: UInt32(n).littleEndian) { Data($0) }
        }
        func number(_ n: Int) -> Data {
            var n = n << 1 ^ n >> 63,
                d = Data(); while n > 127 { d.append(UInt8(n & 127 | 128)); n >>= 7 }; d
                .append(UInt8(n)); return d
        }
        func block(_ all: [Int]) -> Data {
            let d = all
                .reduce(into: Data()) { $0.append(number($1)) }; return word(d.count) + d
        }
        func steps(_ all: [Int]) -> Data {
            block(zip(all, [0] + all).map { $0 - $1 })
        }
        let all = lines.flatMap { $0 }, places = all.map { at($0.x, $0.y) }
        let raw = word(lines.count) + word(all.count) + block(lines.map(\.count)) + word(lines.count) + Data(
            repeating: 0,
            count: lines.count
        )
            + steps(places.map { Int(($0.longitude * 1e6).rounded()) }) +
            steps(places.map { Int(($0.latitude * 1e6).rounded()) }) + steps(all.map { Int(($0.z * 20).rounded()) })
        let tracks =
            try #require(RailTracks(Data("SNRL".utf8) + word(1) + word(raw.count) +
                    (try (raw as NSData).compressed(using: .zlib) as Data)))
        return (TrackNet(tracks), tracks)
    }
    private static func at(_ e: Double, _ n: Double) -> CLLocationCoordinate2D {
        LiveGeo.offset(
            CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44),
            east: e,
            north: n
        )
    }
    private static func north(_ l: LiveLine,
                              _ e: Double) -> Double?
    {
        l.points.map { LiveGeo.xy($0, from: at(0, 0)) }.min { abs(
            $0.x - e
        ) < abs($1.x - e) }?
            .y
    }
    private static func line(_ p: (Double, Double)...) -> [SIMD3<Double>] {
        p.map { SIMD3($0.0, $0.1, 500) }
    }
    private static func usual(_ from: Double, _ to: Double) -> [CLLocationCoordinate2D] {
        (0 ... 100).map { at(
            from + (to - from) * Double($0) / 100,
            0
        ) }
    }

    /// Beyond a way's end: straight on at points, however alike both ways begin, over to the next line, and no further than the track goes.
    @Test func beyondItsEndAWayGoesOnOnItsTrack() throws {
        let (net, tracks) = try Self.made([
            Self.line((-300, 0), (50, 0)),
            Self.line((50, 0), (60, 0.1), (90, 3), (300, 40)),
            Self.line((50, 0), (60, 0), (120, 0)),
            [SIMD3(120, 0, 500), SIMD3(160, 1, 501), SIMD3(190, 4, 503)]
        ])
        let l = net.beyond(Self.usual(-300, 0).map { LiveGeo.offset($0, east: 0, north: 1) }).line, end = LiveGeo.xy(
            try #require(l.last),
            from: Self.at(0, 0)
        )
        #expect(LiveGeo.distM(l[0], Self.at(0, 1)) < 0.1, "from where the way ends")
        #expect(abs(end.x - 190) < 0.5 && abs(end.y - 4) < 0.2, "\(end)")
        #expect(Self.off(Array(l.dropFirst(5)), metres: 200, tracks) == 0)
        let none = net.beyond(Self.usual(-300, 0).map { LiveGeo.offset($0, east: 0, north: 30) }).line
        #expect(
            none.count == 2 && abs(LiveGeo.xy(none[1], from: none[0]).x - 10) < 0.1 && abs(LiveGeo.xy(
                none[1],
                from: none[0]
            ).y) < 0.1,
            "on no track: straight on"
        )
        // Longer than its track, or where nothing is known of a buffer, a train goes on straight where the track ends: it does not carry its last curve on.
        var v = VehicleHop(from: Self.at(160, 1), to: Self.at(160, 1), dep: 0, arr: 0, nextSeq: 2, mode: .rail)
        v.behind = HopWayData(path: Polyline.encode(
            [Self.at(-300, 0), Self.at(0, 0), Self.at(60, 0), Self.at(120, 0), Self.at(160, 1)],
            precision: Polyline.hopPrecision
        ))
        v = net.lay(v)
        #expect(v.behind?.beyond?.after.map { abs($0 - 30) < 1 } == true)
        let known = try #require(v.behind?.beyond)
        v.behind?.beyond = .init(start: known.start, end: known.end)
        let body = try #require(VehicleBodies().body(v, share: 0, length: 300, before: nil)), front = LiveGeo.xy(
            try #require(body.last),
            from: Self.at(160, 1)
        )
        #expect(abs(atan2(front.y - 3, front.x - 30) - atan2(3, 30)) < 0.02, "\(front)")
        // Its heights are asked by that track as well, which climbs there.
        let ride = try #require(VehicleBodies().middle(v, share: 0, length: 300, before: nil)?.ride),
            on = try #require(ride.next.flatMap { RideTrack(
                $0,
                .rail,
                tracks
            ) })
        #expect(abs(try #require(on.sea.last) - 503) < 0.3)
    }

    /// Some boarding points lie at the buffers, not in the middle of the platform: a train comes to stand before them, with all of it on its track, and leaves from there.
    @Test(arguments: [0.0, 40, 74, 80]) func noTrainStandsBeyondTheEndOfItsTrack(left: Double) throws {
        let (net, tracks) = try Self.made([Self.line((-3000, 0), (left, 0))]), length = 150.0, bodies = VehicleBodies()
        func way(_ a: Double, _ b: Double) -> HopWayData {
            HopWayData(path: Polyline.encode(
                [Self.at(a, 0), Self.at(b, 0)],
                precision: Polyline.hopPrecision
            ))
        }
        func hop(_ a: Double, _ b: Double, _ seq: Int) -> VehicleHop {
            VehicleHop(
                from: Self.at(a, 0),
                to: Self.at(b, 0),
                dep: 0,
                arr: 100,
                nextSeq: seq,
                way: way(a, b),
                mode: .rail
            )
        }
        let comes = net.lay(hop(-2500, 0, 2))
        #expect(
            comes.way?.beyond?.after.map { abs($0 - left) < 1 } == true && comes.way?.beyond?.before == nil,
            "\(String(describing: comes.way?.beyond?.after))"
        )
        var there = VehicleHop(from: Self.at(0, 0), to: Self.at(0, 0), dep: 0, arr: 0, nextSeq: 2, mode: .rail)
        there.behind = way(-2500, 0)
        there.onward = OnwardHop(nextSeq: 3, to: Self.at(-2500, 0), dep: 0, arr: 100, way: way(0, -2500))
        var goes = hop(0, -2500, 3)
        goes.behind = there.behind
        (there, goes) = (net.lay(there), net.lay(goes))
        /// Its westernmost and easternmost metre.
        func lies(_ v: VehicleHop, _ share: Double) throws -> (from: Double, to: Double) {
            let b = try #require(bodies.body(v, share: share, length: length, before: nil)),
                e = [b[0], b[b.count - 1]].map { LiveGeo.xy(
                    $0,
                    from: Self.at(0, 0)
                ).x }
            #expect(abs(abs(e[1] - e[0]) - length) < 0.5 && Self.off(b, metres: length, tracks) == 0, "\(share)")
            return (e.min()!, e.max()!)
        }
        let stands = try lies(there, 0)
        #expect(stands.to <= left + 0.1 && stands.to > min(left, 75) - 0.5, "\(stands)")
        var last = -Double.infinity, first = Double.infinity
        for i in 0 ... 500 {
            let share = Double(i) / 500, a = try lies(comes, share), b = try lies(goes, share)
            // (never back, and no faster than it goes)
            #expect(
                i == 0 || a.to > last - 0.01 && a.to - last < 5.1 && b.to < first + 0.01 && first - b.to < 5.1,
                "\(share)"
            )
            (last, first) = (a.to, b.to)
            if i == 0 { #expect(abs(b.to - stands.to) < 0.5, "it leaves from where it stood") }
            if i == 500 { #expect(abs(a.to - stands.to) < 0.5, "it stands where it came to") }
            if i == 250 { #expect(
                abs(a.to + 1250 - 75) < 0.5 && abs(b.to + 1250 - 75) < 0.5,
                "where its times say, away from the stop"
            ) }
        }
        let m = try #require(bodies.middle(there, share: 0, length: length, before: nil))
        #expect(
            abs(LiveGeo.xy(m.at, from: Self.at(0, 0)).x - (stands.from + stands.to) / 2) < 0.1,
            "the camera that goes with it looks at its middle"
        )
    }

    /// A train at a buffer, `length` metres long, on a way of `total` metres from there to the west: where its easternmost metre is after `gone` metres, kept back by some.
    private static func atABuffer(_ net: TrackNet, total: Double, length: Double,
                                  arrives: Bool = false) throws -> (_ gone: Double, _ back: Double) throws -> (
        from: Double,
        to: Double
    ) {
        let (a, b) = arrives ? (-total, 0.0) : (0, -total), bodies = VehicleBodies()
        let v = net.lay(VehicleHop(
            from: at(a, 0),
            to: at(b, 0),
            dep: 0,
            arr: 100,
            nextSeq: 2,
            way: HopWayData(path: Polyline.encode([at(a, 0), at(b, 0)], precision: Polyline.hopPrecision)),
            mode: .rail
        ))
        return { gone, back in
            let x = try #require(bodies.body(v, share: gone / total, length: length, before: nil, back: back))
                .map { LiveGeo.xy(
                    $0,
                    from: at(0, 0)
                ).x }
            return (x.min()!, x.max()!)
        }
    }

    /// Kept behind another one it stands still, and does not go back through the buffer it leaves or away from the one it comes to.
    @Test func atABufferNoTrainIsKeptBackBeyondIt() throws {
        let net = try Self.made([Self.line((-3000, 0), (0, 0))]).net
        let goes = try Self.atABuffer(net, total: 2500, length: 150), comes = try Self.atABuffer(
            net,
            total: 2500,
            length: 150,
            arrives: true
        )
        for d in stride(from: 0.0, through: 50, by: 5) {
            let first = try goes(d, d).to, later = try goes(100 + d, d).to - goes(100, 0).to, last = try comes(
                2450 + d,
                d
            ).to - comes(2450, 0).to
            #expect(abs(first) < 0.1 && abs(later) < 0.1 && abs(last) < 0.1, "\(d): \(first) \(later) \(last)")
        }
    }

    /// The same as the map does it, frame by frame: on time, 15 s late (it catches up, and is kept back as it speeds up more slowly than its times), or behind another one that stands at the buffer.
    @Test(arguments: ["on time", "late", "behind"], [
        false,
        true
    ]) func atABufferATrainIsDrawnOnItsTrackAndNeverBack(how: String, isLong: Bool) throws {
        let net = try Self.made([Self.line((-3000, 0), (0, 0))]).net, layout = VehicleLayout()
        let make = VehicleMake.of(mode: .rail, category: isLong ? "IC" : "S", operator: "SBB", name: "1")
        func way(_ a: Double, _ b: Double) -> HopWayData {
            HopWayData(path: Polyline.encode(
                [Self.at(a, 0), Self.at(b, 0)],
                precision: Polyline.hopPrecision
            ))
        }
        func hop(_ a: Double, _ b: Double, _ dep: Double, _ arr: Double, _ seq: Int) -> VehicleHop {
            net.lay(VehicleHop(
                from: Self.at(a, 0),
                to: Self.at(b, 0),
                dep: dep,
                arr: arr,
                nextSeq: seq,
                way: way(a, b),
                mode: .rail
            ))
        }
        func train(_ id: String, _ hop: VehicleHop) -> MapVehicle {
            MapVehicle(
                id: id,
                hop: hop,
                make: make,
                line: ShownLine(category: "S", number: id),
                headsign: ""
            )
        }
        // (with its front to the east as it came, or to the west as it leaves)
        func stands(_ dep: Double, _ leaves: Bool) -> VehicleHop {
            var v = VehicleHop(
                from: Self.at(0, 0),
                to: Self.at(0, 0),
                dep: dep,
                arr: 0,
                nextSeq: 2,
                point: Self.at(0, 0),
                mode: .rail
            )
            if leaves { v.onward = OnwardHop(
                nextSeq: 3,
                to: Self.at(-2500, 0),
                dep: dep,
                arr: dep + 120,
                way: way(0, -2500)
            ) } else { v.behind = way(-2500, 0) }
            return net.lay(v)
        }
        let goes = hop(0, -2500, 10, 130, 3), comes = hop(-2500, 0, 0, 120, 2)
        var last: Double?
        for k in 0 ..< 800 {
            let t = (how == "behind" ? 80 : 5) + Double(k) / 10
            let list = how == "behind" ? [train("first", stands(1000, false)), train("it", comes)] : [train(
                "it",
                t < (how == "late" ? 25 : 10) ? stands(1000, true) : goes
            )]
            layout.step(list, at: t, clock: t)
            let p = try #require(layout.place(list, clock: t) { _, _ in .yes }.first { $0.vehicle.id == "it" }),
                cars = try #require(p.cars)
            let ends = [cars[0].0, cars[cars.count - 1].1].map { LiveGeo.xy($0, from: Self.at(0, 0)).x },
                m = LiveGeo.xy(
                    try #require(layout.middle(of: p.vehicle)),
                    from: Self.at(0, 0)
                ).x
            let on = how == "behind" ? m - (last ?? m) : (last ?? m) - m
            #expect(ends.max()! < 0.1 && on > -0.01 && on < 5, "\(t): \(ends) \(on)")
            #expect(
                abs(m - (ends[0] + ends[1]) / 2) < 0.2 && LiveGeo.distM(p.middle, Self.at(m, 0)) < make.length / 10,
                "\(t)"
            )
            last = m
        }
        let ended = try #require(last)
        #expect(
            how == "behind" ? ended < -1.5 * make.length && ended > -1.5 * make.length - 20 : ended < -1000,
            "\(ended)"
        )
    }

    /// It is seen to go when it leaves and to halt when it arrives, however long it is: at half its pace at first.
    @Test(arguments: [50.0, 150, 310]) func aTrainLeavesABufferAndHaltsBeforeItOnTime(length: Double) throws {
        let net = try Self.made([Self.line((-3000, 0), (0, 0))]).net
        let goes = try Self.atABuffer(net, total: 2500, length: length), comes = try Self.atABuffer(
            net,
            total: 2500,
            length: length,
            arrives: true
        )
        for d in [2.0, 5, 20, 60] {
            let gone = try -goes(d, 0).to, left = try -comes(2500 - d, 0).to
            #expect(gone > 0.45 * d && left > 0.45 * d, "\(d): \(gone) \(left)")
        }
    }

    /// The next stop is nearer than the train is long: it still stands before the buffer, and between two of them within both, as long as there is that much track.
    @Test func onAShortWayATrainStandsBeforeTheBufferToo() throws {
        let one = try Self.atABuffer(Self.made([Self.line((-3000, 0), (0, 0))]).net, total: 200, length: 310)
        let two = try Self.atABuffer(Self.made([Self.line((-250, 0), (0, 0))]).net, total: 250, length: 200),
            long = try Self.atABuffer(
                Self.made([Self.line((-250, 0), (0, 0))]).net,
                total: 250,
                length: 300
            )
        var last = [0.0, 0]
        for d in stride(from: 0.0, through: 200, by: 2) {
            let a = try one(d, 0), b = try two(d * 1.25, 0), c = try long(d * 1.25, 0)
            #expect(a.to < 0.1 && b.to < 0.1 && b.from > -250.1, "\(d): \(a) \(b)")
            #expect(a.to < last[0] + 0.1 && b.to < last[1] + 0.1, "never back")
            #expect(
                abs(c.to - 25) < 0.5 && abs(c.from + 275) < 0.5,
                "too long for all there is: as far beyond one end as the other"
            )
            last = [a.to, b.to]
        }
        let (a, b, c, d) = (try one(0, 0).to, try one(200, 0).to, try two(0, 0).to, try two(250, 0).from)
        #expect(
            abs(a) < 0.1 && abs(b + 45) < 0.5 && abs(c) < 0.1 && abs(d + 250) < 0.1,
            "from the buffer to where it halts, or to the other one"
        )
    }

    /// Two stops nearer each other than half a train is long, the first at the buffer: it stands before it at both, and neither steps back nor goes on where one hop follows the other. There and back,
    /// and also where the answers say nothing of the way before.
    @Test(arguments: [false, true], [
        true,
        false
    ]) func betweenTwoStopsNearABufferATrainStandsWhereItHasTrack(comes: Bool, isKnown: Bool) throws {
        let net = try Self.made([Self.line((-3000, 0), (0, 0))]).net, length = 310.0, bodies = VehicleBodies(),
            stops = comes ? [
                -2500.0,
                -100,
                0
            ] : [0, -100, -2500]
        func way(_ k: Int) -> HopWayData {
            HopWayData(path: Polyline.encode(
                [Self.at(stops[k], 0), Self.at(stops[k + 1], 0)],
                precision: Polyline.hopPrecision
            ))
        }
        func onward(_ k: Int) -> OnwardHop {
            OnwardHop(
                nextSeq: k + 3,
                to: Self.at(stops[k + 1], 0),
                dep: 0,
                arr: 100,
                way: way(k)
            )
        }
        func rides(_ k: Int) -> VehicleHop {
            var v = VehicleHop(
                from: Self.at(stops[k], 0),
                to: Self.at(stops[k + 1], 0),
                dep: 0,
                arr: 100,
                nextSeq: k + 2,
                way: way(k),
                mode: .rail
            )
            if k == 0, isKnown { v.onward = onward(1) }
            if k == 1, isKnown { v.behind = way(0) }
            return net.lay(v)
        }
        func stands(_ k: Int) -> VehicleHop {
            var v = VehicleHop(
                from: Self.at(stops[k], 0),
                to: Self.at(stops[k], 0),
                dep: 0,
                arr: 0,
                nextSeq: k + 1,
                mode: .rail
            )
            if k > 0 { v.behind = way(k - 1) }
            if k < 2, isKnown || k == 0 { v.onward = onward(k) }
            return net.lay(v)
        }
        var east: [Double] = []
        for k in 0 ... 2 {
            for v in [stands(k)] + (k < 2 ? [rides(k)] : []) {
                for i in 0 ... (v.standing ? 0 : 500) {
                    let x = try #require(bodies.body(v, share: Double(i) / 500, length: length, before: nil))
                        .map { LiveGeo.xy(
                            $0,
                            from: Self.at(0, 0)
                        ).x }
                    #expect(abs(x.max()! - x.min()! - length) < 0.5)
                    east.append(x.max()!)
                }
            }
        }
        #expect(east.max()! < 0.1, "through the buffer by \(east.max()!) m")
        #expect(abs(comes ? east[east.count - 1] : east[0]) < 0.1, "at the buffer")
        let steps = zip(east, east.dropFirst()).map { comes ? $1 - $0 : $0 - $1 }
        #expect(steps.min()! > -0.1 && steps.max()! < 5.1, "\(steps.min()!) \(steps.max()!)")
    }

    /// From far away there are marks, where the times have the trains: the camera that goes with one is there too, also just after the trains were drawn as they lie. And after a while in the background it
    /// is at once where the train is drawn in the frame to come.
    @Test func theCameraIsWhereTheTrainIsDrawnFromNearAndFar() throws {
        let net = try Self.made([Self.line((-3000, 0), (0, 0))]).net, make = VehicleMake.of(
            mode: .rail,
            category: "IC",
            operator: "SBB",
            name: "IC 1"
        ), layout = VehicleLayout()
        var hop = VehicleHop(
            from: Self.at(0, 0),
            to: Self.at(0, 0),
            dep: 1000,
            arr: 0,
            nextSeq: 2,
            point: Self.at(0, 0),
            mode: .rail
        )
        hop.onward = OnwardHop(
            nextSeq: 3,
            to: Self.at(-2500, 0),
            dep: 1000,
            arr: 1120,
            way: HopWayData(path: Polyline.encode([Self.at(0, 0), Self.at(-2500, 0)], precision: Polyline.hopPrecision))
        )
        let v = MapVehicle(
            id: "a",
            hop: net.lay(hop),
            make: make,
            line: ShownLine(category: "IC", number: "1"),
            headsign: ""
        )
        func camera() throws -> Double {
            LiveGeo.xy(try #require(layout.middle(of: v)), from: Self.at(0, 0)).x
        }
        func drawn(_ t: Double) throws -> Double {
            LiveGeo.xy(
                try #require(layout.place([v], clock: t) { _, _ in .yes }.first).middle,
                from: Self.at(0, 0)
            ).x
        }
        layout.step([v], at: 10, clock: 10)
        let first = try camera(), there = try drawn(10)
        #expect(there < -100 && abs(first - there) < make.length / 10, "\(first) \(there)")
        layout.drawsBodies = false
        #expect(try abs(camera()) < 0.1, "the mark is at the stop")
        layout.drawsBodies = true
        #expect(try abs(camera() - there) < make.length / 10)
        _ = try drawn(10.1)
        layout.step([v], at: 60, clock: 60)
        #expect(try abs(camera() - there) < make.length / 10, "after a while without a frame")
        layout.keep([])
        layout.step([v], at: 61, clock: 61)
        #expect(try abs(camera() - there) < make.length / 10, "after the background")
    }

    /// It has come to its last stop, at a buffer, and the answers say no more of the way it came: the camera still looks at its middle, and it is drawn as far as it reaches.
    @Test func atItsLastStopTheCameraIsAtTheTrainsMiddle() throws {
        let net = try Self.made([Self.line((-3000, 0), (0, 0))]).net, make = VehicleMake.of(
            mode: .rail,
            category: "IC",
            operator: "SBB",
            name: "IC 1"
        ), layout = VehicleLayout()
        let way = HopWayData(path: Polyline.encode(
            [Self.at(-1000, 0), Self.at(0, 0)],
            precision: Polyline.hopPrecision
        ))
        let comes = net.lay(VehicleHop(
            from: Self.at(-1000, 0),
            to: Self.at(0, 0),
            dep: 0,
            arr: 60,
            nextSeq: 2,
            way: way,
            mode: .rail
        ))
        let there = VehicleHop(
            from: Self.at(0, 0),
            to: Self.at(0, 0),
            dep: 0,
            arr: 60,
            nextSeq: 2,
            point: Self.at(0, 0),
            mode: .rail
        )
        var reach = 0.0, last: Double?
        for t in stride(from: 40.0, through: 90, by: 0.1) {
            let v = MapVehicle(
                id: "a",
                hop: t < 65 ? comes : there,
                make: make,
                line: ShownLine(category: "IC", number: "1"),
                headsign: ""
            )
            layout.step([v], at: t, clock: t)
            let p = try #require(layout.place([v], clock: t) { _, r in reach = r; return .yes }.first),
                cars = try #require(p.cars)
            let ends = [cars[0].0, cars[cars.count - 1].1].map { LiveGeo.xy($0, from: Self.at(0, 0)).x },
                m = LiveGeo.xy(
                    try #require(layout.middle(of: v)),
                    from: Self.at(0, 0)
                ).x
            #expect(ends[1] < 0.1 && abs(m - (ends[0] + ends[1]) / 2) < 0.2, "\(t): \(ends) \(m)")
            #expect(last.map { m >= $0 - 0.01 && m - $0 < 5 } ?? true, "\(t)")
            let said = try #require(layout.shown["a"]).coordinate
            #expect(LiveGeo.distM(said, cars[0].0) < reach, "\(t)")
            last = m
        }
        #expect(layout.shown["a"]?.stands == true)
    }

    /// Bern's S7 and S9 begin at the buffers of their own station: until version 8 half of each train stood in the rock beyond them.
    @Test(arguments: [
        "_yp}G{all@}BnD{BlCYVUPm@Vo@RiAPgA@iCOaQmA{HaAyEs@oA_@oAe@oBgBo@u@qBoBs@e@}As@}Bo@mBu@sBoAaFmDqBcA",
        "yyp}Gcbll@kBxCi@p@u@rAW\\e@`@eAl@]LiAPgA@iCOaQmA{HaAyEs@oA_@oAe@oBgBo@u@qBoBs@e@}As@}Bo@mBu@sBoAaFmDqBcA"
    ])
    func theTrainsOfBernsOwnStationStandInIt(path: String) throws {
        let w = try #require(Self.world), line = EncodedPath(path).line.points, stop = line[0]
        var v = VehicleHop(from: stop, to: stop, dep: 0, arr: 0, nextSeq: 2, mode: .rail)
        v.onward = OnwardHop(nextSeq: 3, to: try #require(line.last), dep: 0, arr: 200, way: HopWayData(path: path))
        v = w.net.lay(v)
        #expect(try #require(v.onward?.way.beyond?.before) < 20)
        let body = try #require(VehicleBodies().body(v, share: 0, length: 151, before: nil))
        #expect(Self.off(body, metres: 151, w.tracks) == 0)
    }

    /// Where the survey only has a gap, or the way ends on no track, nothing is known of a buffer.
    @Test func notEachEndOfALineIsABuffer() throws {
        let line = Self.usual(-300, 0)
        #expect(try Self.made([Self.line((-300, 0), (50, 0))]).net.beyond(line).ends.map { abs($0 - 50) < 0.5 } == true)
        #expect(
            try Self.made([Self.line((-300, 0), (50, 0)), Self.line((51, 0), (400, 0))]).net.beyond(line).ends == nil,
            "a gap"
        )
        #expect(
            try Self.made([Self.line((-300, 0), (50, 0)), Self.line((50, 0), (90, 40))]).net.beyond(line).ends == nil,
            "a corner"
        )
        #expect(try Self.made([Self.line((-300, 0), (400, 0))]).net.beyond(line).ends == nil, "far away")
        #expect(try Self.made([Self.line((-300, 30), (50, 30))]).net.beyond(line).ends == nil, "on no track")
    }

    /// The survey ends at the border, the tracks do not: a train in Chiasso or Iselle does not halt early. In Luzern there is a buffer, and in Chiasso too, 170 m from the border.
    @Test(arguments: [
        (45.83083, 9.03452, nil),
        (46.20632, 8.20974, nil),
        (47.05018, 8.31022, 50),
        (45.83169, 9.03264, 50)
    ] as [(Double, Double, Double?)]) func atTheBorderTheTracksGoOn(at: (
        latitude: Double,
        longitude: Double,
        left: Double?
    )) throws {
        let w = try #require(Self.world), end = CLLocationCoordinate2D(latitude: at.latitude, longitude: at.longitude),
            p = try #require(w.tracks.places(
                near: end,
                room: 1
            ).first)
        var line = w.tracks.points(of: p.line).map { CLLocationCoordinate2D(
            latitude: Double($0.y) / 1e6,
            longitude: Double($0.x) / 1e6
        ) }
        if p.point == 0 { line.reverse() }
        let l = LiveLine(line), whole = l.lengthKm,
            way = stride(from: 0, through: 1, by: 0.05).compactMap { l.point(atKm: (whole - 0.05) * $0) }
        try #require(whole > 0.08 && LiveGeo.distM(line[line.count - 1], end) < 2)
        let ends = w.net.beyond(way).ends
        #expect(at.left == nil ? ends == nil : abs(try #require(ends) - at.left!) < 2, "\(String(describing: ends))")
    }

    /// Under Bern's platform 2 lies a tunnel, and there it is nearer to the engine's way than the train's own track: what lies beyond a way is on the level it came along on.
    @Test(arguments: [500.0, 480]) func beyondAWayIsTheTrackOfItsLevel(sea: Double) throws {
        let own = Self.line((-600, 0), (400, 0)).map { SIMD3($0.x, $0.y, sea) }, other = [
            SIMD3(-200, 1, 980 - sea),
            SIMD3(60, 1, 980 - sea)
        ]
        let net = try Self.made([own, other]).net, way = Self.usual(-500, 0).map { LiveGeo.offset(
            $0,
            east: 0,
            north: 0.8
        ) }, l = net.beyond(way)
        let end = LiveGeo.xy(try #require(l.line.last), from: Self.at(0, 0))
        #expect(l.ends == nil && abs(end.x - 210) < 1 && abs(end.y) < 0.1, "\(end)")
        // (one that came along the other, which ends there)
        let below = try Self.made([
            own.map { $0.x < -500 ? SIMD3(-200, $0.y, $0.z) : $0 },
            [SIMD3(-600, 1, 980 - sea), SIMD3(60, 1, 980 - sea)]
        ]).net.beyond(way.map { LiveGeo.offset($0, east: 0, north: -0.6) })
        #expect(below.ends.map { abs($0 - 60) < 1 } == true)
        // (the way lies further from the tracks for some metres before its end, and nearer to the other one at its end)
        let astray = net
            .beyond(way.map { let x = LiveGeo.xy($0, from: Self.at(0, 0)).x; return x < -17 && x > -63 ? LiveGeo.offset(
                $0,
                east: 0,
                north: 10
            ) : $0 })
        let far = LiveGeo.xy(try #require(astray.line.last), from: Self.at(0, 0)).x
        #expect(astray.ends == nil && abs(far - 210) < 1, "\(far)")
    }

    /// Of a way the view may show only a later part. The way the train came on ended at the stop, not where that part begins: its rear is not there.
    @Test func aPartOfAWayDoesNotBeginAtTheStop() throws {
        let net = try Self.made([Self.line((-3000, 0), (3000, 0))]).net
        var v = VehicleHop(
            from: Self.at(0, 0),
            to: Self.at(2000, 0),
            dep: 0,
            arr: 100,
            nextSeq: 2,
            way: HopWayData(path: Polyline.encode(Self.usual(400, 2000), precision: Polyline.hopPrecision), start: 0.2),
            mode: .rail
        )
        v.behind = HopWayData(path: Polyline.encode(Self.usual(-1000, 0), precision: Polyline.hopPrecision))
        v = net.lay(v)
        let body = try #require(VehicleBodies().body(v, share: 0.21, length: 200, before: nil)),
            east = body.map { LiveGeo.xy(
                $0,
                from: Self.at(0, 0)
            ).x }
        #expect(
            abs(east[0] - 320) < 2 && abs(east[east.count - 1] - 520) < 2 && abs(LiveGeo.lengthKm(body) - 0.2) < 0.002,
            "\(east)"
        )
    }

    /// The view shows all of a short way but its first metres: both its ends are led, and what is led of each ends before the other begins.
    @Test(arguments: [0.0, 10, 400]) func bothEndsOfAPartAreLed(before: Double) throws {
        let (net, tracks) = try Self.made([
            Self.line((-300, 6), (300, 6)),
            Self.line((300, 6), (380, 0)),
            Self.line((-300, 0), (380, 0)),
            Self.line((380, 0), (1300, 0)),
            Self.line((1300, 0), (1380, 6)),
            Self.line((1380, 6), (2800, 6)),
            Self.line((1300, 0), (2800, 0))
        ])
        let whole = 2500.0, line = Self.usual(before, whole)
        let a = net.track(at: Self.at(0, 6), [.init(from: line, before: before)]), b = net.track(
            at: Self.at(whole, 6),
            [.init(to: line, beyond: before)]
        )
        let l = try #require(net.lay(line, from: a, to: b))
        #expect(Self.off(l.points, metres: whole, tracks) == 0)
        #expect(abs(Self.north(l, before)! - 6) < 0.2 || before > 300)
        #expect(abs(Self.north(l, 700)!) < 0.2 && abs(Self.north(l, whole)! - 6) < 0.2)
    }

    /// Where two lines meet that both go straight on, it is mostly a plain crossing: a train takes the points a little further on.
    @Test func atACrossingItGoesStraightOn() throws {
        let real = [
            Self.line((-300, 6), (240, 6)),
            Self.line((240, 6), (380, 6)),
            Self.line((380, 6), (440, 0)),
            Self.line((-300, 0), (300, 0)),
            Self.line((300, 0), (440, 0)),
            Self.line((440, 0), (2500, 0))
        ]
        let crossing = [Self.line((240, 6), (300, 0)), Self.line((300, 0), (360, -6)), Self.line((360, -6), (2500, -6))]
        let line = Self.usual(0, 2400)
        func north(_ lines: [[SIMD3<Double>]], _ e: Double) throws -> Double {
            let net = try Self.made(lines).net, l = try #require(net.lay(
                line,
                from: net.track(at: Self.at(0, 6), [.init(from: line)]),
                to: nil
            ))
            return try #require(l.point(atKm: e / 1000).map { LiveGeo.xy($0, from: Self.at(0, 0)).y })
        }
        #expect(try abs(north(real + crossing, 340) - 6) < 0.3)
        // (a double slip, for all that is known: where there is no other way it is taken)
        #expect(try abs(north(real.filter { $0 != real[2] } + crossing, 340)) < 0.3)
    }

    /// The boarding point is where one line of the survey ends and the next one begins: there is nothing left of the first one before the train.
    @Test func aStopWhereALineEnds() throws {
        let net = try Self.made([
            Self.line((-300, 6), (0, 6)),
            Self.line((0, 6), (300, 6)),
            Self.line((300, 6), (380, 0)),
            Self.line((-300, 6), (-380, 0)),
            Self.line((-380, 0), (380, 0)),
            Self.line((380, 0), (2500, 0)),
            Self.line((-380, 0), (-2500, 0))
        ]).net
        for far in [2400.0, -2400] {
            let line = Self.usual(0, far), l = try #require(net.lay(
                line,
                from: net.track(at: Self.at(0, 6), [.init(from: line)]),
                to: nil
            ))
            #expect(abs(Self.north(l, 0)! - 6) < 0.2 && abs(Self.north(l, far / 2)!) < 0.2)
        }
    }

    /// A tunnel that lies right under the tracks is not where a train from above goes, nor the other way round.
    @Test(arguments: [500.0, 480]) func tracksUnderOthersAreOthers(sea: Double) throws {
        let own = [
            Self.line((-300, 6), (300, 6)),
            Self.line((300, 6), (380, 0)),
            Self.line((-300, 0), (380, 0)),
            Self.line((380, 0), (2500, 0))
        ].map { $0.map { SIMD3($0.x, $0.y, sea) } }
        // (the engine's line is right on the other one)
        let other = [SIMD3(390, 0.5, 980 - sea), SIMD3(2500, 0.5, 980 - sea)],
            line = Self.usual(0, 2400).map { LiveGeo.offset(
                $0,
                east: 0,
                north: 0.5
            ) }
        let net = try Self.made(own + [other]).net, l = try #require(net.lay(
            line,
            from: net.track(at: Self.at(0, 6), [.init(from: line)]),
            to: nil
        ))
        #expect(abs(Self.north(l, 0)! - 6) < 0.2 && abs(Self.north(l, 1000)!) < 0.2)
    }

    /// Where it is not clear the engine's way stays: on another platform's track, but on a track.
    @Test func whatIsNotClearStaysAsItIs() throws {
        let w = try #require(Self.world),
            v = try #require(w.hops.map(\.hop).first { w.net.lay($0).way?.path?.side?.to != nil })
        // (in the middle of a platform; far from any track)
        for stop in [
            CLLocationCoordinate2D(latitude: 46.9497502, longitude: 7.4387275),
            LiveGeo.offset(v.to, east: 0, north: 3000)
        ] {
            var x = v
            x.to = stop
            x.onward = nil
            #expect(w.net.lay(x).way?.path?.side?.to == nil)
        }
        for mode in [Kante_V1_Mode.tram, .metro, .bus, .funicular] { var x = v; x.mode = mode; #expect(
            w.net.lay(x).way?.path?.side == nil,
            "only trains go to a platform"
        ) }
        #expect(w.net.lay([v.from, v.from], from: nil, to: nil) == nil && w.net.track(at: v.to, []) == nil)
        let broken = CLLocationCoordinate2D(latitude: .nan, longitude: .infinity)
        #expect(w.net.track(at: v.to, [.init(to: [broken, v.to])]) == nil && w.net.track(
            at: broken,
            [.init(to: [v.from, v.to])]
        ) == nil)
    }

    /// The line of a journey is the way of its train.
    @Test func aJourneysLineIsTheTrainsWay() throws {
        let w = try #require(Self.world)
        var n = 0
        for (name, v) in w.hops {
            guard !v.standing, let a = v.way, let b = v.onward?.way, a.start <= 0, a.end >= 1, b.start <= 0, b.end >= 1,
                  let p = a.path?.line.points, let q = b.path?.line.points, LiveGeo.distM(
                      p[p.count - 1],
                      q[0]
                  ) < 0.1 else { continue }
            var x = v
            x.behind = nil
            let line = p + q.dropFirst(), l = w.net.lay(x), laid = w.net.lay(
                line,
                stops: [(0, v.from), (p.count - 1, v.to), (line.count - 1, v.onward!.to)]
            )
            guard let first = l.way?.path, first.side != nil, let laid else { continue }
            n += 1
            #expect(
                abs(laid.lengthKm - LiveGeo.lengthKm(line)) < 0.001 && zip(laid.cum, laid.cum.dropFirst())
                    .allSatisfy { $0 < $1 },
                "\(name)"
            )
            for km in stride(from: 0, to: first.line.lengthKm, by: 0.05) { #expect(
                LiveGeo.distM(laid.point(atKm: km)!, first.line.point(atKm: km)!) < 0.5,
                "\(name) at \(km)"
            ) }
        }
        #expect(n > 5)
        #expect(w.net.lay([v0, v0], stops: []) == nil && w.net.lay([v0, v0], stops: [(0, v0), (5, v0)]) == nil && w.net
            .lay(
                [v0, v0],
                stops: [(1, v0), (0, v0)]
            ) == nil)
    }
    private let v0 = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44)

    @Test func eachWayIsLaidOnce() async throws {
        let w = try #require(Self.world), tracks = w.tracks, hops = w.hops.map(\.hop),
            ways = TrackWays(rest: 0.05) { tracks }
        let a = await ways.lay(hops), n = await ways.count, b = await ways.lay(hops)
        #expect(await ways.count == n && zip(a, b)
            .allSatisfy { $0.way == $1.way && $0.behind == $1.behind && $0.onward == $1.onward })
        #expect(zip(a, hops).contains { $0.way != $1.way })
        #expect(
            a.contains { $0.way?.beyond != nil } && a.contains { $0.behind?.beyond != nil } && a
                .contains { $0.onward?.way.beyond != nil },
            "with the tracks beyond their ends"
        )
        for _ in 0 ..< 200 where await ways.hasNet { try await Task.sleep(for: .milliseconds(50)) }
        #expect(await !ways.hasNet, "the survey is let go")
        // (also when nobody waits for the answer any more)
        let left = TrackWays(rest: 0.05) { tracks }, task = Task { await left.lay(hops) }
        task.cancel()
        _ = await task.value
        for _ in 0 ..< 200 where await left.hasNet { try await Task.sleep(for: .milliseconds(50)) }
        #expect(await !left.hasNet)
        // (of the trains that have gone since nothing is kept)
        let some = TrackWays(rest: 0.05) { tracks }
        _ = await some.lay(hops)
        _ = await some.lay(Array(hops.prefix(3)))
        for _ in 0 ..< 200 where await some.hasNet { try await Task.sleep(for: .milliseconds(50)) }
        #expect(await some.count <= 3)
        let none = await TrackWays { nil }.lay(hops)
        #expect(zip(none, hops).allSatisfy { $0.way == $1.way }, "without a survey the engine's")
    }

    private actor Reads {
        private(set) var count = 0
        func add() {
            count += 1
        }
    }
    @Test func theSurveyIsReadyBeforeTheFirstTrain() async throws {
        let w = try #require(Self.world), tracks = w.tracks, hops = w.hops.map(\.hop), reads = Reads()
        func ways(_ rest: Double) -> TrackWays {
            TrackWays(rest: rest) { await reads.add(); return tracks }
        }
        let early = ways(60)
        await early.getReady()
        await early.getReady()
        #expect(await early.hasNet)
        let laid = await early.lay(hops)
        #expect(await reads.count == 1, "the trains find it there")
        #expect(zip(laid, hops).contains { $0.way != $1.way })
        // (they come while it is being read)
        let (opened, open) = AsyncStream.makeStream(of: Void.self),
            both = TrackWays { await reads.add(); for await _ in opened { break }; return tracks }
        async let ready: Void = both.getReady()
        for _ in 0 ..< 500 where await reads.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        async let trains = both.lay(hops)
        for _ in 0 ..< 20 { try await Task.sleep(for: .milliseconds(10)) }
        open.finish()
        _ = await ready
        #expect(await zip(trains, hops).contains { $0.way != $1.way })
        #expect(await reads.count == 2, "both wait for the same one")
        // (none comes)
        let vain = ways(0.05)
        await vain.getReady()
        for _ in 0 ..< 200 where await vain.hasNet { try await Task.sleep(for: .milliseconds(50)) }
        #expect(await !vain.hasNet, "it is let go")
        // (expected again shortly before that: it stays as long as after the first time)
        let again = ways(1.5), before = await reads.count, start = Date()
        while Date()
            .timeIntervalSince(start) < 2.2 { await again.getReady(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(await again.hasNet)
        #expect(await reads.count == before + 1)
        // (in the background no time passes)
        await again.leave()
        #expect(await !again.hasNet)
    }
}
