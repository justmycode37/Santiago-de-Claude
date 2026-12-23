import SwiftUI
import UIKit

/// The map's own signs are few and quiet: what is not a stop is grey on a small white sheet (dark: on charcoal) with a thin
/// edge; stops, pins and what is chosen have the accent. Only lines have colours of their own.
extension MapTheme {
    private func tone(_ c: Color) -> UIColor { UIColor(c).resolvedColor(with: traits) }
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
    static func symbol(_ name: String, at c: CGPoint, size: CGFloat, weight: UIImage.SymbolWeight = .semibold, _ color: UIColor) {
        let config = UIImage.SymbolConfiguration(pointSize: size, weight: weight)
        guard let image = (UIImage(systemName: name, withConfiguration: config) ?? UIImage(systemName: "mappin", withConfiguration: config))?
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

    static func width(_ s: String, _ font: UIFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: font]).width) }

    /// One line, its middle at the height of `at`; from its left end, or centred on it.
    static func text(_ s: String, at p: CGPoint, _ font: UIFont, _ color: UIColor, centred: Bool = false) {
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (s as NSString).size(withAttributes: a)
        (s as NSString).draw(at: CGPoint(x: centred ? p.x - size.width / 2 : p.x, y: p.y - size.height / 2), withAttributes: a)
    }
}

