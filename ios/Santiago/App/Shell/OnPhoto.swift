import SwiftUI
import UIKit

/// What stands over the aerial photos wears the dark look, white on the blurred photo (`EdgeBlur`), whatever the app looks like: a page's
/// pale colour there would be a fog. With Increase Contrast or Reduce Transparency the map's edges are solid, and it all looks as on every page.
struct OnPhoto: ViewModifier {
    /// At the top of the screen, where also the photos of Explore are.
    var isTop = false
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var isOpaque

    func body(content: Content) -> some View {
        let isSolid = contrast == .increased || isOpaque, isOn = isTop ? app.isTopDark(isSolid: isSolid) : app.isOnPhoto && !isSolid
        content
            .environment(\.colorScheme, isOn ? .dark : scheme)
            .environment(\.ownScheme, scheme)
            .animation(.smooth(duration: 0.3), value: isOn)
    }
}

extension EnvironmentValues {
    /// Light or dark as the app is, for what has a ground of its own over the photos (`OnPhoto`).
    @Entry var ownScheme: ColorScheme? = nil
}

/// The clock and the signs beside it in white over the aerial photos. SwiftUI has them only with the whole window's look, sheets and all; so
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

extension AppModel {
    /// The map is on show with its aerial photos.
    var isOnPhoto: Bool {
        page == .map && map.style == .satellite && !searching
    }

    /// A photo lies under the clock: an aerial one, or one of Explore.
    var isTopOnPhoto: Bool {
        guard page == .explore, !searching else { return isOnPhoto }
        if case .suggestion? = path.last { return photoTop.card }
        return path.isEmpty && photoTop.page
    }
}

extension AppModel {
    /// The clock and what stands beside it are white: not on the map where its edge is solid; Explore's photos lie under the clock with every setting, and are
    /// shaded for white.
    func isTopDark(isSolid: Bool) -> Bool { isTopOnPhoto && !(isOnPhoto && isSolid) }
}

/// What lies under the clock on Explore: on the page itself, and on the card of a suggestion.
struct PhotoTop { var page = false, card = false }
