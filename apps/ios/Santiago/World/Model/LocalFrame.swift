import CoreLocation
import Foundation
import simd

/// Metres round a place, x to the east and y to the north, the way Mercator's map has them: every tile
/// of the world is measured so round its own middle, in numbers a phone's graphics chip can hold.
nonisolated struct LocalFrame: Sendable, Equatable {
    static let equatorM = 40_075_016.685578488
    /// The middle on Mercator's square (0…1, y to the south) and how much of it one metre there is.
    let x: Double, y: Double, metre: Double

    init(_ origin: CLLocationCoordinate2D) {
        x = Self.x(origin.longitude)
        y = Self.y(origin.latitude)
        metre = 1 / (Self.equatorM * cos(origin.latitude * .pi / 180))
    }

    static func x(_ longitude: Double) -> Double {
        (longitude + 180) / 360
    }
    static func y(_ latitude: Double) -> Double {
        let s = sin(latitude * .pi / 180)
        return 0.5 - log((1 + s) / (1 - s)) / (4 * .pi)
    }

    func metres(_ p: CLLocationCoordinate2D) -> SIMD2<Double> {
        SIMD2(Self.x(p.longitude) - x, y - Self.y(p.latitude)) /
            metre
    }
    /// The same place in the metres of another one, without the way over its latitude: that is a shift and a scale.
    func metres(_ m: SIMD2<Double>, in other: LocalFrame) -> SIMD2<Double> {
        SIMD2(x - other.x + m.x * metre, other.y - y + m.y * metre) / other.metre
    }
    func place(_ m: SIMD2<Double>) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: atan(sinh(.pi * (1 - 2 * (y - m.y * metre)))) * 180 / .pi,
            longitude: (x + m.x * metre) * 360 - 180
        )
    }
}
