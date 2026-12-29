// LOGIC_TEST
import CoreGraphics
import CoreLocation
import simd
import Testing
@testable import Santiago

struct MapZoomTests {
    @Test func zoomIsTheWebsZoom() {
        // MapLibre: at zoom 0 the world is 512 points across
        #expect(abs(MapZoom.metresPerPoint(zoom: 0, latitude: 0) - 40_075_016.686 / 512) < 1e-6)
        // Bern at zoom 15: 1.63 m a point
        #expect(abs(MapZoom.metresPerPoint(zoom: 15, latitude: 46.948) - 1.6308) < 0.001)
        #expect(abs(MapZoom
                .zoom(metresPerPoint: MapZoom.metresPerPoint(zoom: 16.3, latitude: 47), latitude: 47) - 16.3) < 1e-9)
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

    @Test func theFewestStopsCount() {
        #expect([MapStops.all, .none, .edges].min() == MapStops.none)
    }

    @Test func fitTakesTheTighterSide() {
        let box = GeoBox(west: 7.40, south: 46.94, east: 7.48, north: 46.96)
        let wide = MapFit.camera(for: box, width: 300, height: 600, maxZoom: 17)
        #expect(abs(wide.zoom - log2(300 / (512 * 0.08 / 360))) < 1e-9)
        #expect(abs(wide.center.longitude - 7.44) < 1e-9)
        #expect(abs(wide.center.latitude - 46.95) < 1e-4)
        let point = MapFit.camera(
            for: GeoBox(west: 7.4, south: 46.9, east: 7.4, north: 46.9),
            width: 300,
            height: 600,
            maxZoom: 16
        )
        #expect(point.zoom == 16)
    }

    @Test func whatIsSeenWellNeedsNoMove() {
        let ends = GeoBox(west: 7.40, south: 46.94, east: 7.48, north: 46.96), at = MapFit.camera(
            for: ends,
            width: 280,
            height: 380,
            maxZoom: 17
        )
        func holds(_ b: GeoBox, _ zoom: Double = at.zoom) -> Bool {
            MapFit.holds(
                b,
                at: at.center,
                zoom: zoom,
                width: 402,
                height: 500,
                padding: 38,
                maxZoom: 17
            )
        }
        #expect(holds(ends))
        #expect(holds(GeoBox(west: 7.39, south: 46.93, east: 7.48, north: 46.97)), "a way that goes round a little")
        #expect(
            !holds(GeoBox(west: 7.34, south: 46.94, east: 7.48, north: 46.96)) && !holds(GeoBox(
                west: 7.40,
                south: 46.80,
                east: 7.48,
                north: 46.96
            )),
            "out of sight"
        )
        #expect(!holds(ends, at.zoom - 1), "much too small")
        // both ends at one place: as near as it goes
        let here = GeoBox(west: 7.4, south: 46.9, east: 7.4, north: 46.9)
        #expect(MapFit.holds(here, at: here.center, zoom: 17, width: 402, height: 500, padding: 38, maxZoom: 17))
    }

    @Test func farAwayTheMapIsThereAtOnce() {
        #expect(!MapFit.isFar(screens: 2.9, zooms: -2.9))
        #expect(MapFit.isFar(screens: 3.1, zooms: 0) && MapFit.isFar(screens: 0, zooms: 3.1) && MapFit.isFar(
            screens: 0,
            zooms: -7
        ))
    }

    @Test func boxes() {
        let pts = [
            CLLocationCoordinate2D(latitude: 46, longitude: 8),
            CLLocationCoordinate2D(latitude: 47, longitude: 7)
        ]
        #expect(GeoBox(pts) == GeoBox(west: 7, south: 46, east: 8, north: 47))
        #expect(GeoBox([CLLocationCoordinate2D]()) == nil)
        #expect(GeoBox(pts)!.padded(0.5) == GeoBox(west: 6.5, south: 45.5, east: 8.5, north: 47.5))
        #expect(GeoBox(pts)!.padded(0.1).contains(GeoBox(pts)!))
    }
}

