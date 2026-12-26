// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// How high a walk goes over the floors of a station (`buildWalk` and `sloped` of the web's xray.ts and bridge-decks.ts).
struct WalkFloorsTests {
    /// A line to the east with a point at each of these metres.
    private static func measure(_ metres: [Double]) -> JourneyMapParts.Measure {
        JourneyMapParts.Measure(metres.map { CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44 + $0 / 76_000) })
    }
    private static func floors(_ levels: [Double], _ metres: [Double], lifts: Set<Int> = []) -> [WalkFloors] { WalkFloors.of(levels, measure(metres), lifts: lifts) { $0 * 4 } }
    private static func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.003 }

    @Test func onTheGroundThereIsNone() {
        #expect(Self.floors([0, 0, 0], [0, 50, 100]).isEmpty && Self.floors([], [0, 50]).isEmpty && Self.floors([1], [0]).isEmpty)
    }

    /// Down between 100 and 200 m, up between 300 and 400: stairs of 6.6 m in the middle of each.
    @Test func downAndUpAgain() throws {
        let f = Self.floors([0, 0, -1, -1, 0, 0], [0, 100, 200, 300, 400, 1000])
        try #require(f.count == 1)
        #expect(Self.close(f[0].range.lowerBound, 0.1) && Self.close(f[0].range.upperBound, 0.4) && f[0].starts && f[0].ends)
        let steps = [(100.0, 0.0), (146.7, 0), (153.3, -4), (346.7, -4), (353.3, 0), (400, 0)]
        #expect(f[0].steps.count == steps.count && zip(f[0].steps, steps).allSatisfy { Self.close($0.x, $1.0 / 1000) && abs($0.y - $1.1) < 1e-9 })
    }

    @Test func fromAPlatformBelowGround() throws {
        let f = Self.floors([-2, -2, 0], [0, 50, 100])
        try #require(f.count == 1)
        #expect(!f[0].starts && f[0].ends && f[0].range == 0...1 && f[0].steps.first?.y == -8 && f[0].steps.last?.y == 0)
    }

    /// 4 m down are five steps of 80 cm, so four treads between them; none in a lift (the web's stairTreads).
    @Test func stairsHaveTreads() {
        let stairs = [SIMD2(0.0, 0.0), SIMD2(100, 0), SIMD2(106.6, -4), SIMD2(200, -4), SIMD2(200.05, 0), SIMD2(300, 0)], t = WalkFloors.treads(stairs)
        #expect(t.count == 4 && zip(t, [101.32, 102.64, 103.96, 105.28]).allSatisfy { abs($0 - $1) < 0.001 }, "\(t)")
        // (two flights that go on in one direction are one)
        #expect(WalkFloors.treads([SIMD2(0, 0), SIMD2(2, 1.5), SIMD2(6, 3)]).map { ($0 * 100).rounded() / 100 } == [1, 2, 4])
        #expect(WalkFloors.treads([SIMD2(0, 0), SIMD2(1, 0.5)]).isEmpty)
    }

    /// Only on the level, half a gap after a flight of stairs.
    @Test func arrowsAreOnTheLevel() {
        #expect(WalkFloors.arrows([SIMD2(0, 0), SIMD2(24, 0), SIMD2(34, -4), SIMD2(60, -4)], every: 10) == [5, 15, 39, 49, 59])
        #expect(WalkFloors.arrows([], every: 10).isEmpty && WalkFloors.arrows([SIMD2(0, 0), SIMD2(3, 0)], every: 10).isEmpty)
    }

    @Test func aLiftGoesStraightUp() throws {
        let f = Self.floors([0, 0, 2, 2], [0, 50, 52, 100], lifts: [1])
        try #require(f.count == 1)
        let s = f[0].steps.map { SIMD2($0.x * 100, $0.y) }, up = try #require(s.firstIndex { $0.y == 8 })
        #expect(up > 0 && s[up - 1].y == 0 && s[up].x - s[up - 1].x < 0.1, "\(s)")
    }

    @Test func twoStationsOnOneWalk() { #expect(Self.floors([0, 1, 0, 0, -1, 0], [0, 10, 20, 500, 510, 520]).count == 2) }
}
