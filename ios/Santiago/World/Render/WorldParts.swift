import CoreLocation

/// The parts of the world, in the app and in the scenes: each part's branch adds its own line.
enum WorldParts {
    static func add(to r: WorldRenderer) {
        #if DEBUG
        r.add(GridPart(CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)))
        #endif
    }
}
