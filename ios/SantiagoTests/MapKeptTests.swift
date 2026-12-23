// LOGIC_TEST
import CoreLocation
import Testing
@testable import Santiago

struct MapKeptTests {
    private let bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)

    private func tiles(_ p: MapKept.Part, _ z: Int) -> Set<[Int]> {
        let n = pow(2, Double(z))
        return Set(p.lines.flatMap { line in
            zip(line, line.dropFirst()).flatMap { a, b in
                (0...400).map { k in
                    let t = Double(k) / 400
                    let lat = a.latitude + (b.latitude - a.latitude) * t, lon = a.longitude + (b.longitude - a.longitude) * t
                    return [Int(((lon + 180) / 360 * n).rounded(.down)), Int((MapFit.mercatorY(lat) * n).rounded(.down))]
                }
            }
        })
    }

    @Test func roundAPlaceIsAFewDozenTilesWithoutHoles() {
        let t = tiles(MapKept.place(bern), 14), xs = t.map { $0[0] }, ys = t.map { $0[1] }
        #expect(t.count == (xs.max()! - xs.min()! + 1) * (ys.max()! - ys.min()! + 1))
        #expect((9...30).contains(t.count))
    }

    @Test func aJourneyIsNearOnlyWhereOneWalks() {
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5403)
        let parts = MapKept.journey(rides: [[zurich, bern]], walks: [[bern, LiveGeo.offset(bern, east: 300, north: 0)], [bern]], stops: [zurich, bern])
        #expect(parts.map(\.to) == [12, 14])
        #expect(tiles(parts[1], 14).count < 14)
        #expect(MapKept.journey(rides: [], walks: [], stops: []).isEmpty)
    }

    @Test func theSamePlaceHasTheSameName() {
        #expect(MapKept.key(bern) == MapKept.key(LiveGeo.offset(bern, east: 100, north: 100)))
        #expect(MapKept.key(bern) != MapKept.key(LiveGeo.offset(bern, east: 9000, north: 0)))
    }
}
