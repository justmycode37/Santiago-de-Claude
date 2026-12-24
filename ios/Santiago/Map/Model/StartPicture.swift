import CoreGraphics
import CoreLocation
import Foundation

/// What is known of the picture of the ground where the app opens: it is on the screen at the next start until the map has drawn itself
/// (src/map-picture-format.ts and src/app/map-picture.ts of the web app).
nonisolated struct StartPicture: Codable, Equatable {
    /// What is in its middle.
    var latitude: Double, longitude: Double
    /// Where on it the place the map opens at was (a sheet over the map moves that up).
    var at: CGPoint
    var zoom: Double, size: CGSize, style: String, taken: Date

    var centre: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    /// How far to move the picture so that `open`, where the map opens now, is where that place was; nil where little of it would be left on the screen.
    func shift(to open: CLLocationCoordinate2D) -> CGVector? {
        let world = MapZoom.tile * pow(2, zoom)
        let x = (open.longitude - longitude) / 360 * world + size.width / 2, y = (MapFit.mercatorY(open.latitude) - MapFit.mercatorY(latitude)) * world + size.height / 2
        let by = CGVector(dx: (at.x - x).rounded(), dy: (at.y - y).rounded())
        return abs(by.dx) <= size.width / 3 && abs(by.dy) <= size.height / 3 ? by : nil
    }

    /// It is of this screen, and the map opens as it did.
    func fits(_ screen: CGSize, zoom: Double, style: String) -> Bool { size == screen && self.zoom == zoom && self.style == style }

    /// Another of `new`'s place would show the same.
    func isAsGood(as new: StartPicture) -> Bool {
        fits(new.size, zoom: new.zoom, style: new.style) && LiveGeo.distM(centre, new.centre) < 40 && new.taken.timeIntervalSince(taken) < 7 * 86_400
    }
}

/// Keeps it on the phone: its words among the app's settings, the picture among what iOS may throw away.
struct StartPictureStore {
    let defaults: UserDefaults
    private static let key = "santiago.map.picture"
    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "map-start.jpg")

    var kept: StartPicture? { defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(StartPicture.self, from: $0) } }
    var image: Data? { try? Data(contentsOf: Self.file) }

    func keep(_ p: StartPicture, _ image: Data) {
        guard (try? image.write(to: Self.file, options: .atomic)) != nil, let words = try? JSONEncoder().encode(p) else { return }
        defaults.set(words, forKey: Self.key)
    }

    func forget() {
        defaults.removeObject(forKey: Self.key)
        try? FileManager.default.removeItem(at: Self.file)
    }
}
