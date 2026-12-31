import SwiftUI
import UIKit

/// The map's own signs are few and quiet: what is not a stop is grey on a small white sheet (dark: on charcoal) with a thin
/// edge; stops with their names, pins and what is chosen have the accent. Only lines have colours of their own.
extension MapTheme {
    private func tone(_ c: Color) -> UIColor {
        UIColor(c).resolvedColor(with: traits)
    }
    /// What a sign lies on, and the thin line round it.
    var sign: UIColor { tone(Palette.card) }
    var edge: UIColor { tone(Palette.line) }
    /// A sign's glyph or number.
    var ink: UIColor { tone(Palette.marker) }
    var accent: UIColor { tone(Palette.accent) }
    var onAccent: UIColor { tone(Palette.onAccent) }
}

/// Draws the pictures of the map's signs, in points.
enum MapDraw {
    static func shadow(_ g: CGContext, blur: CGFloat = 3, y: CGFloat = 1, alpha: CGFloat = 0.3, _ draw: () -> Void) {
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: y), blur: blur, color: UIColor(white: 0, alpha: alpha).cgColor)
        draw()
        g.restoreGState()
    }

    static func disc(_ g: CGContext, _ c: CGPoint, _ r: CGFloat, _ color: UIColor) {
        g.setFillColor(color.cgColor)
        g.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    }

    static func ring(_ g: CGContext, _ c: CGPoint, _ r: CGFloat, _ width: CGFloat, _ color: UIColor) {
        g.setStrokeColor(color.cgColor)
        g.setLineWidth(width)
        g.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    }

    static func pill(_ g: CGContext, _ r: CGRect, radius: CGFloat? = nil, _ color: UIColor) {
        g.setFillColor(color.cgColor)
        g.addPath(UIBezierPath(roundedRect: r, cornerRadius: radius ?? r.height / 2).cgPath)
        g.fillPath()
    }

    /// An SF Symbol in the middle of a place.
    static func symbol(
        _ name: String,
        at c: CGPoint,
        size: CGFloat,
        weight: UIImage.SymbolWeight = .semibold,
        _ color: UIColor
    ) {
        let config = UIImage.SymbolConfiguration(pointSize: size, weight: weight)
        guard let image = ((AppSymbol.isOwn(name) ? UIImage(named: name, in: nil, with: config) : UIImage(
            systemName: name,
            withConfiguration: config
        )) ?? UIImage(systemName: "mappin", withConfiguration: config))?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        image.draw(at: CGPoint(x: c.x - image.size.width / 2, y: c.y - image.size.height / 2))
    }

    /// A small sheet for a glyph or some words, with a thin edge.
    static func sheet(_ g: CGContext, _ r: CGRect, radius: CGFloat, _ theme: MapTheme) {
        shadow(g, blur: 2.5, y: 0.5, alpha: 0.18) { pill(g, r, radius: radius, theme.edge) }
        pill(g, r.insetBy(dx: 0.75, dy: 0.75), radius: radius - 0.75, theme.sign)
    }

    static func font(_ size: CGFloat, _ weight: UIFont.Weight, rounded: Bool = false) -> UIFont {
        let f = UIFont.systemFont(ofSize: size, weight: weight)
        return rounded ? f.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? f : f
    }

    static func width(_ s: String,
                      _ font: UIFont) -> CGFloat
    {
        ceil((s as NSString).size(withAttributes: [.font: font]).width)
    }

    /// One line, its middle at the height of `at`; from its left end, or centred on it.
    static func text(_ s: String, at p: CGPoint, _ font: UIFont, _ color: UIColor, centred: Bool = false) {
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (s as NSString).size(withAttributes: a)
        (s as NSString).draw(
            at: CGPoint(x: centred ? p.x - size.width / 2 : p.x, y: p.y - size.height / 2),
            withAttributes: a
        )
    }
}

extension MapIcon {
    /// Santiago's pin: a drop whose tip stands on the spot. The way ends at the filled one with a hole and starts at the
    /// outlined one; one with a glyph is something found.
    static func pin(symbol: String) -> MapIcon {
        drop(key: symbol, height: 38) { _, c, r, theme in MapDraw.symbol(
            symbol,
            at: c,
            size: r,
            theme.onAccent
        ) }
    }
    static let start = drop(key: "|start", height: 30, outlined: true) { g, c, r, theme in
        MapDraw.ring(g, c, r * 0.36, 2, theme.accent)
    }

