// LOGIC_TEST
import CoreLocation
import Testing
@testable import Santiago

struct TrackSideTests {
    private let zero = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44)
    private func at(_ e: Double, _ n: Double = 0) -> CLLocationCoordinate2D { LiveGeo.offset(zero, east: e, north: n) }
    private func xy(_ c: CLLocationCoordinate2D) -> (x: Double, y: Double) { LiveGeo.xy(c, from: zero) }

    /// How the boarding points lie in Zürich HB, Bern and Basel (24 Dec 2026): on the track's own platform, over the platform, and
    /// beside the next track.
    @Test(arguments: [(0.0, 0.0), (1.8, 0.0), (-2.0, 0.0), (15.1, 16.8), (-15.1, -16.8), (6.1, 4.4), (-6.0, -4.3), (35.8, 34.1), (60.0, 0.0)])
    func theTrackOfAPlatform(edge: Double, track: Double) { #expect(abs(TrackSide.across(edge) - track) < 0.11) }

    /// A train whose platform is the next one goes over to its track before the station, and stands there in all its length.
    @Test func aTrainGoesToItsPlatform() throws {
        let way = [at(-3000), at(0)], side = try #require(TrackSide.of(.rail, from: at(-3000, 1), to: at(0, 15)))
        let l = side.lay(way)
        #expect(abs(xy(l[0]).y) < 0.1, "it leaves on the track it stood on")
        for p in l where xy(p).x > -165 { #expect(abs(xy(p).y - 16.7) < 0.2) }
        for (p, q) in zip(l, l.dropFirst()) where xy(p).x > -1000 { #expect(abs(xy(q).y - xy(p).y) < 0.16 * abs(xy(q).x - xy(p).x), "no kink") }
        #expect(TrackSide.of(.rail, from: nil, to: at(0, 1.5))?.lay(way).count == 2, "the right track stays as it is")
    }

    @Test func aStopFarAlongIsNoOtherTrack() {
        let l = TrackSide(to: .init(at(40, 12))).lay([at(-3000), at(0)])
        #expect(l.count == 2)
    }

    @Test func busesKeepRight() throws {
        let there = try #require(TrackSide.of(.bus, from: nil, to: nil)).lay([at(0), at(100), at(100, 100)]), back = TrackSide(right: TrackSide.lane).lay([at(100, 100), at(100), at(0)])
        #expect(xy(there[0]).y < -1.6 && xy(back[2]).y > 1.6)
        #expect(xy(there[2]).x > 101.6 && xy(back[0]).x < 98.4)
        #expect(TrackSide.of(.tram, from: at(0), to: at(1)) == nil, "each of a tram's tracks is mapped")
    }

    @Test func oneWayOnTwoSidesIsTwoLines() {
        let paths = HopPaths(), text = Polyline.encode([at(0), at(500)], precision: Polyline.hopPrecision)
        let a = paths.line(EncodedPath(text)), b = paths.line(EncodedPath(text, side: TrackSide(right: 2)))
        #expect(LiveGeo.distM(a.points[0], b.points[0]) > 1.5)
        #expect(EncodedPath(text) != EncodedPath(text, side: TrackSide(right: 2)))
    }
}
