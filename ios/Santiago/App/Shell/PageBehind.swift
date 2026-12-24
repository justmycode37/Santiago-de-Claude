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
    fileprivate weak var view: UIView? { didSet { if view !== oldValue { tell() } } }
    private var leaving: Task<Void, Never>?

    /// (as long as the search needs to come in over it)
    static let wait = Duration.milliseconds(400)

    private func tell() {
        leaving?.cancel()
        guard isBehind else { view?.isHidden = false; return }
        leaving = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.wait)) != nil else { return }
            self?.view?.isHidden = true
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
