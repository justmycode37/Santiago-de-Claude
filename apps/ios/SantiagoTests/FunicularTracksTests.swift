// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The two cars of a funicular on their own tracks, with Zürich's Polybahn as the hard one: out of a building, over a street on a bridge, a loop half way (the engine's ways of 26 December 2026).
struct FunicularTracksTests {
    init() throws {
        try RulesDoor.open()
    }

    nonisolated static let up = "gfd`Hgycs@AeBIqBEYk@uC", down = "ehd`Hoeds@j@tCDXHpB@dB"
    nonisolated static func all() throws -> FunicularTracks {
        FunicularTracks(text: String(
            decoding: try RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/funiculars.txt"),
            as: UTF8.self
        ))
    }
    private nonisolated static func way(_ text: String, _ f: FunicularTracks) -> LiveLine {
        LiveLine(TrackSide(passes: true).lay(Polyline.decode(text, precision: Polyline.hopPrecision), on: f))
    }
    /// The place so many metres along it.
    private static func at(_ l: LiveLine, _ metres: Double) -> CLLocationCoordinate2D {
        let km = min(max(0, metres / 1000), l.lengthKm), k = max(1, l.cum.firstIndex { $0 >= km } ?? l.cum.count - 1),
            d = l.cum[k] - l.cum[k - 1], t = d > 0 ? (km - l.cum[k - 1]) / d : 0, a = l.points[k - 1], b = l.points[k]
        return CLLocationCoordinate2D(
            latitude: a.latitude + (b.latitude - a.latitude) * t,
            longitude: a.longitude + (b.longitude - a.longitude) * t
        )
    }

    @Test func thereAreAllWithALoop() throws {
        let f = try Self.all()
        #expect(f.lines.count > 40)
        #expect(FunicularTracks(text: "").lines.isEmpty && FunicularTracks(text: "a b\n\nabc d e f").lines.isEmpty)
        #expect(TrackSide.of(.funicular) == TrackSide(passes: true))
    }

