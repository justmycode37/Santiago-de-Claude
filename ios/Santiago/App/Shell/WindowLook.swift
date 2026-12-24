import SwiftUI
import UIKit

/// Light, dark or as the iPhone (Settings › Dark mode, the side menu's switch): the one place that puts it on the window, so for sheets and
/// covers too. While the app is on the screen it fades over.
struct WindowLook: UIViewRepresentable {
    let appearance: String

    static func style(_ appearance: String) -> UIUserInterfaceStyle {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: .unspecified
        }
    }

    func makeUIView(context: Context) -> Spot { Spot(Self.style(appearance)) }
    func updateUIView(_ view: Spot, context: Context) { view.style = Self.style(appearance) }

    final class Spot: UIView {
        var style: UIUserInterfaceStyle {
            didSet {
                guard style != oldValue else { return }
                Task { [weak self] in self?.fade() } // (not while SwiftUI is placing its views)
            }
        }

        init(_ style: UIUserInterfaceStyle) {
            self.style = style
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.overrideUserInterfaceStyle = style
            if let window { TouchWatch.watch(window) }
        }

        private func fade() {
            guard let window, window.overrideUserInterfaceStyle != style else { return }
            UIView.transition(with: window, duration: 0.35, options: [.transitionCrossDissolve, .allowUserInteraction]) { window.overrideUserInterfaceStyle = self.style }
        }
    }
}
