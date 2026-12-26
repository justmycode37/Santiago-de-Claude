import CoreLocation
import Foundation

/// Full camera and layout metadata for a kept last-frame map snapshot.
/// Rule: the snapshot is only shown if it lies pixel-aligned under the live map's exact opening camera, style,
/// 2D/3D mode, view size, sheet/content insets, language, contrast, and text size; otherwise it is not shown.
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
    var language: String
    var strong: Bool
    var textScale: Double
    var savedAt: Double

    /// Covers `MapModel.placeKey` 1e-4° (~7 m) rounding without any visible jump; rejects moved places or other cities.
    static let maxDistanceM = 15.0
    static let maxZoomDiff = 0.05
    static let maxAngleDeg = 1.0
    static let maxLayoutDiff = 1.0
    static let maxTextScaleDiff = 0.02
    /// Discard snapshots older than 7 days.
    static let maxAgeS = 7 * 86_400.0

    /// Rounds coordinates to 1e-4° (~10 m), matching `MapModel`'s kept position.
    static func roundCoord(_ v: Double) -> Double { (v * 1e4).rounded() / 1e4 }

    func matches(style: String, in3D: Bool, center: CLLocationCoordinate2D, zoom: Double, heading: Double, pitch: Double,
                 width: Double, height: Double, insetTop: Double, insetLeft: Double, insetBottom: Double, insetRight: Double,
                 language: String, strong: Bool, textScale: Double, now: Double) -> Bool {
        guard self.style == style,
              self.in3D == in3D,
              self.language == language,
              self.strong == strong else { return false }
        guard lat.isFinite, lon.isFinite, self.zoom.isFinite, self.heading.isFinite, self.pitch.isFinite,
              self.width.isFinite, self.height.isFinite,
              self.insetTop.isFinite, self.insetLeft.isFinite, self.insetBottom.isFinite, self.insetRight.isFinite,
              self.textScale.isFinite, savedAt.isFinite,
              center.latitude.isFinite, center.longitude.isFinite, zoom.isFinite, heading.isFinite, pitch.isFinite,
              width.isFinite, height.isFinite,
              insetTop.isFinite, insetLeft.isFinite, insetBottom.isFinite, insetRight.isFinite,
              textScale.isFinite, now.isFinite,
              width > 32, height > 32 else { return false }
        guard abs(now - savedAt) <= Self.maxAgeS,
              abs(self.zoom - zoom) <= Self.maxZoomDiff,
              Self.angleDiff(self.heading, heading) <= Self.maxAngleDeg,
              abs(self.pitch - pitch) <= Self.maxAngleDeg,
              abs(self.textScale - textScale) <= Self.maxTextScaleDiff,
              abs(self.width - width) <= Self.maxLayoutDiff,
              abs(self.height - height) <= Self.maxLayoutDiff,
              abs(self.insetTop - insetTop) <= Self.maxLayoutDiff,
              abs(self.insetLeft - insetLeft) <= Self.maxLayoutDiff,
              abs(self.insetBottom - insetBottom) <= Self.maxLayoutDiff,
              abs(self.insetRight - insetRight) <= Self.maxLayoutDiff else { return false }
        return PlatformPack.metres(center, lat, lon) <= Self.maxDistanceM
    }

    #if DEBUG || SANTIAGO_START_BENCH
    /// Returns `nil` when pixel-aligned with the live map, or a short diagnostic reason when rejected.
    func mismatchReason(style: String, in3D: Bool, center: CLLocationCoordinate2D, zoom: Double, heading: Double, pitch: Double,
                        width: Double, height: Double, insetTop: Double, insetLeft: Double, insetBottom: Double, insetRight: Double,
                        language: String, strong: Bool, textScale: Double, now: Double) -> String? {
        if self.style != style { return "style(\(self.style)!=\(style))" }
        if self.in3D != in3D { return "in3D(\(self.in3D)!=\(in3D))" }
        if self.language != language { return "lang(\(self.language)!=\(language))" }
        if self.strong != strong { return "strong(\(self.strong)!=\(strong))" }
        let nums = [lat, lon, self.zoom, self.heading, self.pitch, self.width, self.height,
                    self.insetTop, self.insetLeft, self.insetBottom, self.insetRight, self.textScale, savedAt,
                    center.latitude, center.longitude, zoom, heading, pitch, width, height,
                    insetTop, insetLeft, insetBottom, insetRight, textScale, now]
        guard nums.allSatisfy(\.isFinite), width > 32, height > 32 else { return "invalid_dims(\(width)x\(height))" }
        if abs(now - savedAt) > Self.maxAgeS { return "expired" }
        if abs(self.zoom - zoom) > Self.maxZoomDiff { return "zoom(\(self.zoom)!=\(zoom))" }
        if Self.angleDiff(self.heading, heading) > Self.maxAngleDeg { return "heading(\(self.heading)!=\(heading))" }
        if abs(self.pitch - pitch) > Self.maxAngleDeg { return "pitch(\(self.pitch)!=\(pitch))" }
        if abs(self.textScale - textScale) > Self.maxTextScaleDiff { return "textScale(\(self.textScale)!=\(textScale))" }
        if abs(self.width - width) > Self.maxLayoutDiff || abs(self.height - height) > Self.maxLayoutDiff {
            return "size(\(Int(self.width))x\(Int(self.height))!=\(Int(width))x\(Int(height)))"
        }
        if abs(self.insetTop - insetTop) > Self.maxLayoutDiff || abs(self.insetLeft - insetLeft) > Self.maxLayoutDiff
            || abs(self.insetBottom - insetBottom) > Self.maxLayoutDiff || abs(self.insetRight - insetRight) > Self.maxLayoutDiff {
            return "insets(\(Int(self.insetTop)),\(Int(self.insetBottom))!=\(Int(insetTop)),\(Int(insetBottom)))"
        }
        let d = PlatformPack.metres(center, lat, lon)
        if d > Self.maxDistanceM { return "dist(\(Int(d))m)" }
        return nil
    }
    #endif

    /// Shortest angular distance in degrees [0, 180].
    static func angleDiff(_ a: Double, _ b: Double) -> Double {
        let d = (a - b).truncatingRemainder(dividingBy: 360)
        let norm = d < -180 ? d + 360 : d > 180 ? d - 360 : d
        return abs(norm)
    }
}
