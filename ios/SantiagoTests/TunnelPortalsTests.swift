import CoreLocation
import Testing
@testable import Santiago

/// (the web's own cases, tools/test_map_geometry.mts)
struct TunnelPortalsTests {
    @Test func aTunnelInPiecesHasTwoEnds() {
        let pieces: [TunnelPortals.Line] = [[[0, 0], [500, 0]], [[499, 0], [1000, 0]], [[0, 100], [30, 100]], [[0, 300], [400, 300]]]
        #expect(TunnelPortals.ends(of: pieces) { !($0.y == 300 && $0.x > 300) } == [[0, 0], [1000, 0], [0, 300]])
    }

    /// MapLibre shows a tile of a smaller zoom until the finer ones are there: the same tunnel, a little off.
    @Test func aTunnelInTwoZoomsIsOne() {
        #expect(TunnelPortals.ends(of: [[[2, 1], [198, 0]], [[0, 0], [90, 2], [200, 0]]], atLeast: 150) == [[0, 0], [200, 0]])
        #expect(TunnelPortals.ends(of: [[[0, 0], [90, 2], [200, 0]], [[199, 1], [3, 0]], [[200, 0], [300, 0]]]) == [[0, 0], [300, 0]])
    }

    @Test func aStreetsTunnelHasToBeLonger() {
        #expect(TunnelPortals.ends(of: [[[0, 0], [120, 0]]], atLeast: 150).isEmpty)
        #expect(TunnelPortals.ends(of: [[[0, 0], [200, 0]]], atLeast: 150).count == 2)
    }

    @Test func noneBesideRailsNorAtTheEdge() {
        let mid = CLLocationCoordinate2D(latitude: 47, longitude: 8), box = GeoBox(center: mid, latitudeDelta: 0.01, longitudeDelta: 0.01)
        func at(_ east: Double, _ north: Double) -> CLLocationCoordinate2D { LiveGeo.offset(mid, east: east, north: north) }
        let road = [at(-100, 0), at(100, 0)]
        #expect(TunnelPortals.find(major: [road], minor: [], tracks: [], in: box).count == 2)
        #expect(TunnelPortals.find(major: [road], minor: [], tracks: [[at(95, -50), at(95, 50)]], in: box).count == 1)
        #expect(TunnelPortals.find(major: [[at(-100, 0), at(375, 0)]], minor: [], tracks: [], in: box).count == 1)
    }
}
