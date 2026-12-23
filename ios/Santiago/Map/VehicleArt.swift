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
        var dark: Bool
        /// Below ground: see-through, with a dashed edge.
        var tunnel = false
        /// Points from the rear to each door.
        var doors: [CGFloat] = []
    }

    /// Room round a part for its edge and shadow.
    static let margin: CGFloat = 3
    private static let cache: NSCache<Key, UIImage> = { let c = NSCache<Key, UIImage>(); c.countLimit = 2500; return c }()
    private final class Key: NSObject {
        let car: Car
        init(_ c: Car) { car = c }
        override var hash: Int { car.hashValue }
        override func isEqual(_ o: Any?) -> Bool { (o as? Key)?.car == car }
    }

    static func image(_ car: Car) -> UIImage {
        let key = Key(car)
        if let hit = cache.object(forKey: key) { return hit }
        let image = UIGraphicsImageRenderer(size: CGSize(width: car.length + 2 * margin, height: car.width + 2 * margin)).image { r in
            r.cgContext.translateBy(x: margin, y: margin)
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
        let body = outline(CGRect(x: 0, y: 0, width: L, height: W), c.back ? nose : corner, c.front ? nose : corner)
        func fill(_ p: CGPath, _ color: UInt32, _ alpha: CGFloat = 1) {
            g.addPath(p)
            g.setFillColor(UIColor(hex: color).withAlphaComponent(alpha).cgColor)
            g.fillPath()
        }
        let see: CGFloat = c.tunnel ? 0.5 : 1
        if c.tunnel { fill(body, c.fill, see) } else {
            g.saveGState()
            g.setShadow(offset: CGSize(width: 0, height: min(1, W * 0.06)), blur: min(3, W * 0.25), color: UIColor(hex: 0x0A0E14).withAlphaComponent(0.4).cgColor)
            fill(body, c.fill)
            g.restoreGState()
        }
        if W >= 6 { // the roof
            let x0 = (c.back ? nose : corner) * 0.6 + inset * 0.5, x1 = L - (c.front ? nose + W * 0.32 : corner * 0.6 + inset * 0.5), r = max(0.5, W * 0.08)
            if x1 > x0, W > 2 * inset { fill(outline(CGRect(x: x0, y: inset, width: x1 - x0, height: W - 2 * inset), r, r), VehicleLook.shade(c.fill, 1.22), see) }
        }
        if W >= 5 { // the windscreens
            for x in [c.front ? L - nose * 0.55 - depth : -1, c.back ? nose * 0.55 : -1] where x >= 0 {
                fill(outline(CGRect(x: x, y: side, width: depth, height: W - 2 * side), depth * 0.4, depth * 0.4), c.dark ? 0x9FC3EA : 0x1C2A3D, see)
            }
        }
        g.addPath(body)
        g.setLineWidth(W >= 10 ? 1.3 : 1)
        if c.tunnel { g.setLineDash(phase: 0, lengths: [max(3, W * 0.4), max(2, W * 0.3)]) }
        g.setStrokeColor(UIColor(hex: VehicleLook.shade(c.fill, 0.55)).cgColor)
        g.strokePath()
        g.setLineDash(phase: 0, lengths: [])
        guard !c.tunnel, !c.doors.isEmpty else { return }
        g.setStrokeColor(UIColor(hex: c.dark ? 0xD4DBE3 : 0xEEF0F2).cgColor)
        g.setLineWidth(1.5)
        let half = min(4, W * 0.22)
        for d in c.doors {
            g.move(to: CGPoint(x: d - half, y: W))
            g.addLine(to: CGPoint(x: d + half, y: W))
        }
        g.strokePath()
    }

    // MARK: On a tilted map

    private static let walls: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 300; return c }()

    /// The side of a part with its row of windows, to be laid over it whatever its length.
    static func side(_ fill: UInt32, dark: Bool) -> UIImage { wall(fill, dark, side: true) }
    /// Its rear or front, with one window.
    static func end(_ fill: UInt32, dark: Bool) -> UIImage { wall(fill, dark, side: false) }

    private static func wall(_ fill: UInt32, _ dark: Bool, side: Bool) -> UIImage {
        let key = "\(fill)|\(dark)|\(side)" as NSString
        if let hit = walls.object(forKey: key) { return hit }
        let size = CGSize(width: side ? 60 : 24, height: 20)
        let image = UIGraphicsImageRenderer(size: size).image { r in
            let g = r.cgContext, all = CGRect(origin: .zero, size: size)
            g.setFillColor(UIColor(hex: VehicleLook.shade(fill, side ? 0.72 : 0.62)).cgColor)
            g.fill(all)
            g.setFillColor(UIColor(hex: VehicleLook.shade(fill, 0.55)).cgColor)
            g.fill([CGRect(x: 0, y: 0, width: size.width, height: 1), CGRect(x: 0, y: size.height - 1.5, width: size.width, height: 1.5),
                    CGRect(x: 0, y: 0, width: 1, height: size.height), CGRect(x: size.width - 1, y: 0, width: 1, height: size.height)])
            g.setFillColor(UIColor(hex: dark ? 0x9FC3EA : 0x1C2A3D).cgColor)
            g.fill(CGRect(x: size.width * (side ? 0.06 : 0.14), y: size.height * 0.18, width: size.width * (side ? 0.88 : 0.72), height: size.height * 0.37))
        }
        walls.setObject(image, forKey: key)
        return image
    }
}

extension MapIcon {
    /// A vehicle's badge in its line's colour: the kind of vehicle, and from close the line. One that is not in the
    /// timetable has a rim in sun.
    static func vehicle(_ line: ShownLine, labelled: Bool, extra: Bool) -> MapIcon {
        let color = LineColors.color(for: line), f = MapDraw.font(14, .heavy), h: CGFloat = 26, text = labelled ? line.label : ""
        let w = text.isEmpty ? h : max(h, 36 + MapDraw.width(text, f))
        return MapIcon(key: "vehicle|\(color.bg)|\(color.fg)|\(line.mode.rawValue)|\(text)|\(extra)", size: CGSize(width: w, height: h), bleed: 5) { g, r, theme in
            let rim = extra ? 2.2 : 1.5
            MapDraw.shadow(g) { MapDraw.pill(g, r.insetBy(dx: -rim, dy: -rim), extra ? UIColor(hex: MapDraw.walk) : theme.casing) }
            MapDraw.pill(g, r, UIColor(hex: color.bg))
            let ink = UIColor(hex: color.fg)
            MapDraw.symbol(line.mode.symbol, at: CGPoint(x: text.isEmpty ? r.midX : r.minX + 15, y: r.midY), size: 12, weight: .bold, ink)
            if !text.isEmpty { MapDraw.text(text, at: CGPoint(x: r.minX + 27, y: r.midY), f, ink) }
        }
    }
}
