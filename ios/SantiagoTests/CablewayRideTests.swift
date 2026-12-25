// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// What hangs on the ropes: where on them a ride is, how high a journey's line is, and that no tree is in the way.
struct CablewayRideTests {
    private static let frame = CablewayTests.frame
    private static func at(_ x: Double, _ y: Double) -> CLLocationCoordinate2D { frame.place(SIMD2(x, y)) }
    private static func index() throws -> CablewayIndex { CablewayIndex(try CablewayTests.file([CablewayTests.slope, CablewayTests.tram])) }

    /// A straight line between the stops, 10 m beside the stations: half of the way is half of the rope.
    @Test func aRideGoesAlongTheRopeWhateverItsWay() throws {
        let i = try Self.index(), up = try #require(CablewayRide([Self.at(-8, 10), Self.at(706, 70)], on: i)), down = try #require(CablewayRide([Self.at(706, 70), Self.at(-8, 10)], on: i)), r = up.rope
        #expect(up.from == 0 && up.to == r.length && down.from == r.length && down.to == 0)
        let a = up.at(0), b = up.at(up.length), m = up.at(up.length / 2), n = down.at(down.length / 2)
        #expect(abs(a.sea - 505) < 0.01 && abs(b.sea - 645) < 0.01 && abs(m.sea - r.at(r.length / 2).z) < 0.05 && abs(m.sea - n.sea) < 0.05)
        // (each direction on the right, as far apart as the ropes are)
        #expect(abs(LiveGeo.distM(m.place, n.place) - 5) < 0.1 && simd_dot(m.toward, n.toward) < -0.999)
        let side = LiveGeo.xy(m.place, from: n.place)
        #expect(side.x * m.toward.y - side.y * m.toward.x > 4.9)
        // (nothing goes there)
        #expect(CablewayRide([Self.at(0, 3000), Self.at(700, 3000)], on: i) == nil && CablewayRide([Self.at(0, 0)], on: i) == nil)
    }

