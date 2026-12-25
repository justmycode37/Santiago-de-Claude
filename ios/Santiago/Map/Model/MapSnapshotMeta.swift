import CoreLocation
import Foundation

/// Full camera and layout metadata for a kept last-frame map snapshot.
/// Rule: the snapshot is only shown if it lies pixel-aligned under the live map's exact opening camera, style,
/// 2D/3D mode, view size, and sheet/content insets; otherwise it is not shown.
nonisolated struct MapSnapshotMeta: Codable, Equatable, Sendable {
    var style: String
    var in3D: Bool
    var lat: Double
    var lon: Double
    var zoom: Double
    var heading: Double
    var pitch: Double
    var width: Double
    var height: Double
    var insetTop: Double
    var insetLeft: Double
    var insetBottom: Double
    var insetRight: Double
    var savedAt: Double

    /// Covers `MapModel.placeKey` 1e-4° (~7 m) rounding without any visible jump; rejects moved places or other cities.
    static let maxDistanceM = 15.0
    static let maxZoomDiff = 0.05
    static let maxAngleDeg = 1.0
    static let maxLayoutDiff = 1.0
    /// Discard snapshots older than 7 days.
    static let maxAgeS = 7 * 86_400.0

    func matches(style: String, in3D: Bool, center: CLLocationCoordinate2D, zoom: Double, heading: Double, pitch: Double,
                 width: Double, height: Double, insetTop: Double, insetLeft: Double, insetBottom: Double, insetRight: Double,
                 now: Double) -> Bool {
        guard self.style == style, self.in3D == in3D else { return false }
        let nums = [lat, lon, self.zoom, self.heading, self.pitch, self.width, self.height,
                    self.insetTop, self.insetLeft, self.insetBottom, self.insetRight, savedAt,
                    center.latitude, center.longitude, zoom, heading, pitch, width, height,
                    insetTop, insetLeft, insetBottom, insetRight, now]
        guard nums.allSatisfy(\.isFinite), width > 32, height > 32 else { return false }
        guard abs(now - savedAt) <= Self.maxAgeS else { return false }
        guard abs(self.zoom - zoom) <= Self.maxZoomDiff else { return false }
        guard Self.angleDiff(self.heading, heading) <= Self.maxAngleDeg else { return false }
        guard abs(self.pitch - pitch) <= Self.maxAngleDeg else { return false }
        guard abs(self.width - width) <= Self.maxLayoutDiff, abs(self.height - height) <= Self.maxLayoutDiff else { return false }
        guard abs(self.insetTop - insetTop) <= Self.maxLayoutDiff,
              abs(self.insetLeft - insetLeft) <= Self.maxLayoutDiff,
              abs(self.insetBottom - insetBottom) <= Self.maxLayoutDiff,
              abs(self.insetRight - insetRight) <= Self.maxLayoutDiff else { return false }
        return PlatformPack.metres(center, lat, lon) <= Self.maxDistanceM
    }

    /// Shortest angular distance in degrees [0, 180].
    static func angleDiff(_ a: Double, _ b: Double) -> Double {
        let d = (a - b).truncatingRemainder(dividingBy: 360)
        let norm = d < -180 ? d + 360 : d > 180 ? d - 360 : d
        return abs(norm)
    }
}