struct MapTapTests {
    private func hit(_ r: MapTapRank, _ d: Double) -> MapHit<String> {
        MapHit(
            rank: r,
            distance: d,
            target: "\(r)\(Int(d))"
        )
    }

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
        func place(_ name: String, z: Double, centre: Double) -> MapHit<String> {
            MapHit(
                rank: .place,
                distance: 0,
                target: name,
                z: z,
                centre: centre
            )
        }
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
        return .init(
            priority: p,
            icon: icon,
            places: [CGRect(x: x - 20, y: 12, width: 50, height: 12), CGRect(x: x + 12, y: 0, width: 50, height: 10)],
            always: always
        )
    }
    /// However far they lie apart and beyond the screen: none over another, and none left out that had room.
    @Test func manyNamesNeverMeet() {
        var seed: UInt64 = 7
        func some(_ n: Double) -> CGFloat {
            seed = seed &* 6364136223846793005 &+
                1442695040888963407; return CGFloat(Double(seed >> 33) / Double(1 << 31) * n)
        }
        let items = (0 ..< 400).map { i in
            let icon = CGRect(x: some(3000) - 600, y: some(2600) - 400, width: 8, height: 8)
            return MapLabelLayout.Item(
                priority: Double(i),
                icon: icon,
                places: [CGRect(x: icon.midX - 45, y: icon.maxY, width: 90, height: 16)],
                isOne: true
            )
        }
        let out = MapLabelLayout.place(items)
        #expect(
            out.count { $0 != nil } == MapLabelLayout.most && out.lastIndex { $0 != nil }! < 60,
            "no more than one reads, the most important"
        )
        // (names beside icons of their own are not counted)
        let all = MapLabelLayout.place(items.map { i in var j = i; (j.isOne, j.icon) = (false, i.places[0]); return j })
        #expect(all.count { $0 != nil } > MapLabelLayout.most)
        var boxes: [CGRect] = []
        for (i, k) in zip(items, out).prefix(out.lastIndex { $0 != nil }! + 1) {
            let isFree = [i.places[0], i.icon].allSatisfy { r in !boxes.contains { $0.intersects(r.insetBy(
                dx: -2,
                dy: -2
            )) } }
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
        #expect(MapLabelLayout
            .place([item(1, x: 0)], reserved: [CGRect(x: -20, y: 0, width: 200, height: 40)]) == [nil])
        #expect(MapLabelLayout.place(
            [item(1, x: 0, always: true)],
            reserved: [CGRect(x: -20, y: 0, width: 200, height: 40)]
        ) == [0])
        var peak = item(1, x: 0)
        (peak.isOne, peak.isFirst) = (true, true)
        #expect(MapLabelLayout.place([peak], reserved: [peak.icon]) == [nil], "nor are the names of the world's ground")
    }
    @Test func theOpenOneAlways() {
        // between two others there is no room for its name
        func names(always: Bool) -> [Int?] {
            MapLabelLayout.place([
                item(1, x: 0),
                item(2, x: 60),
                item(3, x: 30, always: always)
            ])
        }
        #expect(names(always: false)[2] == nil)
        #expect(names(always: true)[2] != nil)
    }
}

struct MapSignRoomTests {
    /// Metres east and south of the village street in Lauterbrunnen.
    private func sign(
        _ id: String,
        _ east: Double,
        _ south: Double,
        _ priority: Double,
        zoom: Double = 14,
        shown: Bool = false,
        open: Bool = false,
        heading: Double = 0,
        pitch: Double = 0
    ) -> MapSignRoom.Sign {
        let c = CLLocationCoordinate2D(
            latitude: 46.5960 - south / 111_200,
            longitude: 7.9080 + east / (111_320 * cos(46.596 * .pi / 180))
        )
        return .init(
            id: id,
            at: MapSignRoom.at(c, zoom: zoom, heading: heading, pitch: pitch),
            radius: 11,
            priority: priority,
            isShown: shown,
            always: open
        )
    }
    private func ids(_ s: [MapSignRoom.Sign]) -> [String] {
        zip(s, MapSignRoom.shown(s)).filter(\.1).map(\.0.id)
    }

    @Test func theMoreImportantStaysAndTheOtherComesNearer() {
        // (50 m: 15 points at zoom 14, 30 at 15)
        func street(_ zoom: Double) -> [String] {
            ids([
                sign("bar", 0, 0, 5, zoom: zoom),
                sign("bike", 0, 50, 0, zoom: zoom),
                sign("cafe", 0, 200, 4, zoom: zoom)
            ])
        }
        #expect(street(14) == ["bike", "cafe"])
        #expect(street(15) == ["bar", "bike", "cafe"])
    }

