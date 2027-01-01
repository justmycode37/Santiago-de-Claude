import SwiftUI

/// The heights the card rests at: the way and its buttons, about half the screen, all of it.
enum Station3DRest: String {
    case low, half, large

    /// What the card takes from the scene and its buttons: half the screen at most, but never less than it needs at its lowest (large text).
    static func covered(by height: CGFloat, low: CGFloat, of screen: CGFloat) -> CGFloat {
        min(
            height,
            max(screen * 0.5, min(low, screen * 0.8))
        )
    }

    private static let key = "santiago.station3d.card"
    static var saved: Station3DRest { UserDefaults.standard.string(forKey: key).flatMap(Self.init) ?? .low }
    func save() {
        UserDefaults.standard.set(rawValue, forKey: Self.key)
    }

    func detent(low: CGFloat)
        -> PresentationDetent
    {
        switch self { case .low: .height(low); case .half: .half; case .large: .large }
    }
}
