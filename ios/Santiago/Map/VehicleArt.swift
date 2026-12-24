import UIKit

/// The pictures of the vehicles seen from above (src/app/live-vehicles.ts `drawVehicle`): each part drawn once per size and
/// colour, then only moved and turned.
enum VehicleArt {
    struct Car: Hashable {
        var fill: UInt32
        /// Points along and across.
        var length: CGFloat, width: CGFloat
        /// A cab at that end: rounder, with a windscreen.
        var front: Bool, back: Bool
        /// Below ground: see-through.
        var tunnel = false
        /// Points from the rear to each door.
        var doors: [CGFloat] = []
        /// On the dark map.
        var dark = false
    }

    /// Room round a part for its edge and shadow.
    private static let margin: CGFloat = 3
    private static let cache: NSCache<Key, UIImage> = { let c = NSCache<Key, UIImage>(); c.countLimit = 2500; return c }()
    private final class Key: NSObject {
        let car: Car
        init(_ c: Car) { car = c }
        override var hash: Int { car.hashValue }
        override func isEqual(_ o: Any?) -> Bool { (o as? Key)?.car == car }
    }

    /// Whether that picture is drawn already.
    static func has(_ car: Car) -> Bool { cache.object(forKey: Key(car)) != nil }

    static func image(_ car: Car) -> UIImage {
        let key = Key(car)
        if let hit = cache.object(forKey: key) { return hit }
        let image = UIGraphicsImageRenderer(size: CGSize(width: car.length + 2 * car.margin, height: car.width + 2 * car.margin)).image { r in
            r.cgContext.translateBy(x: car.margin, y: car.margin)
            draw(car, r.cgContext)
        }
        cache.setObject(image, forKey: key)
        return image
    }

    /// The outline of a part: `rb` and `rf` round its rear and front corners.
    private static func outline(_ r: CGRect, _ rb: CGFloat, _ rf: CGFloat) -> CGPath {
        let most = min(r.width, r.height) / 2, b = min(rb, most), f = min(rf, most), p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX + b, y: r.minY))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: f)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: f)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: b)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: b)
        p.closeSubpath()
        return p
    }

    private static func draw(_ c: Car, _ g: CGContext) {
        let L = c.length, W = c.width, corner = W * 0.14, nose = W * 0.36, side = max(0.8, W * 0.12), depth = max(1.2, W * 0.2), inset = max(1, W * 0.2)
        func body(_ y: CGFloat = 0) -> CGPath { outline(CGRect(x: 0, y: y, width: L, height: W), c.back ? nose : corner, c.front ? nose : corner) }
        func fill(_ p: CGPath, _ color: UInt32) {
            g.addPath(p)
            g.setFillColor(UIColor(hex: color).cgColor)
            g.fillPath()
        }
        func stroke(_ p: CGPath, _ color: UIColor, _ width: CGFloat) {
            g.addPath(p)
            g.setLineWidth(width)
            g.setLineJoin(.round)
            g.setStrokeColor(color.cgColor)
            g.strokePath()
        }
        if !c.tunnel { // its shadow
            let shade = UIColor(red: 10 / 255, green: 14 / 255, blue: 20 / 255, alpha: 1), p = body(min(1.5, W * 0.08))
            stroke(p, shade.withAlphaComponent(0.12), min(3, W * 0.25))
            g.addPath(p)
            g.setFillColor(shade.withAlphaComponent(0.24).cgColor)
            g.fillPath()
        }
        g.saveGState()
        g.setAlpha(c.tunnel ? 0.5 : 1)
        fill(body(), c.fill)
        if W >= 6 { // the roof
            let x0 = (c.back ? nose : corner) * 0.6 + inset * 0.5, x1 = L - (c.front ? nose + W * 0.32 : corner * 0.6 + inset * 0.5), r = max(0.5, W * 0.08)
            if x1 > x0 { fill(outline(CGRect(x: x0, y: inset, width: x1 - x0, height: W - 2 * inset), r, r), VehicleLook.shade(c.fill, 1.22)) }
        }
        if W >= 5 { // the windscreens
            for x in [c.front ? L - nose * 0.55 - depth : -1, c.back ? nose * 0.55 : -1] where x >= 0 {
                fill(outline(CGRect(x: x, y: side, width: depth, height: W - 2 * side), depth * 0.4, depth * 0.4), c.dark ? 0x9FC3EA : 0x1C2A3D)
            }
        }
        g.restoreGState()
        if c.tunnel { g.setLineDash(phase: 0, lengths: [max(3, W * 0.4), max(2, W * 0.3)]) }
        stroke(body(), UIColor(hex: VehicleLook.shade(c.fill, 0.55)), W >= 10 ? 1.3 : 1)
        guard !c.doors.isEmpty, !c.tunnel else { return }
        let half = min(4, W * 0.22), doors = CGMutablePath()
        for d in c.doors { doors.addLines(between: [CGPoint(x: d - half, y: W), CGPoint(x: d + half, y: W)]) }
        stroke(doors, UIColor(hex: c.dark ? 0xD4DBE3 : 0xEEF0F2), 1.5)
    }

    // MARK: On a tilted map

    private static let walls: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 300; return c }()

    /// The side of a part with its row of windows, to be laid over it whatever its length.
    static func side(_ fill: UInt32) -> UIImage { wall(fill, side: true) }
    /// Its rear or front, with one window.
    static func end(_ fill: UInt32) -> UIImage { wall(fill, side: false) }

    private static func wall(_ fill: UInt32, side: Bool) -> UIImage {
        let key = "\(fill)|\(side)" as NSString
        if let hit = walls.object(forKey: key) { return hit }
        let size = CGSize(width: side ? 60 : 24, height: 20)
        let image = UIGraphicsImageRenderer(size: size).image { r in
            let g = r.cgContext
            g.setFillColor(UIColor(hex: VehicleLook.shade(fill, side ? 0.84 : 0.74)).cgColor)
            g.fill(CGRect(origin: .zero, size: size))
            g.setFillColor(UIColor(hex: 0x151515).withAlphaComponent(0.42).cgColor)
            g.fill(CGRect(x: size.width * (side ? 0.05 : 0.14), y: size.height * 0.2, width: size.width * (side ? 0.9 : 0.72), height: size.height * 0.34))
        }
        walls.setObject(image, forKey: key)
        return image
    }
}

