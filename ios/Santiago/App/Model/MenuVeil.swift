import Foundation

/// How the page looks behind the open side menu, across the screen: at the far side soft and still itself, towards the menu's words more
/// and more blurred and sunk into its own colour. (docs/layout.md)
nonisolated enum MenuVeil {
    /// The blur's radius at the far side and at the words, in points.
    static let radius: ClosedRange<Double> = 5...26
    /// How much of the page's colour lies over it, there and there.
    static let colour: ClosedRange<Double> = 0.12...0.78
    /// Between these shares of the width it grows.
    static let ramp: ClosedRange<Double> = 0.12...0.98

    /// How far it has grown: 1 at the words, 0 at the far side.
    /// - Parameter x: 0 to 1, from the side the menu comes from
    static func share(at x: Double) -> Double {
        let t = min(1, max(0, (ramp.upperBound - x) / (ramp.upperBound - ramp.lowerBound)))
        return t * t * (3 - 2 * t)
    }

    static func colour(at x: Double) -> Double { colour.lowerBound + share(at: x) * (colour.upperBound - colour.lowerBound) }

    /// The blurs that make it, each over the one before: how strong, and between which shares of the way to the words it comes in. (Blurs
    /// over each other add up as the sides of a right triangle do.)
    static let blurs: [(radius: Double, from: Double, to: Double)] = [(radius.lowerBound, -1, 0), (11, 0, 0.55), (23, 0.35, 1)]

    /// The page is soft all over before the far end of the movement: how much of the first blur is there, and of what is at the words.
    static func parts(_ progress: Double) -> (soft: Double, deep: Double) { (min(1, max(0, progress / 0.45)), min(1, max(0, (progress - 0.15) / 0.85))) }
}
