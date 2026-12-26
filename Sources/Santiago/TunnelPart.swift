import CoreLocation
import Foundation
import simd
enum TunnelPart {
    static let far = (all: 4500.0, light: 3000.0), near = 2000.0
    static let rough = (fronts: 5.0, others: 2.0)
    /// What of a square the land is ready for: it is known finely enough at the front that is nearest to the eye, and at the gallery or the underpass that is.
    /// - Parameters:
    ///   - eye: on Mercator's square
    ///   - off: how far the land may be off at a place, metres; nil: there is none yet
    static func ready(_ c: TunnelIndex.Cell, _ eye: SIMD2<Double>, _ off: (CLLocationCoordinate2D) -> Double?) -> (fronts: Bool, others: Bool) {
        let near = c.nearest(to: eye)
        return (near.front.flatMap(off) ?? .infinity < rough.fronts, near.other.flatMap(off) ?? .infinity < rough.others)
    }

}
