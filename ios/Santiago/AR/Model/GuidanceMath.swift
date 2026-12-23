import CoreLocation
import Foundation

/// The geometry of the way: distance and bearing between two points, which way to turn, and where the camera looks.
nonisolated enum GuidanceMath {
    static let earthRadius = 6_371_008.8

    /// Metres between two points (haversine).
    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let φ1 = a.latitude * .pi / 180, φ2 = b.latitude * .pi / 180
        let dφ = φ2 - φ1, dλ = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dφ / 2) * sin(dφ / 2) + cos(φ1) * cos(φ2) * sin(dλ / 2) * sin(dλ / 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
    }

    /// The initial bearing from a to b, degrees clockwise from true north, 0..<360.
    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let φ1 = a.latitude * .pi / 180, φ2 = b.latitude * .pi / 180, dλ = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dλ) * cos(φ2)
        let x = cos(φ1) * sin(φ2) - sin(φ1) * cos(φ2) * cos(dλ)
        return normalized(atan2(y, x) * 180 / .pi)
    }

    static func normalized(_ deg: Double) -> Double {
        let r = deg.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }

    /// How far to turn from `heading` to face `bearing`: −180…180, negative to the left.
    static func turn(toward bearing: Double, from heading: Double) -> Double {
        var d = normalized(bearing - heading)
        if d > 180 { d -= 360 }
        return d
    }

    /// The compass direction the camera looks in, from the direction it points in an ARKit world aligned with gravity and
    /// heading (x east, y up, z south). Nil when it points almost straight up or down.
    static func cameraHeading(forwardX x: Double, y: Double, z: Double) -> Double? {
        let horizontal = hypot(x, z)
        guard horizontal > 0.2 * max(1e-9, hypot(horizontal, y)) else { return nil }
        return normalized(atan2(x, -z) * 180 / .pi)
    }

    /// "Turn left", "Slightly right", "Straight ahead", "Turn around".
    static func turnWords(_ turn: Double) -> String {
        let a = abs(turn)
        if a <= 15 { return String(localized: "Straight ahead") }
        if a >= 150 { return String(localized: "Behind you") }
        if a <= 45 { return turn < 0 ? String(localized: "Slightly left") : String(localized: "Slightly right") }
        return turn < 0 ? String(localized: "Turn left") : String(localized: "Turn right")
    }

    /// "123 m", "1.4 km".
    static func distanceWords(_ m: Double) -> String {
        if m < 1000 { return "\(Int(m.rounded())) m" }
        return String(format: "%.1f km", m / 1000)
    }

    /// The arrow is drawn only with a position good to 30 m, a camera heading, and more than 8 m to go.
    static func showsArrow(accuracy: Double?, heading: Double?, distance: Double?) -> Bool {
        guard let accuracy, accuracy >= 0, accuracy <= 30, heading != nil, let distance else { return false }
        return distance > 8
    }
}