    /// Which way is up, where no heights are known: on the way and on the way back, from end to end and for the few metres a car is long.
    @Test func theUpperEndIsKnown() throws {
        let f = try Self.all()
        #expect(f.ends.count > 85 && FunicularTracks(text: "").ends.isEmpty)
        for (text, up) in [(Self.up, true), (Self.down, false)] {
            let l = Self.way(text, f)
            #expect(f.climbs(from: l.points[0], to: l.points[l.points.count - 1]) == up)
            for x in stride(from: 5.0, to: l.lengthKm * 1000 - 14, by: 10) { #expect(
                f.climbs(from: Self.at(l, x), to: Self.at(l, x + 8.8)) == up,
                "\(x)"
            ) }
        }
        for l in f.lines { #expect(f.climbs(from: l.right[0], to: l.right[l.right.count - 1]) == f.climbs(
            from: l.right[l.right.count - 1],
            to: l.right[0]
        ).map { !$0 }) }
        #expect(f.climbs(
            from: CLLocationCoordinate2D(latitude: 47.45, longitude: 8.0),
            to: CLLocationCoordinate2D(latitude: 47.451, longitude: 8.0)
        ) == nil)
    }

    /// Up and down at once, as they go: beside each other in the loop, on one track before and after it.
    @Test func theCarsPassEachOther() throws {
        let f = try Self.all(), up = Self.way(Self.up, f), down = Self.way(Self.down, f), length = up.lengthKm * 1000
        #expect(abs(length - down.lengthKm * 1000) < 2)
        #expect(LiveGeo.distM(up.points[0], down.points[down.points.count - 1]) < 1 && LiveGeo.distM(
            up.points[up.points.count - 1],
            down.points[0]
        ) < 1)
        // (the tracks are 2.3 to 2.9 m apart there)
        for x in stride(from: -6.0, through: 6, by: 1) { for y in stride(from: -6.0, through: 6, by: 1) {
            #expect(LiveGeo.distM(Self.at(up, length / 2 + x), Self.at(down, length / 2 + y)) > 2.2)
        } }
        // as the engine has them they go right through each other
        let plain = LiveLine(Polyline.decode(Self.up, precision: Polyline.hopPrecision)),
            back = LiveLine(Polyline.decode(
                Self.down,
                precision: Polyline.hopPrecision
            ))
        #expect(LiveGeo.distM(Self.at(plain, plain.lengthKm * 500), Self.at(back, back.lengthKm * 500)) < 1)
        // the one that goes up is on the right of the one that comes down
        let a = Self.at(up, length / 2), d = LiveGeo.xy(Self.at(up, length / 2 + 5), from: a), o = LiveGeo.xy(
            Self.at(down, length / 2),
            from: a
        )
        #expect(d.x * o.y - d.y * o.x > 0)
        // before the loop both are on one track
        #expect(LiveGeo.distM(Self.at(up, 15), Self.at(down, length - 15)) < 1)
    }

    /// The two cars on the way from one end to the other, leaving at once: the texts are the engine's.
    private static func cars(_ up: String, _ down: String, seconds: Double = 90,
                             motion: HopMotion? = nil) -> [MapVehicle]
    {
        [("up", up), ("down", down)].map { id, text in
            let ends = Polyline.decode(text, precision: Polyline.hopPrecision)
            var way = HopWayData()
            way.path = EncodedPath(text, side: .of(.funicular))
            way.motion = motion
            return MapVehicle(
                id: id,
                hop: VehicleHop(
                    from: ends[0],
                    to: ends[ends.count - 1],
                    dep: 0,
                    arr: seconds,
                    nextSeq: 1,
                    way: way,
                    mode: .funicular
                ),
                make: .of(mode: .funicular, category: "FUN", operator: "", name: "24"),
                line: ShownLine(category: "FUN", number: "24"),
                headsign: ""
            )
        }
    }
    /// The engine's way of one of them, and the same way back.
    private static func texts(_ name: String) throws -> (String, String) {
        if name == "Polybahn" { return (up, down) }
        let points: [CLLocationCoordinate2D]
        if name == "Marzilibahn" { // (the survey's)
            points = try #require(try all().lines.first { LiveGeo.distM(
                $0.right[0],
                CLLocationCoordinate2D(latitude: 46.9452, longitude: 7.4430)
            ) < 30 }).right
        } else {
            let f = try #require(RideHeightsTests.world?.fixture),
                ride = try #require(f.rides
                    .first { $0.mode == Kante_V1_Mode.funicular.rawValue && $0.name.contains(name) })
            points = Polyline.decode(f.ways[ride.ways[ride.now]].path, precision: Polyline.hopPrecision)
        }
        return (
            Polyline.encode(points, precision: Polyline.hopPrecision),
            Polyline.encode(points.reversed(), precision: Polyline.hopPrecision)
        )
    }

    /// Both cars as the map lays them, from one end to the other: each stays on its own rails but for a step to the side where the loop is too narrow for two (Marzilibahn), neither waits for the other,
    /// and their sides never touch: they meet in the middle of the loop, also where that is not half of the line as it is drawn (Stoosbahn, 67 m from it).
    @Test(arguments: [
        "Polybahn",
        "Marzilibahn",
        "Stoosbahn",
        "Bürgenstock"
    ]) func asTheyAreLaidEachStaysOnItsRails(name: String) throws {
        #expect(FunicularTracks.app.lines.count == (try Self.all()).lines.count)
        let (up, down) = try Self.texts(name),
            long = LiveLine(Polyline.decode(up, precision: Polyline.hopPrecision)).lengthKm * 1000,
            takes = long > 500 ? long / 6 : 90
        let cars = Self.cars(up, down, seconds: takes), rails = cars.map { HopPaths().line($0.hop.way!.path!).points },
            layout = VehicleLayout()
        var off = 0.0, least = Double.infinity, clear = Double.infinity, jerk = 0.0, was: [String: (
            CLLocationCoordinate2D,
            Double
        )] = [:]
        for k in 0 ... Int(takes * 10) {
            let t = Double(k) / 10
            layout.step(cars, at: t, clock: t)
            let placed = layout.place(cars, clock: t) { _, _ in .yes }
            #expect(placed.count == 2)
            for p in placed {
                let own = rails[p.vehicle.id == "up" ? 0 : 1]
                // (at an end it reaches beyond its way)
                for (a, b) in try #require(p.cars) { for c in [a, b] {
                    if min(LiveGeo.distM(c, own[0]), LiveGeo.distM(c, own[own.count - 1])) > 14 { off = max(
                        off,
                        zip(own, own.dropFirst()).map { Self.away(c, $0, $1) }.min() ?? .infinity
                    ) }
                } }
                // how fast it is seen to go does not change at once
                let speed = was[p.vehicle.id].map { LiveGeo.distM($0.0, p.shown.coordinate) * 10 } ?? 0
                if let w = was[p.vehicle.id], k > 40, t < takes - 4 { jerk = max(jerk, abs(speed - w.1) / max(w.1, 1)) }
                was[p.vehicle.id] = (p.shown.coordinate, speed)
            }
            // from side to side, not only from the middle of one to the middle of the other
            if let (a, b) = placed[0].cars?.first, let (c, d) = placed[1].cars?.first {
                let axes = [Self.away(a, c, d), Self.away(b, c, d), Self.away(c, a, b), Self.away(d, a, b)].min()!
                clear = min(clear, axes - (placed[0].vehicle.make.width + placed[1].vehicle.make.width) / 2)
            }
            let mid = cars.compactMap { layout.middle(of: $0) }
            if mid.count == 2 { least = min(least, LiveGeo.distM(mid[0], mid[1])) }
        }
        #expect(off < 0.35, "\(off) m off the rails")
        #expect(least > 1.8, "\(least) m from one to the other")
        #expect(clear > 0, "\(clear) m between their sides")
        #expect(jerk < 0.1, "\(jerk) of its speed at once")
    }

    /// Half of the time brings both cars of every one of them to the middle of the loop, a part of the way sent is the same place, and the ends stay where they are.
    @Test func theyMeetInTheMiddleOfTheLoop() throws {
        let paths = HopPaths()
        func place(_ v: VehicleHop, _ f: Double) -> CLLocationCoordinate2D {
            VehicleMotion.point(
                v,
                share: f,
                paths: paths
            )
        }
        for l in try Self.all().lines {
            let hops = Self.cars(
                Polyline.encode(l.right, precision: Polyline.hopPrecision),
                Polyline.encode(l.right.reversed(), precision: Polyline.hopPrecision)
            ).map(\.hop)
            let right = try #require(LiveLine(l.right).point(atKm: l.middles.right / 1000)),
                left = try #require(LiveLine(l.left).point(atKm: l.middles.left / 1000)), n = l.right.count - 1
            #expect(
                LiveGeo.distM(place(hops[0], 0.5), right) < 1.5 && LiveGeo.distM(place(hops[1], 0.5), left) < 1.5,
                "\(l.right[0])"
            )
            #expect(LiveGeo.distM(place(hops[0], 0), l.right[0]) < 1 && LiveGeo
                .distM(place(hops[0], 1), l.right[n]) < 1)
            // it always goes on, and its speed changes little by little
            let line = paths.line(try #require(hops[0].way?.path)), at = (0 ... 100).map { VehicleMotion.onRope(
                Double($0) / 100,
                hops[0].way,
                line
            ) }, steps = zip(at, at.dropFirst()).map { $1 - $0 }
            #expect(steps.allSatisfy { $0 > 0.001 } && zip(steps, steps.dropFirst())
                .allSatisfy { abs($0 - $1) < 0.0002 })
        }
        // (the part of it between a third and the end)
        let (text, _) = try Self.texts("Stoosbahn"), whole = Self.cars(text, text)[0].hop, points = Polyline.decode(
            text,
            precision: Polyline.hopPrecision
        ), line = LiveLine(points)
        var part = whole
        let from = points.firstIndex { p in (line.project(p)?.km ?? 0) > line.lengthKm / 3 } ?? 0,
            share = line.cum[from] / line.lengthKm, sent = Polyline.encode(
                Array(points[from...]),
                precision: Polyline.hopPrecision
            )
        part.way?.path = EncodedPath(sent, side: .of(.funicular))
        part.way?.start = share
        for f in [0.5, 0.7, 0.9] { #expect(LiveGeo.distM(place(whole, f), place(part, f)) < 3, "\(f)") }
        // from a stop on the way it goes as before
        let half = VehicleHop(
            from: points[from],
            to: points[points.count - 1],
            dep: 0,
            arr: 60,
            nextSeq: 2,
            way: Self.cars(sent, sent)[0].hop.way,
            mode: .funicular
        ), there = paths.line(try #require(half.way?.path))
        #expect(there.loop != nil && VehicleMotion.onRope(0.5, half.way, there) == 0.5)
    }

    /// Everywhere on the surveyed track: up at an even slope, also in both stations and over the street, whatever the land under it is.
    @Test(arguments: [up, down]) nonisolated func itStaysOnItsTrack(text: String) throws {
        let tracks = try #require(RideHeightsTests.world?.tracks), f = try Self.all()
        let t = try #require(RideTrack(Self.way(text, f), .funicular, tracks))
        #expect(t.sea.allSatisfy { !$0.isNaN })
        func heights(_ land: Double?) throws -> [Double] {
            let g = RideGround(land: { _ in land.map { ($0, 0.4) } }, rails: { _ in nil }, decks: { _, _, _, _ in })
            return try #require(RideProfile.heights(t, g, in: 0 ..< t.places.count)).heights.map(Double.init)
        }
        let h = try heights(nil)
        for street in [405.0, 412, 430] { #expect(zip(h, try heights(street)).allSatisfy { abs($0 - $1) < 0.01 }) }
        // (26 % at most is what is told of it; the last place may be nearer than 5 m)
        let slopes = zip(h, h.dropFirst()).dropLast().map { abs($0 - $1) / WayHeights.step }
        #expect(slopes.allSatisfy { $0 > 0.17 && $0 < 0.27 }, "\(slopes)")
        #expect(zip(slopes, slopes.dropFirst()).allSatisfy { abs($0 - $1) < 0.03 }, "\(slopes)")
        // over the street the car is well above the trams, or whatever goes there on rails
        var near: [RailTracks.Spot] = [], over: [Double] = []
        for (k, p) in t.places.enumerated() {
            tracks.near(p, toward: .zero, room: 4, into: &near)
            for s in near where s.kind.contains(.tram) && !s.kind.contains(.under) { over.append(h[k] - s.sea) }
        }
        #expect(!over.isEmpty && over.allSatisfy { $0 > 4 }, "\(over)")
        #expect(abs(h[0] - h[h.count - 1]) > 33)
    }

    /// On its bridge over the Seilergraben, which is a landmark: the ends of a common deck come down to the land, so the car must not go by those. The bridge's line in the file is where the model has its rails, 0.38 m under the survey's at its western end and 0.16 m at the other.
    @Test(arguments: [up, down]) nonisolated func itStaysOnTheRailsOfItsBridge(text: String) throws {
        let w = try #require(RideHeightsTests.world), t = try #require(RideTrack(
            Self.way(text, try Self.all()),
            .funicular,
            w.tracks
        ))
        var onDeck = 0
        for up in [-2.4, -1.5, -0.7, 0, 0.5, 2] {
            // (land so far above or below the rails)
            func land(_ p: CLLocationCoordinate2D) -> Double? {
                t.places.indices
                    .min { LiveGeo.distM(t.places[$0], p) < LiveGeo.distM(
                        t.places[$1],
                        p
                    ) }.map { t.sea[$0] + up }
            }
            let g = RideGround(
                land: { p in land(p).map { ($0, 0.4) } },
                rails: { _ in nil },
                decks: { p, toward, mode, add in WorldRides.decks(w.bridges, p, toward, mode, land: land, add) }
            )
            let h = try #require(RideProfile.heights(t, g, in: 0 ..< t.places.count)).heights
            for (k, p) in t.places.enumerated() { g.decks(p, t.toward[k], .funicular) { _, _ in onDeck += 1 } }
            // (the deck it goes by, as `RideProfile` chooses it)
            let rails = t.places.indices.map { k -> Double in
                var deck: (sea: Double, beside: Double)?
                g
                    .decks(t.places[k], t.toward[k], .funicular) { h, beside in
                        if abs(h - t.sea[k]) < 2.5, beside < deck?.beside ?? .infinity { deck = (
                            h,
                            beside
                        ) }
                    }
                return deck?.sea ?? t.sea[k]
            }
            let off = t.places.indices.map { abs(Double(h[$0]) - rails[$0]) }.max() ?? .infinity
            #expect(off < 0.25, "\(off) m off its rails with land \(up) m over them")
        }
        #expect(onDeck > 50)
    }

    /// A car that stands at an end, half of it beyond, is as steep there as on its way; a train does not climb on.
    @Test func atTheEndsItIsAsSteep() {
        let h = WayHeights(
            (0 ..< 30).map { 410 + Float($0) * 5 * 0.24 },
            under: [Bool](repeating: false, count: 30),
            version: 1
        ), p = EncodedPath("p")
        func ride(_ m: Kante_V1_Mode) -> RideHeights {
            RideHeights(
                RideWay(behind: nil, now: p, next: nil, mode: m, length: 145, back: 0),
                now: h
            )
        }
        for (rear, front) in [(-8.8, 0.0), (-4.4, 4.4), (70, 78.8), (145, 153.8), (140.6, 149.4)] {
            #expect(
                abs(ride(.funicular).at(front, now: 0).sea - ride(.funicular).at(rear, now: 0).sea - 8.8 * 0.24) < 0.02,
                "\(rear)"
            )
        }
        #expect(ride(.rail).at(-100, now: 0).sea == 410)
    }

    /// Every one of them: the two tracks lie apart in the middle, and a way between its ends goes over its own one.
    @Test func allOfThemPass() throws {
        let f = try Self.all()
        for l in f.lines {
            let ends = [l.right[0], l.right[l.right.count - 1]], a = LiveLine(f.lay(l.right)),
                b = LiveLine(f.lay(l.left.reversed())), m = a.lengthKm * 500
            #expect(LiveGeo.distM(a.points[0], ends[0]) < 1 && LiveGeo.distM(b.points[0], ends[1]) < 1)
            // (the middle of the loop, which is not always that of the way)
            let apart = stride(from: m * 0.7, through: m * 1.3, by: 2)
                .map { d in b.points.indices.dropFirst().map { k in Self.away(
                    Self.at(a, d),
                    b.points[k - 1],
                    b.points[k]
                ) }.min() ?? 0 }.max() ?? 0
            #expect(apart > 2 && apart < 15, "\(ends[0]): \(apart) m")
        }
        // what is none of them stays as it is
        let other = [
            CLLocationCoordinate2D(latitude: 47.3765, longitude: 8.5444),
            CLLocationCoordinate2D(latitude: 47.3795, longitude: 8.5444)
        ]
        #expect(f.lay(other).map(\.latitude) == other.map(\.latitude) && f.lay([]).isEmpty)
    }
    private static func away(_ p: CLLocationCoordinate2D, _ a: CLLocationCoordinate2D,
                             _ b: CLLocationCoordinate2D) -> Double
    {
        let u = LiveGeo.xy(a, from: p), v = LiveGeo.xy(b, from: p), d = SIMD2(v.x - u.x, v.y - u.y),
            l = simd_length_squared(d), o = SIMD2(
                u.x,
                u.y
            )
        return simd_length(o + d * (l > 0 ? min(1, max(0, -simd_dot(o, d) / l)) : 0))
    }
}
