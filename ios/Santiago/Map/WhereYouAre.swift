import CoreLocation
import UIKit

/// The traveller's dot as on the web (`.user-dot` in index.html, src/app/location.ts): which way the phone points, and how far off it may be.
final class WhereYouAre: MapLayer {
    /// (the map's own: a late look at it may come when it has gone, as in `MapHost.model`)
    private weak var map: MapModel?
    private weak var surface: MapSurface?
    /// Fixes come about once a second: it glides from one to the next.
    static let glide = 1.0
    private var last: CLLocationCoordinate2D?
    /// (made once: two colours made anew are not equal, and the circle would be drawn again with each turn of the phone)
    private static let edge = UIColor(hex: 0x0A84FF).withAlphaComponent(0.45)

    init(map: MapModel) { self.map = map }

    func attach(to surface: MapSurface) {
        self.surface = surface
        surface.observe { [weak self] in if let self, let surface = self.surface { draw(on: surface) } }
    }

    /// (far from the last place it is there at once)
    static func seconds(from a: CLLocationCoordinate2D?, to b: CLLocationCoordinate2D) -> Double {
        guard let a else { return 0 }
        return LiveGeo.distM(a, b) < 200 ? glide : 0
    }

    private func draw(on surface: MapSurface) {
        guard let map else { return }
        guard map.showsUser, let here = map.here else { surface.setMarkers([]); surface.setShapes([]); return }
        var dot = MapMarker(id: "you", coordinate: here.at, icon: .you)
        dot.band = .user
        dot.order = 1
        dot.spoken = String(localized: "My location")
        var pulse = MapMarker(id: "pulse", coordinate: here.at, icon: .youPulse)
        pulse.band = .user
        pulse.beats = true
        pulse.isLight = true
        var list = [pulse, dot]
        if let facing = map.facing {
            var beam = MapMarker(id: "beam", coordinate: here.at, icon: .youBeam(spread: facing.spread))
            beam.band = .user
            beam.order = 0.5
            beam.isLight = true
            beam.rotation = facing.degrees
            beam.alpha = min(1, 0.45 + 15 / facing.spread)
            list.append(beam)
        }
        surface.setMarkers(list, moving: Self.seconds(from: last, to: here.at))
        last = here.at
        // (a ring that would hide behind the pulse is none)
        guard let r = here.accuracy, 2 * r / surface.camera.metresPerPoint >= 40 else { surface.setShapes([]); return }
        surface.setShapes([MapShape(id: "accuracy", geometry: .circle(here.at, radius: r), stroke: Self.edge, width: 1, band: .user)])
    }

    func cameraSettled(_ viewport: MapViewport) { if let surface { draw(on: surface) } }
}

extension MapIcon {
    private static let blue = UIColor(hex: 0x0A84FF)

    static let you = MapIcon(key: "|you", size: CGSize(width: 22, height: 22), bleed: 6) { g, r, theme in
        let c = CGPoint(x: r.midX, y: r.midY)
        MapDraw.shadow(g, blur: 5, y: 1, alpha: 0.3) { MapDraw.disc(g, c, 11, .white) }
        MapDraw.disc(g, c, 7.5, blue)
    }

    static let youPulse = MapIcon(key: "|pulse", size: CGSize(width: 50, height: 50)) { g, r, theme in
        MapDraw.disc(g, CGPoint(x: r.midX, y: r.midY), 25, blue.withAlphaComponent(0.22))
    }

    /// The beam, as wide as the compass is unsure: `spread` is half its angle. (Points up, to the north; the map turns it.)
    static func youBeam(spread: Double) -> MapIcon {
        let half = min(180, (spread / 2).rounded() * 2)
        return MapIcon(key: "|beam|\(half)", size: CGSize(width: 120, height: 120)) { g, r, theme in
            let c = CGPoint(x: r.midX, y: r.midY), space = CGColorSpaceCreateDeviceRGB(), all = 2 * half / 360, soft = 4 / 360.0
            guard let away = CGGradient(colorsSpace: space, colors: [blue.withAlphaComponent(0.8).cgColor, blue.withAlphaComponent(0).cgColor] as CFArray, locations: [0.15, 1]),
                  let across = CGGradient(colorsSpace: space, colors: [0, 1, 1, 0].map { UIColor(white: 0, alpha: $0).cgColor } as CFArray, locations: [0, soft, all - soft, all].map { CGFloat($0) }) else { return }
            g.beginTransparencyLayer(auxiliaryInfo: nil)
            g.drawRadialGradient(away, startCenter: c, startRadius: 0, endCenter: c, endRadius: 60, options: [])
            g.setBlendMode(.destinationIn)
            CGContextDrawConicGradient(g, across, c, -(90 + half) * .pi / 180)
            g.endTransparencyLayer()
        }
    }
}
