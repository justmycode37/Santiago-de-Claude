import UIKit

/// The pictures of the map's own signs (src/app/overlays.ts `DRAW`), in points.
enum MapDraw {
    static let ink: UInt32 = 0x14161A, walk: UInt32 = 0xFFD34B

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
    /// A place's pin: a disc with a glyph and a small tip that stands on the spot.
    static func pin(symbol: String, fill: UIColor, ink: UIColor, key: String, count: Int = 0) -> MapIcon {
        MapIcon(key: "pin|\(key)|\(symbol)|\(count)", size: CGSize(width: 34, height: 40), bleed: 8, anchor: CGPoint(x: 0.5, y: 1)) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.minY + 17), rim: UIColor = .white
            func shape(_ radius: CGFloat, _ tip: CGFloat) -> CGPath {
                let p = CGMutablePath()
                p.addEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: 2 * radius, height: 2 * radius))
                let t = CGMutablePath()
                t.move(to: CGPoint(x: c.x - radius * 0.42, y: c.y + radius * 0.86))
                t.addQuadCurve(to: CGPoint(x: c.x, y: tip), control: CGPoint(x: c.x - 2, y: c.y + radius + 1))
                t.addQuadCurve(to: CGPoint(x: c.x + radius * 0.42, y: c.y + radius * 0.86), control: CGPoint(x: c.x + 2, y: c.y + radius + 1))
                t.closeSubpath()
                return p.union(t)
            }
            MapDraw.shadow(g, blur: 4, y: 1.5) { g.addPath(shape(17, r.maxY)); g.setFillColor(rim.cgColor); g.fillPath() }
            g.addPath(shape(15, r.maxY - 3))
            g.setFillColor(fill.cgColor)
            g.fillPath()
            MapDraw.symbol(symbol, at: c, size: 14, weight: .bold, ink)
            guard count > 1 else { return }
            let f = MapDraw.font(11, .bold), w = max(17, MapDraw.width("\(count)", f) + 9), b = CGRect(x: r.maxX - w / 2 - 3, y: r.minY - 5, width: w, height: 17)
            MapDraw.pill(g, b.insetBy(dx: -1.5, dy: -1.5), .white)
            MapDraw.pill(g, b, UIColor(hex: 0x344D77))
            MapDraw.text("\(count)", at: CGPoint(x: b.midX, y: b.midY), f, .white, centred: true)
        }
    }

    /// A place of the map (toilet, fountain, pharmacy …): a small disc with a glyph.
    static func place(symbol: String, fill: UIColor, ink: UIColor, key: String, size: CGFloat = 26) -> MapIcon {
        MapIcon(key: "place|\(key)|\(symbol)", size: CGSize(width: size, height: size), bleed: 4) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY)
            MapDraw.shadow(g) { MapDraw.disc(g, c, r.width / 2, theme.dark ? UIColor(hex: 0x1C1C1E) : .white) }
            MapDraw.disc(g, c, r.width / 2 - 1.75, fill)
            MapDraw.symbol(symbol, at: c, size: r.width * 0.46, ink)
        }
    }

    /// A stop of the journey: the line's outline with a ring in its colour.
    static func rideStop(_ color: LineColor, radius: CGFloat, stroke: CGFloat) -> MapIcon {
        let side = 2 * (radius + stroke)
        return MapIcon(key: "stop|\(color.bg)|\(radius)|\(stroke)", size: CGSize(width: side, height: side)) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY)
            MapDraw.disc(g, c, r.width / 2, UIColor(hex: color.bg))
            MapDraw.disc(g, c, radius, UIColor(hex: JourneyMapParts.edge(color.bg, dark: theme.dark)))
        }
    }

    /// The board where a ride is boarded: "Platform 7" over a stripe of sun, as the station's signs; without a known platform a
    /// dot of the same colours.
    static func board(_ label: String, noun: String) -> MapIcon {
        let big = MapDraw.font(19, .heavy), small = MapDraw.font(11, .semibold), h: CGFloat = 34
        if label.isEmpty {
            return MapIcon(key: "board|", size: CGSize(width: 30, height: 30), bleed: 5) { g, r, theme in
                let c = CGPoint(x: r.midX, y: r.midY), bg = UIColor(hex: theme.dark ? 0xF2F3F5 : MapDraw.ink)
                MapDraw.shadow(g, blur: 5, y: 2, alpha: 0.4) { MapDraw.disc(g, c, 15, theme.casing) }
                MapDraw.disc(g, c, 13.4, bg)
                MapDraw.disc(g, c, 5.4, UIColor(hex: MapDraw.walk))
            }
        }
        let lw = MapDraw.width(label, big), nw = noun.isEmpty ? 0 : MapDraw.width(noun, small) + 6, w = max(h, lw + nw + 18)
        return MapIcon(key: "board|\(label)|\(noun)", size: CGSize(width: w, height: h), bleed: 7) { g, r, theme in
            let bg = UIColor(hex: theme.dark ? 0xF2F3F5 : MapDraw.ink), ink = UIColor(hex: theme.dark ? MapDraw.ink : 0xFFFFFF)
            MapDraw.shadow(g, blur: 6, y: 2, alpha: 0.4) { MapDraw.pill(g, r.insetBy(dx: -1.5, dy: -1.5), radius: 9.5, theme.casing) }
            g.saveGState()
            g.addPath(UIBezierPath(roundedRect: r, cornerRadius: 8).cgPath)
            g.clip()
            g.setFillColor(bg.cgColor)
            g.fill(r)
            g.setFillColor(UIColor(hex: MapDraw.walk).cgColor)
            g.fill(CGRect(x: r.minX, y: r.maxY - 4, width: r.width, height: 4))
            g.restoreGState()
            let y = r.minY + (h - 4) / 2, x = r.midX - (lw + nw) / 2
            if !noun.isEmpty { MapDraw.text(noun, at: CGPoint(x: x, y: y + 1), small, ink) }
            MapDraw.text(label, at: CGPoint(x: x + nw, y: y), big, ink)
        }
    }

    /// Up or down to another level, by stairs, lift …
    static func level(_ l: JourneyMapParts.Level) -> MapIcon {
        let f = MapDraw.font(12.5, .bold), w = MapDraw.width(l.level, f) + 45
        let glyph = switch l.way { case .stairs: "figure.stairs"; case .escalator: "arrow.up.right"; case .lift: "arrow.up.arrow.down.square"; case .ramp: "figure.walk" }
        return MapIcon(key: "level|\(l.up)|\(l.level)|\(l.way)", size: CGSize(width: w, height: 22), bleed: 4, anchor: CGPoint(x: -5 / w, y: 0.5)) { g, r, theme in
            let ink = UIColor(hex: theme.dark ? 0xF2F3F5 : MapDraw.ink)
            MapDraw.shadow(g) { MapDraw.pill(g, r, UIColor(hex: theme.dark ? 0x23272E : 0xFFFFFF)) }
            g.addPath(UIBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 10.25).cgPath)
            g.setStrokeColor(ink.cgColor)
            g.setLineWidth(1.5)
            g.strokePath()
            MapDraw.symbol(glyph, at: CGPoint(x: r.minX + 14, y: r.midY), size: 10, ink)
            MapDraw.symbol(l.up ? "arrow.up" : "arrow.down", at: CGPoint(x: r.minX + 28, y: r.midY), size: 9, weight: .bold, ink)
            MapDraw.text(l.level, at: CGPoint(x: r.minX + 36, y: r.midY), f, ink)
        }
    }

    /// Where the journey starts.
    static let start = MapIcon(key: "start", size: CGSize(width: 18, height: 18), bleed: 4) { g, r, _ in
        let c = CGPoint(x: r.midX, y: r.midY)
        MapDraw.shadow(g) { MapDraw.disc(g, c, 9, .white) }
        MapDraw.ring(g, c, 5.5, 4, UIColor(hex: MapDraw.ink))
    }

    static let door = MapIcon(key: "door", size: CGSize(width: 16, height: 16)) { g, r, _ in
        let c = CGPoint(x: r.midX, y: r.midY)
        MapDraw.disc(g, c, 8, UIColor(hex: MapDraw.ink))
        MapDraw.disc(g, c, 5.5, UIColor(hex: MapDraw.walk))
    }

    static let portal = MapIcon(key: "portal", size: CGSize(width: 16, height: 15)) { g, r, theme in
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX + 3, y: r.minY + 12))
        p.addLine(to: CGPoint(x: r.minX + 3, y: r.minY + 8))
        p.addArc(center: CGPoint(x: r.minX + 8, y: r.minY + 8), radius: 5, startAngle: .pi, endAngle: 0, clockwise: false)
        p.addLine(to: CGPoint(x: r.minX + 13, y: r.minY + 12))
        for (color, w) in [(theme.dark ? MapDraw.ink : 0xFFFFFF, 4), (theme.dark ? 0xF2F3F5 : MapDraw.ink, 2)] as [(UInt32, CGFloat)] {
            g.addPath(p)
            g.setLineCap(.round)
            g.setLineWidth(w)
            g.setStrokeColor(UIColor(hex: color).cgColor)
            g.strokePath()
        }
    }

    /// The way a walk goes (it points up; `MapMarker.rotation` turns it).
    static let arrow = MapIcon(key: "arrow", size: CGSize(width: 9, height: 9)) { g, r, _ in
        g.move(to: CGPoint(x: r.midX, y: r.minY + 1))
        g.addLine(to: CGPoint(x: r.maxX - 1.2, y: r.maxY - 1))
        g.addLine(to: CGPoint(x: r.midX, y: r.maxY - 2.8))
        g.addLine(to: CGPoint(x: r.minX + 1.2, y: r.maxY - 1))
        g.closePath()
        g.setFillColor(UIColor(hex: MapDraw.ink).cgColor)
        g.fillPath()
    }
}