extension MapIcon {
    /// A pin: a disc with a glyph and a small tip that stands on the spot.
    static func pin(symbol: String, fill: Color = Palette.accent, key: String = "") -> MapIcon {
        MapIcon(key: "pin|\(key)|\(symbol)", size: CGSize(width: 32, height: 38), bleed: 8, anchor: CGPoint(x: 0.5, y: 1)) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.minY + 16), radius: CGFloat = 16
            let disc = CGPath(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius, width: 2 * radius, height: 2 * radius), transform: nil), tip = CGMutablePath()
            tip.move(to: CGPoint(x: c.x - radius * 0.42, y: c.y + radius * 0.86))
            tip.addQuadCurve(to: CGPoint(x: c.x, y: r.maxY), control: CGPoint(x: c.x - 2, y: c.y + radius + 1))
            tip.addQuadCurve(to: CGPoint(x: c.x + radius * 0.42, y: c.y + radius * 0.86), control: CGPoint(x: c.x + 2, y: c.y + radius + 1))
            tip.closeSubpath()
            MapDraw.shadow(g, blur: 4, y: 1.5, alpha: 0.25) {
                g.addPath(disc.union(tip))
                g.setFillColor(UIColor(fill).resolvedColor(with: theme.traits).cgColor)
                g.fillPath()
            }
            MapDraw.symbol(symbol, at: c, size: 15, theme.onAccent)
        }
    }

    /// A place of the map (toilet, fountain, pharmacy …), or where events are: its glyph on a small white disc; the chosen one
    /// on the accent.
    static func place(symbol: String, count: Int = 0, selected: Bool = false) -> MapIcon {
        MapIcon(key: "place|\(symbol)|\(count)|\(selected)", size: CGSize(width: 22, height: 22), bleed: 6) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY)
            if selected {
                MapDraw.shadow(g, blur: 2.5, y: 0.5, alpha: 0.18) { MapDraw.disc(g, c, r.width / 2, theme.accent) }
            } else {
                MapDraw.sheet(g, r, radius: r.width / 2, theme)
            }
            MapDraw.symbol(symbol, at: c, size: 10.5, weight: .medium, selected ? theme.onAccent : theme.ink)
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

    /// A station: a train on a small sign.
    static let station = MapIcon(key: "station", size: CGSize(width: 19, height: 19), bleed: 4) { g, r, theme in
        MapDraw.shadow(g, blur: 2.5, y: 0.5, alpha: 0.2) { MapDraw.pill(g, r, radius: 5.5, theme.accent) }
        MapDraw.symbol("tram.fill", at: CGPoint(x: r.midX, y: r.midY), size: 10.5, weight: .medium, theme.onAccent)
    }

    /// A platform, bay or pier: its number; without one a dot.
    static func edge(_ ref: String, radius: CGFloat) -> MapIcon {
        if ref.isEmpty { return stopDot(radius * 2) }
        let f = MapDraw.font(radius * 1.3, .semibold), w = max(2 * radius, MapDraw.width(ref, f) + radius * 0.9)
        return MapIcon(key: "edge|\(ref)|\(radius)", size: CGSize(width: w, height: 2 * radius), bleed: 3) { g, r, theme in
            MapDraw.sheet(g, r, radius: radius * 0.6, theme)
            MapDraw.text(ref, at: CGPoint(x: r.midX, y: r.midY), f, theme.accent, centred: true)
        }
    }

    // MARK: The journey

    /// A stop of a ride: a white dot in its line.
    static func rideStop(_ color: LineColor, radius: CGFloat, stroke: CGFloat) -> MapIcon {
        let side = 2 * (radius + stroke)
        return MapIcon(key: "stop|\(color.bg)|\(radius)|\(stroke)", size: CGSize(width: side, height: side)) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY)
            MapDraw.disc(g, c, r.width / 2, UIColor(hex: color.bg))
            MapDraw.disc(g, c, radius, UIColor(hex: LineColors.contrast(color.bg, 0xFFFFFF) < 1.3 ? 0x444444 : 0xFFFFFF))
        }
    }

    /// Where a ride is boarded: "Platform 7".
    static func board(_ label: String, noun: String) -> MapIcon {
        let big = MapDraw.font(15, .bold), small = MapDraw.font(12, .medium), h: CGFloat = 26
        let lw = MapDraw.width(label, big), nw = noun.isEmpty ? 0 : MapDraw.width(noun, small) + 5
        return MapIcon(key: "board|\(label)|\(noun)", size: CGSize(width: max(h, lw + nw + 18), height: h), bleed: 6) { g, r, theme in
            MapDraw.sheet(g, r, radius: 8, theme)
            let x = r.midX - (lw + nw) / 2
            if !noun.isEmpty { MapDraw.text(noun, at: CGPoint(x: x, y: r.midY + 0.5), small, theme.ink) }
            MapDraw.text(label, at: CGPoint(x: x + nw, y: r.midY), big, theme.accent)
        }
    }

    /// Up or down to another level, by stairs, lift …
    static func level(_ l: JourneyMapParts.Level) -> MapIcon {
        let f = MapDraw.font(12, .semibold), w = MapDraw.width(l.level, f) + 41
        let glyph = switch l.way { case .stairs: "figure.stairs"; case .escalator: "escalator"; case .lift: "arrow.up.arrow.down.square"; case .ramp: "figure.walk" }
        return MapIcon(key: "level|\(l.up)|\(l.level)|\(l.way)", size: CGSize(width: w, height: 20), bleed: 4, anchor: CGPoint(x: -5 / w, y: 0.5)) { g, r, theme in
            MapDraw.sheet(g, r, radius: 6, theme)
            MapDraw.symbol(glyph, at: CGPoint(x: r.minX + 12, y: r.midY), size: 10, theme.ink)
            MapDraw.symbol(l.up ? "arrow.up" : "arrow.down", at: CGPoint(x: r.minX + 25, y: r.midY), size: 9, theme.ink)
            MapDraw.text(l.level, at: CGPoint(x: r.minX + 33, y: r.midY), f, theme.ink)
        }
    }

    /// Where the journey starts, and the door it ends at.
    static let start = stopDot(15), door = stopDot(10)

    /// Where a walk goes below ground.
    static let portal = MapIcon(key: "portal", size: CGSize(width: 14, height: 13)) { g, r, theme in
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX + 3, y: r.maxY - 2))
        p.addLine(to: CGPoint(x: r.minX + 3, y: r.minY + 6))
        p.addArc(center: CGPoint(x: r.midX, y: r.minY + 6), radius: 4, startAngle: .pi, endAngle: 0, clockwise: false)
        p.addLine(to: CGPoint(x: r.maxX - 3, y: r.maxY - 2))
        for (color, w) in [(theme.sign, 4), (theme.ink, 1.75)] as [(UIColor, CGFloat)] {
            g.addPath(p)
            g.setLineCap(.round)
            g.setLineWidth(w)
            g.setStrokeColor(color.cgColor)
            g.strokePath()
        }
    }
}
