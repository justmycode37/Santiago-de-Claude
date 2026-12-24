import SwiftUI

extension AppModel {
    /// The page lies behind another one or behind the search.
    func isBehind(_ page: AppPage) -> Bool { self.page != page || searching }
}

/// Takes the whole navigation of a page off the screen while it lies behind, once the change of page is over: nothing of it is there for
/// VoiceOver then, and nothing is drawn. It stays as it was, with its path and how far it was scrolled. (Around a `NavigationStack`,
/// `accessibilityHidden` does not reach what is in it, and SwiftUI takes back `accessibilityElementsHidden` on its view.)
final class PageBehind {
    var isBehind = false { didSet { if isBehind != oldValue { tell() } } }
    weak var view: UIView? { didSet { if view !== oldValue { tell() } } }
    private var leaving: Task<Void, Never>?

    private let wait: Duration

    /// - Parameter wait: as long as the search needs to come in over it
    init(wait: Duration = .milliseconds(400)) { self.wait = wait }

    private func tell() {
        leaving?.cancel()
        guard isBehind else { view?.isHidden = false; return }
        leaving = Task { [weak self, wait] in
            try? await Task.sleep(for: wait)
            // (asked again: the page may have come back between the end of the wait and this turn of the main actor)
            guard let self, isBehind, !Task.isCancelled, let view else { return }
            view.isHidden = true
            UIAccessibility.post(notification: .layoutChanged, argument: nil) // (VoiceOver may have stayed on something of it)
        }
    }
}

/// Finds the navigation it is in, from within any of its screens.
struct NavigationFinder: UIViewRepresentable {
    let behind: PageBehind

    func makeUIView(context: Context) -> Spot { Spot(behind) }
    func updateUIView(_ spot: Spot, context: Context) {}

    final class Spot: UIView {
        private let behind: PageBehind

        init(_ behind: PageBehind) {
            self.behind = behind
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("not from a storyboard") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var at: UIResponder? = self
            while let next = at, !(next is UINavigationController) { at = next.next }
            if let navigation = at as? UINavigationController { behind.view = navigation.view }
        }
    }
}
