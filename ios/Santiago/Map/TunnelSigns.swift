import CoreLocation
import OSLog
import MapLibre
import UIKit

/// The round signs where roads go into a tunnel (`tunnel-portals` in the web's src/app/xray.ts), read from the ground's own tiles once they are drawn.
/// They are the ground's, under its names: where a name lies there is no sign.
final class TunnelSigns {
    static let id = "tunnel-portals"
    private static let from: Float = 14
    private static let log = Logger(subsystem: "santiago", category: "Tunnels")
    private var portals: [CLLocationCoordinate2D] = []
    /// Where they were looked for last.
    private var built: MapCameraFrame?

    /// Another style.
    func again(in style: MLNStyle, _ theme: MapTheme) {
        built = nil
        style.setImage(MapIcon.tunnel.image(theme), forName: Self.id)
        let source = MLNShapeSource(identifier: Self.id, shape: MLNPointCollectionFeature(coordinates: portals, count: UInt(portals.count))), layer = MLNSymbolStyleLayer(identifier: Self.id, source: source)
        style.addSource(source)
        layer.minimumZoomLevel = Self.from
        layer.iconImageName = NSExpression(forConstantValue: Self.id)
        layer.iconPadding = NSExpression(forConstantValue: 1)
        if let slot = style.layer(withIdentifier: MapStyle.shapes) { style.insertLayer(layer, below: slot) } else { style.addLayer(layer) }
    }

    /// The map stands still, and all of its ground is there.
    func look(in style: MLNStyle, _ now: MapCameraFrame, box: GeoBox, width: CGFloat) {
        guard now.zoom >= Double(Self.from) - 0.5, let tiles = style.source(withIdentifier: MapStyle.base) as? MLNVectorTileSource else { return }
        if let built, abs(built.zoom - now.zoom) < 0.5, LiveGeo.distM(built.center, now.center) / now.metresPerPoint < width * 0.2 { return }
        built = now
        func lines(_ classes: [String], inTunnels: Bool) -> [[CLLocationCoordinate2D]] {
            tiles.features(sourceLayerIdentifiers: ["transportation"], predicate: NSPredicate(format: "class IN %@", classes)).filter { ($0.attribute(forKey: "brunnel") as? String == "tunnel") == inTunnels }.flatMap { f in
                ((f as? MLNMultiPolylineFeature)?.polylines ?? (f as? MLNPolylineFeature).map { [$0] } ?? []).map { l in
                    [CLLocationCoordinate2D](unsafeUninitializedCapacity: Int(l.pointCount)) { all, n in
                        l.getCoordinates(all.baseAddress!, range: NSRange(location: 0, length: Int(l.pointCount)))
                        n = Int(l.pointCount)
                    }
                }
            }
        }
        portals = TunnelPortals.find(major: lines(["motorway", "trunk", "primary", "secondary", "tertiary"], inTunnels: true), minor: lines(["minor"], inTunnels: true),
                                     tracks: lines(["rail"], inTunnels: false), in: box)
        Self.log.info("\(self.portals.count) at \(now.zoom): \(self.portals.map { String(format: "%.5f,%.5f", $0.longitude, $0.latitude) }.joined(separator: " "), privacy: .public)")
        (style.source(withIdentifier: Self.id) as? MLNShapeSource)?.shape = MLNPointCollectionFeature(coordinates: portals, count: UInt(portals.count))
    }
}

extension MapIcon {
    static let tunnel = MapIcon(key: "tunnel", size: CGSize(width: 22, height: 22)) { g, r, theme in
        let ground = UIColor(hex: theme.dark ? 0x262B38 : 0xFFFFFF), c = CGPoint(x: r.midX, y: r.midY)
        MapDraw.disc(g, c, 10, ground)
        MapDraw.ring(g, c, 10, 1.2, UIColor(hex: theme.dark ? 0x8D97B0 : 0x6B7489))
        g.translateBy(x: r.minX, y: r.minY)
        for (d, color) in [("M5.2 16V10.5A5.8 5.8 0 0 1 16.8 10.5V16Z", UIColor(hex: theme.dark ? 0xD6DCEC : 0x3E4760)), ("M8.4 16H13.6L12 10.8H10Z", ground)] {
            g.addPath(SVGPath.path(d))
            g.setFillColor(color.cgColor)
            g.fillPath()
        }
    }
}
