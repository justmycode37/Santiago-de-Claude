import SwiftUI
import UIKit

/// The app's own colours on the map, for the signs the web has none of (events, Outdoors).
extension MapTheme {
    func tone(_ c: Color) -> UIColor { UIColor(c).resolvedColor(with: traits) }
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
    static func shadow(_ g: CGContext, blur: CGFloat = 3, y: CGFloat = 1, alpha: CGFloat = 0.35, _ draw: () -> Void) {
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: y), blur: blur, color: UIColor(red: 8 / 255, green: 10 / 255, blue: 14 / 255, alpha: alpha).cgColor)
        draw()
        g.restoreGState()
    }

    /// One of the web's icons of lines on its disc, 15 points large.
    static func icon(_ g: CGContext, _ icon: WebIcon, at c: CGPoint, _ width: CGFloat, _ color: UIColor) {
        g.translateBy(x: c.x - 7.5, y: c.y - 7.5)
        g.scaleBy(x: 15 / icon.box.width, y: 15 / icon.box.height)
        for p in icon.parts { path(g, p.path.cgPath, width, color) }
    }

    /// One of the web's paths, with round ends and corners.
    static func path(_ g: CGContext, _ d: String, _ width: CGFloat, _ color: UIColor) { path(g, SVGPath.path(d), width, color) }
    private static func path(_ g: CGContext, _ p: CGPath, _ width: CGFloat, _ color: UIColor) {
        g.addPath(p)
        g.setLineCap(.round)
        g.setLineJoin(.round)
        g.setLineWidth(width)
        g.setStrokeColor(color.cgColor)
        g.strokePath()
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
        guard let image = ((AppSymbol.isOwn(name) ? UIImage(named: name, in: nil, with: config) : UIImage(systemName: name, withConfiguration: config)) ?? UIImage(systemName: "mappin", withConfiguration: config))?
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
    /// The trip's pins (`PIN_ART` in the web's src/app/pins.ts): the way starts at the light one, goes over the smaller ones and ends at the dark one.
    static let start = pin("start", width: 30, light: (0xFFFFFF, 0x14161A), dark: (0x14161A, 0xF2F3F5), spot: (0x14161A, 0xF2F3F5))
    static let via = pin("via", width: 24, light: (0xFFFFFF, 0x14161A), dark: (0x14161A, 0xF2F3F5), spot: (0xFFD34B, 0xFFD34B), ring: 0x14161A)
    static let end = pin("end", width: 30, light: (0x14161A, nil), dark: (0xF2F3F5, nil), spot: (0xFFD34B, 0x14161A))

    /// - Parameters:
    ///   - light: the drop's colour and its outline's on the light map
    ///   - spot: the round spot in it, on the light map and on the dark one
    ///   - ring: round that, on the light map
    private static func pin(_ name: String, width: CGFloat, light: (UInt32, UInt32?), dark: (UInt32, UInt32?), spot: (UInt32, UInt32), ring: UInt32? = nil) -> MapIcon {
        // (drawn in a field of 30 × 38 that begins at −2, −2; its lower edge is 2 points below the place)
        let k = width / 30, h = 38 * k
        return MapIcon(key: "pin|\(name)", size: CGSize(width: width, height: h), bleed: 4, anchor: CGPoint(x: 0.5, y: 1 - 2 / h)) { g, r, theme in
            g.translateBy(x: r.minX, y: r.minY)
            g.scaleBy(x: k, y: k)
            g.translateBy(x: 2, y: 2)
            let p = CGMutablePath(), (fill, edge) = theme.dark ? dark : light
            p.move(to: CGPoint(x: 13, y: 34))
            p.addCurve(to: CGPoint(x: 0, y: 13), control1: CGPoint(x: 10, y: 25), control2: CGPoint(x: 0, y: 20))
            p.addArc(center: CGPoint(x: 13, y: 13), radius: 13, startAngle: .pi, endAngle: 0, clockwise: false)
            p.addCurve(to: CGPoint(x: 13, y: 34), control1: CGPoint(x: 26, y: 20), control2: CGPoint(x: 16, y: 25))
            p.closeSubpath()
            g.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 4, color: UIColor(red: 8 / 255, green: 10 / 255, blue: 14 / 255, alpha: 0.4).cgColor)
            g.beginTransparencyLayer(auxiliaryInfo: nil)
            g.setFillColor(UIColor(hex: fill).cgColor)
            g.addPath(p)
            g.fillPath()
            if let edge {
                g.setStrokeColor(UIColor(hex: edge).cgColor)
                g.setLineWidth(3.5)
                g.setLineJoin(.round)
                g.addPath(p)
                g.strokePath()
            }
            let c = CGPoint(x: 13, y: 13)
            MapDraw.disc(g, c, 5, UIColor(hex: theme.dark ? spot.1 : spot.0))
            if let ring, !theme.dark { MapDraw.ring(g, c, 5, 2, UIColor(hex: ring)) }
            g.endTransparencyLayer()
        }
    }

    /// Something found (`.place-pin` in the web's index.html): what kind it is, on a disc.
    static func found(_ kind: SearchKind) -> MapIcon {
        MapIcon(key: "found|\(kind)", size: CGSize(width: 28, height: 28), bleed: 6) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY)
            MapDraw.shadow(g, blur: 5) { MapDraw.disc(g, c, 14, theme.dark ? UIColor(hex: 0x1C1C1E) : .white) }
            MapDraw.disc(g, c, 12, theme.tone(kind.icon.tile ?? Palette.navy))
            MapDraw.icon(g, kind.icon, at: c, 2.4, theme.tone(kind.icon.ink))
        }
    }

    /// A place of the map, in the colour of its group (`pl` in the web's src/app/overlays.ts).
    static func place(glyph: String, _ group: MapGroup) -> MapIcon {
        MapIcon(key: "pl|\(glyph)|\(group)", size: CGSize(width: 26, height: 26), bleed: 4) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY)
            MapDraw.shadow(g) { MapDraw.disc(g, c, 13, .white) }
            MapDraw.disc(g, c, 11.25, theme.tone(group.tile))
            if let icon = WebIcon.Glyph.named[glyph] { MapDraw.icon(g, icon, at: c, 2.5, group.tile == Palette.sun ? UIColor(hex: 0x344D77) : .white) }
        }
    }

    /// The places of Outdoors: a glyph on a small white disc; the chosen one on the accent.
    static func place(symbol: String, selected: Bool = false, size: CGFloat = 22) -> MapIcon {
        MapIcon(key: "place|\(symbol)|\(selected)|\(size)", size: CGSize(width: size, height: size), bleed: 6) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY)
            if selected {
                MapDraw.shadow(g, blur: 2.5, y: 0.5, alpha: 0.18) { MapDraw.disc(g, c, r.width / 2, theme.accent) }
            } else {
                MapDraw.sheet(g, r, radius: r.width / 2, theme)
            }
            MapDraw.symbol(symbol, at: c, size: (size * 0.48 * 2).rounded() / 2, weight: .medium, selected ? theme.onAccent : theme.ink)
        }
    }

    // MARK: Stops

    /// Swisstopo's signs for a stop and for a station, on the land in 3D, where the ground is drawn without them.
    static func stopDot(_ size: CGFloat) -> MapIcon {
        MapIcon(key: "stopdot", size: CGSize(width: size, height: size), bleed: 2) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY)
            MapDraw.disc(g, c, r.width / 2, .white)
            MapDraw.disc(g, c, r.width / 2 - 1.25, UIColor(hex: 0xE50000))
        }
    }
    static func station(_ size: CGFloat) -> MapIcon {
        MapIcon(key: "station", size: CGSize(width: size, height: size), bleed: 2) { g, r, theme in
            MapDraw.pill(g, r, radius: 1, .white)
            MapDraw.pill(g, r.insetBy(dx: 1.25, dy: 1.25), radius: 0, UIColor(hex: 0xE50000))
        }
    }

    /// A platform, bay or pier: its number on a white dot (the web's `platform-dot`). As large as it is from nearest.
    static func edge(_ ref: String) -> MapIcon {
        let radius: CGFloat = ref.isEmpty ? 6 : 11
        return MapIcon(key: "edge|\(ref)", size: CGSize(width: 2 * radius, height: 2 * radius)) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY)
            MapDraw.disc(g, c, radius, .white)
            MapDraw.text(ref, at: c, MapDraw.font(14, .bold), UIColor(hex: 0x1C1C1E), centred: true)
        }
    }

    // MARK: The journey (`DRAW` in the web's src/app/overlays.ts, `routeLayers` in src/app/journey-map.ts)

    private static let ink = UIColor(hex: 0x14161A), pale = UIColor(hex: 0xF2F3F5), yellow = UIColor(hex: 0xFFD34B)

    /// A stop of a ride: a dot in its line.
    static func rideStop(_ color: LineColor, radius: CGFloat, stroke: CGFloat) -> MapIcon {
        let side = 2 * (radius + stroke)
        return MapIcon(key: "stop|\(color.bg)|\(radius)|\(stroke)", size: CGSize(width: side, height: side)) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY)
            MapDraw.disc(g, c, r.width / 2, UIColor(hex: color.bg))
            MapDraw.disc(g, c, radius, UIColor(hex: JourneyMapParts.edge(color.bg, dark: theme.dark)))
        }
    }

    /// Round the stop where one changes, or the next one, while the way is drawn as on a plan.
    static let change = MapIcon(key: "change", size: CGSize(width: 24, height: 24)) { g, r, theme in
        let c = CGPoint(x: r.midX, y: r.midY)
        MapDraw.disc(g, c, 12, theme.dark ? .white : UIColor(hex: 0x121A28))
        MapDraw.disc(g, c, 10, theme.casing)
    }

    /// Where a ride is boarded: "Platform 7", as at the station; without a number a dot.
    static func board(_ label: String, noun: String) -> MapIcon {
        guard !label.isEmpty else {
            return MapIcon(key: "board", size: CGSize(width: 32, height: 32), bleed: 8) { g, r, theme in
                let c = CGPoint(x: r.midX, y: r.midY)
                MapDraw.shadow(g, blur: 6, y: 2, alpha: 0.4) { MapDraw.disc(g, c, 16, theme.casing) }
                MapDraw.disc(g, c, 14.4, theme.dark ? pale : ink)
                MapDraw.disc(g, c, 5.76, yellow)
            }
        }
        let big = MapDraw.font(21, .heavy), small = MapDraw.font(11, .semibold), h: CGFloat = 38
        let lw = MapDraw.width(label, big), nw = noun.isEmpty ? 0 : MapDraw.width(noun, small) + 6
        return MapIcon(key: "board|\(label)|\(noun)", size: CGSize(width: max(h, lw + nw + 18), height: h), bleed: 9) { g, r, theme in
            MapDraw.shadow(g, blur: 6, y: 2, alpha: 0.4) { MapDraw.pill(g, r.insetBy(dx: -1.5, dy: -1.5), radius: 8.5, theme.casing) }
            g.addPath(UIBezierPath(roundedRect: r, cornerRadius: 7).cgPath)
            g.clip()
            g.setFillColor((theme.dark ? pale : ink).cgColor)
            g.fill(r)
            g.setFillColor(yellow.cgColor)
            g.fill(CGRect(x: r.minX, y: r.maxY - 4.5, width: r.width, height: 4.5))
            let x = r.midX - (lw + nw) / 2, y = r.minY + (h - 4.5) / 2, color = theme.dark ? ink : UIColor.white
            if !noun.isEmpty { MapDraw.text(noun, at: CGPoint(x: x, y: y + 0.5), small, color) }
            MapDraw.text(label, at: CGPoint(x: x + nw, y: y), big, color)
        }
    }

    /// Up or down to another level, by stairs, lift …
    static func level(_ l: JourneyMapParts.Level) -> MapIcon {
        let f = MapDraw.font(13, .bold), w = MapDraw.width(l.level, f) + 39
        let way = switch l.way {
        case .lift: "M2-5h8a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1H2a1 1 0 0 1-1-1v-8a1 1 0 0 1 1-1ZM6-4v8"
        case .stairs: "M0 4h3v-3h3v-3h3v-3"
        case .ramp: "M0 4h2l7-7h3"
        case .escalator: "M0 4h2l7-7h3M0 1h2l7-7h3"
        }
        return MapIcon(key: "level|\(l.up)|\(l.level)|\(l.way)", size: CGSize(width: w, height: 21), bleed: 5, anchor: CGPoint(x: -8 / w, y: 0.5)) { g, r, theme in
            let color = theme.dark ? pale : ink
            MapDraw.shadow(g, blur: 4) { MapDraw.pill(g, r, theme.dark ? UIColor(hex: 0x23272E) : .white) }
            g.addPath(UIBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 9.75).cgPath)
            g.setLineWidth(1.5)
            g.setStrokeColor(color.cgColor)
            g.strokePath()
            MapDraw.text(l.level, at: CGPoint(x: r.minX + 31, y: r.midY), f, color)
            g.translateBy(x: r.minX + 5, y: r.midY)
            MapDraw.path(g, way, 2, color)
            g.translateBy(x: 18, y: 0)
            MapDraw.path(g, l.up ? "M0 5V-5M-4-1L0-5 4-1" : "M0-5V5M-4 1L0 5 4 1", 2, color)
        }
    }

    /// Which way a walk goes, on its line; it points north.
    static let arrow = MapIcon(key: "arrow", size: CGSize(width: 9, height: 9)) { g, r, _ in
        g.translateBy(x: r.minX, y: r.maxY)
        g.rotate(by: -.pi / 2)
        g.addPath(SVGPath.path("M1.2 1L8 4.5 1.2 8 2.8 4.5Z"))
        g.setFillColor(ink.cgColor)
        g.fillPath()
    }

    /// Where the journey starts on foot.
    static let from = MapIcon(key: "from", size: CGSize(width: 18, height: 18), bleed: 4) { g, r, _ in
        let c = CGPoint(x: r.midX, y: r.midY)
        MapDraw.shadow(g) { MapDraw.disc(g, c, 9, .white) }
        MapDraw.ring(g, c, 5.5, 4, ink)
    }

    /// The door the journey ends at.
    static let door = MapIcon(key: "door", size: CGSize(width: 19, height: 19)) { g, r, _ in
        let c = CGPoint(x: r.midX, y: r.midY)
        MapDraw.disc(g, c, 9.5, ink)
        MapDraw.disc(g, c, 7, yellow)
    }

    /// Where the way goes below ground.
    static let portal = MapIcon(key: "portal", size: CGSize(width: 16, height: 15)) { g, _, theme in
        for (color, w) in [(theme.dark ? ink : .white, 4), (theme.dark ? pale : ink, 2)] as [(UIColor, CGFloat)] { MapDraw.path(g, "M3 12V8A5 5 0 0 1 13 8V12", w, color) }
    }
}