    @Test func touchingIsAllowedLyingOnEachOtherIsNot() {
        func two(_ points: Double) -> Int {
            ids([
                .init(id: "a", at: .zero, radius: 11, priority: 0),
                .init(id: "b", at: [points, 0], radius: 11, priority: 0)
            ]).count
        }
        #expect(two(22) == 2 && two(20.5) == 2 && two(20) == 1 && two(0) == 1)
    }

    @Test func oneThatIsSeenIsNotSentAway() {
        #expect(
            ids([sign("bar", 0, 0, 5, shown: true), sign("bike", 0, 50, 0)]) == ["bar"],
            "something more important comes into view"
        )
        #expect(
            ids([sign("bar", 0, 0, 5, shown: true), sign("bike", 0, 50, 0, shown: true)]) == ["bike"],
            "both were there, further in"
        )
        #expect(
            ids([sign("bar", 0, 0, 5, open: true), sign("bike", 0, 50, 0, shown: true)]) == ["bar"],
            "the open one always"
        )
    }

    /// Who the map is from is not covered, and what would lie there leaves its room to the others.
    @Test func whatIsTakenOnTheScreenStaysFree() {
        let words = CGRect(x: 16, y: 400, width: 70, height: 14)
        func at(_ y: Double, open: Bool = false) -> [String] {
            let bike = MapSignRoom.Sign(
                id: "bike",
                at: [0, 0],
                radius: 11,
                priority: 0,
                isShown: true,
                always: open,
                onScreen: CGPoint(x: 40, y: y)
            )
            let bar = MapSignRoom.Sign(
                id: "bar",
                at: [0, -15],
                radius: 11,
                priority: 5,
                onScreen: CGPoint(x: 40, y: y - 15)
            )
            let all = [bike, bar]
            return zip(all, MapSignRoom.shown(all, taken: [words])).filter(\.1).map(\.0.id)
        }
        #expect(at(380) == ["bike"], "it stands above the words")
        #expect(at(395) == ["bar"], "it would touch them")
        #expect(at(407) == [], "both would")
        #expect(at(407, open: true) == ["bike"], "the open one always")
    }

    /// It does not matter in which order they are told, and what was chosen once is chosen again.
    @Test func theSameSignsEachTime() {
        let many = village(120), first = Set(ids(many))
        #expect(Set(ids(many.reversed())) == first)
        #expect(Set(ids(many.map { var s = $0; s.isShown = first.contains(s.id); return s })) == first)
        let seen = many.filter { first.contains($0.id) }, least: Double = 22 * (1 - MapSignRoom.touch)
        for (i, a) in seen.enumerated() { for b in seen[(i + 1)...] { #expect(simd_length(a.at - b.at) >= least) } }
    }

    @Test func aTiltedMapHasLessRoomBehind() {
        func pair(_ east: Double, _ south: Double, heading: Double) -> Int {
            ids([
                sign("a", 0, 0, 0, heading: heading, pitch: 60),
                sign("b", east, south, 1, heading: heading, pitch: 60)
            ]).count
        }
        // (100 m: 30 points across, half of that behind each other)
        #expect(pair(100, 0, heading: 0) == 2 && pair(0, 100, heading: 0) == 1)
        #expect(pair(100, 0, heading: 90) == 1 && pair(0, 100, heading: 90) == 2)
    }

    private func village(_ n: Int) -> [MapSignRoom.Sign] {
        (0 ..< n).map { (i: Int) -> MapSignRoom.Sign in
            let east = Double(i * 37 % 400), south = Double(i * 211 % 900)
            return sign("\(i)", east, south, Double(i % 7))
        }
    }

    /// The time this thread had of the processor: worked out with the names, some five times a second at most while the map is zoomed.
    @Test func itCostsNextToNothing() {
        let many = village(300), started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        for _ in 0 ..< 50 { _ = MapSignRoom.shown(many) }
        let each = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) / 50 / 1e6
        print("300 signs: \(each) ms")
        #expect(each < 10) // (not optimised; a phone's frame has 8)
    }
}

struct MapBandTests {
    @Test func bandsDoNotMix() {
        #expect(MapBand.stops.zPriority(order: 1) < MapBand.places.zPriority(order: 0))
        #expect(MapBand.user.zPriority(order: 1) <= 1000)
    }
}
