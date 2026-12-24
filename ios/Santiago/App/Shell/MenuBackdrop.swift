import SwiftUI

/// What the page behind the side menu becomes while that comes in (`MenuVeil`): softly blurred all over, then more and more towards the
/// menu's words, where it also sinks into its own colour. The page itself is not touched: the blurs lie over it and only their radius moves.
struct MenuBackdrop: View {
    let menu: MenuState
    var body: some View { MenuVeilView(progress: menu.progress).ignoresSafeArea() }
}

/// (animatable: the blurs are UIKit's and have to be told every step of the way)
private struct MenuVeilView: View, Animatable {
    var progress: CGFloat
    @Environment(\.layoutDirection) private var direction
    var animatableData: CGFloat { get { progress } set { progress = newValue } }

    private static let places = (0...16).map { Double($0) / 16 }

    var body: some View {
        let parts = MenuVeil.parts(progress), mirrored = direction == .rightToLeft
        ZStack {
            Blurs(soft: parts.soft, deep: parts.deep, isMirrored: mirrored)
            Palette.sheet.opacity(MenuVeil.colour.lowerBound * parts.soft)
            LinearGradient(stops: Self.places.map { .init(color: Palette.sheet.opacity(MenuVeil.colour(at: $0) - MenuVeil.colour.lowerBound), location: $0) },
                           startPoint: mirrored ? .trailing : .leading, endPoint: mirrored ? .leading : .trailing) // (a gradient does not turn round by itself)
                .opacity(parts.deep)
        }
    }

    private struct Blurs: UIViewRepresentable {
        let soft: Double, deep: Double
        let isMirrored: Bool

        func makeUIView(context: Context) -> MenuBlurView { MenuBlurView() }
        func updateUIView(_ view: MenuBlurView, context: Context) { view.show(soft: soft, deep: deep, isMirrored: isMirrored) }
        func sizeThatFits(_ proposal: ProposedViewSize, uiView: MenuBlurView, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }
    }

    final class MenuBlurView: UIView {
        private let blurs = MenuVeil.blurs.map { _ in HeldBlur(radius: 0) }
        private var isMirrored: Bool?

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            blurs.forEach(addSubview)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            for b in blurs where b.frame != bounds { b.frame = bounds }
        }

        func show(soft: Double, deep: Double, isMirrored: Bool) {
            for (i, b) in blurs.enumerated() { b.radius = MenuVeil.blurs[i].radius * (i == 0 ? soft : deep) }
            guard isMirrored != self.isMirrored else { return }
            self.isMirrored = isMirrored
            let words = CGPoint(x: isMirrored ? 1 : 0, y: 0.5), far = CGPoint(x: isMirrored ? 0 : 1, y: 0.5)
            for (b, how) in zip(blurs, MenuVeil.blurs) {
                b.fade(from: words, to: far, MenuVeilView.places.map { EdgeReach.part(MenuVeil.share(at: $0), from: how.from, to: how.to) })
            }
        }
    }
}