    /// Over a station from one rope to the other there is no jump, neither to the side nor up.
    @Test func inAStationItGoesOverFromOneRopeToTheOther() throws {
        let second = CablewayTests.Made(spots: [.init(x: 730, y: 70, ground: 640, rope: 648, kind: .station), .init(x: 1200, y: 70, ground: 800, rope: 806, kind: .station)])
        let i = CablewayIndex(try CablewayTests.file([CablewayTests.slope, second]))
        let a = try #require(CablewayRide([Self.at(0, 0), Self.at(700, 60)], on: i)), b = try #require(CablewayRide([Self.at(730, 70), Self.at(1200, 70)], on: i))
        let first = CablewayWay(a, next: b), next = CablewayWay(b, behind: a)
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

    @Test func aRideOnARopeSaysHowHighTheFloorIs() throws {
        let i = try Self.index(), text = Polyline.encode([Self.at(0, 0), Self.at(700, 60)], precision: Polyline.hopPrecision), path = EncodedPath(text), length = path.line.lengthKm * 1000
        let ride = RideWay(behind: nil, now: path, next: nil, mode: .cableway, length: length, back: 0)
        let rides = CablewayRides()
        var h = try #require(rides.heights(of: ride, i))
        #expect(h.rope != nil && !h.hasAside && abs(h.at(0, now: 0).sea - 505) < 0.01)
        h.arm = 4.7
        #expect(abs(h.at(0, now: 0).sea - 500.3) < 0.01 && !h.at(100, now: 0).under)
        #expect(rides.heights(of: ride, i)?.version == h.version)
        var other = ride
        other.now = EncodedPath(Polyline.encode([Self.at(0, 3000), Self.at(700, 3000)], precision: Polyline.hopPrecision))
        #expect(rides.heights(of: other, i) == nil)
    }

    /// Where the file has no rope a cabin goes straight from station to station, over what sticks out of the land, and never on it; anew when the land is another. A lift does not.
    @Test func whereNoRopeIsKnownItGoesOverTheLand() throws {
        let i = try Self.index(), path = EncodedPath(Polyline.encode([Self.at(0, 3000), Self.at(800, 3000)], precision: Polyline.hopPrecision)), length = path.line.lengthKm * 1000
        var ride = RideWay(behind: nil, now: path, next: nil, mode: .cableway, length: length, back: 0)
        // (a valley, a hill of 60 m in the middle of it, and the other side)
        func land(_ x: Double) -> Double { 500 + x / 4 - 40 * sin(x / 800 * .pi) + 60 * exp(-pow((x - 400) / 60, 2)) }
        func height(_ c: CLLocationCoordinate2D) -> Double? { land(Self.frame.metres(c).x) }
        let rides = CablewayRides()
        #expect(rides.heights(of: ride, i, over: (1, { _ in nil })) == nil)
        #expect(rides.heights(of: ride, i, over: (1, height)) == nil)
        var h = try #require(rides.heights(of: ride, i, over: (2, height)))
        h.arm = CablewayArm.plain
        #expect(abs(h.at(0, now: 0).sea - 500) < 0.5 && abs(h.at(length, now: 0).sea - 700) < 0.5)
        var last = 0.0, slope = Double.infinity
        for x in stride(from: 0.0, through: length, by: 10) {
            let sea = h.at(x, now: 0).sea
            #expect(sea > land(x) - 0.5 && (x < 80 || x > length - 80 || sea > land(x) + 7), "\(x)")
            // (it bends down over a hill, never up: a taut rope)
            if x > 0 { #expect(sea - last < slope + 0.01); slope = sea - last }
            last = sea
        }
        #expect(h.at(200, now: 0).sea > land(200) + 25)
        #expect(rides.heights(of: ride, i, over: (2, height))?.version == h.version && rides.heights(of: ride, i, over: (3, height))?.version != h.version)
        ride.mode = .lift
        #expect(rides.heights(of: ride, i, over: (3, height)) == nil)
    }

    /// The timetable has a straight line 10 m beside the stations: in 3D the cabin is under its rope and turned as that goes, on the flat map it stays on its way, and between the two it glides.
    @Test func aCabinIsUnderItsRopeInTheWorldAndOnItsWayOnTheFlatMap() throws {
        let i = try Self.index(), ends = [Self.at(-8, 10), Self.at(706, 70)], rides = CablewayRides(), layout = VehicleLayout()
        let hop = VehicleHop(from: ends[0], to: ends[1], dep: 0, arr: 200, nextSeq: 1, frac: 0.5, t: 100, way: HopWayData(path: Polyline.encode(ends, precision: Polyline.hopPrecision)), mode: .cableway)
        let make = VehicleMake.of(mode: .cableway, category: "GB", operator: "", name: ""), v = MapVehicle(id: "a", hop: hop, make: make, line: ShownLine(category: "GB", number: ""), headsign: "")
        layout.step([v], at: 100, clock: 100)
        func decks(_ r: RideWay, _ m: Double) -> RideHeights? { rides.heights(of: r, i) }
        func placed(_ clock: Double, in3D: Bool) throws -> VehicleLayout.Placed { try #require(layout.place([v], clock: clock, decks: in3D ? decks : nil) { _, _ in .yes }.first) }
        let flat = try placed(100, in3D: false), onWay = Self.frame.metres(try #require(flat.cars?.first).0)
        #expect(abs(onWay.y - (10 + (onWay.x + 8) / 714 * 60)) < 0.5)
        var last = flat.middle, p = flat
        for k in 1...40 {
            p = try placed(100 + Double(k) * 0.05, in3D: true)
            #expect(LiveGeo.distM(p.middle, last) < 8, "\(k)")
            last = p.middle
        }
        let car = try #require(p.cars?.first), rear = Self.frame.metres(car.0), front = Self.frame.metres(car.1), up = try #require(CablewayRide(ends, on: i)), along = try #require(p.along.first)
        let there = up.at((along.0 + along.1) / 2)
        #expect(simd_distance((rear + front) / 2, Self.frame.metres(there.place)) < 0.05 && abs(simd_distance(rear, front) - make.length) < 0.05)
        #expect(simd_dot(simd_normalize(front - rear), there.toward) > 0.999)
        // (and back on its way when 3D is left)
        for k in 1...40 { p = try placed(103 + Double(k) * 0.05, in3D: false) }
        #expect(LiveGeo.distM(p.middle, flat.middle) < 0.1)
    }

    @Test func aJourneysLineGoesOnTheRope() throws {
        let i = try Self.index(), way = try #require(i.way([Self.at(-8, 10), Self.at(706, 70)])), r = try #require(i.ropes[0])
        #expect(way.count > 20)
        for (a, b) in zip(way, way.dropFirst()) {
            let d = LiveGeo.xy(b, from: a), sea = try #require(i.rope(at: a, toward: SIMD2(d.x, d.y)))
            #expect(abs(sea - r.at(r.project(a).along).z) < 0.01 && r.project(a).away < 3)
        }
        // (across it there is none, nor where only land is)
        #expect(i.rope(at: Self.at(350, 0), toward: SIMD2(0, 1)) == nil && i.rope(at: Self.at(350, 0), toward: .zero) != nil && i.rope(at: Self.at(350, 100), toward: .zero) == nil)
    }

    /// A tree under a cabin's way is no higher than leaves it free, and one beside it as high as it is.
    @Test func noCrownReachesIntoACabin() throws {
        let i = try Self.index(), corner = Self.at(300, 100), rect = MercatorRect(west: LocalFrame.x(corner.longitude), north: LocalFrame.y(corner.latitude), east: LocalFrame.x(corner.longitude) + 200 * Self.frame.metre, south: LocalFrame.y(corner.latitude) + 200 * Self.frame.metre)
        func tree(_ east: Double, _ south: Double) -> TreeFile.Tree { TreeFile.Tree(x: UInt16(east / 200 * 65535), y: UInt16(south / 200 * 65535), ground: 32768, tall: 100, seed: 200) }
        // (the rope goes 100 m south of the tile's edge, 570 m above the sea where the first two stand; the land there is said to be at 540 m)
        let trees = [tree(50, 100), tree(50, 107), tree(50, 130), tree(3, 100)]
        let free = TreeStand.place(trees, low: 539.5, range: 1, rect: rect, span: (400, 700), sheets: [], houses: []), stands = TreeStand.place(trees, low: 539.5, range: 1, rect: rect, span: (400, 700), sheets: [], houses: [], ropes: i)
        let r = try #require(i.ropes[0]), most = r.at(350).z - 4.7 - 540
        #expect(free.count == 4 && stands.count >= 3)
        let at = stands.first { abs(Double($0.x) / 65535 * 200 - 50) < 1 && abs(Double($0.y) / 65535 * 200 - 100) < 1 }, beside = stands.first { abs(Double($0.y) / 65535 * 200 - 130) < 1 }
        #expect(at.map { Double($0.tall) / 4 < most } == true && beside?.tall == free[2].tall)
    }

    /// Every cabin that is modelled has its arm, and it reaches over the cabin's roof.
    @Test func everyCabinHasItsArm() throws {
        let roster = try #require(VehicleRoster.shared), hung = roster.cars.filter { CablewayArm.known[$0.id] != nil }
        #expect(hung.count == CablewayArm.known.count)
        for c in hung { #expect(CablewayArm.known[c.id]! > c.height + 0.5, "\(c.id)") }
        let makes = VehicleMakes(roster: { roster }), cabin = makes.of(mode: .cableway, category: "GB", operator: "", name: "GB 1")
        #expect(cabin.hangs && cabin.arm > 3)
    }

    /// All cableways of the timetable: a ride from one end to the other is on their rope.
    @Test func everyCablewayOfTheTimetableIsFound() throws {
        let file = try #require(CablewayFile.whole), index = CablewayIndex(file)
        #expect(index.ropes.count { $0 == nil } == 0)
        var found = 0, all = 0
        for (i, l) in file.lines.enumerated() where l.stops.0 > 0 && l.stops.1 > 0 {
            let s = file.spots[l.spots], a = BridgeFile.place(s.first!.point), b = BridgeFile.place(s.last!.point)
            all += 1
            if file.line(near: a, b) == i, CablewayRide([a, b], on: index) != nil { found += 1 }
        }
        #expect(all > 500 && Double(found) > 0.97 * Double(all), "\(found) of \(all)")
    }
}
