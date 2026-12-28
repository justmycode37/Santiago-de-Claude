import CoreLocation
import UIKit

/// The traveller's dot, which way the phone points, and how far off it may be.
final class WhereYouAre: MapLayer {
    /// (the map's own: a late look at it may come when it has gone, as in `MapHost.model`)
    private weak var map: MapModel?
    /// Fixes come about once a second: it glides from one to the next.
    static let glide = 1.0
    private var last: CLLocationCoordinate2D?
    /// (made once: two colours made anew are not equal, and the circle would be drawn again with each turn of the phone)
    private static let haze = UIColor(Palette.accent).withAlphaComponent(0.12)

    init(map: MapModel) {
        self.map = map
    }

    func attach(to surface: MapSurface) {
        surface.observe { [weak self, weak surface] in
            guard let self, let surface else { return }
            draw(on: surface)
        }
    }

    /// (far from the last place it is there at once)
    static func seconds(from a: CLLocationCoordinate2D?, to b: CLLocationCoordinate2D) -> Double {
        guard let a else { return 0 }
        return LiveGeo.distM(a, b) < 200 ? glide : 0
    }

    private func draw(on surface: MapSurface) {
        guard let map else { return }
        guard map.showsUser, var here = map.here else { surface.setMarkers([]); surface.setShapes([]); return }
        // (in a vehicle the dot goes with it, frame by frame: `MapHost.carry`)
        // (…as long as the map has that vehicle: where it was last says nothing any more)
        let carried = map.carried == nil || map.carriedPlace(0) == nil ? nil : surface.host.carried
        if let carried { here = (carried.at, nil) }
        var dot = MapMarker(id: "you", coordinate: here.at, icon: .you)
        dot.band = .user
        dot.order = 1
        dot.spoken = String(localized: "My location")
        dot.height = carried?.sea
        // (on a tilted map it stands on this: on the bridge, the platform or the street)
        var foot = MapMarker(id: "foot", coordinate: here.at, icon: .youFoot)
        foot.band = .user
        foot.rotation = 0
        (foot.liesFlat, foot.isFoot) = (true, true)
        foot.height = carried?.sea
        var list = [foot, dot]
        if let facing = map.facing {
            var cone = MapMarker(id: "cone", coordinate: here.at, icon: .youFace)
            cone.band = .user
            cone.rotation = facing
            cone.height = carried?.sea
            cone.order = 0.5
            cone.liesFlat = true
            list.append(cone)
        }
        surface.setMarkers(list, moving: carried == nil ? Self.seconds(from: last, to: here.at) : 0)
        last = here.at
        guard let r = here.accuracy,
              r > 15 else { surface.setShapes([]); return } // (nearer it would hide behind the dot)
        surface.setShapes([MapShape(
            id: "accuracy",
            geometry: .circle(here.at, radius: r),
            fill: Self.haze,
            band: .user
        )])
    }
}

extension MapIcon {
    static let you = MapIcon(key: "|you", size: CGSize(width: 22, height: 22), bleed: 5) { g, r, theme in
        let c = CGPoint(x: r.midX, y: r.midY)
        MapDraw.shadow(g, blur: 4, y: 1, alpha: 0.3) { MapDraw.disc(g, c, 11, .white) }
        MapDraw.disc(g, c, 8, theme.accent)
    }

    /// What it stands on: a soft shadow and a ring round it, flat on the ground.
    static let youFoot = MapIcon(key: "|foot", size: CGSize(width: 46, height: 46)) { g, r, theme in
        let c = CGPoint(x: r.midX, y: r.midY), ink = UIColor.black
        let colors = [
            ink.withAlphaComponent(theme.dark ? 0.55 : 0.32).cgColor,
            ink.withAlphaComponent(0).cgColor
        ] as CFArray
        if let fade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.35, 1]) {
            g.drawRadialGradient(fade, startCenter: c, startRadius: 0, endCenter: c, endRadius: 17, options: [])
        }
        g.setStrokeColor(theme.accent.withAlphaComponent(0.7).cgColor)
        g.setLineWidth(2)
        g.strokeEllipse(in: CGRect(x: c.x - 20, y: c.y - 20, width: 40, height: 40))
    }

    /// (points up, to the north; the map turns it)
    static let youFace = MapIcon(key: "|face", size: CGSize(width: 96, height: 96)) { g, r, theme in
        let c = CGPoint(x: r.midX, y: r.midY)
        g.move(to: c)
        g.addArc(center: c, radius: r.width / 2, startAngle: -.pi / 2 - 0.5, endAngle: -.pi / 2 + 0.5, clockwise: false)
        g.closePath()
        g.clip()
        let colors = [
            theme.accent.withAlphaComponent(0.55).cgColor,
            theme.accent.withAlphaComponent(0).cgColor
        ] as CFArray
        guard let fade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.2, 1])
        else { return }
        g.drawRadialGradient(fade, startCenter: c, startRadius: 0, endCenter: c, endRadius: r.width / 2, options: [])
    }
}
