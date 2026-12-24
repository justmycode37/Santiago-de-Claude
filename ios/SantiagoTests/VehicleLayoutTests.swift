// LOGIC_TEST
import CoreLocation
import Testing
@testable import Santiago

struct VehicleLayoutTests {
    private let zero = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44)
    private func at(_ e: Double, _ n: Double = 0) -> CLLocationCoordinate2D { LiveGeo.offset(zero, east: e, north: n) }
    private func way(_ pts: CLLocationCoordinate2D...) -> HopWayData { HopWayData(path: Polyline.encode(pts, precision: Polyline.hopPrecision)) }
    private func east(_ c: CLLocationCoordinate2D) -> Double { LiveGeo.xy(c, from: zero).x }

    private func tram(_ id: String, _ hop: VehicleHop, name: String = "9") -> MapVehicle {
        MapVehicle(id: id, hop: hop, make: .of(mode: .tram, category: "T", operator: "", name: name), line: ShownLine(category: "T", number: name), headsign: "")
    }

    @Test(arguments: [
        ("Basler Verkehrs-Betriebe", "3", 7, 42.86), ("Basler Verkehrs-Betriebe", "15", 5, 31.63), ("Städtische Verkehrsbetriebe Bern", "6", 7, 42.5),
        ("BERNMOBIL", "9", 7, 41.45), ("Verkehrsbetriebe Zürich", "10", 5, 36), ("Verkehrsbetriebe Zürich INFO+", "11", 7, 42.86),
        ("Transports Publics Genevois", "14", 6, 44), ("Baselland Transport", "10", 6, 44.89), ("BLT", "19", 7, 44.18), ("Other", "15", 5, 41),
    ]) func tramsAreAsLongAsTheirOperatorsSay(op: String, line: String, parts: Int, length: Double) {
        let m = VehicleMake.of(mode: .tram, category: "T", operator: op, name: line)
        #expect(m.parts.count == parts)
        #expect(abs(m.length - length) < 0.001)
    }

    @Test func longDistanceTrainsAreLong() {
        #expect(VehicleMake.of(mode: .rail, category: "IC", operator: "SBB", name: "IC 1").parts.count == 12)
        #expect(VehicleMake.of(mode: .rail, category: "S", operator: "SBB", name: "S3").parts.count == 4)
        #expect(VehicleMake.of(mode: .bus, category: "B", operator: "PostAuto AG", name: "100").parts == [12])
        #expect(VehicleMake.of(mode: .metro, category: "M", operator: "Transports publics de la région lausannoise", name: "m2").parts.count == 2)
    }

    @Test(arguments: [-1.0, 1.0]) func aBodyLiesRoundTheCornerTheSameWhicheverHopItIsOn(dir: Double) throws {
        let a = at(-80 * dir), b = at(0), d = at(0, 80 * dir), bodies = VehicleBodies()
        let on = OnwardHop(nextSeq: 3, to: d, dep: 75, arr: 135, way: way(b, d))
        let inbound = VehicleHop(from: a, to: b, dep: 0, arr: 60, nextSeq: 2, way: way(a, b), onward: on, mode: .tram)
        let dwell = VehicleHop(from: b, to: b, dep: 75, arr: 60, nextSeq: 2, onward: on, mode: .tram)
        let outward = VehicleHop(from: b, to: d, dep: 75, arr: 135, nextSeq: 3, way: way(b, d), mode: .tram)
        func ends(_ v: VehicleHop, _ f: Double, _ before: VehicleHop?) throws -> (CLLocationCoordinate2D, CLLocationCoordinate2D) {
            let l = try #require(bodies.body(v, share: f, length: 42, before: before))
            return (l[0], l[l.count - 1])
        }
        func same() throws -> [(CLLocationCoordinate2D, CLLocationCoordinate2D)] { [try ends(inbound, 1, nil), try ends(dwell, 0, inbound), try ends(outward, 0, inbound)] }
        let free = try same()
        for e in free { #expect(LiveGeo.distM(e.0, free[0].0) < 0.5 && LiveGeo.distM(e.1, free[0].1) < 0.5) }
        #expect(abs(LiveGeo.distM(free[0].0, b) - 21) < 1)
        // with a mark the front halts at it
        bodies.stopMark = { p, _ in LiveGeo.distM(p, b) < 1 ? b : nil }
        for e in try same() { #expect(LiveGeo.distM(e.1, b) < 1) }
        // one that is too far off the edge does not count
        bodies.stopMark = { _, _ in LiveGeo.offset(zero, east: 0, north: 12) }
        #expect(bodies.inset(dwell, share: 0, length: 42) == 0)
    }

    @Test func oneWithoutAWayHasNoBody() {
        #expect(VehicleBodies().body(VehicleHop(from: at(0), to: at(0), dep: 0, arr: 0, nextSeq: 1, mode: .tram), share: 0, length: 40, before: nil) == nil)
    }

    @Test func oneBehindTheOtherAtAStopAndNeverBack() throws {
        let s = at(0), n = at(400), p = at(-400), layout = VehicleLayout()
        layout.bodies.stopMark = { q, _ in LiveGeo.distM(q, s) < 1 ? s : nil }
        let first = tram("a", VehicleHop(from: s, to: s, dep: 200, arr: 0, nextSeq: 5, point: s, onward: OnwardHop(nextSeq: 6, to: n, dep: 200, arr: 260, way: way(s, n)), mode: .tram))
        func second(_ t: Double) -> MapVehicle {
            tram("b", VehicleHop(from: p, to: s, dep: 0, arr: 60, nextSeq: 5, frac: t / 60, t: t, way: way(p, s), onward: OnwardHop(nextSeq: 6, to: n, dep: 300, arr: 360, way: way(s, n)), mode: .tram))
        }
        var last = -Double.infinity, gap = Double.infinity
        for k in 0..<700 {
            let t = Double(k) / 10, list = [first, second(min(60, t))]
            layout.step(list, at: t, clock: t)
            let placed = layout.place(list, clock: t) { _, _ in .yes }
            let front = east(try #require(placed.first { $0.vehicle.id == "b" }?.cars?.last?.1))
            #expect(front >= last - 0.01)
            last = front
            if t > 50 { gap = min(gap, east(try #require(placed.first { $0.vehicle.id == "a" }?.cars?.first?.0)) - front) }
        }
        #expect(gap > 0)
    }

    /// The one the camera goes along with is where the camera had it, however much later the others are drawn.
    @Test func theOneTheCameraIsWithMovesWithTheCameraOnly() throws {
        let s = at(0), n = at(400), layout = VehicleLayout()
        let list = ["a", "b"].map { tram($0, VehicleHop(from: s, to: n, dep: 0, arr: 40, nextSeq: 5, way: way(s, n), mode: .tram)) }
        layout.step(list, at: 10, clock: 10)
        let placed = layout.place(list, clock: 10) { _, _ in .yes }, a = try #require(placed.first { $0.vehicle.id == "a" })
        let was = try #require(layout.shown["a"]).f, other = try #require(layout.shown["b"]).f
        layout.step(list, at: 10.5, clock: 10.5, led: "a")
        #expect(layout.shown["a"]?.f == was && layout.shown["b"]!.f > other)
        layout.step(one: list[0], at: 10.5, clock: 10.5)
        let gone = east(try #require(layout.again(a).cars?.last?.1)) - east(try #require(a.cars?.last?.1))
        let went = (try #require(layout.shown["a"]).f - was) * 400
        #expect(went > 1 && abs(gone - went) < 0.1)
    }

    @Test func threeAtOneStopStandInARow() throws {
        let s = at(0), n = at(400), p = at(-400), layout = VehicleLayout()
        layout.bodies.stopMark = { q, _ in LiveGeo.distM(q, s) < 1 ? s : nil }
        let list = (1...3).map { i -> MapVehicle in
            var h = VehicleHop(from: s, to: s, dep: Double(i) * 30, arr: 0, nextSeq: 5, point: s,
                               onward: OnwardHop(nextSeq: 6, to: n, dep: Double(i) * 30, arr: Double(i) * 30 + 60, way: way(s, n)), mode: .tram)
            h.behind = way(p, s)
            return tram("\(i)", h)
        }
        layout.step(list, at: 0, clock: 0)
        let x = layout.place(list, clock: 0) { _, _ in .yes }.compactMap { v in v.cars.map { (east($0[0].0) + east($0[$0.count - 1].1)) / 2 } }.sorted(by: >)
        try #require(x.count == 3)
        #expect(x[0] - x[1] > 39.5)
        #expect(x[1] - x[2] > 39.5)
    }

    @Test func oneAnAnswerLeavesOutStaysForTwoMore() {
        let hop = VehicleHop(from: at(0), to: at(100), dep: 0, arr: 60, nextSeq: 1), a = tram("a", hop), b = tram("b", hop)
        var l = MapVehicle.merge([a, b], [a])
        #expect(l.map(\.id) == ["a", "b"])
        l = MapVehicle.merge(l, [a])
        #expect(l.count == 2)
        #expect(MapVehicle.merge(l, [a]).count == 1)
    }

    @Test func aMakeIsFoundOnce() {
        let makes = VehicleMakes(), a = makes.of(mode: .tram, category: "T", operator: "BERNMOBIL", name: "9")
        #expect(a == .of(mode: .tram, category: "T", operator: "BERNMOBIL", name: "9") && a == makes.of(mode: .tram, category: "T", operator: "BERNMOBIL", name: "9"))
        #expect(makes.of(mode: .tram, category: "T", operator: "BERNMOBIL", name: "6") != a)
    }

    @Test func looks() {
        #expect([13.5, 13.75, 13.875, 14, 17].map(VehicleLook.strength) == [0, 0, 0.5, 1, 1])
        // a dot grows until the vehicle itself is drawn
        #expect(VehicleLook.dotScale(13) == 0.6 && VehicleLook.dotScale(14.5) > VehicleLook.dotScale(14) && VehicleLook.dotScale(VehicleLook.bodyZoom) == 1)
        let bus = VehicleMake.of(mode: .bus, category: "B", operator: "", name: "10")
        #expect(VehicleLook.width(bus, zoom: 15, pointsPerMetre: 0.6) == 5)
        #expect(VehicleLook.width(bus, zoom: 19, pointsPerMetre: 10) == 25.5)
        #expect(!VehicleLook.due(since: 0.1, pointsPerSecond: 3, tilted: false, free: false))
        #expect(VehicleLook.due(since: 0.1, pointsPerSecond: 3, tilted: false, free: true))
        #expect(VehicleLook.due(since: 0.016, pointsPerSecond: 40, tilted: false, free: false))
        #expect(VehicleLook.shade(0xFF8000, 0.5) == 0x804000)
        #expect(VehicleLook.shade(0x000000, 1.5) == 0x808080)
    }

    // MARK: Tunnels

    @Test func inATunnelOnlyAlongIt() {
        let t = RailTunnels(trains: [[at(0), at(500)]], trams: [[at(0, 300), at(500, 300)]])
        #expect(t.isUnder(at(100, 2), at(125, 2), .rail))
        #expect(t.isUnder(at(125, 2), at(100, 2), .rail), "either way")
        #expect(!t.isUnder(at(100, 8), at(125, 8), .rail), "another track beside it")
        #expect(!t.isUnder(at(200, -10), at(200, 10), .rail), "one that crosses above")
        #expect(!t.isUnder(at(600), at(625), .rail), "past its end")
        #expect(!t.isUnder(at(100), at(125), .tram), "a tram in the street above")
        #expect(t.isUnder(at(100, 300), at(125, 300), .tram) && !t.isUnder(at(100, 300), at(125, 300), .rail))
    }

    /// Under two hills with a gap of a few metres between, and once under a road, which does not count.
    @Test func aRideKnowsItsTunnels() {
        let t = RailTunnels(trains: [[at(500), at(1000)], [at(1020), at(1500)], [at(3000), at(3020)]])
        let s = t.stretches(of: [at(0), at(1700), at(4000)], .train)
        #expect(s.count == 1 && abs(s[0].lowerBound * 4000 - 500) < 31 && abs(s[0].upperBound * 4000 - 1500) < 31, "\(s)")
        #expect(t.stretches(of: [at(0), at(1700), at(4000)], .bus).isEmpty && t.stretches(of: [at(0), at(4000)], .tram).isEmpty, "on other rails, or none")
        #expect(t.stretches(of: [at(0)], .train).isEmpty && t.stretches(of: [at(5), at(5)], .train).isEmpty)
    }

    @Test func theLongTunnelsAreThere() throws {
        let dir = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../Santiago/Resources/Data").path
        let t = RailTunnels(text: try String(contentsOf: URL(fileURLWithPath: dir + "/Map/rail-tunnels.txt"), encoding: .utf8))
        #expect(t.count > 5000)
        // the Zürich tram's to Schwamendingen; at the main station the trams run above the railway's
        func p(_ lat: Double, _ lon: Double) -> CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
        #expect(!t.isUnder(p(47.37665, 8.5400), p(47.37660, 8.5403), .tram))
    }

    @Test func onlyThePartsInsideAreInATunnel() throws {
        let layout = VehicleLayout()
        layout.tunnels = RailTunnels(trains: [], trams: [[at(200), at(600)]])
        let v = tram("a", VehicleHop(from: at(0), to: at(400), dep: 0, arr: 100, nextSeq: 2, frac: 0.5, t: 50, way: way(at(0), at(400)), mode: .tram))
        layout.step([v], at: 50, clock: 0)
        let p = try #require(layout.place([v], clock: 0) { _, _ in .yes }.first)
        #expect(p.tunnel.count == v.make.parts.count)
        #expect(p.tunnel.first == false && p.tunnel.last == true)
    }
}
