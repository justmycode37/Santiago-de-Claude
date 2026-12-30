// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// What hangs on the ropes: where on them a ride is, how high a journey's line is, and that no tree is in the way.
struct CablewayRideTests {
    init() throws {
        try RulesDoor.open()
    }

    private static let frame = CablewayTests.frame
    private static func at(_ x: Double, _ y: Double) -> CLLocationCoordinate2D {
        frame.place(SIMD2(x, y))
    }
    /// A ride on one rope.
    private static func ride(_ points: [CLLocationCoordinate2D],
                             _ i: CablewayIndex) -> CablewayRide?
    {
        let all = CablewayRide.all(
            points,
            on: i
        ); return all.count == 1 ? all[0] : nil
    }
    private static func index() throws -> CablewayIndex {
        CablewayIndex(try CablewayTests.file([
            CablewayTests.slope,
            CablewayTests.tram
        ]))
    }

    /// A straight line between the stops, 10 m beside the stations: half of the way is half of the rope.
    @Test func aRideGoesAlongTheRopeWhateverItsWay() throws {
        let i = try Self.index(), up = try #require(Self.ride([Self.at(-8, 10), Self.at(706, 70)], i)),
            down = try #require(Self.ride(
                [Self.at(706, 70), Self.at(-8, 10)],
                i
            )), r = up.rope
        #expect(up.from == 0 && up.to == r.length && down.from == r.length && down.to == 0)
        let a = up.at(0), b = up.at(up.length), m = up.at(up.length / 2), n = down.at(down.length / 2)
        #expect(abs(a.sea - 505) < 0.01 && abs(b.sea - 645) < 0.01 && abs(m.sea - r.at(r.length / 2).z) < 0.05 &&
            abs(m.sea - n.sea) < 0.05)
        // (each direction on the right, as far apart as the ropes are)
        #expect(abs(LiveGeo.distM(m.place, n.place) - 5) < 0.1 && simd_dot(m.toward, n.toward) < -0.999)
        let side = LiveGeo.xy(m.place, from: n.place)
        #expect(side.x * m.toward.y - side.y * m.toward.x > 4.9)
        // (nothing goes there)
        #expect(CablewayRide.all([Self.at(0, 3000), Self.at(700, 3000)], on: i).isEmpty && CablewayRide.all(
            [Self.at(0, 0)],
            on: i
        ).isEmpty)
    }

    /// Over a station from one rope to the other there is no jump, neither to the side nor up.
    @Test func inAStationItGoesOverFromOneRopeToTheOther() throws {
        let second = CablewayTests.Made(spots: [
            .init(x: 730, y: 70, ground: 640, rope: 648, kind: .station),
            .init(x: 1200, y: 70, ground: 800, rope: 806, kind: .station)
        ])
        let i = CablewayIndex(try CablewayTests.file([CablewayTests.slope, second]))
        let a = try #require(Self.ride([Self.at(0, 0), Self.at(700, 60)], i)), b = try #require(Self.ride(
            [Self.at(730, 70), Self.at(1200, 70)],
            i
        ))
        let first = CablewayWay([a], next: [b]), next = CablewayWay([b], behind: [a])
        var last = first.at(a.length - 30)
        for s in stride(from: a.length - 29.5, through: a.length + 30, by: 0.5) {
            let now = first.at(s)
            #expect(LiveGeo.distM(now.place, last.place) < 3.5 && abs(now.sea - last.sea) < 0.6, "\(s - a.length)")
            last = now
        }
        for s in [-20.0, -3, 0, 4, 40] {
            let x = first.at(a.length + s), y = next.at(s)
            #expect(LiveGeo.distM(x.place, y.place) < 0.01 && abs(x.sea - y.sea) < 0.01)
        }
    }

    /// One ride of the timetable over two ropes: each has its share of the way, and the change between them is no jump.
    @Test func aRideMayGoOverTwoRopes() throws {
        let second = CablewayTests.Made(spots: [
            .init(x: 760, y: 90, ground: 640, rope: 648, kind: .station),
            .init(x: 1500, y: 90, ground: 800, rope: 806, kind: .station)
        ])
        let i = CablewayIndex(try CablewayTests.file([CablewayTests.slope, second])), ends = [
            Self.at(0, 0),
            Self.at(1500, 90)
        ], up = CablewayRide.all(ends, on: i), down = CablewayRide.all(ends.reversed(), on: i)
        #expect(up.count == 2 && down.count == 2 && up.map(\.from) == [0, 0] && down.map(\.to) == [0, 0])
        let long = LiveGeo.distM(ends[0], ends[1])
        let all = up[0].length + up[1].length, share = up[0].length / up[1].length - up[0].to / up[1].to
        #expect(abs(all - long) < 0.1 && abs(share) < 0.01)
        let way = CablewayWay(up)
        #expect(abs(way.at(0).sea - 505) < 0.1 && abs(way.at(long).sea - 806) < 0.1)
        var last = way.at(0)
        for s in stride(from: 1.0, through: long, by: 1) {
            let now = way.at(s)
            #expect(LiveGeo.distM(now.place, last.place) < 2.5 && abs(now.sea - last.sea) < 1, "\(s)")
            last = now
        }
        #expect(CablewayWay.line(up).count > 50)
    }

    @Test func aRideOnARopeSaysHowHighTheFloorIs() async throws {
        let i = try Self.index(), text = Polyline.encode(
            [Self.at(0, 0), Self.at(700, 60)],
            precision: Polyline.hopPrecision
        ), path = EncodedPath(text), length = path.line.lengthKm * 1000
        var ride = RideWay(behind: nil, now: path, next: nil, mode: .cableway, length: length, back: 0)
        let rides = CablewayRides()
        var changes = 0
        rides.changed = { changes += 1 }
        // (it is looked for away from the main thread)
        #expect(rides.heights(of: ride, i) == nil && rides.way(path, i) == nil)
        await rides.settle()
        #expect(changes == 1 && rides.way(path, i)?.count ?? 0 > 20)
        var h = try #require(rides.heights(of: ride, i))
        #expect(h.rope != nil && !h.hasAside && abs(h.at(0, now: 0).sea - 505) < 0.01)
        h.arm = 4.7
        #expect(abs(h.at(0, now: 0).sea - 500.3) < 0.01 && !h.at(100, now: 0).under)
        #expect(rides.heights(of: ride, i)?.version == h.version)
        var other = ride
        other.now = EncodedPath(Polyline.encode(
            [Self.at(0, 3000), Self.at(700, 3000)],
            precision: Polyline.hopPrecision
        ))
        #expect(rides.heights(of: other, i) == nil)
        await rides.settle()
        #expect(rides.heights(of: other, i) == nil && rides.way(other.now, i) == nil)
        // (what it goes on to is still being looked for: until then it is on its rope all the same)
        ride.next = EncodedPath(Polyline.encode([Self.at(700, 60), Self.at(0, 0)], precision: Polyline.hopPrecision))
        let soon = try #require(rides.heights(of: ride, i))
        await rides.settle()
        #expect(rides.heights(of: ride, i)?.version != soon.version)
    }

    /// Where the file has no rope a cabin goes straight from station to station, over what sticks out of the land, and never on it; anew when the land is another. A lift does not.
    @Test func whereNoRopeIsKnownItGoesOverTheLand() async throws {
        let i = try Self.index(), path = EncodedPath(Polyline.encode(
            [Self.at(0, 3000), Self.at(800, 3000)],
            precision: Polyline.hopPrecision
        )), length = path.line.lengthKm * 1000
        var ride = RideWay(behind: nil, now: path, next: nil, mode: .cableway, length: length, back: 0)
        // (a valley, a hill of 60 m in the middle of it, and the other side)
        func land(_ x: Double) -> Double {
            let valley: Double = 40 * sin(x / 800 * Double.pi), out: Double = (x - 400) / 60,
                hill: Double = 60 * exp(-out * out)
            return 500 + x / 4 - valley + hill
        }
        func height(_ c: CLLocationCoordinate2D) -> Double? {
            land(Self.frame.metres(c).x)
        }
        let rides = CablewayRides()
        #expect(rides.heights(of: ride, i, over: (1, { _ in nil })) == nil)
        await rides.settle()
        #expect(rides.heights(of: ride, i, over: (1, { _ in nil })) == nil)
        #expect(rides.heights(of: ride, i, over: (1, height)) == nil)
        var h = try #require(rides.heights(of: ride, i, over: (2, height)))
        h.arm = CablewayArm.plain
        #expect(abs(h.at(0, now: 0).sea - 500) < 0.5 && abs(h.at(length, now: 0).sea - 700) < 0.5)
        var last = 0.0, slope = Double.infinity
        for x in stride(from: 0.0, through: length, by: 10) {
            let sea = h.at(x, now: 0).sea
            let over = sea - land(x), isInside = x >= 80 && x <= length - 80
            #expect(over > (isInside ? 7 : -0.5), "\(x)")
            // (it bends down over a hill, never up: a taut rope)
            if x > 0 { #expect(sea - last < slope + 0.01); slope = sea - last }
            last = sea
        }
        #expect(h.at(200, now: 0).sea > land(200) + 25)
        #expect(rides.heights(of: ride, i, over: (2, height))?.version == h.version && rides.heights(
            of: ride,
            i,
            over: (3, height)
        )?.version != h.version)
        ride.mode = .lift
        #expect(rides.heights(of: ride, i, over: (3, height)) == nil)
    }

    /// A lift stands in a shaft, also where a rope goes from one of its doors to the other.
    @Test func aLiftHangsOnNoRope() async throws {
        let i = try Self.index(), path = EncodedPath(Polyline.encode(
            [Self.at(0, 0), Self.at(700, 60)],
            precision: Polyline.hopPrecision
        )), rides = CablewayRides()
        var ride = RideWay(
            behind: nil,
            now: path,
            next: nil,
            mode: .cableway,
            length: path.line.lengthKm * 1000,
            back: 0
        )
        _ = rides.heights(of: ride, i)
        await rides.settle()
        #expect(rides.heights(of: ride, i) != nil)
        ride.mode = .lift
        #expect(rides.heights(of: ride, i) == nil)
    }

    /// The timetable has a straight line 10 m beside the stations: in 3D the cabin is under its rope and turned as that goes, on the flat map it stays on its way, and between the two it glides.
    @Test func aCabinIsUnderItsRopeInTheWorldAndOnItsWayOnTheFlatMap() async throws {
        let i = try Self.index(), ends = [Self.at(-8, 10), Self.at(706, 70)], rides = CablewayRides(),
            layout = VehicleLayout()
        let hop = VehicleHop(
            from: ends[0],
            to: ends[1],
            dep: 0,
            arr: 200,
            nextSeq: 1,
            frac: 0.5,
            t: 100,
            way: HopWayData(path: Polyline.encode(ends, precision: Polyline.hopPrecision)),
            mode: .cableway
        )
        let make = VehicleMake.of(mode: .cableway, category: "GB", operator: "", name: ""), v = MapVehicle(
            id: "a",
            hop: hop,
            make: make,
            line: ShownLine(category: "GB", number: ""),
            headsign: ""
        )
        layout.step([v], at: 100, clock: 100)
        func placed(_ clock: Double, in3D: Bool) throws -> VehicleLayout.Placed {
            let on: VehicleLayout.Decks? = in3D ? { ride, _ in rides.heights(of: ride, i) } : nil
            let all = layout.place([v], clock: clock, decks: on, seen: { _, _ in .yes })
            return try #require(all.first)
        }
        let flat = try placed(100, in3D: false), onWay = Self.frame.metres(try #require(flat.cars?.first).0),
            straight: Double = 10 + (onWay.x + 8) / 714 * 60
        #expect(abs(onWay.y - straight) < 0.5)
        // (its rope is looked for when it is asked for)
        _ = try placed(100, in3D: true)
        await rides.settle()
        var last = flat.middle, p = flat
        for k in 1 ... 40 {
            p = try placed(100 + Double(k) * 0.05, in3D: true)
            #expect(LiveGeo.distM(p.middle, last) < 8, "\(k)")
            last = p.middle
        }
        let car = try #require(p.cars?.first), rear = Self.frame.metres(car.0), front = Self.frame.metres(car.1),
            path = try #require(hop.way?.path)
        let up = try #require(Self.ride(path.line.points, i)), along = try #require(p.along.first)
        let there = up.at((along.0 + along.1) / 2)
        #expect(simd_distance((rear + front) / 2, Self.frame.metres(there.place)) < 0.05 && abs(simd_distance(
            rear,
            front
        ) - make.length) < 0.05)
        #expect(simd_dot(simd_normalize(front - rear), there.toward) > 0.999)
        // (and back on its way when 3D is left)
        for k in 1 ... 40 { p = try placed(103 + Double(k) * 0.05, in3D: false) }
        #expect(LiveGeo.distM(p.middle, flat.middle) < 0.1)
    }

    @Test func aJourneysLineGoesOnTheRope() throws {
        let i = try Self.index(), way = CablewayWay.line(CablewayRide.all([Self.at(-8, 10), Self.at(706, 70)], on: i)),
            r = try #require(i.ropes[0])
        #expect(way.count > 20)
        for (a, b) in zip(way, way.dropFirst()) {
            let d = LiveGeo.xy(b, from: a), sea = try #require(i.rope(at: a, toward: SIMD2(d.x, d.y)))
            #expect(abs(sea - r.at(r.project(a).along).z) < 0.01 && r.project(a).away < 3)
        }
        // (across it there is none, nor where only land is)
        #expect(i.rope(at: Self.at(350, 0), toward: SIMD2(0, 1)) == nil && i
            .rope(at: Self.at(350, 0), toward: .zero) != nil && i.rope(
                at: Self.at(350, 100),
                toward: .zero
            ) == nil)
    }

    /// A tree under a cabin's way is no higher than leaves it free, and one beside it as high as it is.
    @Test func noCrownReachesIntoACabin() throws {
        let i = try Self.index(), corner = Self.at(300, 100), rect = MercatorRect(
            west: LocalFrame.x(corner.longitude),
            north: LocalFrame.y(corner.latitude),
            east: LocalFrame.x(corner.longitude) + 200 * Self.frame.metre,
            south: LocalFrame.y(corner.latitude) + 200 * Self.frame.metre
        )
        func tree(_ east: Double, _ south: Double) -> TreeFile.Tree {
            TreeFile.Tree(
                x: UInt16(east / 200 * 65535),
                y: UInt16(south / 200 * 65535),
                ground: 32768,
                tall: 100,
                seed: 200
            )
        }
        // (the rope goes 100 m south of the tile's edge, 570 m above the sea where the first two stand; the land there is said to be at 540 m)
        let trees = [tree(50, 100), tree(50, 107), tree(50, 130), tree(3, 100)]
        let free = TreeStand.place(trees, low: 539.5, range: 1, rect: rect, span: (400, 700), sheets: [], houses: []),
            stands = TreeStand.place(
                trees,
                low: 539.5,
                range: 1,
                rect: rect,
                span: (400, 700),
                sheets: [],
                houses: [],
                ropes: i
            )
        let r = try #require(i.ropes[0]), most = r.at(350).z - 4.7 - 540
        #expect(free.count == 4 && stands.count >= 3)
        let at = stands.first { abs(Double($0.x) / 65535 * 200 - 50) < 1 && abs(Double($0.y) / 65535 * 200 - 100) < 1 },
            beside = stands.first { abs(Double($0.y) / 65535 * 200 - 130) < 1 }
        #expect(at.map { Double($0.tall) / 4 < most } == true && beside?.tall == free[2].tall)
    }

    /// Every cabin that is modelled has its arm, and it reaches over the cabin's roof.
    @Test func everyCabinHasItsArm() throws {
        let roster = try #require(VehicleRoster.shared), hung = roster.cars.filter { CablewayArm.known[$0.id] != nil }
        #expect(hung.count == CablewayArm.known.count)
        for c in hung { #expect(CablewayArm.known[c.id]! > c.height + 0.5, "\(c.id)") }
        let makes = VehicleMakes(roster: { roster }), cabin = makes.of(
            mode: .cableway,
            category: "GB",
            operator: "",
            name: "GB 1"
        )
        #expect(cabin.hangs && cabin.arm > 3)
    }

    /// The camera goes along with a cabin as with all that climbs (`FollowClimbTests`), here over the app's own coarse land: the plane is where it hangs, it stays in the middle at the tilt that was chosen, and the
    /// camera goes back from rock beside the valley and comes near again once, not to and fro.
    @Test(arguments: [
        ("Stechelberg – Mürren", UInt32(8530988), UInt32(8530989), 700.0),
        ("Stand – Titlis", 8530927, 8508493, 500)
    ]) func aFollowedCabinStaysInTheMiddle(_ name: String, _ lower: UInt32, _ upper: UInt32, _ climbs: Double) throws {
        let index = try #require(Self.whole),
            line = try #require(index.file.lines.first { $0.stops.0 == lower && $0.stops.1 == upper }),
            spots = index.file.spots[line.spots]
        let a = BridgeFile.place(spots.first!.point), b = BridgeFile.place(spots.last!.point),
            ride = try #require(CablewayRide.all(
                [a, b],
                on: index
            ).first)
        let overview = try LandTests.overview()
        var keys: Set<TileKey> = [], sheets: [LandSheet] = []
        for p in [a, b] { for x in [-0.03, 0, 0.03] { for y in [-0.04, 0, 0.04] { keys.insert(LandGrid.key(
            9,
            CLLocationCoordinate2D(latitude: p.latitude + x, longitude: p.longitude + y)
        )) } } }
        for k in keys { if let t = try overview.tile(k),
                           let s = LandSheet(k, try LandMesh(QuantizedMesh(t), k).blob()) { sheets.append(s) }
        }
        let way = (0 ... Int(ride.length / WayHeights.step)).map { ride.at(Double($0) * WayHeights.step) }
        let up = FollowClimbTests.Climb(
            places: way.map { $0.place },
            sea: way.map { $0.sea - CablewayArm.plain },
            near: RideHeightsTests.Land(),
            far: BridgeLand(sheets)
        ), speed = 8.0
        for c in [up, up.back] {
            let f = FollowClimbTests.film(c, speed: speed, zoom: 16)
            print("CABIN", name, f)
            #expect(f.climbs > climbs && f.off < 4 && f.tilt > 44.9 && f.raised < 1 && f.apart < 4, "\(name): \(f)")
            for heading in stride(from: 0.0, to: 360, by: 45) {
                let backs = stride(from: 0.0, to: c.metres - speed, by: speed / 2).map { (m: Double) -> Double in
                    let p = c.at(m), q = LiveGeo.xy(c.at(m + speed).place, from: p.place)
                    return WorldAnchor.back(
                        MapShot(center: p.place, zoom: 17, heading: heading, pitch: 45),
                        height: 874,
                        plane: p.sea,
                        pace: SIMD2(q.x, q.y),
                        land: c.land
                    )
                }
                let goes = zip(backs, backs.dropFirst()).count { $0 == 0 && $1 > 0 }
                if goes > 0 { print("CABIN", name, heading, "back", backs.max()!, "times", goes) }
                #expect(goes <= 1, "\(name), \(heading)°: \(backs)")
            }
        }
    }

    private static let whole = CablewayFile.whole.map { CablewayIndex($0) }

    /// All cableways of the timetable: a ride from one end to the other is on their rope.
    @Test func everyCablewayOfTheTimetableIsFound() throws {
        let index = try #require(Self.whole), file = index.file
        #expect(index.ropes.count { $0 == nil } == 0)
        var found = 0, all = 0
        for (i, l) in file.lines.enumerated() where l.stops.0 > 0 && l.stops.1 > 0 {
            let s = file.spots[l.spots], a = BridgeFile.place(s.first!.point), b = BridgeFile.place(s.last!.point)
            all += 1
            // (the same rope, or one beside it that is as long)
            if let r = CablewayRide.all([a, b], on: index).first, let own = index.ropes[i],
               abs(r.rope.length - own.length) < 1 { found += 1 }
        }
        #expect(all > 500 && Double(found) > 0.97 * Double(all), "\(found) of \(all)")
    }
}
