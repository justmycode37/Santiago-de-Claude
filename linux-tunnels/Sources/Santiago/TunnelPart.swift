import CoreLocation
import Foundation
import simd
enum TunnelPart {
    static let far = (all: 4500.0, light: 3000.0), near = 2000.0
    static let rough = (fronts: 5.0, others: 2.0)
    static let sure = (fronts: 1000.0, others: 500.0)
    /// How ready the land is for some of a square: not at any of them that count, at some, or at all.
    enum Ready { case nowhere, partly, everywhere }
    /// What of a square the land is ready for: it has to be known finely enough at the fronts in the picture that are near the eye (`sure`), or at the nearest if none is; and so at the galleries and underpasses. nil: there is none in the picture.
    /// (Land that is not in the picture is not loaded any finer: whoever waits for that waits for ever.)
    /// - Parameters:
    ///   - eye: on Mercator's square
    ///   - sees: whether a place is in the picture, or so many metres beside it
    ///   - off: how far the land may be off at a place, metres; nil: there is none yet
    static func ready(_ c: TunnelIndex.Cell, _ eye: SIMD2<Double>, sees: (TunnelIndex.Cell.Spot, Double) -> Bool = { _, _ in true }, _ off: (CLLocationCoordinate2D) -> Double?) -> (fronts: Ready?, others: Ready?) {
        let metre = cosh(.pi * (1 - 2 * eye.y)) / LocalFrame.equatorM
        func ask(_ some: [TunnelIndex.Cell.Spot], _ sure: Double, _ rough: Double) -> Ready? {
            let far = sure * sure * metre * metre
            var isGood = false, isBad = false, next: (away: Double, at: TunnelIndex.Cell.Spot)?, beside: (away: Double, at: TunnelIndex.Cell.Spot)?
            func look(_ s: TunnelIndex.Cell.Spot) { if off(s.place) ?? .infinity < rough { isGood = true } else if sees(s, 0) { isBad = true } }
            for s in some {
                let away = simd_distance_squared(s.at, eye)
                // (what has its middle just beside the picture may reach into it, and comes, too; but nothing waits for it)
                if away <= far { if sees(s, TunnelIndex.beside) { look(s) }; continue }
                if away < next?.away ?? .infinity, sees(s, 0) { next = (away, s) }
                if away < beside?.away ?? .infinity, sees(s, TunnelIndex.beside) { beside = (away, s) }
            }
            if !isGood, !isBad { for s in [next, beside] { if let s { look(s.at) } } }
            return isBad ? (isGood ? .partly : .nowhere) : isGood ? .everywhere : nil
        }
        return (ask(c.plain, sure.fronts, rough.fronts), ask(c.others, sure.others, rough.others))
    }

}