extension MapIcon {
    /// A vehicle's badge: what it is and, from near, its line's number in the line's colours (`vh` in the web's src/app/overlays.ts). One that is not
    /// in the timetable has a yellow rim.
    static func vehicle(_ line: ShownLine, _ mode: Kante_V1_Mode, extra: Bool = false, named: Bool = true) -> MapIcon {
        let color = LineColors.color(for: line), text = named ? line.label : "", f = MapDraw.font(14, .heavy), h: CGFloat = 26, glyph = VehicleArt.glyph(mode)
        let w = text.isEmpty ? h : max(h, 36 + MapDraw.width(text, f))
        return MapIcon(key: "vehicle|\(glyph.name)|\(color.bg)|\(color.fg)|\(text)|\(extra)", size: CGSize(width: w, height: h), bleed: 6) { g, r, theme in
            let plain: UInt32 = theme.dark ? 0x0B0D10 : 0xFFFFFF, rim: CGFloat = extra ? 2.2 : 1.5, ink = UIColor(hex: color.fg)
            MapDraw.shadow(g) { MapDraw.pill(g, r.insetBy(dx: -rim, dy: -rim), UIColor(hex: extra ? 0xFFD34B : LineColors.contrast(color.bg, plain) < 1.25 ? color.fg : plain)) }
            MapDraw.pill(g, r, UIColor(hex: color.bg))
            if !text.isEmpty { MapDraw.text(text, at: CGPoint(x: r.minX + 27, y: r.midY), f, ink) }
            g.translateBy(x: r.minX + (text.isEmpty ? 4 : 5), y: r.minY + 4)
            g.scaleBy(x: 18 / 24, y: 18 / 24)
            for (d, width) in glyph.paths { MapDraw.path(g, d, width, ink) }
        }
    }
}

extension VehicleArt {
    /// What a vehicle is, drawn in a field of 24 (`VEHICLE_GLYPH` there): paths and how wide they are. (A dot is a line of no length.)
    fileprivate static func glyph(_ mode: Kante_V1_Mode) -> (name: String, paths: [(String, CGFloat)]) {
        switch mode {
        case .rail, .rack: ("rail", [("M8 2.5h8a4 4 0 0 1 4 4V15a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6.5a4 4 0 0 1 4-4zM4 10h16M8 17l-2 3M16 17l2 3", 2.2), ("M3 21h18", 2.4), ("M8.6 13.6h.01M15.4 13.6h.01", 2.6)])
        case .tram, .metro: ("tram", [("M9 5.5h6a3 3 0 0 1 3 3v5.5a3 3 0 0 1-3 3H9a3 3 0 0 1-3-3V8.5a3 3 0 0 1 3-3z", 2.2), ("M6 11.5h12M9.5 20.5l1-3.5M14.5 20.5l-1-3.5M12 5.5V3M9 3h6", 2.2),
                                      ("M9.5 14.2h.01M14.5 14.2h.01", 2.6)])
        case .boat: ("boat", [("M3 18.5c1.5 1.4 3 1.4 4.5 0s3-1.4 4.5 0 3 1.4 4.5 0 3-1.4 4.5 0M5.2 15l-1-4h15.6l-1 4M8 11V6.5h8V11M12 6.5V4", 2.2)])
        case .cableway, .lift: ("cable", [("M3 5.5l18-2.5M12 4.3V8M7 13h10", 2.2), ("M9.5 8h5a2.5 2.5 0 0 1 2.5 2.5v5.5a2.5 2.5 0 0 1-2.5 2.5h-5a2.5 2.5 0 0 1-2.5-2.5V10.5a2.5 2.5 0 0 1 2.5-2.5z", 2.2)])
        case .funicular: ("funicular", [("M3 20.5L21 9.5M6.5 16.6V11l9-5.5v5.6M6.5 13.4l9-5.5", 2.2)])
        default: ("bus", [("M7.5 3.5h9a2.5 2.5 0 0 1 2.5 2.5v8.5a2.5 2.5 0 0 1-2.5 2.5h-9a2.5 2.5 0 0 1-2.5-2.5V6a2.5 2.5 0 0 1 2.5-2.5z", 2.2), ("M5 10.5h14M3 6v3.5M21 6v3.5", 2.2),
                          ("M8.2 19h.01M15.8 19h.01", 3.8), ("M8.6 13.8h.01M15.4 13.8h.01", 2.6)])
        }
    }
}
