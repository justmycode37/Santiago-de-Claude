// LOGIC_TEST
import CoreGraphics
import CoreLocation
import simd
import Testing
@testable import Santiago

struct MapZoomTests {
    @Test func zoomIsTheWebsZoom() {
        // At zoom 0 the world is 512 points across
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

struct MapBandTests {
    @Test func bandsDoNotMix() {
        #expect(MapBand.stops.zPriority(order: 1) < MapBand.places.zPriority(order: 0))
        #expect(MapBand.user.zPriority(order: 1) <= 1000)
    }
}
