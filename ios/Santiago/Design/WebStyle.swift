import SwiftUI
import UIKit

// How the web app's CSS says things, for SwiftUI: type, shadows, curves, glass. The values are in WebLook.swift and Palette.swift.

// MARK: Type

/// The web's two fonts.
nonisolated enum WebFont: Sendable {
    /// The page's (`-apple-system`): the system's
    case page
    /// What stands on the map has the map library's (`.maplibregl-map`: "12px/20px Helvetica Neue"), which leaves lines of 20 to all that sets none.
    case map

    fileprivate var line: CGFloat? { self == .map ? 20 : nil }
}

extension EnvironmentValues { @Entry var webFont = WebFont.page }

/// A font as the web sets it, in CSS pixels and weights ("700 18px/24px" is `.type(18, 700, line: 24)`). It grows with the traveller's text size.
private struct WebType: ViewModifier {
    let size: CGFloat, weight: Int, ownLine: CGFloat?, tracking: CGFloat
    @Environment(\.webFont) private var font
    @ScaledMetric(relativeTo: .body) private var unit = 1.0

    private var line: CGFloat? { ownLine ?? font.line }

    func body(content: Content) -> some View {
        content.font(.web(size * unit, weight, font)).tracking(tracking * unit).lineHeight(line.map { .exact(points: $0 * unit) })
            .padding(.top, lower).padding(.bottom, -lower)
    }

    /// How much lower the web has its words in a set `line-height`: CSS puts them in the middle of the line, SwiftUI puts the baseline the
    /// font's size below the line's top, whatever its height. (34/37.4: 3.2 points up; 17/23.8: 1 down)
    private var lower: CGFloat {
        guard let line else { return 0 }
        let own = UIFont.web(size, weight, font)
        return ((line - own.ascender + own.descender) / 2 + own.ascender - size) * unit
    }
}

extension View {
    /// - Parameter line: `line-height` in points; nil: `normal`, on the map 20
    /// - Parameter tracking: `letter-spacing`
    func type(_ size: CGFloat, _ weight: Int = 400, line: CGFloat? = nil, tracking: CGFloat = 0) -> some View {
        modifier(WebType(size: size, weight: weight, ownLine: line, tracking: tracking))
    }
}

extension Font {
    /// Any of CSS's weights, also 720. Does not grow with the text size: `type` does.
    static func web(_ size: CGFloat, _ weight: Int = 400, _ font: WebFont = .page) -> Font { Font(UIFont.web(size, weight, font)) }
}

extension UIFont {
    static func web(_ size: CGFloat, _ weight: Int = 400, _ font: WebFont = .page) -> UIFont {
        // (it has no 600: CSS takes the next heavier one there is)
        if font == .map, let neue = UIFont(name: weight > 500 ? "HelveticaNeue-Bold" : weight > 400 ? "HelveticaNeue-Medium" : "HelveticaNeue", size: size) { return neue }
        let steps: [(css: Double, weight: UIFont.Weight)] = [(300, .light), (400, .regular), (500, .medium), (600, .semibold), (700, .bold), (800, .heavy), (900, .black)]
        let css = min(900, max(300, Double(weight))), i = min(steps.count - 2, Int(css - 300) / 100), (a, b) = (steps[i], steps[i + 1])
        return .systemFont(ofSize: size, weight: UIFont.Weight(a.weight.rawValue + (b.weight.rawValue - a.weight.rawValue) * (css - a.css) / 100))
    }
}

// MARK: Shadows

/// A `box-shadow`, by day and at night.
struct WebShadow {
    struct Layer { var x: CGFloat, y: CGFloat, blur: CGFloat, spread: CGFloat, color: UInt32, opacity: Double }
    let light: [Layer], dark: [Layer]
}

/// A surface in a colour with the web's shadow under it.
struct WebSurface<S: InsettableShape>: View {
    let color: Color, shape: S, shadow: WebShadow?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            if let shadow {
                let layers = scheme == .dark ? shadow.dark : shadow.light
                ForEach(layers.indices, id: \.self) { i in
                    // (a CSS blur is twice the radius of a system shadow; one without blur is a line round the shape)
                    let l = layers[i], tint = Color(hex: l.color, opacity: l.opacity)
                    if l.blur == 0 { shape.inset(by: -l.spread / 2).stroke(tint, lineWidth: l.spread) } else {
                        shape.fill(color.shadow(.drop(color: tint, radius: l.blur / 2, x: l.x, y: l.y)))
                    }
                }
            }
            shape.fill(color)
        }
    }
}

extension View {
    /// `background`, `border-radius` and `box-shadow` in one.
    func surface(_ color: Color = Palette.barBg, in shape: some InsettableShape, shadow: WebShadow? = .shadow) -> some View {
        background { WebSurface(color: color, shape: shape, shadow: shadow) }
    }

    /// The web's `.glass`: what lies behind, blurred, under the glass's own colour.
    func glass(in shape: some InsettableShape, shadow: WebShadow? = nil) -> some View {
        background {
            ZStack {
                if let shadow { WebSurface(color: Palette.glass.opacity(0.01), shape: shape, shadow: shadow) }
                GlassBlur().clipShape(shape)
                shape.fill(Palette.glass)
            }
        }
    }
}

private struct GlassBlur: UIViewRepresentable {
    func makeUIView(context: Context) -> HeldBlur { HeldBlur(radius: 28, isStill: true) }
    func updateUIView(_ view: HeldBlur, context: Context) {}
}

// MARK: Curves

/// A `cubic-bezier`, for SwiftUI and for UIKit.
struct WebCurve {
    let x1: Double, y1: Double, x2: Double, y2: Double
    var duration: Double?

    init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, duration: Double? = nil) { (self.x1, self.y1, self.x2, self.y2, self.duration) = (x1, y1, x2, y2, duration) }

    /// - Parameter duration: nil where the web's own variable says it
    func animation(_ duration: Double? = nil) -> Animation { .timingCurve(x1, y1, x2, y2, duration: duration ?? self.duration ?? 0.25) }

    func timing() -> UICubicTimingParameters { UICubicTimingParameters(controlPoint1: CGPoint(x: x1, y: y1), controlPoint2: CGPoint(x: x2, y: y2)) }
}
