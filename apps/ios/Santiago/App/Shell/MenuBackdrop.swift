import SwiftUI

/// What lies between the page and the side menu's words while that comes in (`MenuVeil`): a soft blur all over and stronger ones along
/// the side it comes from, as far as the words reach. (Not a blur of the page itself: glass in what SwiftUI blurs falls into hard boxes.)
struct MenuBackdrop: View {
    let menu: MenuState
    var body: some View {
        MenuVeilView(progress: menu.progress, words: menu.words, top: menu.wordsTop).ignoresSafeArea()
    }
}

/// (animatable: the blur is UIKit's and has to be told every step of the way)
private struct MenuVeilView: View, Animatable {
    var progress: CGFloat
    let words: [String: CGRect]
    let top: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction
    var animatableData: CGFloat { get { progress } set { progress = newValue } }

    var body: some View { Blur(
        parts: MenuVeil.parts(progress),
        words: words,
        top: top,
        isDark: scheme == .dark,
        isMirrored: direction == .rightToLeft
    ) }

    private struct Blur: UIViewRepresentable {
        let parts: (soft: Double, deep: Double)
        let words: [String: CGRect]
        let top: CGFloat
        let isDark: Bool, isMirrored: Bool

        func makeUIView(context: Context) -> MenuBlurView {
            MenuBlurView()
        }
        func updateUIView(_ view: MenuBlurView, context: Context) {
            view.overrideUserInterfaceStyle = isDark ? .dark : .light
            view.show(soft: parts.soft, deep: parts.deep)
            (view.words, view.top, view.isMirrored) = (words, top, isMirrored)
        }
        func sizeThatFits(_ proposal: ProposedViewSize, uiView: MenuBlurView,
                          context: Context) -> CGSize?
        {
            proposal.replacingUnspecifiedDimensions()
        }
    }
}

/// The blurs, those along the side in the shape the words give them. The shape is made only when they change; while the menu moves, only the radii do.
final class MenuBlurView: UIView {
    /// Where the menu's lines stand in their list, by their names, and where that list begins on the screen.
    var words: [String: CGRect] = [:] { didSet { if words != oldValue { reshape() } } }
    var top: CGFloat = 0 { didSet { if top != oldValue { setNeedsLayout() } } }
    var isMirrored = false { didSet { if isMirrored != oldValue { reshape() } } }
    func show(soft: Double, deep: Double) {
        page.radius = MenuVeil.soft * soft
        for (b, radius) in zip(blurs, MenuVeil.steps) { b.radius = radius * deep }
    }

    private let page = HeldBlur(radius: 0), blurs = MenuVeil.steps.map { _ in HeldBlur(radius: 0) }
    private let shapes = MenuVeil.steps.map { _ in UIView() }
    private var area = CGRect.zero, isShaped = false

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        addSubview(page)
        for (b, shape) in zip(blurs, shapes) {
            b.mask = shape
            addSubview(b)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
        fatalError()
    }

    private func reshape() {
        (isShaped, _) = (false, setNeedsLayout())
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if page.frame != bounds {
            for b in [page] + blurs { b.frame = bounds }
            isShaped = false
        }
        if !isShaped { makeShape() }
        let place = area.offsetBy(dx: 0, dy: top)
        for shape in shapes where shape.frame != place { shape.frame = place }
    }

    private func makeShape() {
        guard !words.isEmpty, bounds.width > 0 else { return }
        isShaped = true
        let lines = words.values.map { r in isMirrored ? CGRect(
            x: bounds.width - r.maxX,
            y: r.minY,
            width: r.width,
            height: r.height
        ) : r }
        // (a screen more above and below: it goes with the words when the list is scrolled)
        let all = lines.reduce(CGRect.null) { $0.union($1) }
        area = CGRect(x: 0, y: all.minY - bounds.height, width: bounds.width, height: all.height + 2 * bounds.height)
        let masks = MenuVeil.masks(in: area, words: lines, isMirrored: isMirrored)
        for (shape, bytes) in zip(shapes, masks.bytes) { shape.layer.contents = Self.image(
            bytes,
            masks.width,
            masks.height
        ) }
    }

    private static func image(_ bytes: [UInt8], _ width: Int, _ height: Int) -> CGImage? {
        let pixels = Data(bytes.flatMap { [$0, $0, $0, $0] }) // (white, times how much of it there is)
        return CGDataProvider(data: pixels as CFData).flatMap {
            CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: $0,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        }
    }
}
