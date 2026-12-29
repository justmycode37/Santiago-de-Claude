// LOGIC_TEST
import CoreLocation
import Testing
@testable import Santiago

struct TrackSideTests {
    private let zero = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44)
    private func at(_ e: Double, _ n: Double = 0) -> CLLocationCoordinate2D {
        LiveGeo.offset(zero, east: e, north: n)
    }
    private func xy(_ c: CLLocationCoordinate2D) -> (x: Double, y: Double) {
        LiveGeo.xy(c, from: zero)
    }

    @Test func busesKeepRight() throws {
        let there = try #require(TrackSide.of(.bus)).lay([at(0), at(100), at(100, 100)]),
            back = TrackSide(right: TrackSide.lane).lay([
                at(100, 100),
                at(100),
                at(0)
            ])
        #expect(xy(there[0]).y < -1.6 && xy(back[2]).y > 1.6)
        #expect(xy(there[2]).x > 101.6 && xy(back[0]).x < 98.4)
        #expect(TrackSide.of(.tram) == nil && TrackSide.of(.metro) == nil, "each of a tram's tracks is mapped")
        #expect(
            TrackSide.of(.rail) == nil,
            "a train is led by the net of the tracks (TrackNet), never pushed to the side"
        )
    }

    @Test func oneWayOnTwoSidesIsTwoLines() {
        let paths = HopPaths(), text = Polyline.encode([at(0), at(500)], precision: Polyline.hopPrecision)
        let a = paths.line(EncodedPath(text)), b = paths.line(EncodedPath(text, side: TrackSide(right: 2)))
        #expect(LiveGeo.distM(a.points[0], b.points[0]) > 1.5)
        #expect(EncodedPath(text) != EncodedPath(text, side: TrackSide(right: 2)))
    }
}