    private static func drop(
        key: String,
        height: CGFloat,
        outlined: Bool = false,
        _ inside: @escaping (CGContext, CGPoint, CGFloat, MapTheme) -> Void
    ) -> MapIcon {
        // (20 units high, the head's radius is 8)
        let u = height / 20
        return MapIcon(
            key: "pin|\(key)",
            size: CGSize(width: 16 * u, height: height),
            bleed: 8,
            anchor: CGPoint(x: 0.5, y: 1)
        ) { g, r, theme in
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: r.midX + x * u, y: r.minY + y * u)
            }
            let p = CGMutablePath(), c = at(0, 8)
            p.move(to: at(-8, 8))
            p.addArc(center: c, radius: 8 * u, startAngle: .pi, endAngle: 0, clockwise: false)
            p.addCurve(to: at(0.9, 19.7), control1: at(8, 13), control2: at(2.6, 18.2))
            p.addQuadCurve(to: at(-0.9, 19.7), control: at(0, 20.3))
            p.addCurve(to: at(-8, 8), control1: at(-2.6, 18.2), control2: at(-8, 13))
            p.closeSubpath()
            MapDraw.shadow(g, blur: 4, y: 1.5, alpha: 0.25) {
                g.addPath(p)
                g.setFillColor(theme.accent.cgColor)
                g.fillPath()
            }
            if outlined {
                // the drop itself, less its outline
                g.saveGState()
                g.addPath(p)
                g.clip()
                g.addPath(p.copy(strokingWithWidth: 4, lineCap: .round, lineJoin: .round, miterLimit: 10))
                g.addRect(r.insetBy(dx: -8, dy: -8))
                g.clip(using: .evenOdd)
                g.setFillColor(theme.sign.cgColor)
                g.addPath(p)
                g.fillPath()
                g.restoreGState()
            }
            inside(g, c, 8 * u, theme)
        }
    }

    /// A place of the map (toilet, fountain, pharmacy …), or where events are: its glyph on a small white disc; the chosen one
    /// on the accent.
    static func place(symbol: String, count: Int = 0, selected: Bool = false, size: CGFloat = 22) -> MapIcon {
        MapIcon(key: "place|\(symbol)|\(count)|\(selected)|\(size)", size: CGSize(width: size, height: size),
                bleed: 6)
        { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY)
            if selected {
                MapDraw.shadow(g, blur: 2.5, y: 0.5, alpha: 0.18) { MapDraw.disc(g, c, r.width / 2, theme.accent) }
            } else {
                MapDraw.sheet(g, r, radius: r.width / 2, theme)
            }
            MapDraw.symbol(
                symbol,
                at: c,
                size: (size * 0.48 * 2).rounded() / 2,
                weight: .medium,
                selected ? theme.onAccent : theme.ink
            )
            guard count > 1 else { return }
            let f = MapDraw.font(9.5, .semibold), w = max(14, MapDraw.width("\(count)", f) + 7)
            let b = CGRect(x: r.maxX - w / 2 - 2, y: r.minY - 5, width: w, height: 14)
            MapDraw.pill(g, b, theme.accent)
            MapDraw.text("\(count)", at: CGPoint(x: b.midX, y: b.midY), f, theme.onAccent, centred: true)
        }
    }

    // MARK: Stops

    /// A stop: a small dot.
    static func stopDot(_ size: CGFloat) -> MapIcon {
        MapIcon(key: "stopdot", size: CGSize(width: size, height: size), bleed: 2) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY)
            MapDraw.shadow(g, blur: 1.5, y: 0, alpha: 0.2) { MapDraw.disc(g, c, r.width / 2, theme.sign) }
            MapDraw.disc(g, c, r.width / 2 - 1.5, theme.accent)
        }
    }

    /// A platform, bay or pier: its number; without one a dot.
    static func edge(_ ref: String, radius: CGFloat) -> MapIcon {
        if ref.isEmpty { return stopDot(radius * 2) }
        let f = MapDraw.font(radius * 1.3, .semibold), w = max(2 * radius, MapDraw.width(ref, f) + radius * 0.9)
        return MapIcon(key: "edge|\(ref)|\(radius)", size: CGSize(width: w, height: 2 * radius),
                       bleed: 3)
        { g, r, theme in
            MapDraw.sheet(g, r, radius: radius * 0.6, theme)
            MapDraw.text(ref, at: CGPoint(x: r.midX, y: r.midY), f, theme.accent, centred: true)
        }
    }
}
