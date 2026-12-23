import CoreGraphics
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The pictures the station view needs, drawn here: labels, what is painted on trains, and the surfaces at eye height.
nonisolated enum StationPictures {
    static func image(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> CGImage {
        let c = CGContext(data: nil, width: max(1, w), height: max(1, h), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(c)
        return c.makeImage()!
    }
    static func colour(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    static func font(_ size: CGFloat, _ weight: CGFloat) -> CTFont {
        let d = CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: [kCTFontWeightTrait: weight]] as CFDictionary)
        return CTFontCreateCopyWithAttributes(CTFontCreateUIFontForLanguage(.system, size, nil)!, size, nil, d)
    }
    static let regular: CGFloat = 0, medium: CGFloat = 0.23, semibold: CGFloat = 0.3, bold: CGFloat = 0.4, heavy: CGFloat = 0.56

    static func line(_ parts: [(String, CTFont, CGColor)]) -> (line: CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat) {
        let s = NSMutableAttributedString()
        for (t, f, c) in parts where !t.isEmpty { s.append(NSAttributedString(string: t, attributes: [.init(kCTFontAttributeName as String): f, .init(kCTForegroundColorAttributeName as String): c])) }
        let l = CTLineCreateWithAttributedString(s)
        var a: CGFloat = 0, d: CGFloat = 0
        let w = CGFloat(CTLineGetTypographicBounds(l, &a, &d, nil))
        return (l, w, a, d)
    }
    static func symbol(_ name: String, _ size: CGFloat, _ colour: CGColor, scale: CGFloat) -> CGImage? {
        if StationGlyph.isDrawn(name) {
            let s = size * scale * 1.15, n = Int(s.rounded(.up))
            return image(n, n) { c in
                c.translateBy(x: 0, y: CGFloat(n)); c.scaleBy(x: 1, y: -1)
                c.addPath(StationGlyph.escalator(down: name == StationGlyph.escalatorDown, side: s))
                c.setStrokeColor(colour); c.setLineWidth(s * 0.1); c.setLineCap(.round); c.setLineJoin(.round)
                c.strokePath()
            }
        }
        #if canImport(UIKit)
        let c = UIImage.SymbolConfiguration(pointSize: size * scale, weight: .semibold)
        guard let i = UIImage(systemName: name, withConfiguration: c)?.withTintColor(UIColor(cgColor: colour), renderingMode: .alwaysOriginal) else { return nil }
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return UIGraphicsImageRenderer(size: i.size, format: f).image { _ in i.draw(at: .zero) }.cgImage
        #else
        guard let i = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size * scale, weight: .semibold).applying(.init(paletteColors: [NSColor(cgColor: colour)!]))) else { return nil }
        return image(Int(i.size.width.rounded(.up)), Int(i.size.height.rounded(.up))) { c in
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            i.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        }
        #endif
    }

    // MARK: - Labels

    struct Picture { var image: CGImage; var width: CGFloat; var height: CGFloat }

    /// Signs are filled shapes, names are plain words with a rim, as on the map.
    static func label(_ l: StationLabel, look: StationLook, scale: CGFloat, text k: CGFloat) -> Picture {
        let dark = look.dark, paper = dark ? 0x1C1F25 : 0xFFFFFF as UInt32, ink = dark ? 0xF2F2F7 : 0x1C1C1E as UInt32
        let navy = dark ? StationLook.navyDark : StationLook.navy, green = StationLook.green, white: UInt32 = 0xFFFFFF, sunInk: UInt32 = 0x1B2A45
        var size: CGFloat = 12, weight = semibold, fill: UInt32?, fg = ink, corner: CGFloat = 99, padX: CGFloat = 8, padY: CGFloat = 3.5, rim = false, quiet: CGFloat = 0.75, glyph = l.symbol, stroke: UInt32?
        switch l.style {
        case .platform(let chosen): size = chosen ? 15 : 13; weight = bold; fill = chosen ? StationLook.sun : navy; fg = chosen ? sunInk : white; corner = 5; padX = 6
        case .sector: size = 11; weight = bold; fill = paper; fg = ink; corner = 4; padX = 5; padY = 2; stroke = dark ? 0x48484A : 0xC7C7CC
        case .level: size = 12; weight = bold; rim = true; fg = dark ? 0xC9D4E8 : navy
        case .place: rim = true
        case .entrance: rim = true; fg = dark ? 0xC8CCD4 : 0x3A4252; weight = medium
        case .shop(let kind): size = 11; rim = true; weight = medium; fg = kind == "food" ? (dark ? 0xFF9A76 : 0xA64826) : kind == "service" ? (dark ? StationLook.greenDark : green) : kind == "toilets" ? (dark ? 0xE28CAD : 0xA8456B) : (dark ? StationLook.navyInk : navy)
        case .landmark: size = 11; rim = true; weight = medium; fg = dark ? 0x9A9FA8 : 0x5B616C
        case .start: weight = bold; fill = green; fg = white
        case .end: size = 13; weight = bold; fill = dark ? StationLook.rose : 0xA8456B; fg = white
        case .facility: size = 11; fill = paper; stroke = dark ? 0x48484A : 0xC7C7CC
        case .step: fill = navy; fg = white
        case .next: size = 14; weight = bold; fill = StationLook.sun; fg = sunInk; padX = 11; padY = 6
        case .coach(let yours, let alight, let first, let closed):
            size = yours ? 14 : 12; weight = heavy; corner = 6; glyph = nil
            fill = yours ? (alight ? green : StationLook.sun) : closed ? (dark ? 0x3A3A3C : 0xD1D1D6) : first ? 0x5C4A00 : paper
            fg = yours ? (alight ? white : sunInk) : closed ? ink : first ? StationLook.sun : ink
            if !yours { stroke = dark ? 0x48484A : 0xC7C7CC }
        case .vehicle: size = 13; weight = bold; fill = paper; stroke = dark ? 0x48484A : 0xC7C7CC
        case .board(let alight): size = 14; weight = bold; fill = alight ? green : StationLook.sun; fg = alight ? white : sunInk; padX = 11; padY = 6
        }
        size *= k; padX *= k; padY *= k
        if rim { padX = 3; padY = 2; quiet = 0.7 }
        let main = font(size * scale, weight), small = font(size * scale * 0.93, medium), c = colour(fg), q = colour(fg, quiet)
        let t = line([(l.before.isEmpty ? "" : l.before + "  ", small, q), (l.text, main, c), (l.after.isEmpty ? "" : "  " + l.after, small, q)])
        let icon = glyph.flatMap { symbol($0, size * 0.95, c, scale: scale) }, iconW = icon.map { CGFloat($0.width) + 4 * scale } ?? 0
        let w = max(t.width + iconW + 2 * padX * scale, corner < 99 ? (t.ascent + t.descent) * 0.9 + 2 * padY * scale : 0), h = t.ascent + t.descent + 2 * padY * scale
        let m = 3 * scale // (room for the shadow)
        let img = image(Int((w + 2 * m).rounded(.up)), Int((h + 2 * m).rounded(.up))) { g in
            let box = CGRect(x: m, y: m, width: w, height: h)
            if let fill {
                let r = min(corner * k * scale, h / 2), p = CGPath(roundedRect: box, cornerWidth: r, cornerHeight: r, transform: nil)
                g.saveGState()
                g.setShadow(offset: CGSize(width: 0, height: -0.7 * scale), blur: 2.4 * scale, color: colour(0, 0.35))
                g.addPath(p); g.setFillColor(colour(fill)); g.fillPath()
                g.restoreGState()
                if let stroke { g.addPath(p); g.setStrokeColor(colour(stroke)); g.setLineWidth(0.7 * scale); g.strokePath() }
            }
            var x = m + (w - t.width - iconW) / 2
            if let icon { g.draw(icon, in: CGRect(x: x, y: m + (h - CGFloat(icon.height)) / 2, width: CGFloat(icon.width), height: CGFloat(icon.height))); x += iconW }
            let base = CGPoint(x: x, y: m + padY * scale + t.descent)
            if rim {
                // (the same words in the paper's colour, stroked, under them)
                let back = line([(l.before.isEmpty ? "" : l.before + "  ", small, colour(paper)), (l.text, main, colour(paper)), (l.after.isEmpty ? "" : "  " + l.after, small, colour(paper))])
                g.setLineJoin(.round); g.setLineWidth(3 * scale); g.setStrokeColor(colour(paper, 0.9)); g.setTextDrawingMode(.stroke)
                g.textPosition = base; CTLineDraw(back.line, g)
                g.setTextDrawingMode(.fill)
            }
            g.textPosition = base
            CTLineDraw(t.line, g)
        }
        return Picture(image: img, width: (w + 2 * m) / scale, height: (h + 2 * m) / scale)
    }

    // MARK: - Trains

    /// Both sides of a vehicle, unrolled round its profile: windows, doors, the stripe and the class.
    static func skin(_ s: VehicleMesh.Skin) -> CGImage {
        let W: CGFloat = 1024, H: CGFloat = 256, L = CGFloat(s.length)
        return image(Int(W), Int(H)) { g in
            g.translateBy(x: 0, y: H); g.scaleBy(x: 1, y: -1) // from the top down, as the picture is read
            func v(_ h: Float) -> CGFloat { CGFloat(VehicleMesh.along(s.shape, height: h)) * H }
            for m in VehicleMesh.marks(s) {
                let x0 = CGFloat(m.x0) / L * W, x1 = CGFloat(m.x1) / L * W, a = v(m.h0), b = v(m.h1)
                for far in [true, false] {
                    let r = far ? CGRect(x: x0, y: a, width: x1 - x0, height: b - a) : CGRect(x: x0, y: H - b, width: x1 - x0, height: b - a), round = min(4, r.height / 3, r.width / 2)
                    let p = CGPath(roundedRect: r, cornerWidth: round, cornerHeight: round, transform: nil)
                    func fill(_ c: UInt32, _ alpha: CGFloat) { g.addPath(p); g.setFillColor(colour(c, alpha)); g.fillPath() }
                    switch m.kind {
                    case .window: fill(0xEBFAFF, 0.92)
                    case .faint: fill(0xEBFAFF, 0.35)
                    case .frame: fill(0xEBFAFF, 0.75)
                    case .sun: fill(StationLook.sun, 1)
                    case .rose: fill(StationLook.rose, 1)
                    case .door:
                        fill(0xEBFAFF, 0.18)
                        g.addPath(p); g.setStrokeColor(colour(0xEBFAFF, 0.75)); g.setLineWidth(2); g.strokePath()
                    case let .number(n, sun):
                        let t = line([(n, font(64, heavy), colour(sun ? StationLook.sun : 0xFFFFFF))])
                        g.saveGState()
                        g.translateBy(x: r.midX, y: r.midY)
                        // (the far side is seen from behind the picture)
                        if far { g.scaleBy(x: -1, y: 1) } else { g.scaleBy(x: 1, y: -1) }
                        g.textPosition = CGPoint(x: -t.width / 2, y: -(t.ascent - t.descent) / 2)
                        CTLineDraw(t.line, g)
                        g.restoreGState()
                    }
                }
            }
        }
    }

    // MARK: - Surfaces at eye height

    /// A plain sequence of numbers between 0 and 1, the same every time.
    private struct Dice { var seed = 7; mutating func next() -> CGFloat { seed = seed * 16807 % 2147483647; return CGFloat(seed) / 2147483647 } }
    private static func grey(_ v: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: v, green: v, blue: v, alpha: a) }
    private static func fade(_ g: CGContext, _ r: CGRect, from: CGColor, to: CGColor) {
        let gr = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [from, to] as CFArray, locations: [0, 1])!
        g.saveGState(); g.clip(to: r)
        g.drawLinearGradient(gr, start: CGPoint(x: 0, y: r.minY), end: CGPoint(x: 0, y: r.maxY), options: [])
        g.restoreGState()
    }
    private static func grid(_ g: CGContext, _ c: CGColor) {
        g.setFillColor(c)
        for i in 0..<4 { g.fill([CGRect(x: i * 128, y: 0, width: 2, height: 512), CGRect(x: 0, y: i * 128, width: 512, height: 2)]) }
    }
    static func floorTiles() -> CGImage {
        image(512, 512) { g in
            var d = Dice()
            for i in 0..<16 { g.setFillColor(grey((240 + (d.next() * 9).rounded()) / 255)); g.fill(CGRect(x: (i >> 2) * 128, y: (i & 3) * 128, width: 128, height: 128)) }
            for _ in 0..<2600 {
                let light = d.next() >= 0.5
                g.setFillColor(light ? grey(1, 0.05 + d.next() * 0.08) : colour(0x5A5650, 0.05 + d.next() * 0.08))
                g.fill(CGRect(x: d.next() * 512, y: d.next() * 512, width: 1 + d.next() * 2, height: 1 + d.next() * 2))
            }
            grid(g, colour(0x787268, 0.28))
        }
    }
    static func wallPanel() -> CGImage {
        image(128, 512) { g in
            g.setFillColor(colour(0xF3F1ED)); g.fill(CGRect(x: 0, y: 0, width: 128, height: 512))
            fade(g, CGRect(x: 0, y: 0, width: 128, height: 132), from: colour(0x28241E, 0.30), to: colour(0x28241E, 0))
            fade(g, CGRect(x: 0, y: 442, width: 128, height: 70), from: colour(0x28241E, 0), to: colour(0x28241E, 0.22))
            g.setFillColor(colour(0x7A756D)); g.fill(CGRect(x: 0, y: 0, width: 128, height: 18))
            g.setFillColor(colour(0x5A544C, 0.35)); g.fill(CGRect(x: 0, y: 18, width: 2, height: 494))
        }
    }
    static func ceilingPanel(glowing: Bool) -> CGImage {
        image(512, 512) { g in
            g.setFillColor(glowing ? grey(0) : colour(0xF4F4F1)); g.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
            if glowing { g.setShadow(offset: .zero, blur: 30, color: colour(0xFFF0D2, 0.9)) } else { grid(g, colour(0x8C8C87, 0.45)) }
            g.setFillColor(colour(glowing ? 0xFFF6E6 : 0xFFFDF7)); g.fill(CGRect(x: 64, y: 241, width: 384, height: 30))
        }
    }
    static func ballast() -> CGImage {
        image(256, 256) { g in
            var d = Dice()
            g.setFillColor(colour(0xC9C6C0)); g.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            for _ in 0..<900 {
                g.setFillColor(colour(0x3C3A36, 0.04 + d.next() * 0.08))
                let x = d.next() * 256, y = d.next() * 256, r = 1 + d.next() * 4
                g.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            }
        }
    }
    /// A shop front, 2 m wide: glass and a coloured fascia; a room has a door.
    static func front(_ kind: String, glowing: Bool) -> CGImage {
        let H: CGFloat = 512, W: CGFloat = 256
        return image(Int(W), Int(H)) { g in
            func f(_ c: CGColor, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) { g.setFillColor(c); g.fill(CGRect(x: x, y: y * H, width: w, height: h * H)) }
            if glowing {
                f(grey(0), 0, 0, W, 1)
                if kind != "room" { fade(g, CGRect(x: 8, y: 0.05 * H, width: W - 8, height: 0.67 * H), from: colour(0x6B5A40), to: colour(0x3A3226)) }
                f(colour(0x2A2A2A), 0, 0.75, W, 0.13)
                return
            }
            f(colour(0xEFEEEA), 0, 0, W, 1); f(colour(0x56524C), 0, 0, W, 0.05)
            if kind != "room" {
                fade(g, CGRect(x: 0, y: 0.05 * H, width: W, height: 0.67 * H), from: colour(0x9FB6C6), to: colour(0xD9E6EE))
                g.setFillColor(grey(1, 0.28))
                g.addLines(between: [CGPoint(x: 40, y: 0.05 * H), CGPoint(x: 110, y: 0.05 * H), CGPoint(x: 200, y: 0.72 * H), CGPoint(x: 130, y: 0.72 * H)]); g.fillPath()
                f(colour(0x35383D), 0, 0.05, 8, 0.67); f(colour(0x35383D), 0, 0.72, W, 0.03)
            } else { f(colour(0xDEDBD5), 6, 0.05, 244, 0.70); f(colour(0x5A544C, 0.35), 0, 0.05, 2, 0.70) }
            let fascia: UInt32 = switch kind { case "shop": StationLook.navyDark; case "food": 0xC2532B; case "service": StationLook.green; case "toilets": StationLook.rose; default: 0x8C8A85 }
            f(colour(fascia), 0, 0.75, W, 0.13); f(grey(1, 0.75), 0, 0.81, W, 4 / H)
            fade(g, CGRect(x: 0, y: 0, width: W, height: 0.16 * H), from: colour(0x28241E, 0.28), to: colour(0x28241E, 0))
        }
    }
    /// The display over a lift's door: "↑ −1".
    static func liftDisplay(_ text: String) -> CGImage {
        image(256, 96) { g in
            g.setFillColor(colour(0x0D0F12)); g.fill(CGRect(x: 0, y: 0, width: 256, height: 96))
            let t = line([(text, font(58, heavy), colour(StationLook.sun))])
            g.textPosition = CGPoint(x: 128 - t.width / 2, y: 48 - (t.ascent - t.descent) / 2)
            CTLineDraw(t.line, g)
        }
    }
}
