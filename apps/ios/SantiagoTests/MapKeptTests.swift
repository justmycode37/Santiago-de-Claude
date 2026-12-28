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
                (0 ... 400).map { k in
                    let t = Double(k) / 400
                    let lat = a.latitude + (b.latitude - a.latitude) * t,
                        lon = a.longitude + (b.longitude - a.longitude) * t
                    return [
                        Int(((lon + 180) / 360 * n).rounded(.down)),
                        Int((MapFit.mercatorY(lat) * n).rounded(.down))
                    ]
                }
            }
        })
    }

    @Test func roundAPlaceIsAFewDozenTilesWithoutHoles() {
        let t = tiles(MapKept.place(bern), 14), xs = t.map { $0[0] }, ys = t.map { $0[1] }
        #expect(t.count == (xs.max()! - xs.min()! + 1) * (ys.max()! - ys.min()! + 1))
        #expect((9 ... 30).contains(t.count))
    }

    @Test func aJourneyIsNearOnlyWhereOneWalks() {
        let zurich = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5403)
        let parts = MapKept.journey(
            rides: [[zurich, bern]],
            walks: [[bern, LiveGeo.offset(bern, east: 300, north: 0)], [bern]],
            stops: [zurich, bern]
        )
        #expect(parts.map(\.to) == [12, 14])
        #expect(tiles(parts[1], 14).count < 14)
        #expect(MapKept.journey(rides: [], walks: [], stops: []).isEmpty)
        #expect(
            MapKept.journey(rides: [], walks: [[bern, zurich]], stops: []).map(\.to) == [12, 14],
            "a way on foot is there from far too"
        )
    }

    @Test func onARideThePlacesAlongItAreNotKept() {
        var stay = MapKept.Stay(), kept: [Double] = [], east = 0.0
        let atOnce = stay.isWorthIt(bern, speed: 1.2, at: 0)
        #expect(atOnce)
        // ten minutes on a train that stops for a minute every three, from the second one on, then on foot
        for t in 1 ... 900 {
            let speed = t > 600 ? 1.2 : t % 180 < 60 ? 0 : 30.0
            east += speed
            if stay.isWorthIt(
                LiveGeo.offset(bern, east: east, north: 0),
                speed: t % 2 == 0 ? speed : nil,
                at: Double(t)
            ), t > 60 { kept.append(Double(t)) }
        }
        #expect(kept == (720 ... 900).map(Double.init))
    }

    /// (what is forgotten with the last place)
    @Test func onlyAPlacesMapIsAPlaces() {
        for c in [
            bern,
            CLLocationCoordinate2D(latitude: 0, longitude: 0),
            CLLocationCoordinate2D(latitude: -33.4, longitude: -70.6)
        ] { #expect(MapKept.isPlace(MapKept.key(c))) }
        for name in ["journey|place|1", "journey|", "", "a pack of somebody else"] { #expect(
            !MapKept.isPlace(name),
            "\(name)"
        ) }
    }

    /// Location was off for a while: the first place after it counts at once, also after a ride.
    @Test func afterAFreshStartThePlaceIsKeptAtOnce() {
        var stay = MapKept.Stay()
        let onARide = stay.isWorthIt(bern, speed: 30, at: 0), atItsStop = stay.isWorthIt(bern, speed: 0, at: 10)
        #expect(!onARide && !atItsStop)
        stay = MapKept.Stay()
        let atOnce = stay.isWorthIt(bern, speed: 0, at: 11)
        #expect(atOnce)
    }

    @Test func theSamePlaceHasTheSameName() {
        #expect(MapKept.key(bern) == MapKept.key(LiveGeo.offset(bern, east: 100, north: 100)))
        #expect(MapKept.key(bern) != MapKept.key(LiveGeo.offset(bern, east: 9000, north: 0)))
    }
}
