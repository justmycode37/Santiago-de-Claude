import UIKit

/// The pictures of the vehicles seen from above (apps/web/src/app/live-vehicles.ts `drawVehicle`): each part drawn once per size and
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
        /// The real vehicle's car it is (`VehicleRoster.cars`), once its picture is there: drawn instead of the plain shape.
        var top: Int?, isTurned = false
        /// Points a metre: what stands out of a car, its mirrors for one, needs room.
        var metre: CGFloat = 0
        fileprivate var margin: CGFloat { max(
            VehicleArt.margin,
            top == nil ? 0 : (metre * VehicleModel.room).rounded(.up)
        ) }
    }

    /// Room round a part for its edge and shadow.
    private static let margin: CGFloat = 3
    private static let cache: NSCache<Key, UIImage> = { let c = NSCache<Key, UIImage>(); c.countLimit = 2500; return c
    }()
    private final class Key: NSObject {
        let car: Car
        init(_ c: Car) {
            car = c
        }
        override var hash: Int { car.hashValue }
        override func isEqual(_ o: Any?) -> Bool {
            (o as? Key)?.car == car
        }
    }

    /// That picture, if it is drawn already.
    static func drawn(_ car: Car) -> UIImage? {
        cache.object(forKey: Key(car))
    }

    static func image(_ car: Car) -> UIImage {
        let key = Key(car)
        if let hit = cache.object(forKey: key) { return hit }
        let image = UIGraphicsImageRenderer(size: CGSize(
            width: car.length + 2 * car.margin,
            height: car.width + 2 * car.margin
        )).image { r in
            r.cgContext.translateBy(x: car.margin, y: car.margin)
            draw(car, r.cgContext)
        }
        // (what it was to be drawn from went this moment: a plain one, for now)
        if car.top.map({ VehicleTops.shared.picture($0) != nil }) ?? true { cache.setObject(image, forKey: key) }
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
        let L = c.length, W = c.width, corner = W * 0.16, nose = W * 0.38, side = max(0.8, W * 0.14), depth = max(
            1.2,
            W * 0.2
        ), inset = max(1, W * 0.2)
        let body = outline(CGRect(x: 0, y: 0, width: L, height: W), c.back ? nose : corner, c.front ? nose : corner)
        func fill(_ p: CGPath, _ color: UInt32, _ alpha: CGFloat = 1) {
            g.addPath(p)
            g.setFillColor(UIColor(hex: color).withAlphaComponent(alpha).cgColor)
            g.fillPath()
        }
        if c.tunnel { return fill(body, c.fill, 0.4) }
        let picture = c.top.flatMap(VehicleTops.shared.picture)
        g.saveGState()
        g.setShadow(
            offset: CGSize(width: 0, height: min(0.75, W * 0.05)),
            blur: min(2.5, W * 0.25),
            color: UIColor(white: 0, alpha: 0.3).cgColor
        )
        if let picture {
            // (as long as the way it lies on, and a little wider than it is from further away)
            let along = c.metre * VehicleModel.room, across = along * W / max(
                1,
                c.metre * VehicleTops.shared.width(c.top!)
            )
            g.interpolationQuality = .high
            g.translateBy(x: L / 2, y: W / 2)
            // (Core Graphics draws pictures upside down here)
            g.scaleBy(x: c.isTurned ? -1 : 1, y: c.isTurned ? 1 : -1)
            g.draw(
                picture,
                in: CGRect(x: -L / 2 - along, y: -W / 2 - across, width: L + 2 * along, height: W + 2 * across)
            )
        } else { fill(body, c.fill) }
        g.restoreGState()
        if W >= 6, picture == nil { // the roof
            let x0 = (c.back ? nose : corner) * 0.6 + inset * 0.5,
                x1 = L - (c.front ? nose + W * 0.32 : corner * 0.6 + inset * 0.5), r = max(
                    0.5,
                    W * 0.1
                )
            if x1 > x0, W > 2 * inset { fill(
                outline(CGRect(x: x0, y: inset, width: x1 - x0, height: W - 2 * inset), r, r),
                VehicleLook.shade(c.fill, 1.12)
            ) }
        }
        if W >= 7, picture == nil { // the windscreens
            for x in [c.front ? L - nose * 0.55 - depth : -1, c.back ? nose * 0.55 : -1] where x >= 0 {
                fill(
                    outline(CGRect(x: x, y: side, width: depth, height: W - 2 * side), depth * 0.4, depth * 0.4),
                    0x151515,
                    0.45
                )
            }
        }
        guard !c.doors.isEmpty else { return }
        g.setStrokeColor(UIColor(white: 1, alpha: 0.9).cgColor)
        g.setLineWidth(1.5)
        let half = min(4, W * 0.22)
        for d in c.doors {
            g.move(to: CGPoint(x: d - half, y: W))
            g.addLine(to: CGPoint(x: d + half, y: W))
        }
        g.strokePath()
    }

    // MARK: On a tilted map

    private static let walls: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>(); c.countLimit = 300; return c
    }()

    /// The side of a part with its row of windows, to be laid over it whatever its length.
    static func side(_ fill: UInt32) -> UIImage {
        wall(fill, side: true)
    }
    /// Its rear or front, with one window.
    static func end(_ fill: UInt32) -> UIImage {
        wall(fill, side: false)
    }

    private static func wall(_ fill: UInt32, side: Bool) -> UIImage {
        let key = "\(fill)|\(side)" as NSString
        if let hit = walls.object(forKey: key) { return hit }
        let size = CGSize(width: side ? 60 : 24, height: 20)
        let image = UIGraphicsImageRenderer(size: size).image { r in
            let g = r.cgContext
            g.setFillColor(UIColor(hex: VehicleLook.shade(fill, side ? 0.84 : 0.74)).cgColor)
            g.fill(CGRect(origin: .zero, size: size))
            g.setFillColor(UIColor(hex: 0x151515).withAlphaComponent(0.42).cgColor)
            g.fill(CGRect(
                x: size.width * (side ? 0.05 : 0.14),
                y: size.height * 0.2,
                width: size.width * (side ? 0.9 : 0.72),
                height: size.height * 0.34
            ))
        }
        walls.setObject(image, forKey: key)
        return image
    }
}

