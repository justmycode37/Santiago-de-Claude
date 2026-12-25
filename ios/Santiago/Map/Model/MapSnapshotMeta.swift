import CoreLocation
import Foundation

/// Metadata for a kept last-frame map snapshot: lets the Map page verify that the saved picture matches the camera
/// and style it is about to open at, so an outdated or wrong-city picture is never shown.
nonisolated struct MapSnapshotMeta: Codable, Equatable, Sendable {
    var style: String
    var lat: Double
    var lon: Double
    var zoom: Double
    var in3D: Bool
    var savedAt: Double

    /// Maximum horizontal distance (metres) and zoom difference for showing a kept snapshot as the opening curtain.
    static let maxDistanceM = 500.0
    static let maxZoomDiff = 1.5
    /// Discard snapshots older than 7 days.
    static let maxAgeS = 7 * 86_400.0

    func matches(style: String, center: CLLocationCoordinate2D, zoom: Double, now: Double) -> Bool {
        guard self.style == style,
              lat.isFinite, lon.isFinite, self.zoom.isFinite, savedAt.isFinite,
              center.latitude.isFinite, center.longitude.isFinite, zoom.isFinite else { return false }
        guard abs(now - savedAt) <= Self.maxAgeS else { return false }
        guard abs(self.zoom - zoom) <= Self.maxZoomDiff else { return false }
        let dist = PlatformPack.metres(center, lat, lon)
        return dist <= Self.maxDistanceM
    }
}
