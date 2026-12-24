import SwiftUI

extension AppModel {
    /// The page lies behind another one or behind the search: VoiceOver finds nothing of it.
    func isBehind(_ page: AppPage) -> Bool { self.page != page || searching }
}

/// Takes a whole navigation away from VoiceOver, its bar and its search field too, from within any of its screens. (`accessibilityHidden`
/// around a `NavigationStack` does not reach what is in it: that is UIKit's.)
struct OutOfReach: UIViewRepresentable {
    let isHidden: Bool

    func makeUIView(context: Context) -> Spot { Spot() }
    func updateUIView(_ spot: Spot, context: Context) { spot.isAway = isHidden }

    final class Spot: UIView {
        var isAway = false { didSet { tell() } }
        /// (kept: a screen under another one is in no window, and finds it no more)
        private weak var navigation: UINavigationController?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            tell()
        }

        private func tell() {
            if navigation == nil {
                var next: UIResponder? = self
                while let at = next, !(at is UINavigationController) { next = at.next }
                navigation = next as? UINavigationController
            }
            navigation?.view.accessibilityElementsHidden = isAway
        }
    }
}
