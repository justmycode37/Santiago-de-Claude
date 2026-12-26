// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

struct MapSnapshotTests {
    private let bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)

    @Test func matchesOnlyExactOpeningCameraModeStyleSizeInsetsAndAppearance() {
        let now = 1_800_000_000.0
        let meta = MapSnapshotMeta(
            style: "light", in3D: true, lat: bern.latitude, lon: bern.longitude, zoom: 15.0,
            heading: 0.0, pitch: 45.0, width: 393, height: 852,
            insetTop: 59, insetLeft: 0, insetBottom: 160, insetRight: 0,
            language: "en", strong: false, textScale: 1.0,
            savedAt: now - 300
        )

        func matches(
            style: String = "light", in3D: Bool = true, center: CLLocationCoordinate2D? = nil,
            zoom: Double = 15.0, heading: Double = 0.0, pitch: Double = 45.0,
            width: Double = 393, height: Double = 852, insetBottom: Double = 160,
            language: String = "en", strong: Bool = false, textScale: Double = 1.0, at: Double = now
        ) -> Bool {
            meta.matches(
                style: style, in3D: in3D, center: center ?? bern, zoom: zoom, heading: heading, pitch: pitch,
                width: width, height: height, insetTop: 59, insetLeft: 0, insetBottom: insetBottom, insetRight: 0,
                language: language, strong: strong, textScale: textScale, now: at
            )
        }

        // Exact match and 1e-4° (~8 m) rounding match.
        #expect(matches())
        let rounded = matches(center: CLLocationCoordinate2D(latitude: bern.latitude + 0.00005, longitude: bern.longitude + 0.00005))
        #expect(rounded)
        #expect(matches(heading: 359.4), "wrapped heading within 1° matches")
        #expect(matches(textScale: 1.01), "text scale within tolerance matches")

        // Every mismatch must reject so the snapshot never jumps or shows stale appearance/city.
        #expect(!matches(style: "dark"), "different style")
        #expect(!matches(in3D: false), "2D vs 3D mismatch")
        let fiftyFiveMetresAway = matches(center: CLLocationCoordinate2D(latitude: bern.latitude + 0.0005, longitude: bern.longitude))
        #expect(!fiftyFiveMetresAway, "~55 m away must reject")
        let otherCity = matches(center: CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5403))
        #expect(!otherCity, "different city must reject")
        #expect(!matches(zoom: 15.2), "zoom drift > 0.05 must reject")
        #expect(!matches(heading: 5.0), "heading drift > 1° must reject")
        #expect(!matches(pitch: 40.0), "pitch drift > 1° must reject")
        #expect(!matches(width: 402, height: 874), "view size mismatch must reject")
        #expect(!matches(insetBottom: 320), "sheet inset mismatch must reject")
        #expect(!matches(language: "de"), "language mismatch must reject")
        #expect(!matches(strong: true), "high-contrast mismatch must reject")
        #expect(!matches(textScale: 1.25), "text size mismatch must reject")
        #expect(!matches(at: now + MapSnapshotMeta.maxAgeS + 10), "expired snapshot must reject")
    }

    @Test func roundsStoredCoordinatesToTenMetres() {
        #expect(abs(MapSnapshotMeta.roundCoord(46.948849) - 46.9488) < 1e-9)
        #expect(abs(MapSnapshotMeta.roundCoord(7.439151) - 7.4392) < 1e-9)
    }
}
