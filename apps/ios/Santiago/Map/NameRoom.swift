import CoreLocation
import MapLibre
import UIKit

/// The room the app's own names take on the map, for swisstopo's to keep out of: without it "Köniz" the town and "Köniz" the
/// station lie on each other. The style has a layer for it that shows nothing (scripts/build-map-style.mjs).
final class NameRoom {
    struct Taken: Equatable {
        var at: CLLocationCoordinate2D
        /// The name's rectangle, seen from the point on the map.
        var area: CGRect

        static func == (a: Taken,
                        b: Taken) -> Bool
        {
            a.at.latitude == b.at.latitude && a.at.longitude == b.at.longitude && a.area == b.area
        }
    }

    private static let id = "name-room"
    private var taken: [Taken] = []

    /// - Parameter fresh: another style, that knows of none yet
    func take(_ now: [Taken], in style: MLNStyle?, fresh: Bool = false) {
        guard fresh || now != taken,
              let source = style?.source(withIdentifier: Self.id) as? MLNShapeSource else { return }
        taken = now
        source.shape = MLNShapeCollectionFeature(shapes: now.map { t in
            let f = MLNPointFeature()
            f.coordinate = t.at
            f.attributes = ["picture": Self.picture(t.area.size), "offset": [t.area.midX, t.area.midY]]
            return f
        })
    }

    func again(in style: MLNStyle) {
        take(taken, in: style, fresh: true)
    }

    /// (rounded up: a few sizes serve all names)
    private static func picture(_ s: CGSize)
        -> String
    {
        "room|\(Int((s.width / 12).rounded(.up)) * 12)|\(Int((s.height / 6).rounded(.up)) * 6)"
    }

    /// MapLibre asks for a picture it does not know.
    static func image(_ name: String) -> UIImage? {
        let p = name.split(separator: "|")
        guard p.count == 3, p[0] == "room", let w = Double(p[1]), let h = Double(p[2]) else { return nil }
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h)).image { _ in }
    }
}
