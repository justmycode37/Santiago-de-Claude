import CoreLocation
import UIKit

/// The names of swisstopo's map in the world in 3D, where the flat map with its own is hidden (docs/map-3d.md): `NamePart` finds and draws them,
/// here they become markers like the stops, so that all names on the map share one layout and go behind a mountain together.
final class WorldNamesLayer: MapLayer {
    let part = NamePart()
    private weak var surface: MapSurface?
    private var pictures: [NamePicture.Key: UIImage] = [:]
    private var names: [NamePart.Shown] = []

    /// The world is seen: else the flat map has its own names.
    var isShown = false { didSet { if isShown != oldValue { draw() } } }

    /// How far a summit's name stands above it.
    private static let line = 14.0

    init() { part.show = { [weak self] in self?.names = $0; self?.draw() } }

    func attach(to surface: MapSurface) {
        self.surface = surface
        draw()
    }

    private func draw() {
        guard let surface else { return }
        guard isShown else { surface.setMarkers([]); return }
        var kept: [NamePicture.Key: UIImage] = [:]
        surface.setMarkers(names.map { n in
            let key = n.picture.key, image = pictures[key] ?? UIImage(cgImage: n.picture.image, scale: CGFloat(n.picture.image.width) / n.picture.size.width, orientation: .up)
            kept[key] = image
            return marker(n, image)
        })
        pictures = kept
    }

    private func marker(_ n: NamePart.Shown, _ image: UIImage) -> MapMarker {
        let stand = n.name.stand, look = n.name.look, edge = n.picture.edge, ink = UIColor(red: CGFloat(look.ink.x), green: CGFloat(look.ink.y), blue: CGFloat(look.ink.z), alpha: 1)
        // (the anchor is one of the text's box, the halo is round it)
        let text = CGSize(width: image.size.width - 2 * edge, height: image.size.height - 2 * edge)
        var at = CGPoint(x: stand.moved.x - stand.anchor.x * text.width - edge, y: stand.moved.y - stand.anchor.y * text.height - edge), icon = Self.nothing
        if n.name.kind == .peak {
            icon = Self.peak(ink)
            at = CGPoint(x: -image.size.width / 2, y: -Self.line - text.height - edge)
        } else if let spot = stand.spot.flatMap({ MapPictures.spot($0, line: ink) }) {
            icon = spot
        }
        // (a quarter's name stands somewhere in its middle: a little higher or lower it still does, and a stop's dot has room)
        let mayMove = stand.spot == nil && [.place, .area, .water, .street].contains(n.name.kind), origins = (mayMove ? [0, -13, 13] : [0]).map { CGPoint(x: at.x, y: at.y + $0) }
        var m = MapMarker(id: n.name.id, coordinate: n.name.at, icon: icon)
        (m.name, m.writing, m.importance, m.band) = (n.name.text, MapWriting(image: image, origins: origins, edge: edge), n.name.importance, .base)
        return m
    }

    private static let nothing = MapIcon(key: "|nothing", size: CGSize(width: 1, height: 1)) { _, _, _ in }
    /// A thin line up from the summit.
    private static func peak(_ ink: UIColor) -> MapIcon {
        MapIcon(key: "|peak", size: CGSize(width: 3, height: line), anchor: CGPoint(x: 0.5, y: 1)) { g, r, _ in
            g.setFillColor(ink.cgColor)
            g.fill(CGRect(x: r.midX - 0.5, y: r.minY, width: 1, height: r.height))
            MapDraw.disc(g, CGPoint(x: r.midX, y: r.maxY - 1.5), 1.5, ink)
        }
    }
}
