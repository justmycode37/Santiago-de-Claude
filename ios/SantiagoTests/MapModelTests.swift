// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Testing
@testable import Santiago

struct MapZoomTests {
    @Test func zoomIsTheWebsZoom() {
        // MapLibre: at zoom 0 the world is 512 points across
        #expect(abs(MapZoom.metresPerPoint(zoom: 0, latitude: 0) - 40_075_016.686 / 512) < 1e-6)
        // Bern at zoom 15: 1.63 m a point
        #expect(abs(MapZoom.metresPerPoint(zoom: 15, latitude: 46.948) - 1.6308) < 0.001)
        #expect(abs(MapZoom.zoom(metresPerPoint: MapZoom.metresPerPoint(zoom: 16.3, latitude: 47), latitude: 47) - 16.3) < 1e-9)
    }

    @Test func distanceIsWhatMapKitMeasures() {
        // measured on an 874 pt high MKMapView: 1500 m away, a point is 0.9188 m
        let z = MapZoom.zoom(distance: 1500, latitude: 46.948, height: 874)
        #expect(abs(MapZoom.metresPerPoint(zoom: z, latitude: 46.948) - 0.9188) < 0.002)
        #expect(abs(MapZoom.distance(zoom: z, latitude: 46.948, height: 874) - 1500) < 1e-6)
    }

    @Test func curveInterpolates() {
        let c = ZoomCurve([(10, 7), (17, 8)])
        #expect(c.value(at: 5) == 7)
        #expect(c.value(at: 13.5) == 7.5)
        #expect(c.value(at: 20) == 8)
        #expect(ZoomCurve(3).value(at: 12) == 3)
    }

    @Test func aSpanIsThereFromItsFirstZoomToItsLast() {
        let near = ZoomSpan(from: 15, to: 17)
        #expect(!near.contains(14.9) && near.contains(15) && near.contains(16.9) && !near.contains(17))
        #expect(near.contains(14.995)) // (sent to 15, at rest a hair before it)
        #expect(ZoomSpan(from: 17).contains(23) && ZoomSpan(to: 12).contains(0) && ZoomSpan.all.contains(20))
        #expect(!ZoomSpan(to: 12).contains(12))
    }

    @Test func theFewestStopsCount() { #expect([MapStops.all, .none, .edges].min() == MapStops.none) }

    @Test func fitTakesTheTighterSide() {
        let box = GeoBox(west: 7.40, south: 46.94, east: 7.48, north: 46.96)
        let wide = MapFit.camera(for: box, width: 300, height: 600, maxZoom: 17)
        #expect(abs(wide.zoom - log2(300 / (512 * 0.08 / 360))) < 1e-9)
        #expect(abs(wide.center.longitude - 7.44) < 1e-9)
        #expect(abs(wide.center.latitude - 46.95) < 1e-4)
        let point = MapFit.camera(for: GeoBox(west: 7.4, south: 46.9, east: 7.4, north: 46.9), width: 300, height: 600, maxZoom: 16)
        #expect(point.zoom == 16)
    }

    @Test func boxes() {
        let pts = [CLLocationCoordinate2D(latitude: 46, longitude: 8), CLLocationCoordinate2D(latitude: 47, longitude: 7)]
        #expect(GeoBox(pts) == GeoBox(west: 7, south: 46, east: 8, north: 47))
        #expect(GeoBox([CLLocationCoordinate2D]()) == nil)
        #expect(GeoBox(pts)!.padded(0.5) == GeoBox(west: 6.5, south: 45.5, east: 8.5, north: 47.5))
        #expect(GeoBox(pts)!.padded(0.1).contains(GeoBox(pts)!))
    }
}

struct MapTapTests {
    private func hit(_ r: MapTapRank, _ d: Double) -> MapHit<String> { MapHit(rank: r, distance: d, target: "\(r)\(Int(d))") }

