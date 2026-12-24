import SwiftUI
import UIKit

/// The clock and the signs beside it in white by day, on the darker strip under them. SwiftUI has them only with the whole window's look, sheets and all; so
/// an empty window over the app's own, which nothing touches, says it, and only while it is needed.
struct WhiteClock: UIViewRepresentable {
    let isOn: Bool

    func makeUIView(context: Context) -> Spot { Spot() }
    func updateUIView(_ view: Spot, context: Context) { view.isOn = isOn }
    static func dismantleUIView(_ view: Spot, coordinator: ()) { view.end() }

    final class Spot: UIView {
        var isOn = false { didSet { if isOn != oldValue { show() } } }
        private(set) var over: UIWindow?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            show()
        }

        /// At once: an animation's end may find nobody any more, and the window would stay.
        func end() {
            over?.isHidden = true
            over = nil
            isOn = false
        }

        private func show() {
            if isOn, over == nil, let scene = window?.windowScene {
                let w = UIWindow(windowScene: scene)
                w.windowLevel = .normal + 1
                w.isUserInteractionEnabled = false
                w.accessibilityElementsHidden = true
                w.backgroundColor = .clear
                w.rootViewController = Clock()
                w.isHidden = false // (shown, never the key window)
                over = w
            }
            guard let over, let clock = over.rootViewController as? Clock else { return }
            UIView.animate(withDuration: 0.3) {
                clock.isWhite = self.isOn
            } completion: { [weak self] _ in
                guard let self, !isOn else { return }
                self.over?.isHidden = true
                self.over = nil
            }
        }
    }

    private final class Clock: UIViewController {
        var isWhite = false { didSet { setNeedsStatusBarAppearanceUpdate() } }
        override var preferredStatusBarStyle: UIStatusBarStyle { isWhite ? .lightContent : .default }
        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
        }
    }
}
