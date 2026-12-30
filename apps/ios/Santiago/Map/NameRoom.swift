import CoreLocation
import UIKit

/// The room the app's own names take on the map, for swisstopo's to keep out of: without it "Köniz" the town and "Köniz" the
/// station lie on each other.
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

    private var taken: [Taken] = []

    func take(_ now: [Taken], in engine: MapEngineView) {
        guard now != taken else { return }
        taken = now
        let rects = now.map { t in
            [
                t.at.longitude,
                t.at.latitude,
                Double(t.area.minX),
                Double(t.area.minY),
                Double(t.area.maxX),
                Double(t.area.maxY)
            ]
        }
        if let data = try? JSONEncoder().encode(rects) {
            engine.update(channel: "obstacles", json: String(decoding: data, as: UTF8.self))
        }
    }
}