extension MapIcon {
    /// A vehicle's badge: its line's number in the line's colours, as `LineBadge` has it.
    /// One that is not in the timetable has a dashed line inside. One without live data is an outline in the line's colour, not filled with it.
    static func vehicle(_ line: ShownLine, extra: Bool = false, isLive: Bool = true) -> MapIcon {
        let color = LineColors.color(for: line), text = line.label
        guard !text.isEmpty else { return vehicleDot(color, isLive: isLive) }
        let f = MapDraw.font(12, .bold)
        return MapIcon(
            key: "vehicle|\(color.bg)|\(color.fg)|\(text)|\(extra)|\(isLive)",
            size: CGSize(width: max(20, MapDraw.width(text, f) + (extra ? 14 : 10)), height: extra ? 20 : 18),
            bleed: 4
        ) { g, r, theme in
            let edge = isLive ? color.bg : LineColors.outline(color, dark: theme.dark, strong: theme.strong),
                ink = isLive ? UIColor(hex: color.fg) : theme.ink
            MapDraw.shadow(g, blur: 2.5, y: 0.5, alpha: 0.25) { MapDraw.pill(g, r, radius: 5.5, UIColor(hex: edge)) }
            if !isLive { MapDraw.pill(g, r.insetBy(dx: 1.5, dy: 1.5), radius: 4, theme.sign) }
            if extra {
                g.addPath(UIBezierPath(
                    roundedRect: r.insetBy(dx: isLive ? 1.75 : 3, dy: isLive ? 1.75 : 3),
                    cornerRadius: isLive ? 4 : 2.5
                ).cgPath)
                g.setLineDash(phase: 0, lengths: [2.5, 2])
                g.setLineWidth(1)
                g.setStrokeColor(ink.cgColor)
                g.strokePath()
            }
            MapDraw.text(text, at: CGPoint(x: r.midX, y: r.midY), f, ink, centred: true)
        }
    }

    /// A vehicle from further away; without live data a ring.
    static func vehicleDot(_ color: LineColor, isLive: Bool = true) -> MapIcon {
        MapIcon(key: "vehicledot|\(color.bg)|\(color.fg)|\(isLive)", size: CGSize(width: 11, height: 11),
                bleed: 3)
        { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY), fill = !isLive ? LineColors.outline(
                color,
                dark: theme.dark,
                strong: theme.strong
            ) : theme.dark ? color.darkLine : color.bg
            MapDraw.shadow(g, blur: 2, y: 0.5, alpha: 0.3) { MapDraw.disc(g, c, r.width / 2, UIColor(hex: fill)) }
            if !isLive { MapDraw.disc(g, c, r.width / 2 - 2, theme.sign) }
        }
    }
}
