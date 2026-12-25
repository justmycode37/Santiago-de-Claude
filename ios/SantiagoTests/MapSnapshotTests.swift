// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

struct MapSnapshotTests {
    private let bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)

    @Test func matchesSameStylePlaceZoomAndFreshness() {
        let now = 1_800_000_000.0
        let meta = MapSnapshotMeta(style: "light", lat: bern.latitude, lon: bern.longitude, zoom: 15, in3D: true, savedAt: now - 300)

        // Exact match and small ~100 m drift match.
        #expect(meta.matches(style: "light", center: bern, zoom: 15, now: now))
        #expect(meta.matches(style: "light", center: .init(latitude: bern.latitude + 0.0009, longitude: bern.longitude), zoom: 14.2, now: now))

        // Different theme/style, wrong city (>500 m), zoom too different, or expired (>7 days) do not match.
        #expect(!meta.matches(style: "dark", center: bern, zoom: 15, now: now))
        #expect(!meta.matches(style: "satellite", center: bern, zoom: 15, now: now))
        #expect(!meta.matches(style: "light", center: .init(latitude: 47.3779, longitude: 8.5403), zoom: 15, now: now))
        #expect(!meta.matches(style: "light", center: bern, zoom: 12, now: now))
        #expect(!meta.matches(style: "light", center: bern, zoom: 15, now: now + MapSnapshotMeta.maxAgeS + 10))
    }
}