    @Test func rankDecidesUnderTheFinger() {
        #expect(MapTapPicker.pick([hit(.stop, 0), hit(.vehicle, 0), hit(.line, 0)])?.target == "vehicle0")
    }
    @Test func onItBeatsNearIt() {
        #expect(MapTapPicker.pick([hit(.vehicle, 9), hit(.stop, 0)])?.target == "stop0")
    }
    @Test func nearestWithinReach() {
        #expect(MapTapPicker.pick([hit(.vehicle, 20), hit(.stop, 6)])?.target == "stop6")
        #expect(MapTapPicker.pick([hit(.pin, 12), hit(.stop, 6)])?.target == "pin12")
        #expect(MapTapPicker.pick([hit(.pin, 23)]) == nil)
    }
    @Test func anAreaIsMeantOnlyWhereNothingElseIs() {
        #expect(MapTapPicker.pick([hit(.area, 0), hit(.stop, 3)])?.target == "stop3")
        #expect(MapTapPicker.pick([hit(.area, 0), hit(.line, 20)])?.target == "line20")
        #expect(MapTapPicker.pick([hit(.area, 0), hit(.stop, 30)])?.target == "area0")
    }
    @Test func ofTwoAlikeTheUpperThenTheNearer() {
        func place(_ name: String, z: Double, centre: Double) -> MapHit<String> { MapHit(rank: .place, distance: 0, target: name, z: z, centre: centre) }
        for list in [[place("a", z: 1, centre: 2), place("b", z: 2, centre: 9), place("c", z: 2, centre: 4)]] {
            #expect(MapTapPicker.pick(list)?.target == "c")
            #expect(MapTapPicker.pick(list.reversed())?.target == "c")
        }
    }
    @Test func distances() {
        let r = CGRect(x: 10, y: 10, width: 10, height: 10)
        #expect(MapTapPicker.distance(CGPoint(x: 15, y: 15), to: r) == 0)
        #expect(MapTapPicker.distance(CGPoint(x: 23, y: 24), to: r) == 5)
        #expect(MapTapPicker.distance(CGPoint(x: 5, y: 3), toLine: [.zero, CGPoint(x: 10, y: 0)]) == 3)
        #expect(MapTapPicker.distance(.zero, toLine: []) == .infinity)
    }
}

struct MapLabelLayoutTests {
    private func item(_ p: Double, x: CGFloat, always: Bool = false) -> MapLabelLayout.Item {
        let icon = CGRect(x: x, y: 0, width: 10, height: 10)
        return .init(priority: p, icon: icon, places: [CGRect(x: x - 20, y: 12, width: 50, height: 12), CGRect(x: x + 12, y: 0, width: 50, height: 10)], always: always)
    }
    /// However far they lie apart and beyond the screen: none over another, and none left out that had room.
    @Test func manyNamesNeverMeet() {
        var seed: UInt64 = 7
        func some(_ n: Double) -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(Double(seed >> 33) / Double(1 << 31) * n) }
        let items = (0..<400).map { i in
            let icon = CGRect(x: some(3000) - 600, y: some(2600) - 400, width: 8, height: 8)
            return MapLabelLayout.Item(priority: Double(i), icon: icon, places: [CGRect(x: icon.midX - 45, y: icon.maxY, width: 90, height: 16)], isOne: true)
        }
        let out = MapLabelLayout.place(items)
        #expect(out.count { $0 != nil } == MapLabelLayout.most && out.lastIndex { $0 != nil }! < 60, "no more than one reads, the most important")
        // (names beside icons of their own are not counted)
        let all = MapLabelLayout.place(items.map { i in var j = i; (j.isOne, j.icon) = (false, i.places[0]); return j })
        #expect(all.count { $0 != nil } > MapLabelLayout.most)
        var boxes: [CGRect] = []
        for (i, k) in zip(items, out).prefix(out.lastIndex { $0 != nil }! + 1) {
            let isFree = [i.places[0], i.icon].allSatisfy { r in !boxes.contains { $0.intersects(r.insetBy(dx: -2, dy: -2)) } }
            #expect((k != nil) == isFree)
            if k != nil { boxes += [i.places[0], i.icon] }
        }
        #expect(boxes.count == 2 * MapLabelLayout.most)
    }

    @Test func importantFirstThenTheOtherPlace() {
        let out = MapLabelLayout.place([item(2, x: 30), item(1, x: 0)])
        #expect(out == [1, 0])
    }
    @Test func noRoomNoName() {
        let out = MapLabelLayout.place([item(1, x: 0), item(2, x: 20), item(3, x: 40)])
        #expect(out[0] == 0)
        #expect(out[1] != 0)
    }
    /// A name gives way to a vehicle's label, and comes back only with room to spare.
    @Test func vehiclesGoFirst() {
        func side(_ x: CGFloat, first: Bool = false, shown: Bool = false) -> Int? {
            var i = item(1, x: 0)
            (i.places, i.isFirst, i.isShown) = ([CGRect(x: 12, y: 0, width: 50, height: 10)], first, shown)
            return MapLabelLayout.place([i], taken: [CGRect(x: x, y: 0, width: 30, height: 10)])[0]
        }
        #expect(side(40) == nil && side(40, shown: true) == nil && side(40, first: true) == 0)
        #expect(side(66) == nil && side(66, shown: true) == 0 && side(75) == 0)
    }
    /// One that has found room stays there, also when its best place is free again.
    @Test func aNameDoesNotHop() {
        var i = item(1, x: 0)
        i.stays = 1
        #expect(MapLabelLayout.place([i]) == [1])
        #expect(MapLabelLayout.place([i, item(0, x: 20)])[0] != 1, "taken by another")
    }
    /// A summit's line without its name is not there, and takes no room.
    @Test func anIconThatGoesWithItsName() {
        var peak = item(2, x: 30), wall = item(1, x: 30, always: true)
        (peak.isOne, peak.places) = (true, [CGRect(x: 20, y: 12, width: 50, height: 12)])
        wall.places = [peak.places[0]]
        wall.icon = CGRect(x: 200, y: 0, width: 1, height: 1)
        var other = item(3, x: 300)
        other.places = [peak.icon]
        #expect(MapLabelLayout.place([peak, wall, other]) == [nil, 0, 0])
    }
    /// Who the map is from is not written over.
    @Test func whatIsReservedStaysFree() {
        #expect(MapLabelLayout.place([item(1, x: 0)], reserved: [CGRect(x: -20, y: 14, width: 60, height: 12)]) == [1])
        #expect(MapLabelLayout.place([item(1, x: 0)], reserved: [CGRect(x: -20, y: 0, width: 200, height: 40)]) == [nil])
        #expect(MapLabelLayout.place([item(1, x: 0, always: true)], reserved: [CGRect(x: -20, y: 0, width: 200, height: 40)]) == [0])
        var peak = item(1, x: 0)
        (peak.isOne, peak.isFirst) = (true, true)
        #expect(MapLabelLayout.place([peak], reserved: [peak.icon]) == [nil], "nor are the names of the world's ground")
    }
    @Test func theOpenOneAlways() {
        // between two others there is no room for its name
        func names(always: Bool) -> [Int?] { MapLabelLayout.place([item(1, x: 0), item(2, x: 60), item(3, x: 30, always: always)]) }
        #expect(names(always: false)[2] == nil)
        #expect(names(always: true)[2] != nil)
    }
}

struct MapBandTests {
    @Test func bandsDoNotMix() {
        #expect(MapBand.stops.zPriority(order: 1) < MapBand.places.zPriority(order: 0))
        #expect(MapBand.user.zPriority(order: 1) <= 1000)
    }
}
