import SwiftUI

/// What lies between the page and the side menu's words while that comes in (`MenuVeil`): a soft blur all over, a strong one where the words
/// are, and a little of the page's colour under them. (Not a blur of the page itself: glass in what SwiftUI blurs falls into hard boxes.)
struct MenuBackdrop: View {
    let menu: MenuState
    var body: some View { MenuVeilView(progress: menu.progress, words: menu.words, top: menu.wordsTop).ignoresSafeArea() }
}

/// (animatable: the blur is UIKit's and has to be told every step of the way)
private struct MenuVeilView: View, Animatable {
    var progress: CGFloat
    let words: [String: CGRect]
    let top: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction
    var animatableData: CGFloat { get { progress } set { progress = newValue } }

    var body: some View { Blur(parts: MenuVeil.parts(progress), words: words, top: top, isDark: scheme == .dark, isMirrored: direction == .rightToLeft) }

    private struct Blur: UIViewRepresentable {
        let parts: (soft: Double, deep: Double)
        let words: [String: CGRect]
        let top: CGFloat
        let isDark: Bool, isMirrored: Bool

        func makeUIView(context: Context) -> MenuBlurView { MenuBlurView() }
        func updateUIView(_ view: MenuBlurView, context: Context) {
            view.overrideUserInterfaceStyle = isDark ? .dark : .light
            view.show(soft: parts.soft, deep: parts.deep)
            (view.words, view.top, view.isMirrored) = (words, top, isMirrored)
        }
        func sizeThatFits(_ proposal: ProposedViewSize, uiView: MenuBlurView, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }
    }
}

/// The blurs, the strong one in the shape the words give it. The shape is made only when they change; while the menu moves, only the radius does.
final class MenuBlurView: UIView {
    /// Where the menu's lines stand in their list, by their names, and where that list begins on the screen.
    var words: [String: CGRect] = [:] { didSet { if words != oldValue { reshape() } } }
    var top: CGFloat = 0 { didSet { if top != oldValue { setNeedsLayout() } } }
    var isMirrored = false { didSet { if isMirrored != oldValue { reshape() } } }
    func show(soft: Double, deep: Double) {
        page.radius = MenuVeil.soft * soft
        blur.radius = MenuVeil.strong * deep
        tint.alpha = MenuVeil.tint(isDark: overrideUserInterfaceStyle == .dark) * deep
    }

    private let page = HeldBlur(radius: 0), blur = HeldBlur(radius: 0)
    private let shape = UIView(), tint = UIImageView()
    private var area = CGRect.zero, isShaped = false

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        blur.mask = shape
        tint.tintColor = UIColor(Palette.sheet)
        tint.alpha = 0
        addSubview(page)
        addSubview(blur)
        addSubview(tint)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func reshape() { (isShaped, _) = (false, setNeedsLayout()) }

    override func layoutSubviews() {
        super.layoutSubviews()
        if blur.frame != bounds { (page.frame, blur.frame, isShaped) = (bounds, bounds, false) }
        if !isShaped { makeShape() }
        let place = area.offsetBy(dx: 0, dy: top)
        if shape.frame != place { (shape.frame, tint.frame) = (place, place) }
    }

    private func makeShape() {
        guard !words.isEmpty, bounds.width > 0 else { return }
        isShaped = true
        // (each from beyond the edge of the screen, so that nothing of the blur's own end is seen there)
        let lines = words.values.map { r in
            isMirrored ? CGRect(x: r.minX, y: r.minY, width: bounds.width + 200 - r.minX, height: r.height) : CGRect(x: -200, y: r.minY, width: r.maxX + 200, height: r.height)
        }
        let all = lines.reduce(CGRect.null) { $0.union($1) }, far = MenuVeil.room + MenuVeil.reach
        area = CGRect(x: 0, y: all.minY - far, width: bounds.width, height: all.height + 2 * far)
        let image = Self.image(MenuVeil.shares(in: area, words: lines))
        shape.layer.contents = image
        tint.image = image.map { UIImage(cgImage: $0).withRenderingMode(.alwaysTemplate) }
    }

    private static func image(_ s: (width: Int, height: Int, bytes: [UInt8])) -> CGImage? {
        let pixels = Data(s.bytes.flatMap { [$0, $0, $0, $0] }) // (white, times how much of it there is)
        return CGDataProvider(data: pixels as CFData).flatMap {
            CGImage(width: s.width, height: s.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: s.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }
}
