// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The camera goes along with something that climbs: what `MapHost` asks of the dolly, the world's anchor and the land, in its order, frame by frame.
nonisolated struct FollowClimbTests {
    init() throws {
        try RulesDoor.open()
    }

    /// A real ride with its heights (`RideHeightsTests`) over real land: the finest under the way, the app's own overview beside it.
    struct Climb: Sendable {
        let places: [CLLocationCoordinate2D], sea: [Double], near: RideHeightsTests.Land, far: BridgeLand
        var metres: Double { Double(places.count - 1) * WayHeights.step }
        func land(_ c: CLLocationCoordinate2D) -> Double? {
            near.at(c) ?? far.spot(c)?.sea
        }
        func at(_ m: Double) -> (place: CLLocationCoordinate2D, sea: Double) {
            let x = min(max(0, m / WayHeights.step), Double(sea.count - 1)), i = min(Int(x), sea.count - 2),
                t = x - Double(i), a = places[i], b = places[i + 1]
            return (
                CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                       longitude: a.longitude + (b.longitude - a.longitude) * t),
                sea[i] + (sea[i + 1] - sea[i]) * t
            )
        }
        var back: Climb { Climb(places: places.reversed(), sea: sea.reversed(), near: near, far: far) }

        init(places: [CLLocationCoordinate2D], sea: [Double], near: RideHeightsTests.Land, far: BridgeLand) {
            (
                self.places,
                self.sea,
                self.near,
                self.far
            ) = (places, sea, near, far)
        }
        init(_ name: String) throws {
            let w = try #require(RideHeightsTests.world),
                r = try #require(w.fixture.rides.first { $0.name.contains(name) }),
                mode = try #require(Kante_V1_Mode(rawValue: r.mode))
            let t = try #require(RideTrack(EncodedPath(w.fixture.ways[r.ways[r.now]].path), mode, w.tracks, w.tunnels))
            let h = try #require(RideProfile.heights(
                t,
                RideHeightsTests.ground(w, w.rails(t.places)),
                in: 0 ..< t.places.count
            )).heights.map(Double.init)
            let overview = try LandTests.overview()
            var keys = Set<TileKey>()
            for p in stride(from: 0, to: t.places.count, by: 100)
                .map({ t.places[$0] })
            { for a in [-0.03, 0, 0.03] { for b in [
                -0.04,
                0,
                0.04
            ] {
                keys.insert(LandGrid.key(
                    9,
                    CLLocationCoordinate2D(latitude: p.latitude + a, longitude: p.longitude + b)
                ))
            } } }
            let sheets = try keys.compactMap { k in try overview.tile(k).flatMap { LandSheet(
                k,
                try LandMesh(QuantizedMesh($0), k).blob()
            ) } }
            self.init(places: t.places, sea: h, near: w.land, far: BridgeLand(sheets))
        }
    }

    /// What a followed ride looks like, from its beginning to its end.
    struct Film: CustomStringConvertible {
        /// Points between what is followed and where the flat map has it (the middle of the screen, but for the camera's own easing), after the first two seconds.
        var off = 0.0
        /// The least tilt; the most the camera went back, in steps of zoom; and the most the eye had to be lifted out of the land besides.
        var tilt = 90.0, back = 0.0, raised = 0.0
        /// Metres the plane moves by in one frame, at most; and how far it is from the rails.
        var jump = 0.0, apart = 0.0
        var climbs = 0.0, when = ""
        var description: String { String(
            format: "climbs %.0f m: %.1f pt off, tilt %.0f°, back %.2f, raised %.0f m, plane %.2f m a frame, %.1f m apart",
            climbs,
            off,
            tilt,
            back,
            raised,
            jump,
            apart
        ) + " (\(when))" }
    }
    private static let size = CGSize(width: 402, height: 874)

    /// - Parameter leads: the plane is told of what is followed; else it stands still, as it did up to version 9
    static func film(_ c: Climb, speed: Double, zoom: Double, rate: Double = 10, leads: Bool = true) -> Film {
        var a = WorldAnchor(), d = MapDolly(
            MapShot(center: c.at(0).place, zoom: zoom, heading: 0, pitch: 45),
            insets: .zero,
            at: 0
        ), most = MapZoom.pitch, out = Film(), t = 0.0, was: Double?
        d.goAlong(zoom: zoom, heading: 0, pitch: 45, takes: 0.9)
        out.climbs = c.sea.max()! - c.sea.min()!
        while t * speed < c.metres {
            t += 1 / rate
            let v = c.at(t * speed)
            d.move(to: t, place: v.place)
            if leads { d.set(
                lift: WorldAnchor
                    .back(MapShot(center: v.place, zoom: zoom, heading: 0, pitch: 45), height: size.height,
                          plane: a.plane, pace: d.pace, land: c.land),
                takes: 1.5
            ) }
            let s = d.shot, camera = MapCamera(
                middle: s.center,
                zoom: s.zoom,
                pitch: min(s.pitch, most),
                bearing: s.heading,
                size: size
            )
            if leads { a.follow(.at(v.sea)) } else {
                // (`MapHost.tiltLimit`)
                let free = min(MapZoom.pitch, a.highest(camera, land: c.land))
                if abs(free - most) > 0.1 { most = free > most ? free : max(free, min(most, camera.pitch) - 1.5) }
            }
            let f = a.frame(for: camera, scale: 3, time: t, step: 1 / rate, land: c.land).0
            if let was { out.jump = max(out.jump, abs(f.shift - was)) }
            was = f.shift
            guard t > 2 else { continue }
            let p = f.point(f.metres(v.place, height: v.sea))
            // (where the flat map has it: at the funicular's passing loop its track goes 8 m to the side at once, and the camera eases over)
            let flat = WorldFrame(camera, anchor: f.anchor, shift: 0), q = flat.point(flat.metres(v.place, height: 0))!
            let off = p.map { hypot($0.x - q.x, $0.y - q.y) } ?? .infinity
            if off > out.off { (out.off, out.when) = (
                off,
                String(
                    format: "at %.1f s of %.1f, ground %.1f m, plane %.1f m, raised %.1f m",
                    t,
                    c.metres / speed,
                    simd_length(LocalFrame(v.place).metres(s.center)),
                    f.shift - v.sea,
                    a.raised
                )
            ) }
            (out.tilt, out.back, out.raised, out.apart) = (
                min(out.tilt, camera.pitch),
                max(out.back, d.lift),
                max(out.raised, a.raised),
                max(out.apart, abs(f.shift - v.sea))
            )
        }
        return out
    }

    // MARK: Real climbs

    /// The Stoos funicular (700 m up) and the rack railway through the Schöllenen gorge (in and out of tunnels), up and down: what is followed stays in the middle, the tilt as it was chosen.
    /// `lifts`: near the ground the funicular has cliffs behind it that are steeper than the camera looks down: on its way back it comes through one, and the eye is lifted over that for a moment, some
    /// metres, rather than the map laid flat.
    @Test(arguments: [
        ("Stoosbahn", 10.0, 16.0, false),
        ("Stoosbahn", 10, 17.5, true),
        ("R44 Göschenen", 9, 16, false)
    ]) func aClimbStaysInTheMiddle(_ name: String, _ speed: Double, _ zoom: Double, lifts: Bool) throws {
        let up = try Climb(name)
        for c in [up, up.back] {
            let f = Self.film(c, speed: speed, zoom: zoom)
            print("AFTER", name, zoom, f)
            #expect(
                f.climbs > 300 && f.off < (lifts ? 20 : 2) && f.tilt > 44.9 && f.raised < (lifts ? 15 : 1),
                "\(name): \(f)"
            )
        }
    }

    /// The same with a plane that stands still: the reason for all this.
    @Test func aPlaneThatStandsStillLosesIt() throws {
        let f = Self.film(try Climb("Stoosbahn"), speed: 10, zoom: 16, leads: false)
        print("BEFORE", f)
        #expect(f.off > 200)
    }

    /// Through the Gotthard, more than 1,000 m under the mountain: the plane stays with the rails, not up on the land, and the camera goes back until it is over the mountain, softly, at the tilt it has.
    @Test func throughALongTunnel() throws {
        let c = try Climb("IR26 Göschenen (gotthard, to Basel"), f = Self.film(c, speed: 35, zoom: 16, rate: 6)
        print("AFTER Gotthard", f)
        #expect(zip(c.places, c.sea).contains { (c.land($0) ?? 0) - $1 > 1000 })
        #expect(f.apart < 1 && f.off < 2 && f.raised < 1 && f.tilt > 44.9 && f.back > 0.2 && f.back < 3, "\(f)")
    }

    // MARK: The plane

    private static let home = CLLocationCoordinate2D(latitude: 46.7, longitude: 8.6)
    private static func camera(pitch: Double = 45, north: Double = 0) -> MapCamera {
        MapCamera(
            middle: LocalFrame(home).place(SIMD2(0, north)),
            zoom: 16,
            pitch: pitch,
            bearing: 0,
            size: size
        )
    }
    /// The plane, frame by frame, over land 500 m high.
    private static func plane(
        _ a: inout WorldAnchor,
        from t0: Double = 0,
        seconds: Double,
        land: Double = 500,
        _ lead: (Double) -> WorldLead
    ) -> [Double] {
        (1 ... Int(seconds * 60)).map { i in
            let t = t0 + Double(i) / 60
            a.follow(lead(t))
            return a.frame(for: camera(north: t * 10), scale: 3, time: t, step: 1 / 60) { _ in land }.0.shift
        }
    }
    private static func resting() -> WorldAnchor {
        var a = WorldAnchor()
        _ = a.frame(for: camera(), scale: 3, time: 0, step: 0) { _ in 500 }
        return a
    }

    /// Finer land has come, or the rails are known now, and it stands 30 m higher at once: over in a second or so, without a leap and not beyond it.
    @Test func anotherHeightComesSoftly() {
        var a = Self.resting()
        let p = [500] + Self.plane(&a, seconds: 4) { .at($0 < 1 ? 500 : 530) }
        let steps = zip(p, p.dropFirst()).map { $1 - $0 }, jolts = zip(steps, steps.dropFirst()).map { abs($1 - $0) }
        #expect(steps.allSatisfy { $0 > -0.01 && $0 < 1.2 } && jolts.max()! < 0.3 && p
            .max()! < 530.3 && abs(p[150] - 530) < 1 && abs(p.last! - 530) < 0.02)
    }

    /// A bus over uneven land: the world does not tremble with it, and on the hill that comes it does not stay behind.
    @Test func bumpsAreSmoothed() {
        var a = Self.resting()
        func bump(_ t: Double) -> Double {
            0.4 * sin(t * 2 * .pi * 1.5)
        }
        let flat = Self.plane(&a, seconds: 6) { .at(500 + bump($0)) }.suffix(180)
        #expect(flat.max()! - flat.min()! < 0.4, "of 0.8 m")
        let hill = Self.plane(&a, from: 6, seconds: 10) { .at(500 + bump($0) + 1.5 * ($0 - 6)) }
        #expect(abs(hill.last! - 515) < 0.8)
    }

    /// At the portal the mountain stands 400 m over the rails within 100 m: nothing of that is seen in the plane. Where nobody knows the rails' height yet it stays as it is.
    @Test func atAPortalThePlaneGoesOnAsTheRailsDo() {
        var a = Self.resting()
        func rails(_ t: Double) -> Double {
            500 + 0.5 * t
        }
        func run(_ from: Double, _ seconds: Double, _ lead: (Double) -> WorldLead) -> [Double] {
            (1 ... Int(seconds * 60)).map { i in
                let t = from + Double(i) / 60
                a.follow(lead(t))
                return a.frame(for: Self.camera(north: t * 30), scale: 3, time: t, step: 1 / 60) { p in 500 + min(
                    400,
                    max(0, LocalFrame(Self.home).metres(p).y - 150) * 4
                ) }.0.shift
            }
        }
        let p = run(0, 12) { .at(rails($0)) }
        #expect(zip(p, p.dropFirst()).allSatisfy { abs($1 - $0) < 0.02 } && abs(p.last! - rails(12)) < 0.05)
        #expect(run(12, 2) { _ in .unknown }.allSatisfy { $0 == p.last! })
        let q = run(14, 3) { .at(rails($0)) }
        #expect(q.max()! < 509 && abs(q.last! - rails(17)) < 0.05)
    }

    /// It is let go: the plane stays, and at rest the land in the middle becomes the map's, as after any move. And the map was put away meanwhile: it is where it belongs at once.
    @Test func whatIsLetGoLeavesThePlane() throws {
        var a = Self.resting()
        let p = Self.plane(&a, seconds: 3) { .at(500 + 5 * $0) }.last!, at = Self.camera(north: 30)
        #expect(a.rest(at) { _ in 500 } == nil)
        a.follow(.none)
        #expect(a.frame(for: at, scale: 3, time: 3.1, step: 0.1) { _ in 500 }.0.shift == p)
        #expect(try #require(a.rest(at) { _ in 500 }).shift == 500)
        a.follow(.at(900))
        #expect(a.frame(for: at, scale: 3, time: 90, step: 0) { _ in 500 }.0.shift == 900)
    }

    /// The train climbed 400 m while nobody saw the map, and the first frame after that may come soon after the last one: the plane stays until its height is known, and is there at once then.
    @Test func seenAgainItIsThereAtOnce() {
        var a = Self.resting()
        #expect(abs(Self.plane(&a, seconds: 2) { .at(500 + $0) }.last! - 502) < 0.1)
        a.leap()
        let p = Self.plane(&a, from: 2, seconds: 1) { $0 < 2.5 ? .unknown : .at(900 + $0) }
        // (but for some tenths of a metre, until it knows how steeply it goes on: as at any start)
        let off = p[31...].enumerated().map { abs($1 - (902 + Double($0 + 32) / 60)) }.max()!
        #expect(p[..<28].allSatisfy { abs($0 - 502) < 0.1 } && off < 0.6, "\(off) m")
    }

    // MARK: Out of the way of a mountain

    @Test func theCameraGoesBackOnlyFromLandInItsWay() {
        func back(
            _ zoom: Double,
            pitch: Double = 45,
            pace: SIMD2<Double> = .zero,
            _ land: @escaping (SIMD2<Double>) -> Double
        ) -> Double {
            WorldAnchor.back(
                MapShot(center: Self.home, zoom: zoom, heading: 0, pitch: pitch),
                height: Self.size.height,
                plane: 500,
                pace: pace
            ) { land(LocalFrame(Self.home).metres($0)) }
        }
        for z in [12.0, 14, 16, 18, 20] { for p in [0.0, 20, 45, 60] { #expect(
            back(z, pitch: p) { _ in 500 } == 0,
            "flat land, zoom \(z), \(p)°"
        ) } }
        // 1,000 m of rock over it: as far as the eye is 40 m over that
        let up = WorldFrame(Self.camera(), anchor: LocalFrame(Self.home), shift: 500).eye.z, b = back(16) { _ in 1500 }
        #expect(up * pow(2, b) > 1040 && up * pow(2, b - 0.02) < 1040 && b > 0.3)
        // a wall behind it, and one that comes in two seconds; laid flat it is over all of it
        #expect(back(16) { $0.y < -300 ? 1400 : 500 } > 0 && back(16) { $0.y > 300 ? 1400 : 500 } == 0)
        #expect(back(16, pace: SIMD2(0, -30)) { $0.y < -790 ? 1400 : 500 } > 0 &&
            back(16) { $0.y < -790 ? 1400 : 500 } ==
            0)
        #expect(back(16, pitch: 0) { _ in 1400 } == 0)
    }

    /// Numbers that are none move nothing; a camera far out goes no further than the map does; and for what stands still one look a step is enough.
    @Test func oddNumbersAreNoMountain() {
        var a = Self.resting()
        #expect(Self.plane(&a, seconds: 2) { .at($0 < 0.5 ? 500 : $0 < 1 ? .nan : .infinity) }
            .allSatisfy { abs($0 - 500) < 0.01 })
        #expect(abs(Self.plane(&a, from: 2, seconds: 3) { _ in .at(510) }.last! - 510) < 0.1)
        var looks = 0
        func back(
            zoom: Double = 16,
            height: Double = 874,
            plane: Double = 500,
            pace: SIMD2<Double> = .zero,
            _ sea: Double?
        ) -> Double {
            looks = 0
            return WorldAnchor.back(
                MapShot(center: Self.home, zoom: zoom, heading: 0, pitch: 45),
                height: height,
                plane: plane,
                pace: pace
            ) { _ in looks += 1; return sea }
        }
        #expect(back(.nan) == 0 && back(.infinity) == 0 && back(nil) == 0 && back(height: 0, 1500) == 0 && back(
            plane: .nan,
            1500
        ) == 0)
        #expect(back(500) == 0 && looks == 1)
        #expect(back(pace: SIMD2(0, 20), 500) == 0 && looks == 5)
        #expect(back(zoom: 6.5, plane: -1e6, 1e6) == 0.5 && back(plane: -1e6, 1e6) == 5)
    }

    // MARK: A trip, and the traveller's own dot

    /// Its end, without a finger and in 3D: the plane stays, the picture with it, and at rest the land in the middle becomes the map's, as for any free map.
    @Test func aTripsEndLetsTheMapRest() throws {
        var a = Self.resting()
        let at = Self.camera(), here = LocalFrame(Self.home).place(SIMD2(0, -60))
        func land(_ c: CLLocationCoordinate2D) -> Double? {
            500 + 0.3 * LocalFrame(Self.home).metres(c).y
        }
        a.fly(to: land(here)!, at: 0, takes: 1, evenly: true, over: here)
        for i in 1 ... 90 { _ = a.frame(for: at, scale: 3, time: Double(i) / 60, step: 1 / 60, land: land) }
        #expect(abs(a.shift - 482) < 0.1 && a.rest(at, land: land) == nil)
        a.follow(.none)
        #expect(abs(a.frame(for: at, scale: 3, time: 1.6, step: 0.1, land: land).0.shift - 482) < 0.1)
        #expect(a.rest(at, land: land) != nil)
    }

    /// Both are sent on from second to second (`MapHost.perform`, evenly). The camera of a trip looks ahead: the plane is as high as the land under the traveller, not as the land they come to, so
    /// that they are where they belong on the screen, also while they stand.
    @Test func aTripStandsOnItsOwnLand() {
        func land(_ c: CLLocationCoordinate2D) -> Double? {
            500 + 0.3 * LocalFrame(Self.home).metres(c).y
        }
        /// - Returns: the most points between the dot and where it is meant to be, on the way and after ten seconds of standing
        func film(ahead: Double, over: Bool) -> (goes: Double, stands: Double) {
            var a = WorldAnchor(), d = MapDolly(
                MapShot(center: LocalFrame(Self.home).place(SIMD2(0, ahead)), zoom: 17, heading: 0, pitch: 45),
                insets: .zero,
                at: 0
            ), goes = 0.0, stands = 0.0
            for i in 0 ..< 60 * 40 {
                let t = Double(i) / 60, walked = min(t, 30) * 3
                if i % 60 == 0, t <= 30 {
                    let here = LocalFrame(Self.home).place(SIMD2(0, walked + 3)),
                        to = LocalFrame(Self.home).place(SIMD2(
                            0,
                            walked + 3 + ahead
                        )), at = over ? here : to
                    a.fly(to: land(at)!, at: t, takes: 1, evenly: true, over: at)
                    d.go(to: MapShot(center: to, zoom: 17, heading: 0, pitch: 45), takes: 1, evenly: true)
                }
                d.move(to: t)
                let s = d.shot, camera = MapCamera(
                    middle: s.center,
                    zoom: s.zoom,
                    pitch: s.pitch,
                    bearing: 0,
                    size: Self.size
                )
                let f = a.frame(for: camera, scale: 3, time: t, step: 1 / 60, land: land).0
                let north = LocalFrame(Self.home).metres(s.center).y - ahead, here = LocalFrame(Self.home).place(SIMD2(
                    0,
                    north
                )), flat = WorldFrame(camera, anchor: LocalFrame(Self.home), shift: 0)
                guard t > 3, let p = f.point(f.metres(here, height: land(here)!)), let q = flat.point(flat.metres(
                    here,
                    height: 0
                )) else { continue }
                if t < 30 { goes = max(goes, hypot(p.x - q.x, p.y - q.y)) } else if t > 35 { stands = max(
                    stands,
                    hypot(p.x - q.x, p.y - q.y)
                ) }
            }
            return (goes, stands)
        }
        let before = film(ahead: 60, over: false), trip = film(ahead: 60, over: true), dot = film(ahead: 0, over: true)
        print("TRIP before", before, "after", trip, "DOT", dot)
        #expect(before.goes > 15 && trip.goes < 4 && trip.stands < 1 && dot.goes < 4 && dot.stands < 1)
    }
}
