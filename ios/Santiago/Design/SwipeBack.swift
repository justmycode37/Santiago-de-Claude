import SwiftUI

extension View {
    /// On the first page of a `NavigationStack` whose pages have no bar of the system's: a swipe from the edge goes back all the same.
    func swipesBack() -> some View { background { SwipeBack().accessibilityHidden(true) } }
}

/// UIKit lets nobody swipe back where the bar is hidden: the gesture asks its delegate, and that says no. This one says yes on every page but
/// the first. (Only from the edge: inside a page a finger to the side moves a slider or the map.)
private struct SwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Holder { Holder() }
    func updateUIViewController(_ holder: Holder, context: Context) {}

    /// It lives as long as the first page, and so as the stack: without a delegate the gesture would begin on the first page too, and hang.
    final class Holder: UIViewController, UIGestureRecognizerDelegate {
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            allow()
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            allow()
        }

        private func allow() {
            guard let swipe = navigationController?.interactivePopGestureRecognizer else { return }
            swipe.delegate = self
            swipe.isEnabled = true
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let stack = navigationController else { return false }
            return stack.viewControllers.count > 1 && stack.transitionCoordinator == nil
        }
    }
}
