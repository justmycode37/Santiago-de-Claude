// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Testing
@testable import Santiago

struct MapProjectionTests {
    private let middle = CLLocationCoordinate2D(latitude: 47.377, longitude: 8.54)

    /// A camera `height` metres from the middle, tilted, looking `turn` degrees from north, on a view of 400 × 800 points
    /// whose middle it looks at; it mirrors what is behind it.
    /// `high`: for places so many metres above the ground.
    private func camera(tilt: Double, turn: Double, far: Double = 500, focal: Double = 1500,
                        high: Double = 0) -> (CLLocationCoordinate2D) -> CGPoint
    {
        let t = tilt * .pi / 180, h = turn * .pi / 180
        return { [middle] c in
            let p = LiveGeo.xy(c, from: middle), right = p.x * cos(h) - p.y * sin(h),
                ahead = p.x * sin(h) + p.y * cos(h)
            let depth = far + ahead * sin(t) - high * cos(t)
            return CGPoint(x: 200 + focal * right / depth, y: 400 - focal * (ahead * cos(t) + high * sin(t)) / depth)
        }
    }

    @Test(arguments: [(0.0, 0.0), (0, 130), (30, 40), (60, 200), (75, 300)]) func itIsWhereTheMapHasIt(
        tilt: Double,
        turn: Double
    ) throws {
        let there = camera(tilt: tilt, turn: turn), p = try #require(MapProjection(
            round: middle,
            reach: 20,
            point: there
        ))
        for (e, n) in [(0.0, 0.0), (60, 80), (-120, 40), (35, -90), (-70, -70)] {
            let c = LiveGeo.offset(middle, east: e, north: n), a = there(c), b = try #require(p.point(c))
            #expect(hypot(a.x - b.x, a.y - b.y) < 0.5, "\(e), \(n)")
        }
    }

    @Test(arguments: [(0.0, 0.0), (0, 130), (30, 40), (60, 200), (70, 300)]) func whatIsHighIsSeenHigher(
        tilt: Double,
        turn: Double
    ) throws {
        let lens = MapProjection.Lens(focal: 1500, middle: CGPoint(x: 200, y: 400))
        let p = try #require(MapProjection(round: middle, reach: 20, lens: lens, point: camera(tilt: tilt, turn: turn)))
        for (e, n, high) in [(0.0, 0.0, 50.0), (60, 80, 120), (-70, -30, 30), (35, 90, -40)] {
            let c = LiveGeo.offset(middle, east: e, north: n), a = camera(tilt: tilt, turn: turn, high: high)(c),
                b = try #require(p.point(
                    c,
                    height: high
                ))
            #expect(hypot(a.x - b.x, a.y - b.y) < 1, "\(e), \(n), \(high) m up")
        }
        let flat = try #require(MapProjection(round: middle, reach: 20, point: camera(tilt: tilt, turn: turn)))
        #expect(flat.point(middle, height: 50) == flat.point(middle), "without a lens nothing is high")
    }

    @Test(arguments: [0.0, 12, 45, 70]) func itSaysHowTheCameraLooks(tilt: Double) throws {
        let p = try #require(MapProjection(round: middle, reach: 20, point: camera(tilt: tilt, turn: 77)))
        let seen = try #require(p.view(at: CGPoint(x: 200, y: 400)))
        #expect(abs(seen.pitch - tilt) < 0.2)
        #expect(abs(MapZoom.equatorM * cos(middle.latitude * .pi / 180) / seen.world - 500 / 1500) < 0.002)
    }

    @Test func whatIsBehindTheCameraIsNowhere() throws {
        let p = try #require(MapProjection(round: middle, reach: 20, point: camera(tilt: 60, turn: 0)))
        // (the camera stands 433 m south of the middle; the ground is behind it from 577 m on)
        #expect(p.point(LiveGeo.offset(middle, east: 0, north: -500)) != nil)
        #expect(p.point(LiveGeo.offset(middle, east: 0, north: -600)) == nil)
        #expect(p.point(LiveGeo.offset(middle, east: 0, north: 5000)) != nil)
    }

    @Test func aMapWithoutASizeHasNone() {
        #expect(MapProjection(round: middle, reach: 20) { _ in .zero } == nil)
    }
}
