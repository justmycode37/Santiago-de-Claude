// LOGIC_TEST
import CoreLocation
import Testing
@testable import Santiago

struct MapOutlineTests {
    private func c(_ lon: Double, _ lat: Double) -> CLLocationCoordinate2D {
        .init(latitude: lat, longitude: lon)
    }
    private let metre = 1 / (MapZoom.equatorM * cos(47 * Double.pi / 180))

    @Test func partOfALine() {
        let line = [c(8, 47), c(8.1, 47), c(8.4, 47)]
        let part = MapOutline.part(of: line, 0.125 ... 0.5)
        #expect(part.count == 3 && part[1].longitude == 8.1)
        #expect(abs(part[0].longitude - 8.05) < 1e-9 && abs(part[2].longitude - 8.2) < 1e-9 &&
            abs(part[2].latitude - 47) < 1e-9)
        #expect(MapOutline.part(of: line, 0 ... 1).count == 3)
        #expect(MapOutline.part(of: line, 0.5 ... 0.5).isEmpty)
        // where one part ends the other begins
        #expect(abs(MapOutline.part(of: line, 0.5 ... 1)[0].longitude - 8.2) < 1e-9)
        #expect(MapOutline.part(of: [c(8, 47)], 0 ... 0.5).count == 1)
    }

    @Test func howFarATapIsFromALine() {
        let o = MapOutline(lines: [[c(8, 47), c(8.01, 47)], [c(9, 47), c(9, 47.01)]])
        #expect(o.distance(to: c(8.005, 47)) < metre)
        #expect(abs(o.distance(to: c(8.005, 47.001)) / metre - 111.2) < 1)
        #expect(abs(o.distance(to: c(8.011, 47)) / metre - 75.9) < 1, "beyond its end")
        #expect(MapOutline().distance(to: c(8, 47)) == .infinity)
    }

    @Test func insideAnAreaButNotInItsHole() {
        let o = MapOutline(rings: [
            [c(8, 47), c(8.1, 47), c(8.1, 47.1), c(8, 47.1)],
            [c(8.04, 47.04), c(8.06, 47.04), c(8.06, 47.06), c(8.04, 47.06), c(8.04, 47.04)]
        ])
        #expect(o.distance(to: c(8.02, 47.02)) == 0)
        #expect(o.distance(to: c(8.05, 47.05)) == .infinity && o.distance(to: c(8.2, 47.02)) == .infinity)
    }

    @Test func aCircleHasItsRadiusOnTheGround() {
        let m = c(7.44, 46.95), ring = MapOutline.circle(m, radius: 500)
        #expect(ring.first?.latitude == ring.last?.latitude)
        #expect(ring.allSatisfy { abs(LiveGeo.distM(m, $0) - 500) < 2 })
        #expect(MapOutline(rings: [ring]).distance(to: m) == 0)
    }
}
